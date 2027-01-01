import SwiftUI
import AppKit
import Combine
import QuartzCore

struct PlayerProgressView: View {
    var musicManager: MusicManager { .shared }
    @State private var isSeeking = false
    @State private var seekProgress: Double = 0.0

    var lightStyle: Bool = false

    private var timeColor: Color {
        lightStyle ? Color.white.opacity(0.68) : Color.secondary
    }

    var body: some View {
        let trajectory = musicManager.playbackTrajectory
        let duration = musicManager.totalDuration
        let advancing = trajectory.isAdvancing && !isSeeking

        HStack(alignment: .center, spacing: 8) {
            clock(trajectory: trajectory, advancing: advancing) { elapsed in
                elapsed.asMinuteSecondClock
            }

            InteractiveProgressBar(
                value: Binding(
                    get: { isSeeking ? seekProgress : trajectory.progressMotion.value(at: Date()) },
                    set: { seekProgress = $0 }
                ),
                gradient: Gradient(colors: lightStyle
                    ? [.white, .white.opacity(0.75)]
                    : [musicManager.leftGradientColor, musicManager.rightGradientColor]),
                onSeek: { newProgress in
                    isSeeking = false
                    let seekTime = newProgress * musicManager.totalDuration
                    if seekTime.isFinite && musicManager.totalDuration > 0 {
                        Task { await musicManager.seek(to: seekTime) }
                    }
                },
                onDragChanged: { progress in
                    isSeeking = true
                    seekProgress = progress
                },
                rate: advancing ? trajectory.progressMotion.rate : 0
            )
            .frame(height: lightStyle ? 10 : 30)
            .shadow(color: musicManager.accentColor.opacity(lightStyle ? 0.2 : 0.3), radius: lightStyle ? 2 : 4, y: 1)

            clock(trajectory: trajectory, advancing: advancing) { elapsed in
                "-\((max(0, duration - elapsed)).asMinuteSecondClock)"
            }
        }
    }

    @ViewBuilder
    private func clock(trajectory: PlaybackTrajectory, advancing: Bool, text: @escaping (TimeInterval) -> String) -> some View {
        if advancing {
            TimelineView(trajectory.clockSchedule) { context in
                clockText(text(trajectory.elapsed(at: context.date)))
            }
        } else {
            clockText(text(isSeeking ? seekProgress * musicManager.totalDuration : trajectory.elapsed(at: Date())))
        }
    }

    private func clockText(_ string: String) -> some View {
        Text(string)
            .font(.system(size: lightStyle ? 11 : 10, weight: .medium, design: .monospaced))
            .foregroundColor(timeColor)
    }
}

private struct LyricTextView: View {
    var musicManager: MusicManager { .shared }
    @EnvironmentObject var navigationManager: LockScreenNavigationManager
    @Binding var navigationStack: [NotchWidgetMode]
    let isLockScreenMode: Bool
    var onCustomTap: (() -> Void)? = nil

    private static func lineBoundaries(_ lyrics: [LyricLine]) -> [ClosedRange<TimeInterval>] {
        lyrics.flatMap { line -> [ClosedRange<TimeInterval>] in
            var events = [line.timestamp...line.timestamp]
            if let end = line.endTimestamp { events.append(end...end) }
            return events
        }
    }

    var body: some View {
        let _ = musicManager.currentLyric?.id
        TimelineView(KaraokeFillSchedule(
            referenceDate: Date(),
            referenceElapsed: musicManager.lyricsElapsedTime(),
            windows: musicManager.isPlaying ? Self.lineBoundaries(musicManager.lyrics) : []
        )) { context in
            let line = musicManager.lyricLine(at: context.date)
            let lyricText = line?.translatedText ?? line?.text
            let trimmed = lyricText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            (trimmed.isEmpty ? Text(Image(systemName: "ellipsis")) : Text(trimmed))
                .font(.system(size: 12, weight: trimmed.isEmpty ? .bold : .medium))
                .foregroundColor(musicManager.accentColor.opacity(trimmed.isEmpty ? 0.45 : 1))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .frame(maxWidth: .infinity, minHeight: 35, alignment: .center)
                .contentTransition(.opacity)
                .animation(.easeInOut(duration: 0.2), value: line?.id)
                .contentShape(Rectangle())
                .onTapGesture {
                    if let onCustomTap {
                        onCustomTap()
                    } else if isLockScreenMode {
                        navigationManager.navigateTo(.lyrics)
                    } else {
                        navigationStack.append(.musicLyrics)
                    }
                }
        }
    }
}

struct MusicPlayerView: View {
    @Binding var navigationStack: [NotchWidgetMode]
    var musicManager: MusicManager { .shared }
    @ObservedSettings var settings: SettingsObserver
    @EnvironmentObject var navigationManager: LockScreenNavigationManager

    var isLockScreenMode: Bool = false
    var showArtworkSection: Bool = true
    var onQueueAction: (() -> Void)? = nil
    var onDevicesAction: (() -> Void)? = nil
    var onLoginAction: (() -> Void)? = nil
    var onLyricsTap: (() -> Void)? = nil

    @State private var playlistsFeedbackType: MusicPlayerButtonType?
    @State private var devicesFeedbackType: MusicPlayerButtonType?

    @State private var showLikeAnimation = false
    @State private var showTemporaryLikedGlow = false
    @State private var readyCanvasURL: URL?

    @State private var isPressingPlaylists = false
    @State private var isPressingDevices = false
    @State private var longPressTask: Task<Void, Never>?
    @State private var didTriggerLongPress = false
    @StateObject private var holdFeedback = MusicHoldFeedbackController()

    private var holdFeedbackIcon: String? { holdFeedback.icon }
    private var holdFeedbackColor: Color { holdFeedback.color }
    private var holdFeedbackButtonID: String? { holdFeedback.buttonID }

    private var isSpotifyOrAppleMusic: Bool {
        let bundleID = musicManager.lastKnownBundleID
        return bundleID == "com.spotify.client" || bundleID == "com.apple.Music"
    }

    private var shouldShowAirPlay: Bool {
        if settings.settings.preferAirPlayOverSpotify { return true }
        return !musicManager.isPrivateAPIAuthenticated && musicManager.lastKnownBundleID != "com.spotify.client"
    }

    private var showsPhoneAudioButton: Bool {
        musicManager.isPhoneMediaSourceSelected && settings.settings.continuityAudioCast
    }

    private var enabledButtons: [MusicPlayerButtonType] {
        if musicManager.isPhoneMediaSourceSelected {
            return settings.settings.musicPlayerButtonOrder.filter { $0 == .devices && settings.settings.musicDevicesButtonEnabled }
        }
        return settings.settings.musicPlayerButtonOrder.filter { type in
            switch type {
            case .like: return isSpotifyOrAppleMusic && settings.settings.musicLikeButtonEnabled
            case .shuffle: return isSpotifyOrAppleMusic && settings.settings.musicShuffleButtonEnabled
            case .repeat: return isSpotifyOrAppleMusic && settings.settings.musicRepeatButtonEnabled
            case .playlists: return settings.settings.musicPlaylistsButtonEnabled
            case .devices: return settings.settings.musicDevicesButtonEnabled
            }
        }
    }

