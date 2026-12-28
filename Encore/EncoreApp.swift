import AppKit
import Combine
import SwiftUI

@main
@MainActor
struct EncoreApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra("Encore", systemImage: "quote.bubble.fill") {
            MenuBarContent(openPlayer: { delegate.openPlayer() })
                .environmentObject(delegate.spotify)
        }
    }
}

/// Runs Encore in the background, and opens the player when Spotify starts playing.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let spotify = SpotifyController()
    private lazy var lockScreen = LockScreenController(spotify: spotify)
    private lazy var player = PlayerWindow(spotify: spotify, lockScreen: lockScreen)

    private var playbackObserver: AnyCancellable?
    /// The player opens once each time Spotify is opened. If you close it, it stays closed.
    private var hasOpenedForSpotify = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let isLoginLaunch = Self.wasOpenedAtLogin

        playbackObserver = Publishers.CombineLatest(spotify.$status, spotify.$isPlaying)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status, isPlaying in
                self?.spotifyChanged(status, isPlaying: isPlaying)
            }

        spotify.start()
        lockScreen.start()
        if !isLoginLaunch { player.show() }
    }

    /// Opening Encore again, from Applications or Spotlight, brings the player back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        player.show()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func openPlayer() { player.show() }

    private func spotifyChanged(_ status: PlayerStatus, isPlaying: Bool) {
        switch status {
        case .notRunning where hasOpenedForSpotify:
            hasOpenedForSpotify = false
            player.close()
        case .ready where isPlaying, .needsPermission:
            let opensByItself = UserDefaults.standard.object(forKey: "opensWithSpotify") as? Bool ?? true
            guard !hasOpenedForSpotify else { return }
            hasOpenedForSpotify = true
            if opensByItself { player.show() }
        default:
            break
        }
    }

    private static var wasOpenedAtLogin: Bool {
        // macOS adds the code "lgit" under "prdt" when it opens an app at login.
        let property: AEKeyword = 0x7072_6474
        let loginItem: OSType = 0x6C67_6974
        let event = NSAppleEventManager.shared().currentAppleEvent
        return event?.paramDescriptor(forKeyword: property)?.enumCodeValue == loginItem
    }
}

/// The menu behind Encore's icon in the menu bar.
private struct MenuBarContent: View {
    @EnvironmentObject private var spotify: SpotifyController
    @AppStorage("opensWithSpotify") private var opensWithSpotify = true
    @AppStorage("showOnLockScreen") private var showOnLockScreen = true
    @AppStorage("lockScreenStyle") private var lockScreenStyle = LockScreenStyle.fullScreen
    let openPlayer: () -> Void

    var body: some View {
        Button("Show Lyrics", action: openPlayer)
        Divider()

        Toggle("Open When Spotify Plays", isOn: $opensWithSpotify)
        Toggle("Show on Lock Screen", isOn: $showOnLockScreen)
        Picker("Lock Screen Background", selection: $lockScreenStyle) {
            Text("Album Colours").tag(LockScreenStyle.fullScreen)
            Text("My Wallpaper").tag(LockScreenStyle.wallpaper)
        }
        Menu("Lyrics Timing (\(spotify.lyricsShift, specifier: "%+.1f") s)") {
            Button("Show Earlier") { spotify.shiftLyrics(by: 0.1) }
            Button("Show Later") { spotify.shiftLyrics(by: -0.1) }
            Button("Reset") { spotify.resetLyricsShift() }
        }

        Divider()
        Button("Quit Encore") { NSApplication.shared.terminate(nil) }
    }
}
