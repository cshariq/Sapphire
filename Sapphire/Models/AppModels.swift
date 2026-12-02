//
//  AppModels.swift
//  Sapphire
//
//  Created by Shariq Charolia on 205-07-06.
//

import SwiftUI
import NearbyShare
import EventKit

struct LockScreenActivityState: Equatable, Hashable {
    var isUnlocked: Bool
    var isAuthenticating: Bool
    var isCaffeineActive: Bool
    var isFaceIDEnabled: Bool
    var isBluetoothUnlockEnabled: Bool
}

enum NotchWidgetMode: Hashable {
    case defaultWidgets
    case snapZones
    case dragActivated

    case musicPlayer
    case weatherPlayer
    case calendarPlayer
    case sportsPlayer
    case financePlayer
    case shopifyOrders
    case notesPlayer
    case clipboardPlayer
    case mirrorPlayer

    case musicQueueAndPlaylists
    case musicDevices
    case musicLyrics
    case musicPlaylistDetail(SpotifyPlaylist)
    case musicArtistDetail(uri: String, name: String)
    case musicAlbumDetail(uri: String, name: String)

    case nearbyTransfer
    case fileShelf
    case fileShelfLanding
    case fileActionPreview

    case multiAudio
    case multiAudioDeviceAdjust(AudioDevice)
    case multiAudioEQ(AudioDevice)
    case earbudControls(AudioDevice)
    case multiAudioAppEQ(bundleID: String, appName: String)
    case multiAudioApp8D(bundleID: String, appName: String)
    case multiAudioAppSurround(bundleID: String, appName: String)
    case musicApiKeysMissing
    case geminiApiKeysMissing
    case musicLoginPrompt
    case timerDetailView
    case focusSessionDetailView
    case batteryDetailView
    case storageDetailView
    case continuityDetail
    case continuityActivityDetail
    case fileProgressDetail
    case appActivityDetail
    case devDashboard
    case devActivityDetail
    case agentS
    case blipHub
    case circleToSearch
    case updateAvailable
    func hash(into hasher: inout Hasher) {
        switch self {
        case .defaultWidgets:
            hasher.combine(0)
        case .snapZones:
            hasher.combine(1)
        case .dragActivated:
            hasher.combine(2)
        case .musicPlayer:
            hasher.combine(3)
        case .weatherPlayer:
            hasher.combine(4)
        case .calendarPlayer:
            hasher.combine(5)
        case .sportsPlayer:
            hasher.combine(23)
        case .financePlayer:
            hasher.combine(24)
        case .shopifyOrders:
            hasher.combine(33)
        case .notesPlayer:
            hasher.combine(25)
        case .clipboardPlayer:
            hasher.combine(26)
        case .mirrorPlayer:
            hasher.combine(27)
        case .musicQueueAndPlaylists:
            hasher.combine(6)
        case .musicDevices:
            hasher.combine(7)
        case .musicLyrics:
            hasher.combine(8)
        case .musicPlaylistDetail(let playlist):
            hasher.combine(9)
            hasher.combine(playlist)
        case .musicArtistDetail(let uri, let name):
            hasher.combine(29)
            hasher.combine(uri)
            hasher.combine(name)
        case .musicAlbumDetail(let uri, let name):
            hasher.combine(30)
            hasher.combine(uri)
            hasher.combine(name)
        case .nearbyTransfer:
            hasher.combine(10)
        case .fileShelf:
            hasher.combine(11)
        case .fileShelfLanding:
            hasher.combine(12)
        case .fileActionPreview:
            hasher.combine(13)
        case .multiAudio:
            hasher.combine(14)
        case .multiAudioDeviceAdjust(let device):
            hasher.combine(15)
            hasher.combine(device)
        case .multiAudioEQ(let device):
            hasher.combine(16)
            hasher.combine(device)
        case .earbudControls(let device):
            hasher.combine(40)
            hasher.combine(device)
        case .musicApiKeysMissing:
            hasher.combine(17)
        case .geminiApiKeysMissing:
            hasher.combine(18)
        case .musicLoginPrompt:
            hasher.combine(19)
        case .timerDetailView:
            hasher.combine(20)
        case .focusSessionDetailView:
            hasher.combine(32)
        case .batteryDetailView:
            hasher.combine(34)
        case .storageDetailView:
            hasher.combine(39)
        case .continuityDetail:
            hasher.combine(37)
        case .continuityActivityDetail:
            hasher.combine(38)
        case .fileProgressDetail:
            hasher.combine(41)
        case .appActivityDetail:
            hasher.combine(42)
        case .devDashboard:
            hasher.combine(43)
        case .devActivityDetail:
            hasher.combine(44)
        case .multiAudioAppEQ:
            hasher.combine(21)
        case .multiAudioApp8D(let bundleID, let appName):
            hasher.combine(35)
            hasher.combine(bundleID)
            hasher.combine(appName)
        case .multiAudioAppSurround(let bundleID, let appName):
            hasher.combine(36)
            hasher.combine(bundleID)
            hasher.combine(appName)
        case .agentS:
            hasher.combine(22)
        case .blipHub:
            hasher.combine(23)
        case .circleToSearch:
            hasher.combine(28)
        case .updateAvailable:
            hasher.combine(31)
        }
    }
}

