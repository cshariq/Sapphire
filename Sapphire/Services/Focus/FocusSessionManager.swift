import Foundation
import Combine
import AppKit
import UserNotifications

enum FocusPhase: String, Codable, Equatable {
    case idle
    case focusing
    case onBreak
    case finished
}

struct CompletedFocusSession: Codable, Equatable, Identifiable {
    let id: UUID
    let startedAt: Date
    let finishedAt: Date
    let plannedDuration: TimeInterval
    let actualDuration: TimeInterval
    let completedBlocks: Int

    var dateKey: DateComponents {
        let cal = Calendar.current
        return cal.dateComponents([.year, .month, .day], from: finishedAt)
    }
}

struct FocusDayRecord: Codable, Equatable {
    let date: DateComponents
    var totalSeconds: TimeInterval
    var sessionCount: Int
}

struct FocusImmunityDay: Codable, Equatable, Identifiable {
    let id: UUID
    let reportedAt: Date
    let date: DateComponents
}

struct FocusStreakMonth: Codable, Equatable {
    var bought: Int = 0
    var used: Int = 0
}

struct FocusStreakSnapshot: Equatable {
    let streak: Int
    let canRestore: Bool
    let brokenDay: DateComponents?
    let passesAvailableThisMonth: Int
    let passesBaseAllowance: Int
    let passesUsedThisMonth: Int
    let tierName: String
    let upcomingImmunityDays: [DateComponents]
}

private struct FocusEnvironmentSettings: Equatable {
    let dimInactiveApps: Bool
    let dimInactiveOpacity: Double
    let disableDimInMissionControl: Bool
    let hideWallpaper: Bool
    let appLimitEnabled: Bool
    let appLimit: Int

    init(_ settings: Settings) {
        dimInactiveApps = settings.focusDimInactiveApps
        dimInactiveOpacity = settings.focusDimInactiveOpacity
        disableDimInMissionControl = settings.focusDisableDimInMissionControl
        hideWallpaper = settings.focusHideWallpaper
        appLimitEnabled = settings.focusAppLimitEnabled
        appLimit = settings.focusAppLimit
    }
}

private struct FocusAmbientSettings: Equatable {
    let enabled: Bool
    let type: FocusAmbientSoundType
    let volume: Double

    init(_ settings: Settings) {
        enabled = settings.focusAmbientSoundEnabled
        type = settings.focusAmbientSoundType
        volume = settings.focusAmbientSoundVolume
    }
}

@MainActor
final class FocusSessionManager: ObservableObject {
    static let shared = FocusSessionManager()

