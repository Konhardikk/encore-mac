import AppKit
import SwiftUI

/// The main window. Encore only appears in the Dock while it's open.
@MainActor
final class PlayerWindow: NSObject, NSWindowDelegate {
    private let spotify: SpotifyController
    private let lockScreen: LockScreenController
    private var window: NSWindow?
    private var keyMonitor: Any?
    private let settings = UserDefaults.standard

    init(spotify: SpotifyController, lockScreen: LockScreenController) {
        self.spotify = spotify
        self.lockScreen = lockScreen
        super.init()
    }

    func show() {
        NSApplication.shared.setActivationPolicy(.regular)

        if let window {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        } else {
            let window = makeWindow()
            self.window = window
            listenForKeys()
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            if settings.bool(forKey: "playerWasFullScreen") {
                DispatchQueue.main.async { window.toggleFullScreen(nil) }
            }
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    func close() {
        window?.close()
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Encore"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary, .moveToActiveSpace]
        window.contentMinSize = NSSize(width: 420, height: 560)
        window.delegate = self

        let content = NSHostingView(
            rootView: PlayerView()
                .environmentObject(spotify)
                .environmentObject(lockScreen)
        )
        content.sizingOptions = []
        window.contentView = content

        window.center()
        // Remembers the size and position from last time.
        window.setFrameAutosaveName("EncorePlayer")
        return window
    }

    func windowWillClose(_ notification: Notification) {
        settings.set(window?.styleMask.contains(.fullScreen) ?? false, forKey: "playerWasFullScreen")
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil

        // Let the window finish closing first, then remove it so nothing keeps animating.
        let closing = window
        window = nil
        DispatchQueue.main.async {
            closing?.contentView = nil
            if self.window == nil { NSApplication.shared.setActivationPolicy(.accessory) }
        }
    }

    // MARK: - Keyboard

    private func listenForKeys() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            return self.handle(event) ? nil : event
        }
    }

    /// Returns true if the key did something.
    private func handle(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if modifiers.isEmpty {
            // Holding an arrow keeps skipping, but holding other keys shouldn't repeat them.
            if event.specialKey == .leftArrow { spotify.skip(by: -10); return true }
            if event.specialKey == .rightArrow { spotify.skip(by: 10); return true }
            guard ["\u{20}", "l", "s"].contains(key) else { return false }
            guard !event.isARepeat else { return true }

            switch key {
            case "l": toggleLyrics()
            case "s": switchStyle()
            default: spotify.playPause()
            }
            return true
        }

        if modifiers == .command {
            if event.specialKey == .leftArrow { spotify.previous(); return true }
            if event.specialKey == .rightArrow { spotify.next(); return true }
            if key == "]" { spotify.shiftLyrics(by: 0.1); return true }
            if key == "[" { spotify.shiftLyrics(by: -0.1); return true }
            if key == "w" { close(); return true }
        }
        return false
    }

    private func toggleLyrics() {
        let isShown = settings.object(forKey: "showLyrics") as? Bool ?? true
        settings.set(!isShown, forKey: "showLyrics")
    }

    private func switchStyle() {
        let style = LyricsStyle(rawValue: settings.string(forKey: "lyricsStyle") ?? "") ?? .motion
        settings.set((style == .motion ? LyricsStyle.list : .motion).rawValue, forKey: "lyricsStyle")
    }
}
