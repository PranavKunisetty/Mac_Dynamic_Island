import AppKit
import SwiftUI

// MARK: - Root

struct IslandRootView: View {
    @EnvironmentObject private var spotify: SpotifyController
    @EnvironmentObject private var state: IslandState
    @Namespace private var namespace

    var body: some View {
        let size = state.islandSize(hasTrack: spotify.track != nil)
        let ear = IslandState.earRadius

        ZStack(alignment: .top) {
            Group {
                if state.expanded {
                    ExpandedView(namespace: namespace)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                } else {
                    CollapsedView(namespace: namespace)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, ear)
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(Color.black)
            .clipShape(IslandShape(topRadius: ear, bottomRadius: state.expanded ? 26 : 10))
            .shadow(color: .black.opacity(state.expanded ? 0.5 : 0), radius: 14, y: 6)
            .contextMenu { IslandMenu() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
        .animation(state.expanded ? IslandState.openAnimation : IslandState.closeAnimation, value: state.expanded)
        .animation(IslandState.openAnimation, value: state.showLibrary)
        .animation(.easeInOut(duration: 0.25), value: spotify.track != nil)
    }
}

/// Notch silhouette: flat top that flares into the menu bar, rounded bottom corners.
struct IslandShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: CGFloat {
        get { bottomRadius }
        set { bottomRadius = newValue }
    }

    func path(in r: CGRect) -> Path {
        let t = topRadius
        let b = min(bottomRadius, (r.height - t) / 2, (r.width - 2 * t) / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + t, y: r.minY + t), control: CGPoint(x: r.minX + t, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + t, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: r.minX + t + b, y: r.maxY), control: CGPoint(x: r.minX + t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - t, y: r.maxY - b), control: CGPoint(x: r.maxX - t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t, y: r.minY + t))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - t, y: r.minY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Collapsed

struct CollapsedView: View {
    @EnvironmentObject private var spotify: SpotifyController
    @EnvironmentObject private var state: IslandState
    let namespace: Namespace.ID

    init(namespace: Namespace.ID) { self.namespace = namespace }

    var body: some View {
        let height = state.notchSize.height
        HStack(spacing: 0) {
            if spotify.track != nil {
                ArtworkView(image: spotify.artwork, size: max(14, height - 12), corner: 5)
                    .matchedGeometryEffect(id: "artwork", in: namespace)
                    .padding(.leading, 6)
                    .frame(width: IslandState.wingWidth, alignment: .leading)
                Spacer(minLength: 0)
                BarsView(playing: spotify.isPlaying, color: spotify.accent)
                    .frame(width: 16, height: 12)
                    .padding(.trailing, 8)
                    .frame(width: IslandState.wingWidth, alignment: .trailing)
            }
        }
        .frame(height: height)
    }
}

// MARK: - Expanded

struct ExpandedView: View {
    @EnvironmentObject private var spotify: SpotifyController
    @EnvironmentObject private var state: IslandState
    let namespace: Namespace.ID

    init(namespace: Namespace.ID) { self.namespace = namespace }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                ArtworkView(image: spotify.artwork, size: 56, corner: 10)
                    .matchedGeometryEffect(id: "artwork", in: namespace)
                    .onTapGesture { spotify.activateSpotify() }
                    .help("Open Spotify")
                VStack(alignment: .leading, spacing: 3) {
                    Text(spotify.track?.name ?? "Nothing playing")
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                BarsView(playing: spotify.isPlaying, color: spotify.accent)
                    .frame(width: 18, height: 16)
            }
            ScrubberView()
            ControlsView()
            VolumeView()
            if state.showLibrary {
                LibraryView()
                    .frame(height: IslandState.libraryHeight - 12)
                    .transition(.opacity)
            }
        }
        .foregroundStyle(Color.white)
        .padding(.top, state.notchSize.height + 6)
        .padding(.horizontal, 18)
        .padding(.bottom, 16)
    }

    private var subtitle: String {
        if spotify.automationDenied {
            return "Allow control in System Settings › Privacy & Security › Automation › Spotify Island"
        }
        return spotify.track?.artist ?? "Pick something from your playlists"
    }
}

struct ControlsView: View {
    @EnvironmentObject private var spotify: SpotifyController
    @EnvironmentObject private var state: IslandState

