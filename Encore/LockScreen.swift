import AppKit
import Combine
import IOKit.ps
import SwiftUI

enum LockScreenStyle: String {
    /// The album colours cover everything, and Encore draws its own clock.
    case fullScreen
    /// Only the lyrics and player show, over the normal lock screen.
    case wallpaper

    static var saved: LockScreenStyle {
        let name = UserDefaults.standard.string(forKey: "lockScreenStyle") ?? ""
        return LockScreenStyle(rawValue: name) ?? .fullScreen
    }
}

/// Where things go on the lock screen, as fractions of the screen's height from the top.
struct LockScreenLayout {
    let lyricsTop: CGFloat
    let lyricsBottom: CGFloat
    let controlsTop: CGFloat
    let controlsSize: CGSize

    init(_ style: LockScreenStyle) {
        switch style {
        case .fullScreen:
            lyricsTop = 0.29
            lyricsBottom = 0.75
            controlsTop = 0.765
            controlsSize = CGSize(width: 560, height: 140)
        case .wallpaper:
            // macOS keeps its clock above this area and the password box below it.
            lyricsTop = 0.27
            lyricsBottom = 0.70
            controlsTop = 0.715
            controlsSize = CGSize(width: 560, height: 92)
        }
    }
}

/// Shows the player over the lock screen while a song plays, and removes it on unlock.
@MainActor
final class LockScreenController: ObservableObject {
    @Published private(set) var isShowing = false
    @Published private(set) var style = LockScreenStyle.saved

    private let spotify: SpotifyController
    private var space: LockScreenSpace?
    private var lyricsPanel: LockScreenPanel?
    private var controlsPanel: LockScreenPanel?

    private var hasStarted = false
    private var isLocked = false
    private var isDisplayAwake = true
    private var hasShownSinceLock = false
    private var isShowingPasswordBox = false
    private var passwordBoxTask: Task<Void, Never>?

    private var watchTask: Task<Void, Never>?
    private var playbackObserver: AnyCancellable?
    private var activity: NSObjectProtocol?
    private var activityKeepsDisplayOn = false

    init(spotify: SpotifyController) {
        self.spotify = spotify
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true

        space = LockScreenSpace()
        guard space != nil else {
            log("this version of macOS doesn't have the calls Encore needs")
            return
        }

        let system = DistributedNotificationCenter.default()
        system.addObserver(
            self,
            selector: #selector(screenLocked),
            name: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        system.addObserver(
            self,
            selector: #selector(screenUnlocked),
            name: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(
            self,
            selector: #selector(displaySlept),
            name: NSWorkspace.screensDidSleepNotification,
            object: nil
        )
        workspace.addObserver(
            self,
            selector: #selector(displayWoke),
            name: NSWorkspace.screensDidWakeNotification,
            object: nil
        )

        playbackObserver = Publishers.CombineLatest(spotify.$status, spotify.$isPlaying)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.update() }

        log("ready")
    }

    // MARK: - What the Mac is doing

    @objc private func screenLocked() {
        guard !isLocked else { return }
        log("locked")
        isLocked = true
        hasShownSinceLock = false
        isShowingPasswordBox = false
        watchForUnlock()
        update()
    }

    @objc private func screenUnlocked() {
        guard isLocked else { return }
        log("unlocked")
        isLocked = false
        watchTask?.cancel()
        passwordBoxTask?.cancel()
        update()
    }

    @objc private func displaySlept() {
        isDisplayAwake = false
        update()
    }

    @objc private func displayWoke() {
        isDisplayAwake = true
        update()
    }

    /// Moves the player out of the way for a while, so the password box can be used.
    func showPasswordBox() {
        isShowingPasswordBox = true
        update()
        passwordBoxTask?.cancel()
        passwordBoxTask = Task {
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard !Task.isCancelled else { return }
            isShowingPasswordBox = false
            update()
        }
    }

    /// The unlock message can arrive late, so check several times a second as well.
    /// Otherwise the player could cover the desktop for a moment after unlocking.
    private func watchForUnlock() {
        watchTask?.cancel()
        watchTask = Task {
            var hasSeenLock = false
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }

                if Self.sessionIsLocked {
                    hasSeenLock = true
                } else if hasSeenLock {
                    screenUnlocked()
                    return
                }
                updateActivity()
            }
        }
    }

    private static var sessionIsLocked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    // MARK: - Showing and hiding

    private func update() {
        let isEnabled = UserDefaults.standard.object(forKey: "showOnLockScreen") as? Bool ?? true
        // Pausing keeps the player there, so the song can be started again.
        let hasMusic = spotify.status == .ready && (spotify.isPlaying || hasShownSinceLock)
        let shouldShow = isLocked && isDisplayAwake && isEnabled && hasMusic && !isShowingPasswordBox

        if shouldShow && !isShowing { show() }
        if !shouldShow && isShowing { hide() }
        updateActivity()
    }

    private func show() {
        guard let space, let screen = NSScreen.screens.first else { return }

        let lyrics = lyricsPanel ?? LockScreenPanel(
            content: LockScreenLyrics().environmentObject(spotify).environmentObject(self),
            acceptsClicks: false
        )
        let controls = controlsPanel ?? LockScreenPanel(
            content: LockScreenControls().environmentObject(spotify).environmentObject(self),
            acceptsClicks: true
        )
        lyricsPanel = lyrics
        controlsPanel = controls

        style = LockScreenStyle.saved
        let layout = LockScreenLayout(style)
        let area = screen.frame
        let size = layout.controlsSize
        lyrics.setFrame(area, display: true)
        controls.setFrame(
            NSRect(
                x: area.midX - size.width / 2,
                y: area.maxY - area.height * layout.controlsTop - size.height,
                width: size.width,
                height: size.height
            ),
            display: true
        )

        for panel in [lyrics, controls] {
            panel.orderFrontRegardless()
            space.add(panel)
        }
        isShowing = true
        hasShownSinceLock = true
        log("showing the player")
    }

    private func hide() {
        isShowing = false
        lyricsPanel?.orderOut(nil)
        controlsPanel?.orderOut(nil)
        log("player hidden")
    }

    /// Keeps the lyrics running smoothly in the background.
    /// While plugged in, it also stops the display turning off during a song.
    private func updateActivity() {
        let keepsDisplayOn = isShowing && spotify.isPlaying && Self.isPluggedIn
        let isNeeded = isLocked && spotify.isPlaying
        if isNeeded, activity != nil, activityKeepsDisplayOn == keepsDisplayOn { return }

        if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
        guard isNeeded else { return }

        activityKeepsDisplayOn = keepsDisplayOn
        activity = ProcessInfo.processInfo.beginActivity(
            options: keepsDisplayOn
                ? [.userInitiatedAllowingIdleSystemSleep, .idleDisplaySleepDisabled]
                : [.userInitiatedAllowingIdleSystemSleep],
            reason: "Showing the current song on the lock screen"
        )
    }

    private static var isPluggedIn: Bool {
        // macOS reports -2, meaning unlimited time, when the Mac isn't running on its battery.
        IOPSGetTimeRemainingEstimate() == -2
    }

    /// These messages appear at the bottom of Xcode's window.
    private func log(_ message: String) {
        print("Lock screen:", message)
    }
}