    private var primarySlotCount: Int { showsPhoneAudioButton ? 1 : 2 }
    private var primaryButtons: [MusicPlayerButtonType] { Array(enabledButtons.prefix(primarySlotCount)) }
    private var accessoryButtons: [MusicPlayerButtonType] { Array(enabledButtons.dropFirst(primarySlotCount)) }

    private var longPressNavigation: MusicLongPressNavigation {
        MusicLongPressNavigation(
            openQueue: { handleButtonTap(for: .musicQueueAndPlaylists) },
            openDevices: { handleButtonTap(for: .musicDevices) }
        )
    }

    private var isSpotifyPlaying: Bool {
        musicManager.isSpotifyLiveSourceSelected || musicManager.isSpotifySourceActive
    }

    private var spotifyArtist: SpotifyArtistProfile? {
        guard isSpotifyPlaying, settings.settings.spotifyShowArtistProfile else { return nil }
        return musicManager.spotifyPrivateAPI.nowPlayingArtist
    }

    private var nextQueueTrack: PlayerState.Track? {
        guard isSpotifyPlaying, settings.settings.spotifyShowNextSong else { return nil }
        return musicManager.nativeQueue.first
    }

    private var nextTrackPillInfo: (title: String, artist: String)? {
        guard settings.settings.spotifyShowNextSong else { return nil }
        if isSpotifyPlaying, let next = nextQueueTrack {
            return (next.metadata?.title ?? "", next.metadata?.artistName ?? "")
        }
        if musicManager.lastKnownBundleID == "com.apple.Music",
           let next = musicManager.appleMusicNextTrack {
            return (next.title, next.artist)
        }
        return nil
    }

    private var nextTrackArtworkURL: URL? {
        if isSpotifyPlaying { return nextQueueTrack?.metadata?.imageURL }
        if musicManager.lastKnownBundleID == "com.apple.Music" {
            return musicManager.appleMusicNextTrack?.artworkURL
        }
        return nil
    }

    private struct SuggestedSong: Identifiable {
        let id: String
        let name: String
        let play: () async -> Void
    }

    private var isAppleMusicPlaying: Bool {
        musicManager.lastKnownBundleID == "com.apple.Music" && !isSpotifyPlaying
    }

    private var suggestedTracks: [SuggestedSong] {
        guard settings.settings.spotifyShowSuggestedSongs else { return [] }
        if isSpotifyPlaying {
            return musicManager.spotifyPrivateAPI.relatedTracks.prefix(4).map { track in
                SuggestedSong(id: track.id, name: track.name) { [musicManager] in
                    _ = await musicManager.play(trackUri: track.uri, contextUri: track.albumURI)
                }
            }
        }
        if isAppleMusicPlaying {
            return musicManager.appleSuggestedTracks.prefix(4).map { song in
                SuggestedSong(id: song.id, name: song.title) { [musicManager] in
                    _ = await musicManager.appleMusic.play(song: song)
                }
            }
        }
        return []
    }

    private var appleArtist: AppleMusicArtist? {
        guard isAppleMusicPlaying, settings.settings.spotifyShowArtistProfile else { return nil }
        return musicManager.appleNowPlaying.artist
    }