    var body: some View {
        let accent = Color(nsColor: spotify.accent)
        HStack(spacing: 0) {
            ControlButton(symbol: "shuffle", size: 13, active: spotify.shuffling, accent: accent,
                          help: "Shuffle") { spotify.toggleShuffle() }
            Spacer(minLength: 0)
            ControlButton(symbol: "repeat", size: 13, active: spotify.repeating, accent: accent,
                          help: "Repeat playlist/album") { spotify.toggleRepeat() }
            Spacer(minLength: 0)
            ControlButton(symbol: "backward.fill", size: 18, help: "Previous") { spotify.previous() }
            Spacer(minLength: 0)
            ControlButton(symbol: spotify.isPlaying ? "pause.fill" : "play.fill", size: 26,
                          help: spotify.isPlaying ? "Pause" : "Play") { spotify.playPause() }
            Spacer(minLength: 0)
            ControlButton(symbol: "forward.fill", size: 18, help: "Next") { spotify.next() }
            Spacer(minLength: 0)
            ControlButton(symbol: "repeat.1", size: 13, active: spotify.loopOne, accent: accent,
                          help: "Loop this song") { spotify.loopOne.toggle() }
            Spacer(minLength: 0)
            ControlButton(symbol: "music.note.list", size: 13, active: state.showLibrary, accent: accent,
                          help: "Playlists") { state.showLibrary.toggle() }
        }
        .frame(height: 32)
        .padding(.horizontal, 4)
    }
}

struct ControlButton: View {
    let symbol: String
    var size: CGFloat = 16
    var active: Bool? = nil
    var accent: Color = .white
    var help: String = ""
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .help(help)
    }

    private var color: Color {
        switch active {
        case .some(true): return accent
        case .some(false): return Color.white.opacity(0.45)
        case .none: return .white
        }
    }
}

struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Scrubber & volume

struct ScrubberView: View {
    @EnvironmentObject private var spotify: SpotifyController
    @State private var scrubPosition: TimeInterval?

    var body: some View {
        // Redraws twice a second only while expanded and playing; paused otherwise.
        TimelineView(.animation(minimumInterval: 0.5, paused: !spotify.isPlaying || scrubPosition != nil)) { context in
            let duration = max(spotify.track?.duration ?? 0, 1)
            let position = scrubPosition ?? spotify.position(at: context.date)
            VStack(spacing: 4) {
                DragBar(fraction: position / duration, tint: Color(nsColor: spotify.accent),
                        onChange: { scrubPosition = $0 * duration },
                        onEnd: { fraction in
                            spotify.seek(to: fraction * duration)
                            scrubPosition = nil
                        })
                HStack {
                    Text(formatTime(position))
                    Spacer()
                    Text("-" + formatTime(duration - position))
                }
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.5))
            }
        }
        .disabled(spotify.track == nil)
    }
}

struct VolumeView: View {
    @EnvironmentObject private var spotify: SpotifyController
    @State private var lastSent = Date.distantPast

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.fill").font(.system(size: 9))
            DragBar(fraction: spotify.volume / 100, tint: Color.white.opacity(0.85), height: 4,
                    onChange: { fraction in
                        // Throttle AppleScript calls while dragging.
                        if Date().timeIntervalSince(lastSent) > 0.1 {
                            lastSent = Date()
                            spotify.setVolume(fraction * 100)
                        }
                    },
                    onEnd: { spotify.setVolume($0 * 100) })
            Image(systemName: "speaker.wave.3.fill").font(.system(size: 9))
        }
        .foregroundStyle(Color.white.opacity(0.5))
        .padding(.horizontal, 2)
    }
}

/// A custom slider. (Native sliders render as "inactive" in a window that is never key.)
struct DragBar: View {
    let fraction: Double
    let tint: Color
    let height: CGFloat
    let onChange: (Double) -> Void
    let onEnd: (Double) -> Void
    @State private var dragging = false