enum CircleSearchBrowserEngine: String, Codable, CaseIterable, Identifiable, Hashable {
    case google
    case bing
    case yandex
    case tineye

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .google: return "Google Lens"
        case .bing: return "Bing"
        case .yandex: return "Yandex"
        case .tineye: return "tineye"
        }
    }
}

enum LiveActivityContent: Equatable {
    case none
    case full(view: AnyView, id: AnyHashable, bottomCornerRadius: CGFloat? = nil)
    case standard(data: StandardActivityData, id: AnyHashable)

    var renderIdentity: AnyHashable? {
        switch self {
        case .none: return nil
        case .full(_, let id, _), .standard(_, let id): return id
        }
    }

    var layoutKind: LiveActivityLayoutKind {
        switch self {
        case .none: return .none
        case .full: return .full
        case .standard: return .standard
        }
    }

    static func == (lhs: LiveActivityContent, rhs: LiveActivityContent) -> Bool {
        switch (lhs, rhs) {
        case (.none, .none):
            return true
        case let (.full(_, lhsId, lhsRadius), .full(_, rhsId, rhsRadius)):
            return lhsId == rhsId && lhsRadius == rhsRadius
        case let (.standard(data: lhsData, id: lhsId), .standard(data: rhsData, id: rhsId)):
            return lhsId == rhsId && lhsData == rhsData
        default:
            return false
        }
    }
}

enum LiveActivityLayoutKind: Equatable {
    case none
    case standard
    case full
}

enum MusicBottomContentType: Equatable {
    case none
    case peek(title: String, artist: String?)
    case lyrics(line: LyricLine)
    case upNext(title: String, artist: String?, artworkURL: URL?)
}

enum SportsBottomContentType: Equatable {
    case none
    case commentary(text: String, id: String)
}

public struct StatsPayload: Equatable, Hashable {
    public var cpu: CPU_Load?
    public var ram: RAM_Usage?
    public var disk: drive?
    public var gpu: GPU_Info?
    public var sensors: Sensors_List?
    public var battery: Battery_Usage?

    public var systemPower: Double? {
        sensors?.sensors.first(where: { $0.key == "PSTR" })?.value
    }

    public var batteryPower: Double? {
        guard let b = battery else { return nil }
        return abs(b.powerDraw)
    }

