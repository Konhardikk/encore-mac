import AppKit
import Combine
import CoreServices

struct Track: Equatable {
    let id: String
    let title: String
    let artist: String
    let album: String
    let artworkURL: URL?
    let duration: TimeInterval
}

enum PlayerStatus {
    case connecting
    case notInstalled
    case notRunning
    case needsPermission
    case nothingPlaying
    case ready
}

private let spotifyID = "com.spotify.client"

/// Asks macOS whether Encore may control Spotify, showing the system prompt the first time.
/// This waits for the user's answer, so never call it on the main thread.
private func requestAutomationPermission() -> OSStatus {
    let target = NSAppleEventDescriptor(bundleIdentifier: spotifyID)
    return withExtendedLifetime(target) {
        AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true)
    }
}

/// What Spotify said when it was asked what's playing.
private enum SpotifyReply {
    case playing(track: Track, isPlaying: Bool, position: TimeInterval, date: Date)
    case stopped
    case failed(code: Int?)
}

/// Talks to Spotify with AppleScript on its own queue.
/// Spotify can be slow to answer, and this way the animation never has to wait for it.
private final class SpotifyScripts: @unchecked Sendable {
    // Everything below is only used on this queue, one script at a time.
    private let queue = DispatchQueue(label: "Encore.Spotify", qos: .userInitiated)
    private var compiled: [String: NSAppleScript] = [:]

    private let stateSource = """
    with timeout of 3 seconds
        tell application id "\(spotifyID)"
            if player state is stopped then return {"stopped"}
            set playState to "paused"
            if player state is playing then set playState to "playing"
            set artAddress to ""
            try
                set artAddress to artwork url of current track
            end try
            return {playState, id of current track, name of current track, artist of current track, album of current track, artAddress, duration of current track, player position}
        end tell
    end timeout
    """

    func readState() async -> SpotifyReply {
        await withCheckedContinuation { continuation in
            queue.async {
                let (result, code) = self.run(self.stateSource, keep: true)
                guard let result else { return continuation.resume(returning: .failed(code: code)) }
                continuation.resume(returning: self.reply(from: result, date: Date()))
            }
        }
    }

    /// Returns AppleScript's error number, or nil if the command worked.
    /// Set keep for commands that are always the same, so they only need preparing once.
    func send(_ command: String, keep: Bool) async -> Int? {
        let source = """
        with timeout of 3 seconds
            tell application id "\(spotifyID)" to \(command)
        end timeout
        """
        return await withCheckedContinuation { continuation in
            queue.async {
                let (result, code) = self.run(source, keep: keep)
                continuation.resume(returning: result == nil ? (code ?? 0) : nil)
            }
        }
    }

    private func run(_ source: String, keep: Bool) -> (result: NSAppleEventDescriptor?, code: Int?) {
        guard let script = compiled[source] ?? NSAppleScript(source: source) else { return (nil, nil) }
        if keep { compiled[source] = script }

        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error { return (nil, error[NSAppleScript.errorNumber] as? Int) }
        return (result, nil)
    }

    private func reply(from result: NSAppleEventDescriptor, date: Date) -> SpotifyReply {
        guard let state = result.atIndex(1)?.stringValue, state != "stopped",
              let id = result.atIndex(2)?.stringValue else { return .stopped }

        let address = result.atIndex(6)?.stringValue ?? ""
        let track = Track(
            id: id,
            title: result.atIndex(3)?.stringValue ?? "Unknown title",
            artist: result.atIndex(4)?.stringValue ?? "",
            album: result.atIndex(5)?.stringValue ?? "",
            artworkURL: address.hasPrefix("http") ? URL(string: address) : nil,
            duration: (result.atIndex(7)?.doubleValue ?? 0) / 1000 // Spotify reports milliseconds
        )
        return .playing(
            track: track,
            isPlaying: state == "playing",
            position: result.atIndex(8)?.doubleValue ?? 0,
            date: date
        )
    }
}

/// Keeps track of what Spotify is playing and controls it.
@MainActor
final class SpotifyController: ObservableObject {
    @Published private(set) var status: PlayerStatus = .connecting
    @Published private(set) var track: Track?
    @Published private(set) var artwork: Artwork?
    @Published private(set) var lyrics: LyricsState = .loading
    @Published private(set) var isPlaying = false