    init(fraction: Double, tint: Color, height: CGFloat = 5,
         onChange: @escaping (Double) -> Void, onEnd: @escaping (Double) -> Void) {
        self.fraction = fraction
        self.tint = tint
        self.height = height
        self.onChange = onChange
        self.onEnd = onEnd
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let clamped = min(max(fraction.isFinite ? fraction : 0, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18))
                Capsule().fill(tint).frame(width: width * clamped)
            }
            .frame(height: dragging ? height + 3 : height)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        dragging = true
                        onChange(min(max(value.location.x / width, 0), 1))
                    }
                    .onEnded { value in
                        dragging = false
                        onEnd(min(max(value.location.x / width, 0), 1))
                    }
            )
        }
        .frame(height: 14)
        .animation(.easeOut(duration: 0.15), value: dragging)
    }
}

// MARK: - Shared bits

struct ArtworkView: View {
    let image: NSImage?
    let size: CGFloat
    let corner: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Color.white.opacity(0.1)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.4))
                        .foregroundStyle(Color.white.opacity(0.5))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

struct RemoteThumb: View {
    let url: URL?
    let size: CGFloat

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().aspectRatio(contentMode: .fill)
        } placeholder: {
            Color.white.opacity(0.08)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

/// Equalizer bars animated by Core Animation (rendered by the window server at a capped
/// frame rate), so a playing island costs almost no CPU in this app.
struct BarsView: NSViewRepresentable {
    let playing: Bool
    let color: NSColor

    func makeNSView(context: Context) -> BarsNSView { BarsNSView() }

    func updateNSView(_ view: BarsNSView, context: Context) {
        view.update(playing: playing, color: color)
    }
}

final class BarsNSView: NSView {
    private let bars: [CALayer] = (0..<4).map { _ in CALayer() }
    private let restScales: [CGFloat] = [0.35, 0.6, 0.45, 0.3]
    private let durations: [CFTimeInterval] = [0.42, 0.55, 0.47, 0.62]
    private var animating = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for (index, bar) in bars.enumerated() {
            bar.anchorPoint = CGPoint(x: 0.5, y: 0)
            bar.cornerRadius = 1.2
            bar.transform = CATransform3DMakeScale(1, restScales[index], 1)
            layer?.addSublayer(bar)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let gap: CGFloat = 2.5
        let width = max(1, (bounds.width - gap * CGFloat(bars.count - 1)) / CGFloat(bars.count))
        for (index, bar) in bars.enumerated() {
            bar.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height)
            bar.position = CGPoint(x: CGFloat(index) * (width + gap) + width / 2, y: 0)
        }
        CATransaction.commit()
    }

    func update(playing: Bool, color: NSColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in bars { bar.backgroundColor = color.cgColor }
        CATransaction.commit()

        guard playing != animating else { return }
        animating = playing
        for (index, bar) in bars.enumerated() {
            if playing {
                let animation = CABasicAnimation(keyPath: "transform.scale.y")
                animation.fromValue = 0.25
                animation.toValue = 1.0
                animation.duration = durations[index]
                animation.autoreverses = true
                animation.repeatCount = .infinity
                animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                animation.timeOffset = Double(index) * 0.17
                animation.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 24)
                bar.add(animation, forKey: "bounce")
            } else {
                bar.removeAnimation(forKey: "bounce")
            }
        }
    }
}

func formatTime(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds.isFinite ? seconds : 0))
    return String(format: "%d:%02d", total / 60, total % 60)
}

// MARK: - Right-click menu

struct IslandMenu: View {
    @EnvironmentObject private var api: SpotifyAPI

    var body: some View {
        Toggle("Open at Login", isOn: Binding(get: { LoginItem.isEnabled },
                                              set: { LoginItem.setEnabled($0) }))
        Divider()
        if api.isAuthorized {
            Button("Disconnect Spotify Account") { api.signOut() }
        } else {
            Button("Connect Spotify Account…") { Task { await api.connect() } }
        }
        Button("Set Spotify Client ID…") { api.promptForClientID() }
        Divider()
        Button("Quit Spotify Island") { NSApp.terminate(nil) }
    }
}