    private var appleArtistSubtitle: String? {
        let details = musicManager.appleNowPlaying
        var parts: [String] = []
        if let genre = details.genreNames.first { parts.append(genre) }
        if let date = details.releaseDate { parts.append(String(Calendar.current.component(.year, from: date))) }
        if let plays = details.playCount, plays > 0 { parts.append(String(localized: "\(plays) plays by you")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static let suggestionRowHeight: CGFloat = 23

    private var reservesSuggestionSlot: Bool {
        guard settings.settings.spotifyShowSuggestedSongs else { return false }
        if !suggestedTracks.isEmpty { return true }
        if isSpotifyPlaying {
            let api = musicManager.spotifyPrivateAPI
            guard api.isLoggedIn, let uri = api.playerState?.track?.uri,
                  uri.contains("spotify:track:") else { return false }
            return api.relatedTracksURI != uri
        }
        return isAppleMusicPlaying && !musicManager.appleSuggestionsResolved
    }

    private var reservesLyricSlot: Bool { musicManager.hasDisplayableLyrics }

    private var showConcertTickets: Bool {
        isSpotifyPlaying
            && settings.settings.spotifyShowConcertTickets
            && !musicManager.spotifyPrivateAPI.artistConcerts.isEmpty
    }

    var body: some View {
        VStack(spacing: 4) {
            if showArtworkSection {
                artworkSection
                    .padding(.top, 8)
            }

            let showsControls = musicManager.isPlaying || musicManager.totalDuration > 0
            controlsSection
                .opacity(showsControls ? 1 : 0)
                .allowsHitTesting(showsControls)
                .animation(.easeInOut(duration: 0.3), value: showsControls)
        }
        .frame(width: 400).padding(10)
        .animation(.easeInOut(duration: 0.4), value: musicManager.isPlaying)
        .animation(.default, value: enabledButtons)
        .onAppear {
            resetTransientButtonState()
            Task {
                await musicManager.setDetailPlayerOpen(true)
                await musicManager.refreshPlayerUIAfterReturning()
            }
        }
        .onDisappear {
            resetTransientButtonState()
            Task { await musicManager.setDetailPlayerOpen(false) }
        }
        .onChange(of: musicManager.isLiked) { _, isLiked in
            if isLiked {
                showTemporaryLikedGlow = true
                Task {
                    try? await Task.sleep(for: .seconds(4))
                    showTemporaryLikedGlow = false
                }
            } else {
                showTemporaryLikedGlow = false
            }
        }
    }

    private var artworkSection: some View {
        HStack(spacing: 12) {
            ZStack {
                let showLiveCanvas = settings.settings.spotifyCanvasLiveVideo
                    && !isLockScreenMode
                    && isSpotifyPlaying
                    && musicManager.spotifyPrivateAPI.currentCanvas?.isPlayableVideo == true
                let canvasURL = showLiveCanvas ? musicManager.spotifyPrivateAPI.currentCanvas?.videoURL : nil
                if let canvasURL {
                    SpotifyCanvasView(canvasURL: canvasURL) { ready in
                        readyCanvasURL = ready ? canvasURL : (readyCanvasURL == canvasURL ? nil : readyCanvasURL)
                    }
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .id(canvasURL)
                }

                let isShowingVideo = canvasURL != nil && readyCanvasURL == canvasURL
                MusicArtworkImage(image: musicManager.artwork, size: 56, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .opacity(isShowingVideo ? 0.0 : 1.0)
                    .animation(.easeInOut(duration: 0.3), value: isShowingVideo)
                    .compositingGroup()
                    .shadow(color: musicManager.accentColor.opacity(0.35), radius: 6, y: 3)
                    .id(musicManager.currentTrackArtworkToken)
                    .transition(.notchArtworkSwap)

                Image(systemName: "heart.fill")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                    .scaleEffect(showLikeAnimation ? 1.0 : 0.45)
                    .opacity(showLikeAnimation ? 1.0 : 0.0)
                    .frame(width: 56, height: 56)

                if showConcertTickets {
                    Button {
                        handleButtonTap(for: .musicQueueAndPlaylists)
                        UserDefaults.standard.set(0, forKey: "lastSelectedMusicPane")
                    } label: {
                        Image(systemName: "ticket.fill")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 18, height: 18)
                            .background(Color.pink.gradient, in: Circle())
                            .shadow(color: .pink.opacity(0.45), radius: 3, y: 1)
                    }
                    .buttonStyle(.plain)
                    .frame(width: 56, height: 56, alignment: .bottomTrailing)
                    .offset(x: 4, y: 4)
                    .help("Nearby concerts")
                }
            }
            .frame(width: 56, height: 56)
            .animation(.easeInOut, value: showTemporaryLikedGlow)
            .onTapGesture(count: 2) {
                guard isSpotifyOrAppleMusic else { return }
                Task {
                    let wasLiked = musicManager.isLiked
                    await musicManager.toggleLike()
                    if musicManager.isLiked || musicManager.isLiked != wasLiked {
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.6)) { showLikeAnimation = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                            withAnimation { showLikeAnimation = false }
                        }
                    }
                }
            }
            .onTapGesture {
                if isLockScreenMode {
                    LockScreenMusicPaneController.shared.open()
                } else {
                    musicManager.openInSourceApp()
                }
            }

            Button(action: { handleButtonTap(for: .musicQueueAndPlaylists) }) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        MarqueeText(
                            
                            Text(musicManager.title ?? String(localized: "Title"))
                                .font(.system(size: 15, weight: .semibold, design: .rounded))
                        )
                    }

                    if let artist = spotifyArtist {
                        HStack(spacing: 6) {
                            if let url = artist.avatarURL ?? artist.headerImageURL {
                                CachedAsyncImage(url: url) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: {
                                    Circle().fill(Color.white.opacity(0.1))
                                }
                                .frame(width: 16, height: 16)
                                .clipShape(Circle())
                                .id(artist.uri)
                            }
                            Text(artist.name)
                                .font(.system(size: 12, weight: .medium, design: .rounded))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if artist.isVerified {
                                Image(systemName: "checkmark.seal.fill")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.cyan)
                            }
                        }
                        HStack(spacing: 8) {
                            if let listeners = artist.monthlyListeners ?? artist.followers {
                                Text("Monthly Listener: \(formattedListenerCount(listeners))")
                                    .font(.system(size: 10, weight: .medium, design: .rounded))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                        }
                    } else if let artist = appleArtist {
                        HStack(spacing: 6) {
                            if let url = artist.artworkURL {
                                CachedAsyncImage(url: url) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: {
                                    Circle().fill(Color.white.opacity(0.1))
                                }
                                .frame(width: 16, height: 16)
                                .clipShape(Circle())
                                .id(artist.id)
                            }
                            Text(musicManager.artist ?? artist.name)
                                .font(.system(size: 12, weight: .medium, design: .rounded))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if let subtitle = appleArtistSubtitle {
                            Text(subtitle)
                                .font(.system(size: 10, weight: .medium, design: .rounded))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    } else {
                        Text(musicManager.artist ?? String(localized: "Artist"))
                            .font(.system(size: 12, design: .rounded))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .buttonStyle(.plain)
            .id("track-\(musicManager.uri ?? musicManager.title ?? "")-\(musicManager.artist ?? "")")
            .layoutPriority(1)

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 6) {
                if let pill = nextTrackPillInfo {
                    ZStack(alignment: .topTrailing) {
                        NextTrackInline(
                            title: pill.title,
                            artist: pill.artist,
                            artworkURL: nextTrackArtworkURL,
                            accent: musicManager.accentColor
                        ) {
                            handleButtonTap(for: .musicQueueAndPlaylists)
                            UserDefaults.standard.set(0, forKey: "lastSelectedMusicPane")
                        }
                        .id("next-inline-\(pill.title)-\(pill.artist)")
                        .transition(.opacity)

                        if settings.settings.showPopularityInMusicPlayer {
                            popularityAccessory
                                .id("pop-\(musicManager.uri ?? "")-\(musicManager.playCountValue ?? -1)-\(musicManager.popularity ?? -1)")
                                .padding(.trailing, 4)
                                .offset(y: -26)
                        }
                    }
                    .offset(y: 8)
                    .transition(.opacity)
                } else {
                    WaveformView()
                        .scaleEffect(1.05)
                        .overlay(alignment: .topTrailing) {
                            if settings.settings.showPopularityInMusicPlayer {
                                popularityAccessory
                                    .id("pop-\(musicManager.uri ?? "")-\(musicManager.playCountValue ?? -1)-\(musicManager.popularity ?? -1)")
                                    .fixedSize()
                                    .offset(y: -24)
                            }
                        }
                        .transition(.opacity)
                }
            }
            .frame(minWidth: nextTrackPillInfo == nil ? nil : 110, maxWidth: 168, alignment: .trailing)
            .animation(.easeInOut(duration: 0.2), value: nextTrackPillInfo?.title)
        }
    }

    private var controlsSection: some View {
        VStack(spacing: 3) {
            PlayerProgressView()

            if reservesSuggestionSlot {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(suggestedTracks) { track in
                            Button {
                                Task { await track.play() }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 8, weight: .bold))
                                    Text(track.name)
                                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(musicManager.accentColor.opacity(0.16), in: Capsule())
                                .foregroundStyle(musicManager.accentColor)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.leading, 2)
                }
                .frame(height: Self.suggestionRowHeight)
                .opacity(suggestedTracks.isEmpty ? 0 : 1)
                .animation(.easeInOut(duration: 0.25), value: suggestedTracks.isEmpty)
                .padding(.top, 1)
            }

            if reservesLyricSlot {
                LyricTextView(
                    navigationStack: $navigationStack,
                    isLockScreenMode: isLockScreenMode,
                    onCustomTap: onLyricsTap
                )
            }

            HStack {
                if showsPhoneAudioButton {
                    PhoneAudioOnMacButton()
                        .frame(width: 40, height: 40)
                } else {
                    MusicPlayerActionButton(type: primaryButtons.first, size: .primary)
                }
                Spacer()
                SeekButton(
                    systemName: "backward.fill",
                    onTap: { Task { await musicManager.previousTrack() } },
                    onSeek: { isForward in Task { await musicManager.seek(by: isForward ? 5.0 : -5.0) } },
                    onLongPressAction: skipHoldClosure(for: .previous),
                    holdAction: skipHoldAction(for: .previous),
                    onHoldBegan: { action in
                        beginHoldFeedback(action: action, buttonID: "previous")
                    },
                    onHoldEnded: endHoldFeedback,
                    displayedSystemName: holdFeedbackButtonID == "previous" ? holdFeedbackIcon : nil
                )
                .frame(width: 44, height: 44)
                .foregroundStyle(holdFeedbackButtonID == "previous" ? holdFeedbackColor : .primary)
                .help(MusicLongPressUI.skipHelp(primary: String(localized: "music.playback.previous", defaultValue: "Previous"), target: .previous, settings: settings.settings.value))
                Spacer()
                LongPressControlButton(
                    onTap: { Task { await (musicManager.isPlaying ? musicManager.pause() : musicManager.play()) } },
                    onLongPress: accessoryLongPressHandler(for: .playPause),
                    onHoldBegan: { action in beginHoldFeedback(action: action, buttonID: "playPause") },
                    holdAction: settings.settings.value.resolvedAccessoryHoldAction(for: .playPause),
                    onHoldEnded: endHoldFeedback
                ) {
                    Image(systemName: holdFeedbackButtonID == "playPause"
                          ? (holdFeedbackIcon ?? (musicManager.isPlaying ? "pause.fill" : "play.fill"))
                          : (musicManager.isPlaying ? "pause.fill" : "play.fill"))
                        .font(.system(size: 28))
                        .contentTransition(.symbolEffect(.replace))
                        .foregroundStyle(holdFeedbackButtonID == "playPause" ? holdFeedbackColor : .primary)
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .notchHoverTile(size: 52)
                .animation(.easeInOut(duration: 0.15), value: musicManager.isPlaying)
                .animation(.easeInOut(duration: 0.15), value: holdFeedbackIcon)
                .help(MusicLongPressUI.accessoryHelp(primary: String(localized: "Play / Pause"), target: .playPause, settings: settings.settings.value))
                Spacer()
                SeekButton(
                    systemName: "forward.fill",
                    onTap: { Task { await musicManager.nextTrack() } },
                    onSeek: { isForward in Task { await musicManager.seek(by: isForward ? 5.0 : -5.0) } },
                    onLongPressAction: skipHoldClosure(for: .next),
                    holdAction: skipHoldAction(for: .next),
                    onHoldBegan: { action in
                        beginHoldFeedback(action: action, buttonID: "next")
                    },
                    onHoldEnded: endHoldFeedback,
                    displayedSystemName: holdFeedbackButtonID == "next" ? holdFeedbackIcon : nil
                )
                .frame(width: 44, height: 44)
                .foregroundStyle(holdFeedbackButtonID == "next" ? holdFeedbackColor : .primary)
                .help(MusicLongPressUI.skipHelp(primary: String(localized: "music.playback.next", defaultValue: "Next"), target: .next, settings: settings.settings.value))
                Spacer()
                MusicPlayerActionButton(type: showsPhoneAudioButton ? primaryButtons.first : primaryButtons.dropFirst().first, size: .primary)
            }
            .buttonStyle(PlainButtonStyle()).font(.system(size: 22)).foregroundColor(.primary)
            .padding(.top, (!reservesLyricSlot && accessoryButtons.isEmpty) ? 8 : 0)
            .padding(.bottom, !reservesLyricSlot ? 4 : 0)

            if !accessoryButtons.isEmpty {
                HStack(spacing: 25) { ForEach(accessoryButtons) { buttonType in MusicPlayerActionButton(type: buttonType, size: .accessory) } }
                .frame(maxWidth: .infinity).padding(.top, 4)
            }
        }
    }

    private func accessoryLongPressHandler(for target: MusicLongPressTarget) -> (() -> Void)? {
        guard let action = settings.settings.value.resolvedAccessoryHoldAction(for: target) else { return nil }
        return holdFeedback.handler(for: action, musicManager: musicManager, navigation: longPressNavigation)
    }

    private func skipHoldAction(for target: MusicLongPressTarget) -> MusicLongPressAction? {
        holdFeedback.skipAction(for: target, settings: settings.settings.value)
    }

    private func skipHoldClosure(for target: MusicLongPressTarget) -> (() -> Void)? {
        guard let action = skipHoldAction(for: target) else { return nil }
        return holdFeedback.handler(for: action, musicManager: musicManager, navigation: longPressNavigation)
    }

    private func beginHoldFeedback(action: MusicLongPressAction, buttonID: String) {
        holdFeedback.begin(action: action, buttonID: buttonID, musicManager: musicManager)
    }

    private func endHoldFeedback() {
        holdFeedback.end()
    }

    private func resetTransientButtonState() {
        longPressTask?.cancel()
        longPressTask = nil
        isPressingPlaylists = false
        isPressingDevices = false
        didTriggerLongPress = false
        playlistsFeedbackType = nil
        devicesFeedbackType = nil
        holdFeedback.reset()
    }

    @ViewBuilder
    private var popularityAccessory: some View {
        if let playCount = musicManager.playCountValue {
            PlayCountIndicator(playCount: playCount)
        } else if let popularity = musicManager.popularity {
            PopularityIndicator(popularity: popularity)
        } else if let fetchedPopularity = musicManager.fetchedSpotifyPopularity {
            PopularityIndicator(popularity: fetchedPopularity)
        }
    }

    private func formattedListenerCount(_ value: Int) -> String {
        if ChineseFormatting.isActive { return ChineseFormatting.compactCount(value) }
        if value >= 1_000_000 { return String(format: "%.1fM", Double(value) / 1_000_000) }
        if value >= 1_000 { return String(format: "%.1fK", Double(value) / 1_000) }
        return "\(value)"
    }

    private var needsSpotifyLogin: Bool {
        !musicManager.isPrivateAPIAuthenticated
            && !musicManager.isOfficialAPIAuthenticated
            && !musicManager.isAppleMusicContext
            && !musicManager.isOtherPlayerSourceActive
            && !musicManager.isTidalContext
    }

    private func handleButtonTap(for targetMode: NotchWidgetMode) {
        if let onQueueAction, targetMode == .musicQueueAndPlaylists {
            if needsSpotifyLogin {
                onLoginAction?()
                return
            }
            onQueueAction()
            return
        }

        if let onDevicesAction, targetMode == .musicDevices {
            onDevicesAction()
            return
        }

        if let onLoginAction, targetMode == .musicLoginPrompt {
            onLoginAction()
            return
        }

        if isLockScreenMode {
            let destination: LockScreenMusicView
            switch targetMode {
            case .musicQueueAndPlaylists: destination = .queueAndPlaylists
            case .musicDevices: destination = .devices
            case .musicLoginPrompt: destination = .loginPrompt
            default: return
            }
            if needsSpotifyLogin {
                if targetMode != .musicDevices { navigationManager.navigateTo(.loginPrompt); return }
            }
            navigationManager.navigateTo(destination)
        } else {
            if needsSpotifyLogin {
                if targetMode != .musicDevices { navigationStack.append(.musicLoginPrompt); return }
            }
            navigationStack.append(targetMode)
        }
    }

    private func triggerHapticFeedback() { NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now) }

