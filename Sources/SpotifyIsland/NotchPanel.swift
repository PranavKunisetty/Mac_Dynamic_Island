import AppKit
import Combine
import SwiftUI

/// UI state of the island, shared by the SwiftUI views and the window controller
/// (which needs the same sizes for hover hit-testing).
@MainActor
final class IslandState: ObservableObject {
    @Published var expanded = false
    @Published var showLibrary = false
    @Published var notchSize = CGSize(width: 190, height: 32)
    @Published var hasNotch = true

    static let earRadius: CGFloat = 8
    static let wingWidth: CGFloat = 40
    static let expandedWidth: CGFloat = 420
    static let bodyHeight: CGFloat = 196
    static let libraryHeight: CGFloat = 268
    static let windowWidth: CGFloat = 470

    func islandSize(hasTrack: Bool) -> CGSize {
        if expanded {
            let body = Self.bodyHeight + (showLibrary ? Self.libraryHeight : 0)
            return CGSize(width: Self.expandedWidth, height: notchSize.height + body)
        }
        let wings = hasTrack ? 2 * Self.wingWidth : 0
        return CGSize(width: notchSize.width + wings + 2 * Self.earRadius, height: notchSize.height)
    }
}

/// Borderless, non-activating panel that sits over the notch on every Space.
final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { false }   // never steal keyboard focus from the app you're in
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Lets the first click on the island hit a button even though the panel is never key.
final class FirstMouseHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class NotchPanelController {
    private let panel: NotchPanel
    private let spotify: SpotifyController
    private let state: IslandState
    private var monitors: [Any] = []
    private var cancellables = Set<AnyCancellable>()
    private var collapseWork: DispatchWorkItem?
    private var screenFrame: NSRect = .zero

    private let spring = Animation.spring(response: 0.36, dampingFraction: 0.82)

    init(spotify: SpotifyController, api: SpotifyAPI, state: IslandState) {
        self.spotify = spotify
        self.state = state

        panel = NotchPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true

        let root = IslandRootView()
            .environmentObject(spotify)
            .environmentObject(api)
            .environmentObject(state)
        let host = FirstMouseHostingView(rootView: AnyView(root))
        host.sizingOptions = []   // the window size is ours, not SwiftUI's
        panel.contentView = host

        layoutPanel()

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.layoutPanel() }
            .store(in: &cancellables)

        // Only on screen while Spotify is running.
        spotify.$isRunning
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] running in self?.setVisible(running) }
            .store(in: &cancellables)

        // Hover detection. A mouse-moved monitor needs no special permission and costs a
        // rectangle check per event; nothing runs while the mouse is still.
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseMoved() }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.mouseMoved() }
            return event
        }) {
            monitors.append(local)
        }
    }

    // MARK: - Placement

    private func targetScreen() -> NSScreen? {
        NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func layoutPanel() {
        guard let screen = targetScreen() else { return }
        screenFrame = screen.frame

        if screen.safeAreaInsets.top > 0,
           let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea {
            state.notchSize = CGSize(width: screen.frame.width - left.width - right.width,
                                     height: screen.safeAreaInsets.top)
            state.hasNotch = true
        } else {
            // No notch (external display or older Mac): draw a small pill in the menu bar.
            let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
            state.notchSize = CGSize(width: 190, height: menuBar > 0 ? menuBar : 24)
            state.hasNotch = false
        }

        let height = state.notchSize.height + IslandState.bodyHeight + IslandState.libraryHeight + 30
        let width = IslandState.windowWidth
        panel.setFrame(NSRect(x: screenFrame.midX - width / 2, y: screenFrame.maxY - height,
                              width: width, height: height), display: true)
    }

    private func setVisible(_ visible: Bool) {
        if visible {
            layoutPanel()
            panel.orderFrontRegardless()
        } else {
            collapse(animated: false)
            panel.orderOut(nil)
        }
    }

    // MARK: - Hover

    private func islandRect() -> NSRect {
        let size = state.islandSize(hasTrack: spotify.track != nil)
        return NSRect(x: screenFrame.midX - size.width / 2, y: screenFrame.maxY - size.height,
                      width: size.width, height: size.height)
    }

    private func mouseMoved() {
        guard panel.isVisible else { return }
        let point = NSEvent.mouseLocation
        let rect = islandRect()

        if state.expanded {
            let dragging = NSEvent.pressedMouseButtons & 1 != 0
            if dragging || rect.insetBy(dx: -8, dy: -8).contains(point) {
                collapseWork?.cancel()
                collapseWork = nil
            } else if collapseWork == nil {
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated { self?.collapse(animated: true) }
                }
                collapseWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
            }
        } else {
            // A slightly larger target than the visible island makes it easy to hit.
            let hot = NSRect(x: rect.minX - 4, y: rect.minY - 6, width: rect.width + 8, height: rect.height + 6)
            if hot.contains(point) { expand() }
        }
    }

    private func expand() {
        collapseWork?.cancel()
        collapseWork = nil
        withAnimation(spring) { state.expanded = true }
        panel.ignoresMouseEvents = false
        spotify.refresh()   // pick up shuffle/repeat/volume changed inside Spotify itself
    }

    private func collapse(animated: Bool) {
        collapseWork = nil
        if animated {
            withAnimation(spring) {
                state.expanded = false
                state.showLibrary = false
            }
        } else {
            state.expanded = false
            state.showLibrary = false
        }
        panel.ignoresMouseEvents = true
    }
}
