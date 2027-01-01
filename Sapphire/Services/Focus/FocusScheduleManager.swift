import Foundation
import Combine
import AppKit
import UserNotifications

enum FocusScheduleRepeat: String, Codable, CaseIterable, Identifiable {
    case once, daily, weekdays, weekly, custom, monthly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .once: return String(localized: "Once")
        case .daily: return String(localized: "Daily")
        case .weekdays: return String(localized: "Weekdays")
        case .weekly: return String(localized: "Weekly")
        case .custom: return String(localized: "Specific days")
        case .monthly: return String(localized: "Monthly")
        }
    }
}

struct ScheduledFocusSession: Codable, Equatable, Identifiable {
    var id = UUID()
    var startTime: Date = Date()
    var repeatInterval: FocusScheduleRepeat = .daily
    var repeatWeekdays: [Int]? = nil
    var duration: TimeInterval = 25 * 60
    var isActive: Bool = true
    var lastFiredDate: Date?
    var profileId: UUID?

    private static let weekdayShort = [
        "", String(localized: "Sun"), String(localized: "Mon"), String(localized: "Tue"), String(localized: "Wed"),
        String(localized: "Thu"), String(localized: "Fri"), String(localized: "Sat"),
    ]

    var sortedDisplayWeekdays: [Int] {
        let days = repeatWeekdays ?? []
        return [2, 3, 4, 5, 6, 7, 1].filter { days.contains($0) }
    }

    func customRepeats(on weekday: Int) -> Bool {
        guard repeatInterval == .custom else { return true }
        let days = repeatWeekdays ?? []
        return days.isEmpty || days.contains(weekday)
    }

    var repeatDescription: String {
        guard repeatInterval == .custom else { return repeatInterval.displayName }
        let days = sortedDisplayWeekdays
        guard !days.isEmpty else { return String(localized: "Every day") }
        return days.map { Self.weekdayShort[$0] }.joined(separator: String(localized: "focus.schedule.weekdaySeparator", defaultValue: ", ", comment: "Separator between weekday names in a focus schedule's repeat summary."))
    }
}

@MainActor
final class FocusScheduleManager: ObservableObject {
    static let shared = FocusScheduleManager()

    private static let graceWindow: TimeInterval = 4 * 60
    private let settings = SettingsModel.shared
    private let sessionManager = FocusSessionManager.shared
    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private var notificationObservers: [(NotificationCenter, NSObjectProtocol)] = []

    private init() {
        settings.changes(of: \.scheduledFocusSessions)
            .sink { [weak self] _ in self?.checkSchedules() }
            .store(in: &cancellables)

        sessionManager.$phase
            .removeDuplicates()
            .dropFirst()
            .filter { $0 == .idle || $0 == .finished }
            .sink { [weak self] _ in self?.checkSchedules() }
            .store(in: &cancellables)

        observe(
            [.NSCalendarDayChanged, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange,
             NSApplication.didBecomeActiveNotification],
            in: .default
        )
        observe([NSWorkspace.didWakeNotification], in: NSWorkspace.shared.notificationCenter)
        checkSchedules()
    }

    deinit {
        timer?.invalidate()
        for (center, observer) in notificationObservers {
            center.removeObserver(observer)
        }
    }