    @ViewBuilder
    private func MusicPlayerActionButton(type: MusicPlayerButtonType?, size: ButtonSize) -> some View {
        if let type = type {
            let iconSize: CGFloat = size == .primary ? 18 : 16
            let frameSize: CGFloat = size == .primary ? 40 : 30

            switch type {
            case .playlists:
                LongPressControlButton(
                    onTap: { handleButtonTap(for: .musicQueueAndPlaylists) },
                    onLongPress: accessoryLongPressHandler(for: .playlists),
                    onHoldBegan: { action in beginHoldFeedback(action: action, buttonID: "playlists") },
                    holdAction: settings.settings.value.resolvedAccessoryHoldAction(for: .playlists),
                    onHoldEnded: endHoldFeedback
                ) {
                    Image(systemName: holdFeedbackButtonID == "playlists"
                          ? (holdFeedbackIcon ?? type.systemImage)
                          : type.systemImage)
                        .font(.system(size: iconSize + 2))
                        .contentTransition(.symbolEffect(.replace))
                }
                .foregroundStyle(holdFeedbackButtonID == "playlists" ? holdFeedbackColor : .secondary)
                .frame(width: frameSize, height: frameSize)
                .animation(.easeInOut(duration: 0.15), value: holdFeedbackIcon)
                .help(MusicLongPressUI.accessoryHelp(primary: String(localized: "Queue"), target: .playlists, settings: settings.settings.value))

            case .devices:
                let deviceIcon: String = musicManager.currentOutputDeviceSystemImage()
                LongPressControlButton(
                    onTap: {
                        UserDefaults.standard.set(3, forKey: "lastSelectedMusicPane")
                        handleButtonTap(for: .musicDevices)
                    },
                    onLongPress: accessoryLongPressHandler(for: .devices),
                    onHoldBegan: { action in beginHoldFeedback(action: action, buttonID: "devices") },
                    holdAction: settings.settings.value.resolvedAccessoryHoldAction(for: .devices),
                    onHoldEnded: endHoldFeedback
                ) {
                    Image(systemName: holdFeedbackButtonID == "devices"
                          ? (holdFeedbackIcon ?? deviceIcon)
                          : deviceIcon)
                        .font(.system(size: iconSize))
                        .contentTransition(.symbolEffect(.replace))
                }
                .foregroundStyle(holdFeedbackButtonID == "devices" ? holdFeedbackColor : .secondary)
                .frame(width: frameSize, height: frameSize)
                .help(MusicLongPressUI.accessoryHelp(primary: String(localized: "Playback device"), target: .devices, settings: settings.settings.value))
                .id(deviceIcon)
                .animation(.easeInOut(duration: 0.2), value: deviceIcon)
                .animation(.easeInOut(duration: 0.15), value: holdFeedbackIcon)

            case .like:
                LongPressControlButton(
                    onTap: { Task { await musicManager.toggleLike() } },
                    onLongPress: accessoryLongPressHandler(for: .like),
                    onHoldBegan: { action in beginHoldFeedback(action: action, buttonID: "like") },
                    holdAction: settings.settings.value.resolvedAccessoryHoldAction(for: .like),
                    onHoldEnded: endHoldFeedback
                ) {
                    Image(systemName: holdFeedbackButtonID == "like"
                          ? (holdFeedbackIcon ?? (musicManager.isLiked ? "heart.fill" : "heart"))
                          : (musicManager.isLiked ? "heart.fill" : "heart"))
                        .font(.system(size: iconSize))
                        .contentTransition(.symbolEffect(.replace))
                }
                .foregroundColor(holdFeedbackButtonID == "like"
                                 ? holdFeedbackColor
                                 : (musicManager.isLiked ? .pink : .secondary))
                .frame(width: frameSize, height: frameSize)
                .animation(.spring(), value: musicManager.isLiked)
                .animation(.easeInOut(duration: 0.15), value: holdFeedbackIcon)
                .help(MusicLongPressUI.accessoryHelp(primary: String(localized: "Like"), target: .like, settings: settings.settings.value))

            case .shuffle:
                LongPressControlButton(
                    onTap: { Task { await musicManager.toggleShuffle() } },
                    onLongPress: accessoryLongPressHandler(for: .shuffle),
                    onHoldBegan: { action in beginHoldFeedback(action: action, buttonID: "shuffle") },
                    holdAction: settings.settings.value.resolvedAccessoryHoldAction(for: .shuffle),
                    onHoldEnded: endHoldFeedback
                ) {
                    Image(systemName: holdFeedbackButtonID == "shuffle"
                          ? (holdFeedbackIcon ?? (musicManager.spotifyPrivateAPI.isSmartShuffleActive ? "sparkles" : type.systemImage))
                          : (musicManager.spotifyPrivateAPI.isSmartShuffleActive ? "sparkles" : type.systemImage))
                        .font(.system(size: iconSize))
                        .contentTransition(.symbolEffect(.replace))
                }
                .foregroundColor(
                    holdFeedbackButtonID == "shuffle"
                        ? holdFeedbackColor
                        : (musicManager.spotifyPrivateAPI.isSmartShuffleActive
                            ? .purple
                            : (musicManager.shuffleState ? .green : .secondary))
                )
                .frame(width: frameSize, height: frameSize)
                .animation(.easeInOut, value: musicManager.shuffleState)
                .animation(.easeInOut, value: musicManager.spotifyPrivateAPI.isSmartShuffleActive)
                .animation(.easeInOut(duration: 0.15), value: holdFeedbackIcon)
                .help(
                    musicManager.spotifyPrivateAPI.isSmartShuffleActive
                        ? MusicLongPressUI.accessoryHelp(primary: String(localized: "Smart Shuffle — tap for Off"), target: .shuffle, settings: settings.settings.value)
                        : (musicManager.shuffleState
                            ? MusicLongPressUI.accessoryHelp(primary: String(localized: "Shuffle — tap for Smart Shuffle"), target: .shuffle, settings: settings.settings.value)
                            : MusicLongPressUI.accessoryHelp(primary: String(localized: "Off — tap for Shuffle"), target: .shuffle, settings: settings.settings.value))
                )

            case .repeat:
                LongPressControlButton(
                    onTap: { Task { await musicManager.cycleRepeatMode() } },
                    onLongPress: accessoryLongPressHandler(for: .repeatMode),
                    onHoldBegan: { action in beginHoldFeedback(action: action, buttonID: "repeat") },
                    holdAction: settings.settings.value.resolvedAccessoryHoldAction(for: .repeatMode),
                    onHoldEnded: endHoldFeedback
                ) {
                    Image(systemName: holdFeedbackButtonID == "repeat"
                          ? (holdFeedbackIcon ?? (musicManager.repeatState == .track ? "repeat.1" : "repeat"))
                          : (musicManager.repeatState == .track ? "repeat.1" : "repeat"))
                        .font(.system(size: iconSize))
                        .contentTransition(.symbolEffect(.replace))
                }
                .foregroundColor(holdFeedbackButtonID == "repeat"
                                 ? holdFeedbackColor
                                 : (musicManager.repeatState != .off ? .green : .secondary))
                .frame(width: frameSize, height: frameSize)
                .animation(.easeInOut, value: musicManager.repeatState)
                .animation(.easeInOut(duration: 0.15), value: holdFeedbackIcon)
                .help(MusicLongPressUI.accessoryHelp(primary: String(localized: "Repeat"), target: .repeatMode, settings: settings.settings.value))
            }
        } else {
            Rectangle().fill(Color.clear).frame(width: 40, height: 40)
        }
    }

