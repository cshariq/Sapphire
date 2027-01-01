import XCTest
@testable import Sapphire

final class UnlockTimingTests: XCTestCase {
    func testNoWaitOnceTheLockScreenHasBeenUpForAMoment() {
        XCTAssertEqual(UnlockSettle.wait(sinceLock: 30, sinceDisplayWake: 0.9, isDisplayAsleep: false), 0)
        XCTAssertEqual(UnlockSettle.wait(sinceLock: 30, sinceDisplayWake: nil, isDisplayAsleep: false), 0)
        XCTAssertEqual(UnlockSettle.wait(sinceLock: 0.75, sinceDisplayWake: 100, isDisplayAsleep: false), 0)
    }

    func testWaitsForALockScreenThatJustAppearedButNeverLongerThanBefore() {
        XCTAssertEqual(UnlockSettle.wait(sinceLock: 30, sinceDisplayWake: 0.7, isDisplayAsleep: false), 0.05, accuracy: 0.001)
        for sinceLock in stride(from: 0.0, through: 2, by: 0.05) {
            for sinceWake in stride(from: 0.0, through: 2, by: 0.05) {
                let wait = UnlockSettle.wait(sinceLock: sinceLock, sinceDisplayWake: sinceWake, isDisplayAsleep: false)
                XCTAssertTrue((0...0.12).contains(wait))
            }
        }
    }

    func testWaitsWhenTheDisplayIsAsleepOrTheLockTimeIsUnknown() {
        XCTAssertEqual(UnlockSettle.wait(sinceLock: 30, sinceDisplayWake: 30, isDisplayAsleep: true), 0.12)
        XCTAssertEqual(UnlockSettle.wait(sinceLock: nil, sinceDisplayWake: 30, isDisplayAsleep: false), 0.12)
    }

    func testFieldIsClearedOnlyWhenSomethingMayHaveBeenTyped() {
        XCTAssertTrue(UnlockSettle.needsClearing(sinceLock: 10, sinceKeyDown: 2))
        XCTAssertFalse(UnlockSettle.needsClearing(sinceLock: 10, sinceKeyDown: 50))
        XCTAssertTrue(UnlockSettle.needsClearing(sinceLock: nil, sinceKeyDown: 50))
    }

    func testARunningCameraIsKeptAfterWake() {
        let start = ContinuousClock.now
        var feed = CameraFeed()
        XCTAssertFalse(feed.isDelivering(at: start))
        XCTAssertFalse(feed.noteFrame(at: start))
        XCTAssertTrue(feed.isDelivering(at: start + .milliseconds(100)))
        XCTAssertFalse(feed.isDelivering(at: start + .milliseconds(500)))
    }

    func testProgressFromBeforeSleepIsNeverReused() {
        let start = ContinuousClock.now
        var feed = CameraFeed()
        XCTAssertFalse(feed.noteFrame(at: start))
        XCTAssertFalse(feed.noteFrame(at: start + .milliseconds(33)))
        XCTAssertTrue(feed.noteFrame(at: start + .seconds(600)))
        XCTAssertFalse(feed.noteFrame(at: start + .seconds(600) + .milliseconds(33)))
    }

    func testCameraGetsTimeToStartBeforeARestart() {
        XCTAssertEqual(CameraFeed.graceAfterWake(sinceDisplayWake: nil), .milliseconds(900))
        XCTAssertEqual(CameraFeed.graceAfterWake(sinceDisplayWake: .milliseconds(300)), .milliseconds(600))
        XCTAssertEqual(CameraFeed.graceAfterWake(sinceDisplayWake: .seconds(5)), .milliseconds(200))
    }

    func testLooksForAFaceOnEveryFrameRightAfterInput() {
        XCTAssertEqual(FaceProbeRate.interval(idleFor: 60, sinceInput: 0.5), 0)
        XCTAssertEqual(FaceProbeRate.interval(idleFor: 5, sinceInput: 10), 0.2)
        XCTAssertEqual(FaceProbeRate.interval(idleFor: 60, sinceInput: 60), 0.5)
    }

    func testSpeedDidNotLoosenFaceMatching() {
        XCTAssertEqual(FaceIDConfig.requiredConsecutiveFrames, 3)
        XCTAssertEqual(FaceIDConfig.unlockIdentityThreshold, 0.48)
        XCTAssertEqual(FaceIDConfig.livenessWindow, 10)
        XCTAssertEqual(FaceIDConfig.livenessFallbackLogitThreshold, -0.42)
    }
}
