import AppKit
import Combine

let spotifyBundleID = "com.spotify.client"

struct Track: Equatable, Sendable {
    let id: String          // spotify:track:…
    let name: String
    let artist: String
    let album: String
    let duration: TimeInterval
    let artworkURL: URL?
}

struct PlayerSnapshot: Sendable {
    var state: String       // "playing" | "paused" | "stopped"
    var position: TimeInterval
    var shuffling: Bool
    var repeating: Bool
    var volume: Double
    var track: Track?
}

/// Runs AppleScript against Spotify on a private serial queue so the UI never blocks.
final class SpotifyScriptRunner: @unchecked Sendable {
    private let queue = DispatchQueue(label: "spotify-island.applescript", qos: .userInitiated)
    private var compiled: [String: NSAppleScript] = [:]
    /// Called (on the runner's queue) when macOS refuses Automation access (error -1743).
    var onPermissionDenied: (@Sendable () -> Void)?

    func run<T: Sendable>(_ source: String, cache: Bool,
                          parse: @escaping @Sendable (NSAppleEventDescriptor) -> T?) async -> T? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.execute(source, cache: cache, parse: parse))
            }
        }
    }

    /// Fire-and-forget command, e.g. `playpause`.
    func send(_ command: String) {
        let source = "tell application id \"\(spotifyBundleID)\" to \(command)"
        queue.async { _ = self.execute(source, cache: false) { _ in true } }
    }

    private func execute<T>(_ source: String, cache: Bool, parse: (NSAppleEventDescriptor) -> T?) -> T? {
        // Never talk to Spotify unless it is already running: a `tell` would launch it.
        guard NSRunningApplication.runningApplications(withBundleIdentifier: spotifyBundleID)
            .contains(where: { !$0.isTerminated }) else { return nil }

        let script: NSAppleScript
        if let cached = compiled[source] {
            script = cached
        } else {
            guard let fresh = NSAppleScript(source: source) else { return nil }
            if cache { compiled[source] = fresh }
            script = fresh
        }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error {
            if (error[NSAppleScript.errorNumber] as? Int) == -1743 { onPermissionDenied?() }
            return nil
        }
        return parse(result)
    }
}