    enum ButtonSize {
        case primary, accessory
        var style: AnyButtonStyle { AnyButtonStyle(BlurButtonStyle()) }
    }
    struct AnyButtonStyle: ButtonStyle {
        private let _makeBody: (Configuration) -> AnyView
        init<S: ButtonStyle>(_ style: S) { _makeBody = { configuration in AnyView(style.makeBody(configuration: configuration)) } }
        func makeBody(configuration: Configuration) -> some View { _makeBody(configuration) }
    }
}

struct PressableButton: ViewModifier {
    @Binding var isPressing: Bool
    var size: MusicPlayerView.ButtonSize
    func body(content: Content) -> some View {
        content
            .scaleEffect(isPressing ? 0.9 : 1.0)
            .blur(radius: isPressing ? 2 : 0)
            .animation(.interpolatingSpring(stiffness: 300, damping: 15), value: isPressing)
    }
}

struct NextTrackInline: View {
    let title: String
    let artist: String
    let artworkURL: URL?
    let accent: Color
    var onTap: (() -> Void)? = nil

    @State private var isHovering = false

    private let cornerRadius: CGFloat = 10

    private var helpText: String {
        artist.isEmpty ? String(localized: "Up next: \(title)") : String(localized: "Up next: \(title) — \(artist)")
    }