    public static func == (lhs: StatsPayload, rhs: StatsPayload) -> Bool {
        lhs.cpu?.totalUsage == rhs.cpu?.totalUsage &&
        lhs.ram?.usage == rhs.ram?.usage &&
        lhs.disk?.uuid == rhs.disk?.uuid && lhs.disk?.activity.read == rhs.disk?.activity.read && lhs.disk?.activity.write == rhs.disk?.activity.write &&
        lhs.gpu?.id == rhs.gpu?.id && lhs.gpu?.utilization == rhs.gpu?.utilization &&
        lhs.battery?.level == rhs.battery?.level &&
        lhs.systemPower == rhs.systemPower &&
        lhs.batteryPower == rhs.batteryPower
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(cpu?.totalUsage)
        hasher.combine(ram?.usage)
        hasher.combine(disk?.uuid)
        hasher.combine(disk?.activity.read)
        hasher.combine(disk?.activity.write)
        hasher.combine(gpu?.id)
        hasher.combine(gpu?.utilization)
        hasher.combine(battery?.level)
        hasher.combine(systemPower)
        hasher.combine(batteryPower)
    }
}

enum StandardActivityData: Equatable {
    case music(bottom: MusicBottomContentType)
    case intelligenceAgent(status: String, stepTitle: String, current: Int, total: Int)
    case devActivity(task: DevTask, additionalCount: Int)
    case appActivity(activity: AppActivity, additionalCount: Int)
    case weather(data: ProcessedWeatherData)
    case calendar(event: EKEvent)
    case battery(state: BatteryState, style: BatteryNotificationStyle, timeRemaining: String?, systemState: BatterySystemState)
    case timer
    case focusSession
    case desktop(number: Int)
    case focus(mode: FocusModeInfo)
    case fileShelf(count: Int)
    case fileProgress(task: FileTask)
    case bluetooth(device: BluetoothDeviceState)
    case continuity(snapshot: ContinuityConnectivitySnapshot)
    case continuityExternal(activity: ContinuityLiveExternalActivity)
    case continuityMedia(state: ContinuityMediaState, artwork: NSImage?, deviceName: String)
    case audioSwitch(event: AudioSwitchEvent)
    case geminiLive(payload: GeminiPayload)
    case microphone(payload: MicrophonePayload)
    case nearbyTransfer(payload: NearbyTransferPayload)
    case hud(type: HUDType)
    case reminder(reminder: EKReminder)
    case lockScreen
    case unlocked
    case capsLock(isOn: Bool)
    case snapDragHint
    case updateAvailable(version: String)
    case stats(payload: StatsPayload)
    case sports(payload: SportsPayload, bottom: SportsBottomContentType = .none)
    case finance(payload: FinancePayload)

    static func == (lhs: StandardActivityData, rhs: StandardActivityData) -> Bool {
        switch (lhs, rhs) {
        case let (.music(a), .music(b)): return a == b
        case let (.weather(a), .weather(b)): return a == b
        case let (.calendar(a), .calendar(b)): return a == b
        case let (.reminder(a), .reminder(b)): return a == b
        case (.timer, .timer): return true
        case (.focusSession, .focusSession): return true
        case let (.battery(s1, st1, t1, sy1), .battery(s2, st2, t2, sy2)):
                    return s1 == s2 && st1 == st2 && t1 == t2 && sy1 == sy2
        case let (.desktop(a), .desktop(b)): return a == b
        case let (.focus(a), .focus(b)): return a == b
        case let (.fileShelf(a), .fileShelf(b)): return a == b
        case let (.fileProgress(a), .fileProgress(b)): return a == b
        case let (.bluetooth(a), .bluetooth(b)): return a == b
        case let (.continuity(a), .continuity(b)): return a == b
        case let (.continuityExternal(a), .continuityExternal(b)): return a == b
        case let (.continuityMedia(s1, a1, d1), .continuityMedia(s2, a2, d2)): return s1 == s2 && a1 === a2 && d1 == d2
        case let (.audioSwitch(a), .audioSwitch(b)): return a == b
        case let (.geminiLive(a), .geminiLive(b)): return a == b
        case let (.microphone(a), .microphone(b)): return a == b
        case let (.appActivity(a, c1), .appActivity(b, c2)): return a == b && c1 == c2
        case let (.nearbyTransfer(a), .nearbyTransfer(b)): return a == b
        case let (.hud(a), .hud(b)): return a == b
        case (.lockScreen, .lockScreen): return true
        case (.unlocked, .unlocked): return true
        case let (.capsLock(a), .capsLock(b)): return a == b
        case (.snapDragHint, .snapDragHint): return true
        case let (.updateAvailable(a), .updateAvailable(b)): return a == b
        case let (.stats(a), .stats(b)): return a == b
        case let (.sports(a, bottomA), .sports(b, bottomB)): return a == b && bottomA == bottomB
        case let (.finance(a), .finance(b)): return a == b
        case let (.intelligenceAgent(s1, t1, c1, tot1), .intelligenceAgent(s2, t2, c2, tot2)):
            return s1 == s2 && t1 == t2 && c1 == c2 && tot1 == tot2
        case let (.devActivity(t1, c1), .devActivity(t2, c2)): return t1 == t2 && c1 == c2
        default: return false
        }
    }
}

