import SwiftUI

struct PlayerView: View {
    @EnvironmentObject private var spotify: SpotifyController
    @EnvironmentObject private var lockScreen: LockScreenController

    var body: some View {
        ZStack {
            Backdrop(artwork: spotify.artwork)
                .ignoresSafeArea()

            if lockScreen.isShowing {
                // Nobody can see this window now, so save the battery.
                EmptyView()
            } else if let track = spotify.track, spotify.status == .ready {
                NowPlaying(track: track)
            } else {
                StatusMessage()
            }
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
    }
}

// MARK: - Background

private struct Backdrop: View {
    let artwork: Artwork?

    var body: some View {
        ZStack {
            Color(red: 0.07, green: 0.08, blue: 0.10)

            if let artwork {
                Color.clear
                    .overlay {
                        Image(decorative: artwork.backdrop, scale: 1)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                    }
                    .clipped()
                    // Bright covers are darkened more, so white text stays readable.
                    .overlay(Color.black.opacity(0.38 + 0.24 * artwork.brightness))
                    .id(artwork.url)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.8), value: artwork?.url)
    }
}

// MARK: - Player

enum LyricsStyle: String {
    case motion
    case list
}

private struct NowPlaying: View {
    @EnvironmentObject private var spotify: SpotifyController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("showLyrics") private var showLyrics = true
    @AppStorage("lyricsStyle") private var lyricsStyle = LyricsStyle.motion
    let track: Track

    var body: some View {
        let lyricsVisible = showLyrics && spotify.lyrics != .unavailable
        let usesMotion = lyricsVisible && lyricsStyle == .motion && !reduceMotion

        ZStack {
            if usesMotion {
                MotionPlayer(track: track).transition(.opacity)
            } else {
                CoverPlayer(track: track).transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.5), value: usesMotion)
    }
}

/// The lyrics fill the window, with a slim player along the bottom.
private struct MotionPlayer: View {
    @EnvironmentObject private var spotify: SpotifyController
    let track: Track

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if case .synced(let lines) = spotify.lyrics {
                    LyricMotion(lines: lines, accent: spotify.artwork?.accent ?? .white)
                        .id(track.id)
                        .mask(LinearGradient.edgeFade)
                    IntroCard(track: track, firstLine: lines.first?.time)
                } else {
                    IntroCard(track: track, firstLine: nil)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            PlayerBar(track: track)
        }
        .background(Color.black.opacity(0.5).ignoresSafeArea())
    }
}

private extension LinearGradient {
    /// Softens the top and bottom edges of whatever it masks.
    static let edgeFade = LinearGradient(
        stops: [
            .init(color: .clear, location: 0),
            .init(color: .black, location: 0.08),
            .init(color: .black, location: 0.92),
            .init(color: .clear, location: 1)
        ],
        startPoint: .top,
        endPoint: .bottom
    )
}

/// Shows the cover and title until the singing starts.
private struct IntroCard: View {
    @EnvironmentObject private var spotify: SpotifyController
    let track: Track
    /// When the first line is sung, or nil while the lyrics are still loading.
    let firstLine: TimeInterval?

    var body: some View {
        GeometryReader { area in
            TimelineView(.periodic(from: .now, by: 0.2)) { timeline in
                let position = spotify.lyricsPosition(at: timeline.date)
                let isShowing = firstLine.map { position < $0 - 0.7 } ?? true
                let side = max(120, min(area.size.width * 0.5, area.size.height * 0.55, 340))

                VStack(spacing: 22) {
                    Cover(artwork: spotify.artwork, isPlaying: spotify.isPlaying)
                        .frame(width: side, height: side)
                    VStack(spacing: 5) {
                        Text(track.title).font(.title.weight(.bold))
                        Text(track.artist).font(.title3).foregroundStyle(.white.opacity(0.75))
                    }
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 32)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(isShowing ? 1 : 0)
                .scaleEffect(isShowing ? 1 : 1.06)
                .animation(.easeInOut(duration: 0.45), value: isShowing)
                .accessibilityHidden(!isShowing)
            }
        }
        .allowsHitTesting(false)
    }
}

private struct PlayerBar: View {
    @EnvironmentObject private var spotify: SpotifyController
    let track: Track