    var body: some View {
        Button {
            onTap?()
        } label: {
            HStack(spacing: 8) {
                Group {
                    if let artworkURL {
                        CachedAsyncImage(url: artworkURL) { image in
                            image
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        } placeholder: {
                            placeholderTile
                        }
                    } else {
                        placeholderTile
                    }
                }
                .frame(width: 26, height: 26)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 1) {
                    Text("UP NEXT")
                        .font(.system(size: 7, weight: .heavy, design: .rounded))
                        .kerning(1.1)
                        .foregroundStyle(accent)
                    Text(title.isEmpty ? String(localized: "Unknown track") : title)
                        .font(.system(size: 8, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if !artist.isEmpty {
                        Text(artist)
                            .font(.system(size: 6, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(alignment: .leading)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 5)
            .frame(alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(accent.opacity(isHovering ? 0.14 : 0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(accent.opacity(isHovering ? 0.4 : 0.22), lineWidth: 1)
            )
            .scaleEffect(isHovering ? 1.02 : 1.0)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isHovering)
        .onHover { isHovering = $0 }
        .help(helpText)
    }

    private var placeholderTile: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(accent.opacity(0.18))
            Image(systemName: "music.note")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(accent)
        }
    }
}

struct NotchMediaSourceSwitcher: View {
    var musicManager: MusicManager { .shared }

    private var keys: [String] {
        musicManager.activeMediaSources.keys.sorted { a, b in
            if musicManager.isPhoneMediaSource(a) { return false }
            if musicManager.isPhoneMediaSource(b) { return true }
            if a.contains("spotify-live") { return false }
            if b.contains("spotify-live") { return true }
            return a < b
        }
    }

    var body: some View {
        let sourceKeys = keys
        let selectedKey = musicManager.currentSourceKey
        if sourceKeys.count > 1, let fallbackKey = sourceKeys.first {
            HStack(spacing: 3) {
                ForEach(sourceKeys, id: \.self) { key in
                    let selected = (selectedKey ?? fallbackKey) == key
                    Button {
                        musicManager.selectSource(key: key, userInitiated: true)
                    } label: {
                        Image(nsImage: musicManager.sourceAppIcon(for: key))
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 16, height: 16)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .padding(3)
                            .background(
                                Circle()
                                    .fill(selected ? Color.white.opacity(0.22) : Color.clear)
                            )
                            .opacity(selected ? 1.0 : 0.55)
                    }
                    .buttonStyle(.plain)
                    .help(label(for: key))
                }
            }
            .padding(2)
            .background(Capsule(style: .continuous).fill(Color.white.opacity(0.08)))
            .overlay(Capsule(style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 1))
            .fixedSize()
            .animation(.easeInOut(duration: 0.2), value: selectedKey)
            .animation(.easeInOut(duration: 0.2), value: sourceKeys.joined(separator: "|"))
            .id("sources-\(sourceKeys.joined(separator: "|"))-\(selectedKey ?? "")")
        }
    }

    private func label(for key: String) -> String {
        if musicManager.isPhoneMediaSource(key) {
            let device = musicManager.phoneMediaDeviceName ?? String(localized: "Phone")
            guard let app = musicManager.phoneMediaAppName, !app.isEmpty else { return device }
            return "\(device) · \(app)"
        }
        if key.contains("spotify-live") || key.lowercased().contains("spotify") { return "Spotify" }
        if let track = musicManager.activeMediaSources[key] {
            return musicManager.appName(for: track.payload.bundleIdentifier)
        }
        return String(localized: "App")
    }
}

struct MusicWidgetView: View {
    static let artworkCornerRadius: CGFloat = 30

    @Environment(\.navigationStack) var navigationStack
    var musicManager: MusicManager { .shared }
    @ObservedSettings var settings: SettingsObserver
    @State private var isHoveringArtwork = false

    var onExpand: (() -> Void)? = nil

    var body: some View {
        if let title = musicManager.title, !title.isEmpty {
            Button {
                if let onExpand {
                    onExpand()
                } else {
                    navigationStack.wrappedValue.append(.musicPlayer)
                }
            } label: {
                HStack(alignment: .center, spacing: 16) {
                    albumArt

                    VStack(alignment: .leading, spacing: 8) {
                        MusicInfoView(
                            title: musicManager.title,
                            album: musicManager.album,
                            artist: musicManager.artist
                        )
                        .animation(.easeInOut(duration: 0.2), value: musicManager.title)
                        .animation(.easeInOut(duration: 0.2), value: musicManager.artist)
                        .animation(.easeInOut(duration: 0.2), value: musicManager.album)

                        MusicControlsView(
                            isPlaying: musicManager.isPlaying,
                            onPrevious: { Task { await musicManager.previousTrack() } },
                            onPlayPause: { Task { await (musicManager.isPlaying ? musicManager.pause() : musicManager.play()) } },
                            onNext: { Task { await musicManager.nextTrack() } }
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 100)
                .frame(maxWidth: 300)
                .fixedSize()
            }
            .buttonStyle(.plain)
        } else {
            OpenPlayerView(
                player: settings.settings.defaultMusicPlayer,
                action: openDefaultPlayer
            )
        }
    }

    private var albumArt: some View {
        MusicArtworkImage(image: musicManager.artwork, size: 100)
            .cornerRadius(Self.artworkCornerRadius)
            .shadow(color: musicManager.accentColor.opacity(0.7), radius: 8, y: 5)
            .onHover { hovering in
                self.isHoveringArtwork = hovering
            }
    }

    private func openDefaultPlayer() {
        settings.settings.defaultMusicPlayer.open()
    }
}

private struct OpenPlayerView: View {
    let player: DefaultMusicPlayer
    let action: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "music.note")
                .font(.system(size: 40, weight: .light))
                .foregroundColor(.white.opacity(0.8))

            Button(action: action) {
                Text("Open \(player.displayName)")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.15))
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(width: 300, height: 100)
    }
}

private struct MusicInfoView: View {
    let title: String?
    let album: String?
    let artist: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title = title, !title.isEmpty {
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
            }

            if let album = album, !album.isEmpty, album != title {
                Text(album)
                    .font(.system(size: 14, weight: .medium))
            }
            if let artist = artist, !artist.isEmpty {
                Text(artist)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundColor(.white.opacity(0.7))
            }
        }
        .foregroundStyle(.white)
        .lineLimit(1)
        .padding(.top, 8)
        .minimumScaleFactor(0.8)
    }
}

private struct MusicControlsView: View {
    let isPlaying: Bool
    let onPrevious: () -> Void
    let onPlayPause: () -> Void
    let onNext: () -> Void

    var musicManager: MusicManager { .shared }
    @ObservedSettings var settings: SettingsObserver

    let buttonHitboxSize: CGFloat = 37