    private func observe(_ names: [Notification.Name], in center: NotificationCenter) {
        for name in names {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkSchedules() }
            }
            notificationObservers.append((center, observer))
        }
    }

    func checkSchedules() {
        let now = Date()
        var schedules = settings.current.scheduledFocusSessions
        var changed = false

        for index in schedules.indices {
            guard schedules[index].isActive else { continue }
            guard !sessionManager.isSessionActive else { break }
            guard let occurrence = firingOccurrence(schedules[index], now: now) else { continue }
            fire(&schedules[index], occurrence: occurrence)
            changed = true
        }

        if changed {
            settings.settings.scheduledFocusSessions = schedules
        }
        scheduleNextCheck()
    }

    private func scheduleNextCheck() {
        timer?.invalidate()
        timer = nil

        let nextDate = settings.current.scheduledFocusSessions
            .filter(\.isActive)
            .compactMap(nextFireDate(for:))
            .min()
        guard let nextDate else { return }

        let delay = max(0.05, nextDate.timeIntervalSinceNow)
        let nextTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.timer = nil
                self?.checkSchedules()
            }
        }
        nextTimer.tolerance = min(1, delay * 0.05)
        timer = nextTimer
    }

    private func firingOccurrence(_ schedule: ScheduledFocusSession, now: Date) -> Date? {
        let cal = Calendar.current
        let sched = cal.dateComponents([.hour, .minute], from: schedule.startTime)
        guard let hour = sched.hour, let minute = sched.minute,
              let candidate = cal.date(bySettingHour: hour, minute: minute, second: 0, of: now) else { return nil }
        return shouldFire(schedule, now: now, candidate: candidate) ? candidate : nil
    }

    private func shouldFire(_ schedule: ScheduledFocusSession, now: Date, candidate: Date) -> Bool {
        let cal = Calendar.current
        let timeSince = now.timeIntervalSince(candidate)
        guard timeSince >= 0, timeSince <= Self.graceWindow else { return false }

        switch schedule.repeatInterval {
        case .once:
            return true
        case .daily:
            return !hasFired(schedule, on: candidate)
        case .weekdays:
            guard let weekday = cal.dateComponents([.weekday], from: now).weekday,
                  (2...6).contains(weekday) else { return false }
            return !hasFired(schedule, on: candidate)
        case .weekly:
            guard cal.component(.weekday, from: now) == cal.component(.weekday, from: schedule.startTime) else { return false }
            return !hasFired(schedule, on: candidate)
        case .custom:
            guard schedule.customRepeats(on: cal.component(.weekday, from: now)) else { return false }
            return !hasFired(schedule, on: candidate)
        case .monthly:
            guard cal.component(.day, from: now) == cal.component(.day, from: schedule.startTime) else { return false }
            return !hasFired(schedule, on: candidate)
        }
    }

    private func hasFired(_ schedule: ScheduledFocusSession, on date: Date) -> Bool {
        guard let last = schedule.lastFiredDate else { return false }
        return Calendar.current.isDate(last, inSameDayAs: date)
    }

    static func sessionID(for schedule: ScheduledFocusSession, occurrence: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMddHHmm"
        return "sched-\(schedule.id.uuidString)-\(formatter.string(from: occurrence))"
    }

    private func fire(_ schedule: inout ScheduledFocusSession, occurrence: Date) {
        schedule.lastFiredDate = Date()
        if schedule.repeatInterval == .once {
            schedule.isActive = false
        }
        let store = FocusProfileStore.shared
        let profile = schedule.profileId.flatMap(store.profile(id:)) ?? store.activeProfile
        let focusSeconds = schedule.profileId == nil ? Int(schedule.duration) : nil
        let sessionID = Self.sessionID(for: schedule, occurrence: occurrence)
        guard sessionManager.timeline.sessionId != sessionID else { return }
        if profile.id != store.activeProfileID { store.select(profile.id) }
        sessionManager.startScheduledSession(profile: profile, focusSeconds: focusSeconds, sessionID: sessionID, occurrence: occurrence)
        postStartedNotification(duration: TimeInterval(focusSeconds ?? profile.durationSeconds))
    }

    private func postStartedNotification(duration: TimeInterval) {
        guard settings.current.focusNotificationsEnabled else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = String(localized: "Focus session started ")
            content.body = String(localized: "Your scheduled focus session is running for \(String(Int(duration / 60))) minutes. Stay focused!")
            content.sound = .default
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    func nextFireDate(for schedule: ScheduledFocusSession) -> Date? {
        let cal = Calendar.current
        let sched = cal.dateComponents([.hour, .minute], from: schedule.startTime)
        guard let hour = sched.hour, let minute = sched.minute else { return nil }

        guard var date = cal.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) else { return nil }
        for _ in 0..<400 {
            if date > Date(), matchesOccurrence(schedule, date: date) {
                return date
            }
            guard let next = cal.date(byAdding: .day, value: 1, to: date) else { return nil }
            date = next
        }
        return nil
    }

    private func matchesOccurrence(_ schedule: ScheduledFocusSession, date: Date) -> Bool {
        let cal = Calendar.current
        switch schedule.repeatInterval {
        case .once, .daily:
            return true
        case .weekdays:
            guard let weekday = cal.dateComponents([.weekday], from: date).weekday else { return false }
            return (2...6).contains(weekday)
        case .weekly:
            return cal.component(.weekday, from: date) == cal.component(.weekday, from: schedule.startTime)
        case .custom:
            return schedule.customRepeats(on: cal.component(.weekday, from: date))
        case .monthly:
            return cal.component(.day, from: date) == cal.component(.day, from: schedule.startTime)
        }
    }
}