    // Spotify is only asked for its position now and then.
    // In between, position(at:) works it out from the last answer.
    @Published private var lastPosition: TimeInterval = 0
    private var lastPositionDate = Date()

    private var hasStarted = false
    private var hasPermission = false
    private var isAskingPermission = false
    private var artworkTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var lyricsCache: [String: LyricsState] = [:]

    private let scripts = SpotifyScripts()
    private var isRefreshing = false
    private var needsAnotherRefresh = false
    private var seekTask: Task<Void, Never>?
    private var lastSeekSent = Date.distantPast
    /// Just after a seek or pause, Spotify can still report the old state, so ignore it until then.
    private var settleDate = Date.distantPast
    /// Spotify takes a moment to start the sound after a new song, a jump or a pause. Encore's
    /// clock would run ahead by that much, so the next answer from Spotify is used exactly.
    private var needsExactPosition = false

    /// How much earlier (or later, if negative) the lyrics appear, in seconds.
    @Published private(set) var lyricsShift = UserDefaults.standard.double(forKey: "lyricsTiming")

    // MARK: - Starting up

    func start() {
        guard !hasStarted else { return }
        hasStarted = true

        // Spotify announces every play, pause and track change.
        // Without deliverImmediately, macOS holds these back while Encore isn't the active app.
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(refresh),
            name: Notification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )

        // Notice Spotify opening and quitting straight away.
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspace.addObserver(self, selector: #selector(refresh), name: name, object: nil)
        }

        // It doesn't announce scrubbing, so check regularly too.
        Task {
            while !Task.isCancelled {
                refresh()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    // MARK: - Reading Spotify

    @objc func refresh() {
        guard isSpotifyRunning else {
            return show(spotifyURL == nil ? .notInstalled : .notRunning)
        }
        guard hasPermission else { return askForPermission() }
        guard !isRefreshing else {
            needsAnotherRefresh = true
            return
        }

        isRefreshing = true
        Task {
            let reply = await scripts.readState()
            isRefreshing = false
            apply(reply)
            if needsAnotherRefresh {
                needsAnotherRefresh = false
                refresh()
            }
        }
    }

    private func apply(_ reply: SpotifyReply) {
        switch reply {
        case .stopped:
            show(.nothingPlaying)

        case .failed(let code):
            handleError(code)

        case .playing(let newTrack, let nowPlaying, let position, let date):
            let isNewTrack = track?.id != newTrack.id
            if isNewTrack || Date() > settleDate {
                let difference = position - self.position(at: date)
                if isNewTrack || needsExactPosition || isPlaying != nowPlaying || abs(difference) > 0.15 {
                    setPosition(position, at: date)
                    needsExactPosition = false
                } else if abs(difference) > 0.03 {
                    // Close the gap gently, because a sudden jump would make the lyrics jitter.
                    setPosition(position - difference / 2, at: date)
                }
                if isPlaying != nowPlaying { isPlaying = nowPlaying }
            }

            if track != newTrack {
                let artChanged = track?.artworkURL != newTrack.artworkURL
                track = newTrack
                loadLyrics(for: newTrack)
                checkPositionSoon()
                if artChanged || artwork == nil { loadArtwork(from: newTrack.artworkURL) }
            }
            if status != .ready { status = .ready }
        }
    }

    /// Checks again once a new song is properly under way.
    private func checkPositionSoon() {
        needsExactPosition = true
        Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            needsExactPosition = true
            refresh()
        }
    }

    func position(at date: Date) -> TimeInterval {
        let elapsed = isPlaying ? date.timeIntervalSince(lastPositionDate) : 0
        let position = max(0, lastPosition + elapsed)
        guard let duration = track?.duration, duration > 0 else { return position }
        return min(position, duration)
    }

    /// The position to use for lyrics, including the user's own adjustment.
    func lyricsPosition(at date: Date) -> TimeInterval {
        position(at: date) + lyricsShift
    }

    func shiftLyrics(by seconds: TimeInterval) {
        setLyricsShift(((lyricsShift + seconds) * 10).rounded() / 10)
    }

    func resetLyricsShift() { setLyricsShift(0) }

    private func setLyricsShift(_ seconds: TimeInterval) {
        lyricsShift = min(3, max(-3, seconds))
        UserDefaults.standard.set(lyricsShift, forKey: "lyricsTiming")
    }

    // MARK: - Controlling Spotify

    func playPause() {
        // Update the screen straight away rather than waiting for Spotify.
        setPosition(position(at: Date()))
        isPlaying.toggle()
        settleDate = Date().addingTimeInterval(0.5)
        needsExactPosition = true
        send(isPlaying ? "play" : "pause")
    }

    func next() { send("next track") }
    func previous() { send("previous track") }

    /// Jumps forwards, or backwards if the number is negative.
    func skip(by seconds: TimeInterval) {
        guard let track else { return }
        let end = max(0, track.duration - 1)
        seek(to: min(end, max(0, position(at: Date()) + seconds)))
    }

    func seek(to seconds: TimeInterval) {
        setPosition(seconds)
        settleDate = Date().addingTimeInterval(0.5)
        seekTask?.cancel()

        // The first jump goes out at once. When an arrow key is held down, the rest are
        // combined so that Spotify isn't flooded.
        let wait = 0.2 - Date().timeIntervalSince(lastSeekSent)
        guard wait > 0 else { return sendSeek(to: seconds) }
        seekTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled else { return }
            sendSeek(to: seconds)
        }
    }