    var body: some View {
        HStack(spacing: 0) {
            SeekButton(
                systemName: "backward.end.fill",
                onTap: onPrevious,
                onSeek: { isForward in
                    Task { await musicManager.seek(by: isForward ? 5.0 : -5.0) }
                },
                onLongPressAction: MusicLongPressUI.skipHoldHandler(
                    for: .previous,
                    settings: settings.settings.value,
                    musicManager: musicManager,
                    navigation: .notifications
                )
            )
            .frame(width: buttonHitboxSize, height: buttonHitboxSize)
            .help(MusicLongPressUI.skipHelp(primary: String(localized: "music.playback.previous", defaultValue: "Previous"), target: .previous, settings: settings.settings.value))

            Button(action: onPlayPause) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .frame(width: buttonHitboxSize, height: buttonHitboxSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            SeekButton(
                systemName: "forward.end.fill",
                onTap: onNext,
                onSeek: { isForward in
                    Task { await musicManager.seek(by: isForward ? 5.0 : -5.0) }
                },
                onLongPressAction: MusicLongPressUI.skipHoldHandler(
                    for: .next,
                    settings: settings.settings.value,
                    musicManager: musicManager,
                    navigation: .notifications
                )
            )
            .frame(width: buttonHitboxSize, height: buttonHitboxSize)
            .help(MusicLongPressUI.skipHelp(primary: String(localized: "music.playback.next", defaultValue: "Next"), target: .next, settings: settings.settings.value))
        }
        .font(.system(size: 16))
        .foregroundColor(.white)
    }
}

struct CoreAnimationWaveformView: NSViewRepresentable, Equatable {
    var isPlaying: Bool
    var barCount: Int
    var volumeScale: CGFloat
    var barThickness: CGFloat
    var leftGradientColor: Color
    var rightGradientColor: Color

    static func == (lhs: CoreAnimationWaveformView, rhs: CoreAnimationWaveformView) -> Bool {
        return lhs.isPlaying == rhs.isPlaying &&
               lhs.barCount == rhs.barCount &&
               lhs.volumeScale == rhs.volumeScale &&
               lhs.barThickness == rhs.barThickness &&
               lhs.leftGradientColor == rhs.leftGradientColor &&
               lhs.rightGradientColor == rhs.rightGradientColor
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.frame = CGRect(x: 0, y: 0, width: 22, height: 22)
        context.coordinator.setupLayers(in: view.layer!, with: context)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.update(isPlaying: isPlaying)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 22, height: proposal.height ?? 22)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    class Coordinator {
        var parent: CoreAnimationWaveformView
        var maskLayers: [CALayer] = []
        private var hasSetup = false

        private var lastIsPlaying: Bool? = nil
        private var lastLeftColor: Color? = nil
        private var lastRightColor: Color? = nil
        private var lastVolumeScale: CGFloat? = nil

        init(_ parent: CoreAnimationWaveformView) {
            self.parent = parent
        }

        static func withoutImplicitAnimations(_ body: () -> Void) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            body()
            CATransaction.commit()
        }

        func setupLayers(in parentLayer: CALayer, with context: Context) {
            guard !hasSetup else { return }
            hasSetup = true

            let spacing = min(3, (parentLayer.bounds.width - CGFloat(parent.barCount) * parent.barThickness)
                              / CGFloat(max(1, parent.barCount - 1)))
            let totalSpacing = CGFloat(parent.barCount - 1) * spacing
            let totalWidth = CGFloat(parent.barCount) * parent.barThickness + totalSpacing
            var xOffset = (parentLayer.bounds.width - totalWidth) / 2.0

            for _ in 0..<parent.barCount {
                let barContainerLayer = CALayer()
                barContainerLayer.frame = CGRect(x: xOffset, y: 0, width: parent.barThickness, height: parentLayer.bounds.height)

                let gradientLayer = CAGradientLayer()
                gradientLayer.frame = barContainerLayer.bounds
                gradientLayer.colors = [
                    NSColor(parent.leftGradientColor).cgColor,
                    NSColor(parent.rightGradientColor).cgColor
                ]
                gradientLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
                gradientLayer.endPoint = CGPoint(x: 0.5, y: 1.0)

                let maskLayer = CALayer()
                maskLayer.backgroundColor = NSColor.black.cgColor
                maskLayer.cornerRadius = parent.barThickness / 2
                maskLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
                maskLayer.position = CGPoint(
                    x: barContainerLayer.bounds.midX,
                    y: barContainerLayer.bounds.midY
                )
                maskLayer.bounds = CGRect(x: 0, y: 0, width: parent.barThickness, height: parent.barThickness)

                gradientLayer.mask = maskLayer
                barContainerLayer.addSublayer(gradientLayer)
                parentLayer.addSublayer(barContainerLayer)

                maskLayers.append(maskLayer)

                xOffset += parent.barThickness + spacing
            }
        }

        func update(isPlaying: Bool) {
            let colorsChanged = parent.leftGradientColor != lastLeftColor || parent.rightGradientColor != lastRightColor
            let playStateChanged = isPlaying != lastIsPlaying
            let scaleChanged = parent.volumeScale != lastVolumeScale

            guard colorsChanged || playStateChanged || scaleChanged else { return }

            lastLeftColor = parent.leftGradientColor
            lastRightColor = parent.rightGradientColor
            lastIsPlaying = isPlaying
            lastVolumeScale = parent.volumeScale

            let minHeight = parent.barThickness
            let animationKey = "pathAnimation"

            for (index, maskLayer) in maskLayers.enumerated() {
                if let gradient = (maskLayer.superlayer as? CAGradientLayer), colorsChanged {
                     gradient.colors = [
                        NSColor(parent.leftGradientColor).cgColor,
                        NSColor(parent.rightGradientColor).cgColor
                    ]
                }

                if isPlaying {
                    if playStateChanged || scaleChanged || maskLayer.animation(forKey: animationKey) == nil {
                        maskLayer.removeAnimation(forKey: animationKey)

                        let highValues = [0.5, 0.8, 0.65, 0.7, 0.9, 0.6]
                        let speeds = [1.8, 1.2, 1.4, 1.6, 1.0, 1.7]

                        let maxHeight = 22.0
                        let targetHeight = minHeight + (maxHeight - minHeight) * (highValues[index] * parent.volumeScale)

                        Self.withoutImplicitAnimations {
                            maskLayer.cornerRadius = parent.barThickness / 2
                            maskLayer.bounds = CGRect(x: 0, y: 0, width: parent.barThickness, height: minHeight)
                        }

                        let animation = CABasicAnimation(keyPath: "bounds.size.height")
                        animation.fromValue = minHeight
                        animation.toValue = targetHeight
                        animation.duration = 1.5 / speeds[index]
                        animation.autoreverses = true
                        animation.repeatCount = .infinity
                        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)

                        maskLayer.add(animation, forKey: animationKey)
                    }
                } else if playStateChanged || maskLayer.animation(forKey: animationKey) != nil {
                    maskLayer.removeAllAnimations()
                    Self.withoutImplicitAnimations {
                        maskLayer.bounds = CGRect(x: 0, y: 0, width: parent.barThickness, height: minHeight)
                    }
                }
            }
        }
    }
}

struct WaveformView: View {
    var musicManager: MusicManager { .shared }
    @ObservedSettings var settingsModel: SettingsObserver

    @State private var isHovering = false
    @State private var output: MusicWaveformOutput?
    @Environment(\.displayScale) private var displayScale

    private var barThickness: CGFloat {
        let settings = settingsModel.settings
        let points = settings.waveformBarThickness / (settings.waveformBarThicknessUsesPixels ? max(1, displayScale) : 1)
        return min(points, (22 - CGFloat(barCount - 1)) / CGFloat(barCount))
    }