enum NearbyTransferState: Equatable, Hashable { case waitingForConsent, inProgress, finished, failed(String) }
struct NearbyTransferPayload: Identifiable, Hashable {
    let id: String, device: RemoteDeviceInfo, transfer: TransferMetadata, destinationURLs: [URL]
    var state: NearbyTransferState = .waitingForConsent; var progress: Double?
    static func == (lhs: NearbyTransferPayload, rhs: NearbyTransferPayload) -> Bool { lhs.id == rhs.id && lhs.state == rhs.state && lhs.progress == rhs.progress }
    func hash(into hasher: inout Hasher) { hasher.combine(id); hasher.combine(state); hasher.combine(progress) }
}

enum GeminiLiveState: Equatable, Hashable { case active }
struct GeminiPayload: Identifiable, Hashable {
    let id = UUID(); var state: GeminiLiveState = .active; var isMicMuted: Bool = true
}

struct RestrictedAppPayload: Identifiable, Hashable {
    let id = UUID()
    let appName: String
    let bundleID: String
}

struct MicrophonePayload: Identifiable, Equatable, Hashable {
    let id = UUID()
    var isMuted: Bool
    var audioLevel: Float
}

struct LyricWord: Identifiable, Hashable {
    let id: UUID
    let text: String
    let timestamp: TimeInterval
    let endTimestamp: TimeInterval?

    init(
        id: UUID = UUID(),
        text: String,
        timestamp: TimeInterval,
        endTimestamp: TimeInterval? = nil
    ) {
        self.id = id
        self.text = text
        self.timestamp = timestamp
        self.endTimestamp = endTimestamp
    }
}

struct LyricLine: Identifiable, Hashable {
    let id: UUID
    let text: String
    let timestamp: TimeInterval
    let endTimestamp: TimeInterval?
    let words: [LyricWord]
    var translatedText: String?
    let background: [LyricWord]
    let agent: String?
    let songPart: String?
    let romanization: String?

    var hasWordTiming: Bool { !words.isEmpty }

    func replacing(
        timestamp: TimeInterval? = nil,
        endTimestamp: TimeInterval?? = nil,
        words: [LyricWord]? = nil,
        background: [LyricWord]? = nil,
        text: String? = nil
    ) -> LyricLine {
        LyricLine(
            id: id,
            text: text ?? self.text,
            timestamp: timestamp ?? self.timestamp,
            endTimestamp: endTimestamp ?? self.endTimestamp,
            words: words ?? self.words,
            translatedText: translatedText,
            background: background ?? self.background,
            agent: agent,
            songPart: songPart,
            romanization: romanization
        )
    }

    var hasReconstructibleWordTiming: Bool {
        hasWordTiming && words.map(\.text).joined() == text
    }

