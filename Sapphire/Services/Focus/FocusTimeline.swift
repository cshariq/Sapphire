import Foundation

struct FocusSessionPlan: Codable, Equatable, Hashable {
    var focusSeconds: Int
    var breakSeconds: Int
    var breaksEnabled: Bool
    var longBreakSeconds: Int
    var longBreakEnabled: Bool
    var longBreakEvery: Int
    var rounds: Int
    var blockDuringBreaks: Bool

    static let standard = FocusSessionPlan(
        focusSeconds: 25 * 60, breakSeconds: 5 * 60, breaksEnabled: true,
        longBreakSeconds: 15 * 60, longBreakEnabled: false, longBreakEvery: 4,
        rounds: 4, blockDuringBreaks: false
    )

    init(focusSeconds: Int, breakSeconds: Int, breaksEnabled: Bool, longBreakSeconds: Int,
         longBreakEnabled: Bool, longBreakEvery: Int, rounds: Int, blockDuringBreaks: Bool) {
        self.focusSeconds = focusSeconds
        self.breakSeconds = breakSeconds
        self.breaksEnabled = breaksEnabled
        self.longBreakSeconds = longBreakSeconds
        self.longBreakEnabled = longBreakEnabled
        self.longBreakEvery = longBreakEvery
        self.rounds = rounds
        self.blockDuringBreaks = blockDuringBreaks
    }

    private enum CodingKeys: String, CodingKey {
        case focusSeconds, breakSeconds, breaksEnabled, longBreakSeconds
        case longBreakEnabled, longBreakEvery, rounds, blockDuringBreaks
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = FocusSessionPlan.standard
        focusSeconds = max(1, try c.decodeIfPresent(Int.self, forKey: .focusSeconds) ?? d.focusSeconds)
        breakSeconds = max(1, try c.decodeIfPresent(Int.self, forKey: .breakSeconds) ?? d.breakSeconds)
        breaksEnabled = try c.decodeIfPresent(Bool.self, forKey: .breaksEnabled) ?? d.breaksEnabled
        longBreakSeconds = max(1, try c.decodeIfPresent(Int.self, forKey: .longBreakSeconds) ?? d.longBreakSeconds)
        longBreakEnabled = try c.decodeIfPresent(Bool.self, forKey: .longBreakEnabled) ?? d.longBreakEnabled
        longBreakEvery = max(1, try c.decodeIfPresent(Int.self, forKey: .longBreakEvery) ?? d.longBreakEvery)
        rounds = min(48, max(1, try c.decodeIfPresent(Int.self, forKey: .rounds) ?? d.rounds))
        blockDuringBreaks = try c.decodeIfPresent(Bool.self, forKey: .blockDuringBreaks) ?? d.blockDuringBreaks
    }
}

struct FocusSegment: Equatable {
    var index: Int
    var round: Int
    var isFocus: Bool
    var isLongBreak: Bool
    var start: TimeInterval
    var duration: TimeInterval
    var end: TimeInterval { start + duration }
}

enum FocusTimelineState: String, Codable {
    case idle, running, paused, finished
}

struct FocusTimeline: Codable, Equatable {
    var v: Int = 1
    var sessionId: String = ""
    var revision: Int64 = 0
    var changedAt: Int64 = 0
    var sentAt: Int64 = 0
    var origin: String = "mac"
    var state: FocusTimelineState = .idle
    var profileId: String = ""
    var profileName: String = ""
    var intensity: String = FocusIntensity.standard.rawValue
    var plan: FocusSessionPlan = .standard
    var extras: [Int] = []
    var anchorAt: Int64 = 0
    var anchorElapsed: Int = 0

    static func epochMillis(_ date: Date = Date()) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    var isActive: Bool { state == .running || state == .paused }

    var focusIntensity: FocusIntensity { FocusIntensity(rawValue: intensity) ?? .standard }