    enum TransientIcon: Equatable {
        case paused, played, skippedForward, skippedBackward

        var systemName: String {
            switch self {
            case .paused: return "pause.fill"
            case .played: return "play"
            case .skippedForward: return "forward.end.fill"
            case .skippedBackward: return "backward.end.fill"
            }
        }
    }

    private var barCount: Int {
        min(max(settingsModel.settings.waveformBarCount, 1), 6)
    }

    private var outputSource: MusicWaveformOutput.Source? {
        let settings = settingsModel.settings
        guard musicManager.isPlaying, !settings.useStaticWaveform,
              settings.musicLiveActivityWaveformStyle == .spectrum || settings.musicWaveformIsVolumeSensitive else { return nil }
        if let pid = musicManager.spectrumProcessID { return .player(pid) }
        return settings.musicWaveformIsVolumeSensitive ? .system : nil
    }

    private var volumeScale: CGFloat {
        guard settingsModel.settings.musicWaveformIsVolumeSensitive else {
            return settingsModel.settings.musicLiveActivityWaveformStyle == .spectrum ? 1 : 0.7
        }
        return CGFloat(MusicWaveformOutput.scale(for: output?.volume ?? 1))
    }

    private var spectrumRequest: MusicSpectrum.Request? {
        guard let output, case .player(let pid) = output.source else { return nil }
        return MusicSpectrum.Request(
            style: settingsModel.settings.musicLiveActivityWaveformStyle,
            isPlaying: musicManager.isPlaying, isStatic: settingsModel.settings.useStaticWaveform,
            barCount: barCount, processID: pid, route: output.route
        )
    }

    var body: some View {
        ZStack {
            if isHovering {
                Button(action: {
                    Task {
                        if musicManager.isPlaying {
                            await musicManager.pause()
                        } else {
                            await musicManager.play()
                        }
                    }
                }) {
                    Image(systemName: musicManager.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(musicManager.accentColor)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .transition(.opacity.combined(with: .scale(scale: 0.8)))

            } else if let icon = musicManager.transientIcon {
                iconBody(systemName: icon.systemName)

            } else if settingsModel.settings.musicLiveActivityWaveformStyle == .spectrum {
                MusicSpectrumBars(
                    request: spectrumRequest,
                    count: barCount,
                    thickness: barThickness,
                    scale: volumeScale,
                    colors: settingsModel.settings.waveformUseGradient
                        ? [musicManager.leftGradientColor, musicManager.rightGradientColor]
                        : [musicManager.accentColor]
                )

            } else if musicManager.isPlaying && !settingsModel.settings.useStaticWaveform {
                animatedWaveformBody

            } else {
                staticWaveformBody
            }
        }
        .frame(width: 22, height: 22, alignment: .center)
        .animation(.spring(response: 0.4, dampingFraction: 0.7), value: musicManager.isPlaying)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isHovering)
        .animation(.default, value: musicManager.transientIcon)
        .onHover { hovering in
            self.isHovering = hovering
        }
        .onChange(of: outputSource, initial: true) { _, source in
            output = source.map { MusicWaveformOutput.shared(for: $0) }
        }
        .onDisappear { output = nil }
    }

    private var animatedWaveformBody: some View {
        CoreAnimationWaveformView(
            isPlaying: musicManager.isPlaying,
            barCount: barCount,
            volumeScale: volumeScale,
            barThickness: barThickness,
            leftGradientColor: musicManager.leftGradientColor,
            rightGradientColor: musicManager.rightGradientColor
        )
        .id(waveformLayoutID)
    }

    private var staticWaveformBody: some View {
        let useGradient = settingsModel.settings.waveformUseGradient
        return CoreAnimationWaveformView(
            isPlaying: false,
            barCount: barCount,
            volumeScale: volumeScale,
            barThickness: barThickness,
            leftGradientColor: useGradient ? musicManager.leftGradientColor : musicManager.accentColor,
            rightGradientColor: useGradient ? musicManager.rightGradientColor : musicManager.accentColor
        )
        .id(waveformLayoutID)
        .transition(.opacity)
    }

    private var waveformLayoutID: String {
        "\(barCount)-\(barThickness)"
    }

    private func iconBody(systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 16, weight: .semibold))
            .foregroundColor(musicManager.accentColor)
            .transition(.opacity.animation(.easeOut(duration: 0.2)))
    }
}

struct MusicLiveActivityRightView: View {
    var musicManager: MusicManager { .shared }
    @ObservedSettings var settingsModel: SettingsObserver

    private var isPhoneMedia: Bool { musicManager.isPhoneMediaSourceSelected }

    private var showText: Bool {
        MusicLiveActivityChromePolicy.showsRightText(
            mode: settingsModel.settings.musicLiveActivityRightTextMode,
            isPhoneMedia: isPhoneMedia
        )
    }

    private var showWaveform: Bool {
        MusicLiveActivityChromePolicy.showsWaveform(
            mode: settingsModel.settings.musicLiveActivityWaveformMode,
            rightTextMode: settingsModel.settings.musicLiveActivityRightTextMode,
            isPhoneMedia: isPhoneMedia
        )
    }

    var body: some View {
        if showText {
            HStack(spacing: 7) {
                textBlock
                if showWaveform { waveform }
            }
        } else if showWaveform {
            waveform
        }
    }

    private var textBlock: some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(musicManager.title ?? String(localized: "Now Playing"))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(.white.opacity(0.95))
                .lineLimit(1)
            HStack(spacing: 3) {
                if isPhoneMedia {
                    Image(systemName: "iphone.gen3")
                        .font(.system(size: 8))
                }
                Text(subtitle)
                    .lineLimit(1)
            }
            .font(.system(size: 10.5))
            .foregroundColor(.white.opacity(0.62))
        }
        .frame(maxWidth: 150, alignment: .trailing)
    }

    private var subtitle: String {
        if let artist = musicManager.artist, !artist.isEmpty { return artist }
        if isPhoneMedia { return musicManager.phoneMediaDeviceName ?? "Phone" }
        return musicManager.album ?? ""
    }

    @ViewBuilder
    private var waveform: some View {
        switch settingsModel.settings.musicLiveActivityWaveformStyle {
        case .classic, .spectrum:
            WaveformView()
        case .continuity:
            NotchSymbolView(
                systemName: musicManager.isPlaying ? "waveform" : "pause.fill",
                pointSize: 12,
                weight: .semibold,
                color: NSColor.white.withAlphaComponent(0.85),
                variableColor: musicManager.isPlaying
            )
            .frame(width: 16)
        }
    }
}

private struct PhoneAudioOnMacButton: View {
    @ObservedObject private var audio = ContinuityManager.shared.audioReceiver

    var body: some View {
        Button {
            ContinuityManager.shared.startAudioCast()
        } label: {
            Image(systemName: audio.isPlaying ? "speaker.wave.2.fill" : "macbook.and.iphone")
                .font(.system(size: audio.isPlaying ? 18 : 16))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(audio.isPlaying ? Color.green : Color.secondary)
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.15), value: audio.isPlaying)
        .help(audio.isPlaying
              ? String(localized: "Stop playing phone audio on this Mac")
              : String(localized: "Play phone audio on this Mac"))
    }
}
