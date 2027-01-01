import CoreGraphics
import Foundation
import os

enum UnlockSettle {
    static let readyAfter: TimeInterval = 0.75
    static let longestWait: TimeInterval = 0.12

    static func wait(sinceLock: TimeInterval?, sinceDisplayWake: TimeInterval?, isDisplayAsleep: Bool) -> TimeInterval {
        guard !isDisplayAsleep, let sinceLock else { return longestWait }
        let visibleFor = min(sinceLock, sinceDisplayWake ?? .infinity)
        return min(longestWait, max(0, readyAfter - visibleFor))
    }

    static func needsClearing(sinceLock: TimeInterval?, sinceKeyDown: TimeInterval) -> Bool {
        guard let sinceLock else { return true }
        return sinceKeyDown <= sinceLock
    }
}

struct CameraFeed {
    static let staleAfter: Duration = .milliseconds(400)
    static let startAllowance: Duration = .milliseconds(900)
    static let resetGap: Duration = .seconds(2)

    private var lastFrame: ContinuousClock.Instant?

    mutating func noteFrame(at now: ContinuousClock.Instant) -> Bool {
        defer { lastFrame = now }
        guard let lastFrame else { return false }
        return lastFrame.duration(to: now) > Self.resetGap
    }

    func isDelivering(at now: ContinuousClock.Instant) -> Bool {
        guard let lastFrame else { return false }
        return lastFrame.duration(to: now) < Self.staleAfter
    }

    static func graceAfterWake(sinceDisplayWake: Duration?) -> Duration {
        guard let sinceDisplayWake else { return startAllowance }
        return max(.milliseconds(200), startAllowance - sinceDisplayWake)
    }
}

enum FaceProbeRate {
    static let recentInput: TimeInterval = 3

    static func interval(idleFor: TimeInterval, sinceInput: TimeInterval) -> TimeInterval {
        if sinceInput < recentInput { return 0 }
        return idleFor > 15 ? 0.5 : 0.2
    }

    static var sinceInput: TimeInterval {
        guard let any = CGEventType(rawValue: ~0) else { return .infinity }
        return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: any)
    }
}

enum UnlockLog {
    private static let logger = Logger(subsystem: "com.cshariq.sapphire", category: "FaceIDTiming")

    static func note(_ text: String) {
        print("[FaceID timing] \(text)")
        logger.notice("\(text, privacy: .public)")
    }
}