/// Everything the island knows about Spotify. Updates are event driven: Spotify posts a
/// distributed notification on every play/pause/track change, and we only then ask it
/// (one AppleScript call) for the details. Nothing polls in the background.
@MainActor
final class SpotifyController: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var track: Track?
    @Published private(set) var isPlaying = false
    @Published private(set) var shuffling = false
    @Published private(set) var repeating = false
    @Published private(set) var volume: Double = 50
    @Published private(set) var artwork: NSImage?
    @Published private(set) var accent: NSColor = .white
    @Published private(set) var automationDenied = false
    /// Playback position at `anchorDate`; the UI extrapolates while playing.
    @Published private(set) var positionAnchor: TimeInterval = 0
    @Published private(set) var anchorDate = Date()
    /// "Loop this song". Spotify's AppleScript only exposes repeat on/off (whole context),
    /// so repeat-one is done here: just before the song ends we jump back to 0.
    @Published var loopOne = false { didSet { scheduleLoop() } }

    private let runner = SpotifyScriptRunner()
    private var observers: [NSObjectProtocol] = []
    private var loopWork: DispatchWorkItem?
    private var artworkTask: Task<Void, Never>?
    private var loadedArtworkURL: URL?
    private var lastManualSkip = Date.distantPast
    /// Spotify brings its window forward when it gets `play track`. For a moment after we send
    /// one, any Spotify activation is undone and focus goes back to where it was.
    private var keepInBackgroundUntil = Date.distantPast
    private var appBeforePlay: NSRunningApplication?
    private var spotifyWasHidden = false

    private static let statusScript = """
    tell application id "com.spotify.client"
        set res to {player state as string, player position, shuffling, repeating, sound volume}
        try
            set t to current track
            set res to res & {id of t, name of t, artist of t, album of t, duration of t, artwork url of t}
        end try
        return res
    end tell
    """

    init() {
        isRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: spotifyBundleID).isEmpty

        runner.onPermissionDenied = { [weak self] in
            Task { @MainActor in self?.automationDenied = true }
        }

        let distributed = DistributedNotificationCenter.default()
        observers.append(distributed.addObserver(
            forName: Notification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil, queue: .main
        ) { [weak self] note in
            let state = note.userInfo?["Player State"] as? String
            MainActor.assumeIsolated { self?.handlePlaybackChange(state: state) }
        })

        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == spotifyBundleID else { return }
            MainActor.assumeIsolated { self?.spotifyLaunched() }
        })
        observers.append(workspace.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == spotifyBundleID else { return }
            MainActor.assumeIsolated { self?.spotifyQuit() }
        })
        observers.append(workspace.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == spotifyBundleID else { return }
            MainActor.assumeIsolated { self?.spotifyActivated() }
        })
    }

    // MARK: - Reading state

    func position(at date: Date) -> TimeInterval {
        guard isPlaying else { return positionAnchor }
        let p = positionAnchor + date.timeIntervalSince(anchorDate)
        return min(p, track?.duration ?? p)
    }

    func refresh() {
        guard isRunning else { return }
        Task {
            guard let snapshot = await runner.run(Self.statusScript, cache: true, parse: { SpotifyController.parseStatus($0) }) else { return }
            apply(snapshot)
        }
    }

    private func handlePlaybackChange(state: String?) {
        // Spotify posts "Stopped" while quitting; asking it anything then could relaunch it.
        if state == "Stopped" {
            isPlaying = false
            scheduleLoop()
            return
        }
        if let state { isPlaying = (state == "Playing") }
        refresh()
    }

    private func spotifyLaunched() {
        isRunning = true
        // Spotify needs a moment before it answers AppleScript.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    private func spotifyQuit() {
        isRunning = false
        isPlaying = false
        track = nil
        artwork = nil
        loadedArtworkURL = nil
        loopWork?.cancel()
    }

    private nonisolated static func parseStatus(_ d: NSAppleEventDescriptor) -> PlayerSnapshot? {
        guard d.numberOfItems >= 5 else { return nil }
        func string(_ i: Int) -> String { d.atIndex(i)?.stringValue ?? "" }
        func number(_ i: Int) -> Double { d.atIndex(i)?.doubleValue ?? 0 }
        func bool(_ i: Int) -> Bool { d.atIndex(i)?.booleanValue ?? false }

        var snapshot = PlayerSnapshot(state: string(1), position: number(2), shuffling: bool(3),
                                      repeating: bool(4), volume: number(5), track: nil)
        if d.numberOfItems >= 11, !string(6).isEmpty {
            snapshot.track = Track(id: string(6), name: string(7), artist: string(8), album: string(9),
                                   duration: number(10) / 1000, // Spotify reports milliseconds
                                   artworkURL: URL(string: string(11)))
        }
        return snapshot
    }

    private func apply(_ s: PlayerSnapshot) {
        let now = Date()
        automationDenied = false

        // Loop-one safety net: with crossfade on, Spotify can move to the next song before our
        // timer fires. If the song changed by itself right at the end, go back to it.
        if loopOne, let old = track, let new = s.track, new.id != old.id,
           now.timeIntervalSince(lastManualSkip) > 2,
           old.duration - position(at: now) < 15 {
            runner.send("previous track")
            refreshSoon()
            return
        }

        let playing = (s.state == "playing")
        if isPlaying != playing { isPlaying = playing }
        if shuffling != s.shuffling { shuffling = s.shuffling }
        if repeating != s.repeating { repeating = s.repeating }
        if volume != s.volume { volume = s.volume }
        positionAnchor = s.position
        anchorDate = now
        if track != s.track {
            track = s.track
            loadArtwork(s.track?.artworkURL)
        }
        scheduleLoop()
    }

    // MARK: - Commands

    func playPause() {
        isPlaying.toggle()
        positionAnchor = position(at: Date())
        anchorDate = Date()
        runner.send("playpause")
        refreshSoon()
    }

    func next() {
        lastManualSkip = Date()
        runner.send("next track")
        refreshSoon()
    }

    func previous() {
        lastManualSkip = Date()
        runner.send("previous track")
        refreshSoon()
    }

    func seek(to seconds: TimeInterval) {
        let target = max(0, min(seconds, track?.duration ?? seconds))
        positionAnchor = target
        anchorDate = Date()
        runner.send(String(format: "set player position to %.2f", target))
        scheduleLoop()
        refreshSoon()
    }

    func toggleShuffle() {
        shuffling.toggle()
        runner.send("set shuffling to \(shuffling)")
        refreshSoon()
    }

    func toggleRepeat() {
        repeating.toggle()
        runner.send("set repeating to \(repeating)")
        refreshSoon()
    }

    func setVolume(_ value: Double) {
        volume = max(0, min(100, value))
        runner.send("set sound volume to \(Int(volume.rounded()))")
    }

    /// Plays a track (or a playlist/album when `uri` is one), optionally inside a playlist so
    /// that next/previous continue through that playlist.
    func play(uri: String, context: String?) {
        lastManualSkip = Date()
        keepSpotifyInBackground()
        let safeURI = uri.replacingOccurrences(of: "\"", with: "")
        if let context {
            let safeContext = context.replacingOccurrences(of: "\"", with: "")
            runner.send("play track \"\(safeURI)\" in context \"\(safeContext)\"")
        } else {
            runner.send("play track \"\(safeURI)\"")
        }
        refreshSoon()
    }

    /// Plays from the playlist browser. Prefers the Web API, which leaves the Spotify window
    /// alone; falls back to AppleScript (which Spotify answers by coming to the front).
    func playFromLibrary(track: String?, context: String, using api: SpotifyAPI) {
        lastManualSkip = Date()
        Task {
            if api.canControlPlayback {
                do {
                    try await api.play(trackURI: track, contextURI: context)
                    refreshSoon()
                    return
                } catch {
                    NSLog("Spotify Island: Web API play failed, using AppleScript: \(error)")
                }
            }
            if let track {
                play(uri: track, context: context)
            } else {
                play(uri: context, context: nil)
            }
        }
    }

    func activateSpotify() {
        NSRunningApplication.runningApplications(withBundleIdentifier: spotifyBundleID).first?.activate()
    }

    // MARK: - Keep Spotify in the background

    private func keepSpotifyInBackground() {
        let front = NSWorkspace.shared.frontmostApplication
        // If you're already in Spotify, it coming forward is fine.
        guard front?.bundleIdentifier != spotifyBundleID else { return }
        appBeforePlay = front
        spotifyWasHidden = NSRunningApplication
            .runningApplications(withBundleIdentifier: spotifyBundleID).first?.isHidden ?? false
        keepInBackgroundUntil = Date().addingTimeInterval(2)
    }

    private func spotifyActivated() {
        guard Date() < keepInBackgroundUntil,
              let spotify = NSRunningApplication.runningApplications(withBundleIdentifier: spotifyBundleID).first
        else { return }
        keepInBackgroundUntil = .distantPast
        if spotifyWasHidden {
            // It was hidden before (Cmd-H): put it back exactly like that.
            spotify.hide()
        }
        appBeforePlay?.activate()
        // macOS may refuse to hand focus to another app from a background app. If Spotify is
        // still in front a moment later, hide it so focus returns to the previous app anyway.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if spotify.isActive { spotify.hide() }
        }
    }

    private func refreshSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    // MARK: - Loop one

    private func scheduleLoop() {
        loopWork?.cancel()
        loopWork = nil
        guard loopOne, isPlaying, let track, track.duration > 3 else { return }
        let remaining = track.duration - position(at: Date()) - 0.8
        let id = track.id
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.loopOne, self.isPlaying, self.track?.id == id else { return }
                self.seek(to: 0)
            }
        }
        loopWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, remaining), execute: work)
    }

    // MARK: - Artwork

    private func loadArtwork(_ url: URL?) {
        guard url != loadedArtworkURL else { return }
        loadedArtworkURL = url
        artworkTask?.cancel()
        guard let url else {
            artwork = nil
            accent = .white
            return
        }
        artworkTask = Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  !Task.isCancelled,
                  let image = NSImage(data: data) else { return }
            self?.artwork = image
            self?.accent = image.islandAccentColor ?? .white
        }
    }
}

extension NSImage {
    /// Average colour of the artwork, brightened so it reads well on the black island.
    var islandAccentColor: NSColor? {
        guard let cg = cgImage(forProposedRect: nil, context: nil, hints: nil),
              let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let base = NSColor(srgbRed: CGFloat(data[0]) / 255, green: CGFloat(data[1]) / 255,
                           blue: CGFloat(data[2]) / 255, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        base.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return NSColor(hue: h, saturation: min(1, s * 1.15), brightness: max(b, 0.8), alpha: 1)
    }
}