    private static let monthKeyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM"
        return formatter
    }()

    private static let shortWeekdayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE"
        return formatter
    }()

    @Published private(set) var timeline = FocusTimeline()
    @Published private(set) var phase: FocusPhase = .idle
    private(set) var remainingSeconds: TimeInterval = 0
    @Published private(set) var totalSeconds: TimeInterval = 0
    @Published private(set) var isPaused: Bool = false
    @Published private(set) var completedToday: TimeInterval = 0
    @Published private(set) var currentBlockIndex: Int = 0
    @Published private(set) var currentRound: Int = 0
    @Published private(set) var isLongBreak: Bool = false

    @Published private(set) var isFocusBlock: Bool = true

    @Published private(set) var history: [CompletedFocusSession] = []

    var isSessionActive: Bool { phase == .focusing || phase == .onBreak }
    var isRunning: Bool { isSessionActive && !isPaused }
    var totalRounds: Int { timeline.plan.rounds }

    var blocksCompletedThisSession: Int { sessionCompletedBlocks }

    var isBlockingActive: Bool { blocker.isBlocking }

    func isAppBlocked(_ bundleID: String) -> Bool { blocker.isBlocked(bundleID: bundleID) }

    func requestTemporaryUnlock(bundleID: String) {
        blocker.requestUnblock(bundleID: bundleID, cooldown: 15 * 60)
    }

    func remainingUnlockTime(bundleID: String) -> TimeInterval? {
        blocker.remainingUnblockTime(bundleID: bundleID)
    }

    func hasPendingUnlockRequest(bundleID: String) -> Bool {
        blocker.hasPendingUnblockRequest(bundleID: bundleID)
    }

    var sessionProfile: FocusProfile {
        let store = FocusProfileStore.shared
        if timeline.isActive, let id = UUID(uuidString: timeline.profileId), let profile = store.profile(id: id) {
            return profile
        }
        return store.activeProfile
    }

    var focusIntensity: FocusIntensity {
        timeline.isActive ? timeline.focusIntensity : FocusProfileStore.shared.activeProfile.intensity
    }

    func requestProductiveWebsiteAccess(domain: String) -> Bool {
        blocker.requestProductiveWebsiteAccess(domain: domain)
    }

    var canEndSessionEarly: Bool { focusIntensity.canEndSessionEarly }

    var progress: Double {
        progress(at: Date())
    }

    func progress(at date: Date) -> Double {
        guard totalSeconds > 0 else { return 0 }
        return min(1, max(0, 1 - (remaining(at: date) / totalSeconds)))
    }

    func remaining(at date: Date = Date()) -> TimeInterval {
        guard timeline.isActive else { return 0 }
        return timeline.remaining(at: date)
    }

    var remainingLabel: String {
        Self.format(remaining())
    }

    var currentBlockEndDate: Date? {
        guard isSessionActive else { return nil }
        if isPaused { return Date().addingTimeInterval(remaining()) }
        return timeline.endDateOfCurrentSegment()
    }

    static func format(_ time: TimeInterval) -> String {
        time.asStopwatchClock
    }

    private var boundaryTimer: Timer?
    private var appliedState: FocusTimelineState = .idle
    private var appliedSessionID = ""
    private var appliedSegmentIndex: Int?
    private var blockStartDate: Date?
    private var sessionCompletedBlocks = 0
    private var localRevision: Int64 = 0

    private static let timelineDefaultsKey = "focus.timeline.v1"
    private static let revisionDefaultsKey = "focus.timeline.revision"

    private func scheduleBoundaryTimer() {
        boundaryTimer?.invalidate()
        boundaryTimer = nil
        guard timeline.state == .running, let end = timeline.endDateOfCurrentSegment() else { return }
        let delay = max(0.05, end.timeIntervalSinceNow)
        boundaryTimer = Timer.scheduledCoalescing(
            withTimeInterval: delay,
            repeats: false,
            toleranceFraction: min(0.1, 0.25 / delay)
        ) { [weak self] _ in
            guard let self else { return }
            self.boundaryTimer = nil
            self.refreshFromTimeline()
        }
    }

    private let settingsModel = SettingsModel.shared
    private let blocker: FocusBlocker
    private let notificationSuppressor = FocusNotificationSuppressor.shared
    private let environmentManager = FocusEnvironmentManager.shared
    private let websiteBlocker = FocusWebsiteBlocker.shared
    private let ambientManager = FocusAmbientSoundManager.shared
    private var cancellables = Set<AnyCancellable>()
    private var historyURL: URL
    private var dailyURL: URL
    private var streakURL: URL

    private var immunityDays: [FocusImmunityDay] = []
    private var restoredStreakDayKeys: Set<String> = []
    private var streakMonthBook: [String: FocusStreakMonth] = [:]

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sapphire", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        historyURL = base.appendingPathComponent("focus-sessions.json")
        dailyURL = base.appendingPathComponent("focus-daily.json")
        streakURL = base.appendingPathComponent("focus-streaks.json")
        blocker = FocusBlocker()

        loadHistory()
        loadDaily()
        loadStreaks()

        settingsModel.changes(of: \.focusStrictUnblockCooldown)
            .sink { [weak self] _ in
                self?.syncBlocking()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .focusProfilesDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncBlocking() }
            .store(in: &cancellables)

        FocusProfileStore.shared.$activeProfileID
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.syncBlocking() }
            }
            .store(in: &cancellables)

        settingsModel.changes(of: FocusEnvironmentSettings.init)
            .sink { [weak self] _ in self?.syncEnvironment() }
            .store(in: &cancellables)

        settingsModel.changes(of: FocusAmbientSettings.init)
            .sink { [weak self] _ in self?.syncAmbientFromSettings() }
            .store(in: &cancellables)

        restoreTimeline()
        syncBlocking()
        syncEnvironment()
        syncAmbientFromSettings()
    }

    func startFocusSession() {
        let profile = FocusProfileStore.shared.activeProfile
        start(profile: profile, plan: profile.plan)
    }

    func startFocusSession(duration: TimeInterval) {
        let profile = FocusProfileStore.shared.activeProfile
        var plan = profile.plan
        plan.focusSeconds = max(60, Int(duration.rounded()))
        start(profile: profile, plan: plan)
    }

    func startScheduledSession(profile: FocusProfile, focusSeconds: Int?, sessionID: String, occurrence: Date) {
        guard !isSessionActive, timeline.sessionId != sessionID else { return }
        var plan = profile.plan
        if let focusSeconds { plan.focusSeconds = max(60, focusSeconds) }
        start(profile: profile, plan: plan, sessionID: sessionID, changedAt: FocusTimeline.epochMillis(occurrence))
    }

    private func start(profile: FocusProfile, plan: FocusSessionPlan, sessionID: String = UUID().uuidString, changedAt: Int64? = nil) {
        guard !isSessionActive else { return }
        let now = Date()
        commit(changedAt: changedAt) { t in
            t.sessionId = sessionID
            t.state = .running
            t.profileId = profile.id.uuidString
            t.profileName = profile.name
            t.intensity = profile.intensity.rawValue
            t.plan = plan
            t.extras = []
            t.anchorAt = FocusTimeline.epochMillis(now)
            t.anchorElapsed = 0
        }
    }

    func pauseSession() {
        guard isSessionActive, !isPaused else { return }
        let now = Date()
        commit { t in
            t.anchorElapsed = Int(t.elapsed(at: now))
            t.anchorAt = FocusTimeline.epochMillis(now)
            t.state = .paused
        }
    }

    func resumeSession() {
        guard isSessionActive, isPaused else { return }
        commit { t in
            t.anchorAt = FocusTimeline.epochMillis()
            t.state = .running
        }
    }

    func togglePause() {
        if isPaused { resumeSession() } else { pauseSession() }
    }

    func stopSession() {
        guard canEndSessionEarly else { return }
        endSession()
    }

    func stopSessionFromSync() {
        endSession()
    }

    func dismissFinishedSession() {
        guard phase == .finished else { return }
        endSession()
    }

    private func endSession() {
        guard timeline.isActive || phase == .finished else { return }
        commit { t in
            t.state = .idle
        }
    }

    func postponeBreak(by extra: TimeInterval = 5 * 60) {
        guard isSessionActive, isFocusBlock else { return }
        extend(by: extra)
    }

    func extend(by extra: TimeInterval = 5 * 60) {
        guard isSessionActive, let segment = timeline.currentSegment() else { return }
        let added = max(0, Int(extra.rounded()))
        guard added > 0 else { return }
        commit { t in
            if t.extras.count <= segment.index {
                t.extras.append(contentsOf: Array(repeating: 0, count: segment.index + 1 - t.extras.count))
            }
            t.extras[segment.index] += added
        }
    }

    func skipBlock() {
        guard isSessionActive, !isFocusBlock, let segment = timeline.currentSegment() else { return }
        let now = Date()
        commit { t in
            t.anchorElapsed = Int(segment.end.rounded(.up))
            t.anchorAt = FocusTimeline.epochMillis(now)
        }
    }

    func applyRemoteTimeline(_ incoming: FocusTimeline, receivedAt: Date = Date()) {
        let remote = incoming.adjustedForSkew(receivedAt: receivedAt)
        guard remote.wins(over: timeline) else { return }
        localRevision = max(localRevision, remote.revision)
        if remote.isActive, let id = UUID(uuidString: remote.profileId),
           FocusProfileStore.shared.profile(id: id) != nil,
           FocusProfileStore.shared.activeProfileID != id {
            FocusProfileStore.shared.select(id)
        }
        timeline = remote
        persistTimeline()
        refreshFromTimeline()
    }

    private func commit(changedAt: Int64? = nil, _ mutate: (inout FocusTimeline) -> Void) {
        var t = timeline
        mutate(&t)
        localRevision = max(localRevision, t.revision) + 1
        t.revision = localRevision
        t.changedAt = changedAt ?? FocusTimeline.epochMillis()
        t.origin = "mac"
        t.v = 1
        timeline = t
        persistTimeline()
        refreshFromTimeline()
    }

    private func persistTimeline() {
        let defaults = UserDefaults.standard
        if let data = try? JSONEncoder().encode(timeline) {
            defaults.set(data, forKey: Self.timelineDefaultsKey)
        }
        defaults.set(NSNumber(value: localRevision), forKey: Self.revisionDefaultsKey)
    }

    private func restoreTimeline() {
        let defaults = UserDefaults.standard
        localRevision = (defaults.object(forKey: Self.revisionDefaultsKey) as? NSNumber)?.int64Value ?? 0
        guard let data = defaults.data(forKey: Self.timelineDefaultsKey),
              var restored = try? JSONDecoder().decode(FocusTimeline.self, from: data) else { return }
        localRevision = max(localRevision, restored.revision)
        if restored.state == .finished { restored.state = .idle }
        timeline = restored
        refreshFromTimeline(announce: false)
    }

    private func refreshFromTimeline(now: Date = Date(), announce: Bool = true) {
        if timeline.isFinished(at: now) {
            timeline.state = .finished
            persistTimeline()
        }
        let t = timeline
        let segment = t.isActive ? t.currentSegment(at: now) : nil
        let wasActive = appliedState == .running || appliedState == .paused
        let sameSession = appliedSessionID == t.sessionId

        if wasActive, !t.isActive || !sameSession {
            if t.state == .finished, sameSession {
                completeSegments(through: t.segments().count - 1, timeline: t, now: now)
                finishSessionEffects(announce: announce)
            } else {
                recordPartialBlock(now: now)
                stopSessionEffects()
            }
        }

        if t.isActive, wasActive, sameSession, let previous = appliedSegmentIndex, let segment, segment.index > previous {
            completeSegments(through: segment.index - 1, timeline: t, now: now)
            announceSegment(segment, timeline: t, announce: announce)
        }

        if t.isActive, !wasActive || !sameSession {
            let currentIndex = segment?.index ?? 0
            sessionCompletedBlocks = t.segments().filter { $0.isFocus && $0.index < currentIndex }.count
            appliedSegmentIndex = segment?.index
            beginSessionEffects(announce: announce)
        }

        appliedState = t.state
        appliedSessionID = t.sessionId
        if let segment {
            if appliedSegmentIndex != segment.index || blockStartDate == nil {
                blockStartDate = segment.isFocus ? now.addingTimeInterval(-(t.elapsed(at: now) - segment.start)) : nil
            }
            appliedSegmentIndex = segment.index
        } else {
            appliedSegmentIndex = nil
            blockStartDate = nil
        }

        let nextPhase: FocusPhase = {
            guard t.isActive, let segment else { return t.state == .finished ? .finished : .idle }
            return segment.isFocus ? .focusing : .onBreak
        }()
        if phase != nextPhase { phase = nextPhase }
        let paused = t.state == .paused
        if isPaused != paused { isPaused = paused }
        let focusBlock = segment?.isFocus ?? true
        if isFocusBlock != focusBlock { isFocusBlock = focusBlock }
        let longBreak = segment?.isLongBreak ?? false
        if isLongBreak != longBreak { isLongBreak = longBreak }
        let round = segment?.round ?? 0
        if currentRound != round { currentRound = round }
        let index = segment?.index ?? 0
        if currentBlockIndex != index { currentBlockIndex = index }
        let length = segment?.duration ?? 0
        if totalSeconds != length { totalSeconds = length }
        remainingSeconds = t.isActive ? t.remaining(at: now) : 0

        syncBlocking()
        scheduleBoundaryTimer()
    }

    private func completeSegments(through lastIndex: Int, timeline t: FocusTimeline, now: Date) {
        guard let first = appliedSegmentIndex else { return }
        let segments = t.segments()
        guard first <= lastIndex, lastIndex < segments.count else { return }
        for segment in segments[first...lastIndex] where segment.isFocus {
            sessionCompletedBlocks += 1
            recordBlock(startedAt: now.addingTimeInterval(-segment.duration), duration: segment.duration, planned: segment.duration)
        }
        blockStartDate = nil
    }

    private func recordPartialBlock(now: Date) {
        guard isFocusBlock, let start = blockStartDate else { return }
        let actual = now.timeIntervalSince(start)
        guard actual >= 5 else { return }
        recordBlock(startedAt: start, duration: actual, planned: totalSeconds)
        blockStartDate = nil
    }

    private func announceSegment(_ segment: FocusSegment, timeline t: FocusTimeline, announce: Bool) {
        NotificationCenter.default.post(
            name: .focusSessionBlockCompleted, object: nil,
            userInfo: ["phase": segment.isFocus ? "focus" : "break"]
        )
        guard announce else { return }
        if segment.isFocus {
            postCompletionNotification(
                title: String(localized: "Break over"),
                body: String(localized: "Round \(segment.round + 1) of \(t.plan.rounds) starts now.")
            )
        } else {
            let minutes = Int((segment.duration / 60).rounded())
            postCompletionNotification(
                title: segment.isLongBreak ? String(localized: "Time for a long break") : String(localized: "Focus block complete"),
                body: String(localized: "Great work! Take a \(minutes) minute break.")
            )
        }
    }

    private func beginSessionEffects(announce: Bool) {
        environmentManager.setEnabled(true)
        startAmbientIfEnabled()
        guard announce else { return }
        runStartAutomationShortcut()
        refreshShortcutTimerIfNeeded()
        ensureNotificationAuthorization()
    }

    private func stopSessionEffects() {
        teardownEnvironment()
        stopShortcutTimerIfNeeded()
    }

    private func finishSessionEffects(announce: Bool) {
        teardownEnvironment()
        stopShortcutTimerIfNeeded()
        NotificationCenter.default.post(name: .focusSessionEnded, object: nil)
        guard announce else { return }
        postCompletionNotification(
            title: String(localized: "Focus session complete"),
            body: Self.completionMessage(blocks: sessionCompletedBlocks, total: Self.format(completedToday))
        )
    }

    static func completionMessage(blocks: Int, total: String) -> String {
        if blocks == 1 {
            return String(localized: "You finished 1 block. Total focus today: \(total).")
        }
        return String(localized: "You finished \(String(blocks)) blocks. Total focus today: \(total).")
    }

    private func ensureNotificationAuthorization() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        }
    }

    private func postCompletionNotification(title: String, body: String) {
        guard settingsModel.current.focusNotificationsEnabled else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: UUID().uuidString,
                content: content,
                trigger: nil
            )
            center.add(request)
        }
    }

    private func recordBlock(startedAt: Date, duration actual: TimeInterval, planned: TimeInterval) {
        guard actual >= 5 else { return }
        let finishedAt = startedAt.addingTimeInterval(actual)
        let record = CompletedFocusSession(
            id: UUID(),
            startedAt: startedAt,
            finishedAt: finishedAt,
            plannedDuration: planned,
            actualDuration: actual,
            completedBlocks: max(1, sessionCompletedBlocks)
        )
        history.insert(record, at: 0)
        if history.count > 200 { history.removeLast(history.count - 200) }
        saveHistory()

        var total = completedToday + actual
        var count = 1
        if let today = dailyRecords.first(where: { $0.date == record.dateKey }) {
            total = today.totalSeconds + actual
            count = today.sessionCount + 1
            dailyRecords.removeAll { $0.date == today.date }
        }
        dailyRecords.insert(FocusDayRecord(date: record.dateKey, totalSeconds: total, sessionCount: count), at: 0)
        if dailyRecords.count > 366 { dailyRecords.removeLast(dailyRecords.count - 366) }
        saveDaily()
        completedToday = dailyRecords
            .filter { $0.date == Calendar.current.dateComponents([.year, .month, .day], from: Date()) }
            .reduce(0) { $0 + $1.totalSeconds }
    }

    private func loadHistory() {
        guard let data = try? Data(contentsOf: historyURL),
              let decoded = try? JSONDecoder().decode([CompletedFocusSession].self, from: data) else {
            return
        }
        history = decoded
    }

    private func saveHistory() {
        if let data = try? JSONEncoder().encode(history) {
            try? data.write(to: historyURL, options: .atomic)
        }
    }

    func clearAllHistory() {
        history.removeAll()
        dailyRecords.removeAll()
        completedToday = 0
        saveHistory()
        saveDaily()
    }

    private var dailyRecords: [FocusDayRecord] = []

    private func loadDaily() {
        guard let data = try? Data(contentsOf: dailyURL),
              let decoded = try? JSONDecoder().decode([FocusDayRecord].self, from: data) else {
            return
        }
        dailyRecords = decoded
        completedToday = dailyRecords
            .filter { $0.date == Calendar.current.dateComponents([.year, .month, .day], from: Date()) }
            .reduce(0) { $0 + $1.totalSeconds }
    }

    private func saveDaily() {
        if let data = try? JSONEncoder().encode(dailyRecords) {
            try? data.write(to: dailyURL, options: .atomic)
        }
    }

    var totalFocusTimeAllTime: TimeInterval {
        dailyRecords.reduce(0) { $0 + $1.totalSeconds }
    }

    var totalSessionCountAllTime: Int {
        dailyRecords.reduce(0) { $0 + $1.sessionCount }
    }

    var averageSessionDuration: TimeInterval {
        guard totalSessionCountAllTime > 0 else { return 0 }
        return totalFocusTimeAllTime / Double(totalSessionCountAllTime)
    }

    private static let immunityLeadDays = 3

    private static let streakBrokenThresholdDays = 3

    private func dayKey(_ components: DateComponents) -> String {
        "\(components.year ?? 0)-\(components.month ?? 0)-\(components.day ?? 0)"
    }
    private func dayKey(for date: Date) -> String {
        dayKey(Calendar.current.dateComponents([.year, .month, .day], from: date))
    }

    func isStreakCovered(_ date: Date) -> Bool {
        if restoredStreakDayKeys.contains(dayKey(for: date)) { return true }
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: date)
        if immunityDays.contains(where: { dayKey($0.date) == dayKey(comps) }) { return true }
        return dailyRecords.contains { $0.date == comps }
    }
    func isImmunized(_ date: Date) -> Bool {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return immunityDays.contains { dayKey($0.date) == dayKey(comps) }
    }

    var currentStreak: Int {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        var cursor = today
        var streak = 0
        if !isStreakCovered(today) {
            guard let yesterday = cal.date(byAdding: .day, value: -1, to: today) else { return 0 }
            cursor = yesterday
        }
        while isStreakCovered(cursor) {
            streak += 1
            guard let prev = cal.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = prev
        }
        return streak
    }

    var restorableBreakDate: Date? {
        guard streakPassesAvailableThisMonth > 0 else { return nil }
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        var gap = today
        while isStreakCovered(gap), let prev = cal.date(byAdding: .day, value: -1, to: gap) {
            gap = prev
        }
        guard gap < today else { return nil }
        let age = cal.dateComponents([.day], from: gap, to: today).day ?? 0
        guard age >= Self.streakBrokenThresholdDays else { return nil }
        guard let before = cal.date(byAdding: .day, value: -1, to: gap),
              isStreakCovered(before) else { return nil }
        return gap
    }

    var canRestoreStreak: Bool { restorableBreakDate != nil }

    @discardableResult
    func restoreStreak() -> Bool {
        guard let breakDay = restorableBreakDate else { return false }
        restoredStreakDayKeys.insert(dayKey(for: breakDay))
        recordStreakPassUsed()
        saveStreaks()
        objectWillChange.send()
        return true
    }

    var streakPassBaseAllowance: Int {
        switch SubscriptionAccess.resolvedTier() {
        case .ultra: return 4
        case .pro: return 3
        case .basic: return 2
        case .core: return 1
        case .free: return 1
        }
    }

    private var currentMonthKey: String {
        Self.monthKeyFormatter.string(from: Date())
    }

    private var currentStreakMonth: FocusStreakMonth {
        get { streakMonthBook[currentMonthKey] ?? FocusStreakMonth() }
        set { streakMonthBook[currentMonthKey] = newValue }
    }

    var streakPassesUsedThisMonth: Int { currentStreakMonth.used }
    var streakPassesAvailableThisMonth: Int {
        max(0, streakPassBaseAllowance - currentStreakMonth.used)
    }

    private func recordStreakPassUsed() {
        var month = currentStreakMonth
        month.used += 1
        currentStreakMonth = month
    }

    func canScheduleImmunity(on date: Date) -> Bool {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let target = cal.startOfDay(for: date)
        let daysAhead = cal.dateComponents([.day], from: today, to: target).day ?? 0
        return daysAhead >= Self.immunityLeadDays
    }

    @discardableResult
    func scheduleImmunity(on date: Date) -> Bool {
        guard canScheduleImmunity(on: date) else { return false }
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: date)
        guard !immunityDays.contains(where: { dayKey($0.date) == dayKey(comps) }) else { return false }
        immunityDays.append(FocusImmunityDay(id: UUID(), reportedAt: Date(), date: comps))
        saveStreaks()
        objectWillChange.send()
        return true
    }

    func removeImmunityDay(id: UUID) {
        immunityDays.removeAll { $0.id == id }
        saveStreaks()
        objectWillChange.send()
    }

    var allImmunityDays: [FocusImmunityDay] {
        immunityDays.sorted { a, b in
            (a.date.year ?? 0, a.date.month ?? 0, a.date.day ?? 0)
                < (b.date.year ?? 0, b.date.month ?? 0, b.date.day ?? 0)
        }
    }

    var pastImmunityDays: [FocusImmunityDay] {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let key = dayKey(comps)
        return allImmunityDays.filter { dayKey($0.date) <= key }.reversed()
    }

    var upcomingImmunityDays: [FocusImmunityDay] {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let key = dayKey(comps)
        return allImmunityDays.filter { dayKey($0.date) >= key }
    }

    var streakSnapshot: FocusStreakSnapshot {
        let cal = Calendar.current
        return FocusStreakSnapshot(
            streak: currentStreak,
            canRestore: canRestoreStreak,
            brokenDay: restorableBreakDate.map { cal.dateComponents([.year, .month, .day], from: $0) },
            passesAvailableThisMonth: streakPassesAvailableThisMonth,
            passesBaseAllowance: streakPassBaseAllowance,
            passesUsedThisMonth: streakPassesUsedThisMonth,
            tierName: SubscriptionFeatureCatalog.tierDisplayName(SubscriptionAccess.resolvedTier()),
            upcomingImmunityDays: upcomingImmunityDays.map { $0.date }
        )
    }

    private func loadStreaks() {
        guard let data = try? Data(contentsOf: streakURL) else { return }
        struct Persisted: Codable {
            var immunityDays: [FocusImmunityDay]
            var restoredStreakDayKeys: Set<String>
            var streakMonthBook: [String: FocusStreakMonth]
        }
        guard let decoded = try? JSONDecoder().decode(Persisted.self, from: data) else { return }
        immunityDays = decoded.immunityDays
        restoredStreakDayKeys = decoded.restoredStreakDayKeys
        streakMonthBook = decoded.streakMonthBook
    }

    private func saveStreaks() {
        struct Persisted: Codable {
            var immunityDays: [FocusImmunityDay]
            var restoredStreakDayKeys: Set<String>
            var streakMonthBook: [String: FocusStreakMonth]
        }
        let payload = Persisted(
            immunityDays: immunityDays,
            restoredStreakDayKeys: restoredStreakDayKeys,
            streakMonthBook: streakMonthBook
        )
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: streakURL, options: .atomic)
        }
    }

    var bestDay: (date: DateComponents, seconds: TimeInterval)? {
        dailyRecords
            .filter { $0.totalSeconds > 0 }
            .max(by: { $0.totalSeconds < $1.totalSeconds })
            .map { (date: $0.date, seconds: $0.totalSeconds) }
    }

    var totalFocusSeconds: TimeInterval {
        dailyRecords.reduce(0) { $0 + $1.totalSeconds }
    }

    var totalRoundsCompleted: Int {
        dailyRecords.reduce(0) { $0 + $1.sessionCount }
    }

    var weeklyData: [(label: String, seconds: TimeInterval)] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let totals = dailyRecords.reduce(into: [DateComponents: TimeInterval]()) { result, record in
            result[record.date, default: 0] += record.totalSeconds
        }
        return (0..<7).reversed().map { daysAgo in
            let date = cal.date(byAdding: .day, value: -daysAgo, to: today)!
            let key = cal.dateComponents([.year, .month, .day], from: date)
            let seconds = totals[key, default: 0]
            let label: String = {
                if daysAgo == 0 { return String(localized: "Today") }
                if daysAgo == 1 { return String(localized: "Yest") }
                return Self.shortWeekdayFormatter.string(from: date)
            }()
            return (label, seconds)
        }
    }

    private func syncBlocking() {
        let settings = settingsModel.settings
        let profile = sessionProfile
        let blockDuringBreaks = timeline.isActive ? timeline.plan.blockDuringBreaks : profile.blockDuringBreaks
        let enabled = isSessionActive && profile.blockingEnabled && (isFocusBlock || blockDuringBreaks)
        let websites = profile.effectiveWebsites()
        blocker.setBlocking(
            enabled: enabled,
            apps: Array(profile.blockedMacApps),
            websites: Array(websites),
            intensity: focusIntensity,
            strictCooldown: settings.focusStrictUnblockCooldown,
            mode: profile.blockingMode,
            allowedApps: Array(profile.allowedMacApps)
        )
        websiteBlocker.setEnabled(
            enabled && !websites.isEmpty,
            domains: websites,
            productiveAccessValidator: { [weak self] domain in
                self?.requestProductiveWebsiteAccess(domain: domain) ?? false
            }
        )
        syncNotificationSuppression(enabled: enabled, intensity: focusIntensity, apps: profile.blockedMacApps)
    }

    private func syncEnvironment() {
        let settings = settingsModel.settings
        environmentManager.configure(
            dimInactive: settings.focusDimInactiveApps,
            dimOpacity: settings.focusDimInactiveOpacity,
            disableDimInMissionControl: settings.focusDisableDimInMissionControl,
            hideWallpaper: settings.focusHideWallpaper,
            appLimitEnabled: settings.focusAppLimitEnabled,
            appLimit: settings.focusAppLimit
        )
    }

    private func teardownEnvironment() {
        environmentManager.setEnabled(false)
        websiteBlocker.setEnabled(false, domains: [])
        ambientManager.stop()
        runEndAutomationShortcut()
    }

    private func startAmbientIfEnabled() {
        let settings = settingsModel.settings
        guard settings.focusAmbientSoundEnabled else { return }
        ambientManager.start(type: settings.focusAmbientSoundType, volume: settings.focusAmbientSoundVolume)
    }

    private func syncAmbientFromSettings() {
        let settings = settingsModel.settings
        guard isSessionActive else { return }
        if settings.focusAmbientSoundEnabled {
            if !ambientManager.isPlaying {
                ambientManager.start(type: settings.focusAmbientSoundType, volume: settings.focusAmbientSoundVolume)
            } else {
                ambientManager.setType(settings.focusAmbientSoundType)
                ambientManager.volume = settings.focusAmbientSoundVolume
            }
        } else if ambientManager.isPlaying {
            ambientManager.stop()
        }
    }

    private func runStartAutomationShortcut() {
        let name = settingsModel.current.focusStartShortcutName
        guard !name.isEmpty else { return }
        runShortcut(named: name)
    }

    private func runEndAutomationShortcut() {
        let name = settingsModel.current.focusEndShortcutName
        guard !name.isEmpty else { return }
        runShortcut(named: name)
    }

    private func runShortcut(named name: String) {
        ShortcutsCatalog.run(name: name)
    }

    static func refreshInstalledShortcuts() {
        ShortcutsCatalog.shared.requestRefresh(force: true)
    }

    private func syncNotificationSuppression(enabled: Bool, intensity: FocusIntensity, apps: Set<String>) {
        guard enabled, intensity.suppressesNotifications else {
            notificationSuppressor.restoreAll()
            return
        }
        notificationSuppressor.suppress(Array(apps))
    }

    private static let shortcutNames: [String: String] = [
        "startTimer": "Start Timer",
        "stopTimer": "Stop Timer",
        "startStopwatch": "Start Stopwatch",
        "stopStopwatch": "Stop the Stopwatch",
        "lapStopwatch": "Lap Stopwatch",
        "resetStopwatch": "Reset Stopwatch",
    ]

    func runShortcutCommand(_ command: String, value: TimeInterval? = nil) {
        let settings = settingsModel.settings
        guard settings.focusShortcutsEnabled,
              let name = Self.shortcutNames[command] else { return }

        Task {
            let available = await ShortcutsCatalog.shared.names()
            guard available.contains(name) else { return }
            ShortcutsCatalog.run(name: name, argument: value.map { String(Int($0)) })
        }
    }

    private func refreshShortcutTimerIfNeeded() {
        let settings = settingsModel.settings
        switch settings.focusShortcutSyncMode {
        case .none:
            return
        case .timer:
            runShortcutCommand("startTimer", value: totalSeconds)
        case .stopwatch:
            runShortcutCommand("startStopwatch")
        }
    }

    private func stopShortcutTimerIfNeeded() {
        let settings = settingsModel.settings
        switch settings.focusShortcutSyncMode {
        case .none:
            return
        case .timer:
            runShortcutCommand("stopTimer")
        case .stopwatch:
            runShortcutCommand("stopStopwatch")
        }
    }
}

extension Notification.Name {
    static let focusSessionBlockCompleted = Notification.Name("com.sapphire.focusBlockCompleted")
    static let focusSessionEnded = Notification.Name("com.sapphire.focusSessionEnded")
    static let focusRestrictedAppOpened = Notification.Name("com.sapphire.focusRestrictedAppOpened")
}