    var body: some View {
        VStack(spacing: 4) {
            ProgressBar(duration: track.duration, tint: spotify.artwork?.accent ?? .white)

            HStack(spacing: 12) {
                HStack(spacing: 10) {
                    if let artwork = spotify.artwork {
                        Image(decorative: artwork.cover, scale: 1)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 40, height: 40)
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(track.title).font(.callout.weight(.semibold))
                        Text(track.artist).font(.caption).foregroundStyle(.white.opacity(0.75))
                    }
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Controls(isCompact: true)

                HStack(spacing: 2) {
                    StyleToggle()
                    LyricsToggle()
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 6)
        .padding(.bottom, 14)
    }
}

/// The big cover, with the lyrics as a list beside it.
private struct CoverPlayer: View {
    @EnvironmentObject private var spotify: SpotifyController
    @AppStorage("showLyrics") private var showLyrics = true
    let track: Track

    var body: some View {
        GeometryReader { proxy in
            let lyricsVisible = showLyrics && spotify.lyrics != .unavailable
            // In a narrow window the lyrics take the cover's place instead.
            let isWide = proxy.size.width >= 760
            let sideBySide = lyricsVisible && isWide
            let availableWidth = sideBySide ? proxy.size.width * 0.4 : proxy.size.width - 80
            let side = max(120, min(availableWidth, proxy.size.height - 260, 520))

            HStack(spacing: 64) {
                VStack(spacing: 26) {
                    ZStack {
                        if lyricsVisible && !isWide {
                            LyricsView()
                        } else {
                            Cover(artwork: spotify.artwork, isPlaying: spotify.isPlaying)
                        }
                    }
                    .frame(width: side, height: side)

                    VStack(spacing: 5) {
                        Text(track.title)
                            .font(.title2.weight(.semibold))
                        Text(track.artist)
                            .font(.title3)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .lineLimit(1)

                    ProgressBar(duration: track.duration, tint: spotify.artwork?.accent ?? .white)

                    Controls()
                        .frame(maxWidth: .infinity)
                        .overlay(alignment: .leading) { StyleToggle() }
                        .overlay(alignment: .trailing) { LyricsToggle() }
                }
                .frame(width: side)

                if sideBySide {
                    LyricsView()
                        .frame(maxWidth: 560)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.spring(response: 0.55, dampingFraction: 0.85), value: lyricsVisible)
        }
    }
}

private struct Cover: View {
    let artwork: Artwork?
    let isPlaying: Bool

    var body: some View {
        ZStack {
            Color.white.opacity(0.08)

            if let artwork {
                Image(decorative: artwork.cover, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .id(artwork.url)
                    .transition(.opacity)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 64))
                    .foregroundStyle(.white.opacity(0.4))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(0.45), radius: 30, y: 16)
        .scaleEffect(isPlaying ? 1 : 0.9)
        .animation(.spring(response: 0.45, dampingFraction: 0.75), value: isPlaying)
        .animation(.easeInOut(duration: 0.5), value: artwork?.url)
    }
}

private struct ProgressBar: View {
    @EnvironmentObject private var spotify: SpotifyController
    @State private var dragFraction: Double?
    let duration: TimeInterval
    let tint: Color

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
            let elapsed = dragFraction.map { $0 * duration } ?? spotify.position(at: timeline.date)
            let fraction = duration > 0 ? min(1, max(0, elapsed / duration)) : 0

            VStack(spacing: 4) {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.25))
                        Capsule().fill(tint).frame(width: proxy.size.width * CGFloat(fraction))
                    }
                    .frame(height: dragFraction == nil ? 5 : 8)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                dragFraction = min(1, max(0, Double(value.location.x / proxy.size.width)))
                            }
                            .onEnded { _ in
                                if let dragFraction { spotify.seek(to: dragFraction * duration) }
                                dragFraction = nil
                            }
                    )
                }
                .frame(height: 16)

                HStack {
                    Text(clock(elapsed))
                    Spacer()
                    Text(clock(duration))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.75))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Song position")
            .accessibilityValue("\(clock(elapsed)) of \(clock(duration))")
            .accessibilityAdjustableAction { direction in
                let step: TimeInterval = direction == .increment ? 10 : -10
                spotify.seek(to: min(duration, max(0, elapsed + step)))
            }
        }
    }

    private func clock(_ time: TimeInterval) -> String {
        let seconds = Int(time)
        let hours = seconds / 3600
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

private struct Controls: View {
    @EnvironmentObject private var spotify: SpotifyController
    var isCompact = false

    var body: some View {
        let small: CGFloat = isCompact ? 16 : 22
        let large: CGFloat = isCompact ? 24 : 34

        HStack(spacing: isCompact ? 10 : 36) {
            button("Previous", icon: "backward.fill", size: small) { spotify.previous() }
            button(
                spotify.isPlaying ? "Pause" : "Play",
                icon: spotify.isPlaying ? "pause.fill" : "play.fill",
                size: large
            ) { spotify.playPause() }
            button("Next", icon: "forward.fill", size: small) { spotify.next() }
        }
    }

    private func button(
        _ label: String,
        icon: String,
        size: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size))
                .frame(width: isCompact ? 38 : 48, height: isCompact ? 38 : 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct LyricsToggle: View {
    @EnvironmentObject private var spotify: SpotifyController
    @AppStorage("showLyrics") private var showLyrics = true

    var body: some View {
        let unavailable = spotify.lyrics == .unavailable
        let label = unavailable ? "No synced lyrics for this song" : (showLyrics ? "Hide lyrics" : "Show lyrics")

        Button {
            showLyrics.toggle()
        } label: {
            Image(systemName: showLyrics && !unavailable ? "quote.bubble.fill" : "quote.bubble")
                .font(.system(size: 18))
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .disabled(unavailable)
        .opacity(unavailable ? 0.35 : 1)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Switches between the lyric video and the list.
private struct StyleToggle: View {
    @EnvironmentObject private var spotify: SpotifyController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("showLyrics") private var showLyrics = true
    @AppStorage("lyricsStyle") private var lyricsStyle = LyricsStyle.motion

    var body: some View {
        // With Reduce Motion on in System Settings, the lyrics always stay as a list.
        if showLyrics, spotify.lyrics != .unavailable, !reduceMotion {
            let isMotion = lyricsStyle == .motion
            let label = isMotion ? "Show lyrics as a list" : "Show lyrics as a lyric video"

            Button {
                lyricsStyle = isMotion ? .list : .motion
            } label: {
                Image(systemName: isMotion ? "list.bullet" : "textformat.size")
                    .font(.system(size: 18))
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .help(label)
            .accessibilityLabel(label)
        }
    }
}

private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Lyrics

private struct LyricsView: View {
    @EnvironmentObject private var spotify: SpotifyController

    var body: some View {
        ZStack {
            Color.clear
            if case .synced(let lines) = spotify.lyrics {
                LyricsList(lines: lines)
                    .id(spotify.track?.id)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.4), value: spotify.lyrics)
    }
}

private struct LyricsList: View {
    @EnvironmentObject private var spotify: SpotifyController
    @State private var current: Int?
    let lines: [LyricLine]

    var body: some View {
        GeometryReader { area in
            ScrollViewReader { scroller in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(lines) { line in
                            row(line, size: area.size.width > 340 ? 28 : 21)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Leaves room for the first and last lines to reach the middle.
                    .padding(.vertical, area.size.height / 2)
                }
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: 0.2),
                            .init(color: .black, location: 0.8),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .onChange(of: current) { index in
                    withAnimation(.spring(response: 0.6, dampingFraction: 0.9)) {
                        scroller.scrollTo(index ?? 0, anchor: .center)
                    }
                }
            }
        }
        .task { await followSong() }
    }

    private func row(_ line: LyricLine, size: CGFloat) -> some View {
        let isCurrent = line.id == current
        return Button {
            spotify.seek(to: line.time)
        } label: {
            Text(line.text)
                .font(.system(size: size, weight: .bold))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isCurrent ? 1 : 0.45)
        .scaleEffect(isCurrent ? 1 : 0.95, anchor: .leading)
        .animation(.easeOut(duration: 0.3), value: isCurrent)
    }

    /// Checks ten times a second which line is being sung.
    @MainActor
    private func followSong() async {
        while !Task.isCancelled {
            // Make up for checking only ten times a second.
            let position = spotify.lyricsPosition(at: Date()) + 0.05
            let index = lines.lastIndex { $0.time <= position }
            if index != current { current = index }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }
}

// MARK: - When there's no song to show

private struct StatusMessage: View {
    @EnvironmentObject private var spotify: SpotifyController

    var body: some View {
        VStack(spacing: 12) {
            switch spotify.status {
            case .connecting, .ready:
                Text("Connecting to Spotify…").font(.title2.weight(.semibold))
                detail("If macOS asks to let Encore control Spotify, click Allow.")
            case .notInstalled:
                Text("Spotify isn't installed").font(.title2.weight(.semibold))
                detail("Encore works with the Spotify desktop app, not the web player.")
            case .notRunning:
                Text("Spotify isn't open").font(.title2.weight(.semibold))
                Button("Open Spotify") { spotify.openSpotify() }.controlSize(.large)
            case .needsPermission:
                Text("Encore can't control Spotify yet").font(.title2.weight(.semibold))
                detail("In Privacy & Security > Automation, turn on Spotify under Encore.")
                Button("Open Settings") { spotify.openPrivacySettings() }.controlSize(.large)
            case .nothingPlaying:
                Text("Nothing is playing").font(.title2.weight(.semibold))
                detail("Play a song in Spotify and it will show up here.")
            }
        }
        .multilineTextAlignment(.center)
        .padding(40)
    }

    private func detail(_ text: String) -> some View {
        Text(text).foregroundStyle(.white.opacity(0.75))
    }
}

// MARK: - Lock screen

/// The lyrics on the lock screen, with the album colours filling the screen behind them.
struct LockScreenLyrics: View {
    @EnvironmentObject private var spotify: SpotifyController
    @EnvironmentObject private var lockScreen: LockScreenController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("showLyrics") private var showLyrics = true
    @AppStorage("lyricsStyle") private var lyricsStyle = LyricsStyle.motion

    var body: some View {
        GeometryReader { screen in
            let height = screen.size.height
            let layout = LockScreenLayout(lockScreen.style)

            ZStack(alignment: .top) {
                if lockScreen.isShowing, let track = spotify.track {
                    fill.transition(.opacity)

                    if lockScreen.style == .fullScreen {
                        LockScreenClock(screenHeight: height)
                            .padding(.top, height * 0.105)
                            .transition(.opacity)
                    }

                    content(for: track)
                        .frame(width: screen.size.width, height: height * (layout.lyricsBottom - layout.lyricsTop))
                        .offset(y: height * layout.lyricsTop)
                        .transition(.opacity)
                }
            }
            .frame(width: screen.size.width, height: height, alignment: .top)
            .animation(.easeInOut(duration: 0.6), value: lockScreen.isShowing)
        }
        .ignoresSafeArea()
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var fill: some View {
        if lockScreen.style == .fullScreen {
            ZStack {
                Backdrop(artwork: spotify.artwork)
                Color.black.opacity(0.35)
            }
        } else {
            // Dims the wallpaper evenly, so the lyrics are easy to read on any picture.
            Color.black.opacity(0.4)
        }
    }

    @ViewBuilder
    private func content(for track: Track) -> some View {
        if showLyrics, case .synced(let lines) = spotify.lyrics {
            if lyricsStyle == .motion && !reduceMotion {
                ZStack {
                    LyricMotion(lines: lines, accent: spotify.artwork?.accent ?? .white)
                        .id(track.id)
                        .mask(LinearGradient.edgeFade)
                    IntroCard(track: track, firstLine: lines.first?.time)
                }
            } else {
                LyricsView().frame(maxWidth: 720)
            }
        } else {
            IntroCard(track: track, firstLine: nil)
        }
    }
}

/// Takes the place of the Mac's own clock, which is hidden behind the full-screen background.
private struct LockScreenClock: View {
    let screenHeight: CGFloat

    var body: some View {
        TimelineView(.everyMinute) { timeline in
            VStack(spacing: 0) {
                Text(timeline.date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated))
                    .font(.system(size: screenHeight * 0.025, weight: .semibold))
                Text(timeline.date, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
                    .font(.system(size: screenHeight * 0.11, weight: .semibold))
                    .monospacedDigit()
            }
            .foregroundStyle(.white.opacity(0.9))
        }
    }
}

/// The small player under the lyrics.
struct LockScreenControls: View {
    @EnvironmentObject private var spotify: SpotifyController
    @EnvironmentObject private var lockScreen: LockScreenController

    var body: some View {
        ZStack(alignment: .top) {
            if lockScreen.isShowing, let track = spotify.track {
                VStack(spacing: 12) {
                    player(for: track)
                    if lockScreen.style == .fullScreen { unlockHint }
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.easeInOut(duration: 0.6), value: lockScreen.isShowing)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
    }

    private func player(for track: Track) -> some View {
        VStack(spacing: 2) {
            ProgressBar(duration: track.duration, tint: spotify.artwork?.accent ?? .white)

            ZStack {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(track.title).font(.callout.weight(.semibold))
                        Text(track.artist).font(.caption).foregroundStyle(.white.opacity(0.75))
                    }
                    .lineLimit(1)
                    .frame(maxWidth: 180, alignment: .leading)
                    Spacer()
                }
                Controls(isCompact: true)
            }
        }
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity)
        .frame(height: 92)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.black.opacity(0.4))
        )
    }

    /// The real password box is behind the player, so this moves the player out of the way.
    private var unlockHint: some View {
        Button {
            lockScreen.showPasswordBox()
        } label: {
            Label("Touch ID to unlock, or click to use your password", systemImage: "touchid")
                .font(.callout.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 14)
                .frame(height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
    }
}