// MARK: - The windows

/// A see-through window that never takes the keyboard, so typing always goes to the password box.
private final class LockScreenPanel: NSPanel {
    init<Content: View>(content: Content, acceptsClicks: Bool) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        let shieldLevel = Int(CGShieldingWindowLevel())
        level = NSWindow.Level(rawValue: acceptsClicks ? shieldLevel + 1 : shieldLevel)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        canHide = false
        animationBehavior = .none
        canBecomeVisibleWithoutLogin = true
        ignoresMouseEvents = !acceptsClicks

        let view = FirstClickHostingView(rootView: content)
        view.sizingOptions = []
        contentView = view
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Lets buttons work on the first click, even though the window is never active.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - Apple's private part

/// Creates a layer above the lock screen and moves windows into it.
///
/// Apple has no public way to do this, so it uses SkyLight, a private part of macOS, and a
/// macOS update could break it. The sequence of calls comes from SkyLightWindow by Lakr Aream
/// (MIT licence, github.com/Lakr233/SkyLightWindow).
private final class LockScreenSpace {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CreateSpace = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias SetLevel = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindows = @convention(c) (Int32, Int32, CFArray, Int32) -> Int32

    private let connection: Int32
    private let space: Int32
    private let addWindows: AddWindows

    init?() {
        let path = "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight"
        guard let library = dlopen(path, RTLD_NOW),
              let mainConnection = dlsym(library, "SLSMainConnectionID"),
              let createSpace = dlsym(library, "SLSSpaceCreate"),
              let setLevel = dlsym(library, "SLSSpaceSetAbsoluteLevel"),
              let showSpaces = dlsym(library, "SLSShowSpaces"),
              let addWindows = dlsym(library, "SLSSpaceAddWindowsAndRemoveFromSpaces") else { return nil }

        let connection = unsafeBitCast(mainConnection, to: MainConnection.self)()
        let space = unsafeBitCast(createSpace, to: CreateSpace.self)(connection, 1, 0)
        guard space != 0 else { return nil }

        // The lock screen is at level 300, and its notifications are at 400.
        // From macOS 27 some of these calls return meaningless numbers, so the results are ignored.
        _ = unsafeBitCast(setLevel, to: SetLevel.self)(connection, space, 400)
        _ = unsafeBitCast(showSpaces, to: ShowSpaces.self)(connection, [space] as CFArray)

        self.connection = connection
        self.space = space
        self.addWindows = unsafeBitCast(addWindows, to: AddWindows.self)
    }

    @MainActor
    func add(_ window: NSWindow) {
        _ = addWindows(connection, space, [window.windowNumber] as CFArray, 7)
    }
}