    func segments() -> [FocusSegment] {
        var result: [FocusSegment] = []
        var cursor: TimeInterval = 0
        func append(round: Int, isFocus: Bool, isLong: Bool, base: Int) {
            let k = result.count
            let extra = k < extras.count ? extras[k] : 0
            let duration = TimeInterval(max(1, base + extra))
            result.append(FocusSegment(index: k, round: round, isFocus: isFocus, isLongBreak: isLong, start: cursor, duration: duration))
            cursor += duration
        }
        for r in 0..<max(1, plan.rounds) {
            append(round: r, isFocus: true, isLong: false, base: plan.focusSeconds)
            if r < plan.rounds - 1, plan.breaksEnabled {
                let long = plan.longBreakEnabled && (r + 1) % max(1, plan.longBreakEvery) == 0
                append(round: r, isFocus: false, isLong: long, base: long ? plan.longBreakSeconds : plan.breakSeconds)
            }
        }
        return result
    }

    func total() -> TimeInterval { segments().last?.end ?? 0 }

    func elapsed(at now: Date = Date()) -> TimeInterval {
        let base = TimeInterval(anchorElapsed)
        guard state == .running else { return base }
        let delta = TimeInterval(Self.epochMillis(now) - anchorAt) / 1000
        return base + max(0, delta)
    }

    func currentSegment(at now: Date = Date()) -> FocusSegment? {
        let e = elapsed(at: now)
        return segments().first { $0.end > e }
    }

    func remaining(at now: Date = Date()) -> TimeInterval {
        guard let segment = currentSegment(at: now) else { return 0 }
        return max(0, segment.end - elapsed(at: now))
    }

    func isFinished(at now: Date = Date()) -> Bool {
        isActive && elapsed(at: now) >= total()
    }

    func endDateOfCurrentSegment(from now: Date = Date()) -> Date? {
        guard state == .running, let segment = currentSegment(at: now) else { return nil }
        return now.addingTimeInterval(segment.end - elapsed(at: now))
    }

    func wins(over local: FocusTimeline) -> Bool {
        if revision != local.revision { return revision > local.revision }
        if changedAt != local.changedAt { return changedAt > local.changedAt }
        return origin > local.origin
    }

    func adjustedForSkew(receivedAt: Date) -> FocusTimeline {
        guard sentAt > 0 else { return self }
        var copy = self
        let skew = Self.epochMillis(receivedAt) - sentAt
        copy.anchorAt = anchorAt + skew
        return copy
    }

    var syncSignature: Int {
        var hasher = Hasher()
        hasher.combine(sessionId)
        hasher.combine(revision)
        hasher.combine(state)
        hasher.combine(extras)
        hasher.combine(anchorAt)
        hasher.combine(anchorElapsed)
        hasher.combine(profileId)
        return hasher.finalize()
    }
}

extension FocusTimeline {
    private enum CodingKeys: String, CodingKey {
        case v, sessionId, revision, changedAt, sentAt, origin, state
        case profileId, profileName, intensity, plan, extras, anchorAt, anchorElapsed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decodeIfPresent(Int.self, forKey: .v) ?? 1
        sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        revision = try c.decodeIfPresent(Int64.self, forKey: .revision) ?? 0
        changedAt = Self.decodeMillis(c, .changedAt)
        sentAt = Self.decodeMillis(c, .sentAt)
        origin = try c.decodeIfPresent(String.self, forKey: .origin) ?? ""
        state = (try? c.decodeIfPresent(FocusTimelineState.self, forKey: .state)) ?? .idle
        profileId = try c.decodeIfPresent(String.self, forKey: .profileId) ?? ""
        profileName = try c.decodeIfPresent(String.self, forKey: .profileName) ?? ""
        intensity = try c.decodeIfPresent(String.self, forKey: .intensity) ?? FocusIntensity.standard.rawValue
        plan = (try? c.decodeIfPresent(FocusSessionPlan.self, forKey: .plan)) ?? .standard
        extras = (try? c.decodeIfPresent([Int].self, forKey: .extras)) ?? []
        anchorAt = Self.decodeMillis(c, .anchorAt)
        if let whole = try? c.decodeIfPresent(Int.self, forKey: .anchorElapsed) {
            anchorElapsed = whole
        } else {
            anchorElapsed = Int((try? c.decodeIfPresent(Double.self, forKey: .anchorElapsed)) ?? 0)
        }
    }

    private static func decodeMillis(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Int64 {
        if let whole = try? c.decodeIfPresent(Int64.self, forKey: key) { return whole }
        if let fractional = try? c.decodeIfPresent(Double.self, forKey: key) { return Int64(fractional.rounded()) }
        return 0
    }
}