    func wordFillEndTimestamp(at index: Int) -> TimeInterval? {
        guard words.indices.contains(index) else { return nil }
        if let end = words[index].endTimestamp { return end }
        if words.indices.contains(index + 1) { return words[index + 1].timestamp }
        return endTimestamp
    }

    init(
        id: UUID = UUID(),
        text: String,
        timestamp: TimeInterval,
        endTimestamp: TimeInterval? = nil,
        words: [LyricWord] = [],
        translatedText: String? = nil,
        background: [LyricWord] = [],
        agent: String? = nil,
        songPart: String? = nil,
        romanization: String? = nil
    ) {
        self.id = id
        self.text = text
        self.timestamp = timestamp
        self.endTimestamp = endTimestamp
        self.words = words
        self.translatedText = translatedText
        self.background = background
        self.agent = agent
        self.songPart = songPart
        self.romanization = romanization
    }
}

enum LyricsTimeline {
    static func activeIndices(
        in lyrics: [LyricLine],
        at time: TimeInterval,
        trackDuration: TimeInterval? = nil
    ) -> [Int] {
        var activeIndices: [Int] = []
        activeIndices.reserveCapacity(2)
        forEachActiveIndex(in: lyrics, at: time, trackDuration: trackDuration) {
            activeIndices.append($0)
        }
        activeIndices.reverse()
        return activeIndices
    }

    private static func forEachActiveIndex(
        in lyrics: [LyricLine],
        at time: TimeInterval,
        trackDuration: TimeInterval?,
        body: (Int) -> Void
    ) {
        guard time.isFinite, time >= 0 else { return }
        if let trackDuration, trackDuration.isFinite, trackDuration >= 0, time >= trackDuration { return }

        var latestFollowingStartAtOrBeforeTime: TimeInterval?

        for index in lyrics.indices.reversed() {
            let line = lyrics[index]
            let start = line.timestamp
            guard start.isFinite, start <= time else { continue }

            let isActive: Bool
            if let end = line.endTimestamp, end.isFinite, end >= start {
                isActive = time < end
            } else if let followingStart = latestFollowingStartAtOrBeforeTime,
                      followingStart > start {
                isActive = false
            } else if let trackDuration, trackDuration.isFinite, trackDuration >= start {
                isActive = time < trackDuration
            } else {
                isActive = true
            }

            if isActive { body(index) }

            latestFollowingStartAtOrBeforeTime = max(
                latestFollowingStartAtOrBeforeTime ?? start,
                start
            )
        }
    }

    static func primaryIndex(
        in lyrics: [LyricLine],
        at time: TimeInterval,
        trackDuration: TimeInterval? = nil
    ) -> Int? {
        var best: Int?
        forEachActiveIndex(in: lyrics, at: time, trackDuration: trackDuration) { index in
            guard let current = best else {
                best = index
                return
            }
            let candidate = lyrics[index].timestamp
            let incumbent = lyrics[current].timestamp
            if candidate > incumbent || (candidate == incumbent && index > current) {
                best = index
            }
        }
        return best
    }

}

struct BatteryState: Equatable, Hashable {
    let level: Int, isCharging: Bool, isPluggedIn: Bool
    var isLow: Bool { level <= 20 && !isCharging }
}

struct SportsPayload: Equatable, Hashable {
    let league: String
    let homeTeam: String
    let awayTeam: String
    let homeScore: Int
    let awayScore: Int
    let status: String
    let time: String
    let league_logo: String?
    let homeLogoURL: URL?
    let awayLogoURL: URL?

    init(league: String, homeTeam: String, awayTeam: String, homeScore: Int, awayScore: Int, status: String, time: String, league_logo: String? = nil, homeLogoURL: URL? = nil, awayLogoURL: URL? = nil) {
        self.league = league
        self.homeTeam = homeTeam
        self.awayTeam = awayTeam
        self.homeScore = homeScore
        self.awayScore = awayScore
        self.status = status
        self.time = time
        self.league_logo = league_logo
        self.homeLogoURL = homeLogoURL
        self.awayLogoURL = awayLogoURL
    }
}

