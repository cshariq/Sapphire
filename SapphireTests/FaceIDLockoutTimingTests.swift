import XCTest
@testable import Sapphire

final class FaceIDLockoutTimingTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000)

    private func timing(spoof: Double? = nil, noMatch: Double? = nil) -> FaceIDLockoutTiming {
        var settings = Settings()
        if let spoof { settings.faceIDSpoofLockDuration = spoof }
        if let noMatch { settings.faceIDMismatchTimeout = noMatch }
        return FaceIDLockoutTiming(settings: settings)
    }

    func testDefaultsMatchWhatTheSlidersShow() {
        XCTAssertEqual(timing().spoofLock, 3)
        XCTAssertEqual(timing().noMatch, 30)
    }

    func testNoMatchStopsAtTheChosenTime() {
        for seconds in [5.0, 6, 30, 120] {
            let limits = timing(noMatch: seconds)
            XCTAssertFalse(limits.stopsForNoMatch(since: start, at: start.addingTimeInterval(seconds - 0.1)))
            XCTAssertTrue(limits.stopsForNoMatch(since: start, at: start.addingTimeInterval(seconds)))
        }
    }

    func testSpoofLocksAtTheChosenTime() {
        for seconds in [1.0, 3, 15] {
            let limits = timing(spoof: seconds)
            XCTAssertFalse(limits.locksForSpoof(since: start, at: start.addingTimeInterval(seconds - 0.1)))
            XCTAssertTrue(limits.locksForSpoof(since: start, at: start.addingTimeInterval(seconds)))
        }
    }

    func testEachSliderOnlyChangesItsOwnLimit() {
        XCTAssertEqual(timing(spoof: 9).noMatch, 30)
        XCTAssertEqual(timing(noMatch: 60).spoofLock, 3)
    }

    func testNothingLocksBeforeAStreakStarts() {
        XCTAssertFalse(timing().locksForSpoof(since: nil, at: .distantFuture))
        XCTAssertFalse(timing().stopsForNoMatch(since: nil, at: .distantFuture))
    }

    func testValuesOutsideTheSlidersAreHeldToTheirLimits() {
        XCTAssertEqual(timing(spoof: 0, noMatch: 0), timing(spoof: 1, noMatch: 5))
        XCTAssertEqual(timing(spoof: 900, noMatch: 9_000), timing(spoof: 15, noMatch: 120))
    }
}