    private func sendSeek(to seconds: TimeInterval) {
        lastSeekSent = Date()
        settleDate = Date().addingTimeInterval(0.5)
        needsExactPosition = true
        let position = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), seconds)
        send("set player position to \(position)", keep: false)
    }

    func openSpotify() {
        guard let url = spotifyURL else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    func openPrivacySettings() {
        let address = "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }

    // MARK: - Helpers

    private var spotifyURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: spotifyID)
    }

    private var isSpotifyRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: spotifyID).isEmpty
    }

    /// Switches to a status with no song on screen.
    private func show(_ newStatus: PlayerStatus) {
        guard status != newStatus else { return }
        artworkTask?.cancel()
        lyricsTask?.cancel()
        track = nil
        artwork = nil
        lyrics = .loading
        isPlaying = false
        status = newStatus
    }

    private func setPosition(_ seconds: TimeInterval, at date: Date = Date()) {
        lastPositionDate = date
        lastPosition = seconds
    }

    private func send(_ command: String, keep: Bool = true) {
        guard hasPermission, isSpotifyRunning else { return }
        Task {
            if let code = await scripts.send(command, keep: keep) { handleError(code) }
            // Check the result once Spotify has settled.
            try? await Task.sleep(nanoseconds: 600_000_000)
            refresh()
        }
    }

    private func handleError(_ code: Int?) {
        if code == -1743 { // Permission was turned off
            hasPermission = false
            show(.needsPermission)
        } else {
            // Usually Spotify is still starting up. The next check tries again.
            print("Spotify script error:", code ?? 0)
        }
    }

    private func askForPermission() {
        guard !isAskingPermission else { return }
        isAskingPermission = true
        Task {
            let result = await Task.detached { requestAutomationPermission() }.value
            isAskingPermission = false
            if result == noErr {
                hasPermission = true
                refresh()
            } else if result == -1743 { // The user said no
                show(.needsPermission)
            }
        }
    }

    private func loadLyrics(for track: Track) {
        lyricsTask?.cancel()
        if let saved = lyricsCache[track.id] {
            lyrics = saved
            return
        }
        lyrics = .loading
        lyricsTask = Task {
            let found = try? await LyricsService.find(for: track)
            guard !Task.isCancelled else { return }
            // A failed connection isn't saved, so the song is looked up again next time.
            if let found { lyricsCache[track.id] = found }
            lyrics = found ?? .unavailable
        }
    }

    private func loadArtwork(from url: URL?) {
        artworkTask?.cancel()
        guard let url else {
            artwork = nil
            return
        }
        artworkTask = Task {
            let loaded = await Artwork.load(from: url)
            guard !Task.isCancelled else { return }
            artwork = loaded
        }
    }
}
