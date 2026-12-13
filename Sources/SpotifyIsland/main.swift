import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    // Accessory: no Dock icon, no menu bar. The island is the whole UI.
    app.setActivationPolicy(.accessory)
    app.run()
}