struct ESPNLeagueRoute: Hashable, Codable {
    let sport: String
    let league: String
    let displayName: String
    let shortName: String?

    init(sport: String, league: String, displayName: String, shortName: String? = nil) {
        self.sport = sport
        self.league = league
        self.displayName = displayName
        self.shortName = shortName
    }
}

struct LiveSportsEvent: Equatable {
    let eventId: String
    let homeTeam: String
    let awayTeam: String
    let homeScore: Int
    let awayScore: Int
    let homeScoreDisplay: String
    let awayScoreDisplay: String
    let status: String
    let clock: String
    let homeLogoURL: URL?
    let awayLogoURL: URL?
    let leagueRoute: ESPNLeagueRoute
    let isLive: Bool
    let dataSource: String

    init(
        eventId: String,
        homeTeam: String,
        awayTeam: String,
        homeScore: Int,
        awayScore: Int,
        homeScoreDisplay: String? = nil,
        awayScoreDisplay: String? = nil,
        status: String,
        clock: String,
        homeLogoURL: URL?,
        awayLogoURL: URL?,
        leagueRoute: ESPNLeagueRoute,
        isLive: Bool,
        dataSource: String = "ESPN"
    ) {
        self.eventId = eventId
        self.homeTeam = homeTeam
        self.awayTeam = awayTeam
        self.homeScore = homeScore
        self.awayScore = awayScore
        self.homeScoreDisplay = homeScoreDisplay ?? String(homeScore)
        self.awayScoreDisplay = awayScoreDisplay ?? String(awayScore)
        self.status = status
        self.clock = clock
        self.homeLogoURL = homeLogoURL
        self.awayLogoURL = awayLogoURL
        self.leagueRoute = leagueRoute
        self.isLive = isLive
        self.dataSource = dataSource
    }
}

struct SportsComment: Identifiable, Equatable {
    let id: String
    let text: String
    let clock: String?
    let period: String?
}

struct FinancePayload: Equatable, Hashable {
    let symbol: String
    let price: String
    let change: String
    let changePercent: String
    let isPositive: Bool
    let name: String
    let isAfterHours: Bool
    let closingPrice: String?
    let sessionBadge: String?
    let modeLabel: String?
    let isPrivacyMasked: Bool

    init(
        symbol: String,
        price: String,
        change: String,
        changePercent: String,
        isPositive: Bool,
        name: String,
        isAfterHours: Bool,
        closingPrice: String?,
        sessionBadge: String? = nil,
        modeLabel: String? = nil,
        isPrivacyMasked: Bool = false
    ) {
        self.symbol = symbol
        self.price = price
        self.change = change
        self.changePercent = changePercent
        self.isPositive = isPositive
        self.name = name
        self.isAfterHours = isAfterHours
        self.closingPrice = closingPrice
        self.sessionBadge = sessionBadge
        self.modeLabel = modeLabel
        self.isPrivacyMasked = isPrivacyMasked
    }

    var unitPrice: Double {
        Double(price.replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: "")) ?? 0
    }

    var changeValue: Double {
        Double(change.replacingOccurrences(of: "+", with: "").replacingOccurrences(of: ",", with: "")) ?? 0
    }
}

struct PortfolioPositionStats: Equatable {
    let invested: String?
    let current: String?
    let totalPL: String?
    let dailyPL: String?
    let openPL: String?
    let holdingPeriod: String?
    let isTotalPLPositive: Bool
    let isDailyPLPositive: Bool
    let isOpenPLPositive: Bool
}

enum SportLayoutKind: CaseIterable {
    case football, basketball, hockey, baseball, soccer
    case cricket, tennis, racing, combat, golf, rugby
    case volleyball, lacrosse, olympics, esports, australianFootball, fieldSports
    case generic

    static func from(league: String) -> SportLayoutKind {
        SportLayoutRegistry.resolve(league: league)
    }
}