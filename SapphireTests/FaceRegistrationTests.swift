import XCTest
@testable import Sapphire

final class FaceRegistrationTests: XCTestCase {
    func testSmallTurnCountsWhenVisionOnlyReportsCoarseSteps() {
        let left = FaceTurn(precise: -0.23, outline: nil, coarse: 0)
        XCTAssertTrue(left.isLeft)
        XCTAssertFalse(left.isRight)

        let right = FaceTurn(precise: nil, outline: 0.33, coarse: 0)
        XCTAssertTrue(right.isRight)
        XCTAssertFalse(right.isLeft)

        XCTAssertTrue(FaceTurn(coarse: -.pi / 4).isLeft)
        XCTAssertTrue(FaceTurn(coarse: .pi / 4).isRight)
    }

    func testFacingForwardIsNotATurn() {
        for turn in [FaceTurn(), FaceTurn(precise: 0.1, outline: -0.1), FaceTurn(precise: -0.1, outline: 0.1)] {
            XCTAssertTrue(turn.isCentered)
            XCTAssertFalse(turn.isLeft)
            XCTAssertFalse(turn.isRight)
        }
        XCTAssertFalse(FaceTurn(precise: 0.5).isCentered)
        XCTAssertFalse(FaceTurn(coarse: .pi / 4).isCentered)
    }

    func testTurnIsMeasuredFromTheFrontPose() {
        let rest = FaceTurn.average([FaceTurn(precise: 0.2, outline: 0.1), FaceTurn(precise: 0.3)])
        XCTAssertEqual(rest.precise ?? 0, 0.25, accuracy: 0.0001)
        XCTAssertEqual(rest.outline ?? 0, 0.1, accuracy: 0.0001)

        XCTAssertFalse(FaceTurn(precise: 0.3).relative(to: rest).isRight)
        XCTAssertTrue(FaceTurn(precise: 0.0).relative(to: rest).isLeft)
        XCTAssertTrue(FaceTurn(precise: 0.5).relative(to: rest).isRight)
        XCTAssertEqual(FaceTurn(precise: 0.2).relative(to: FaceTurn.average([])), FaceTurn(precise: 0.2))
    }

    func testUnmirroredCameraSwapsSides() {
        let turn = FaceTurn(precise: 0.3, outline: 0.3, coarse: 0)
        XCTAssertTrue(turn.mirrored.isLeft)
        XCTAssertEqual(turn.mirrored.mirrored, turn)
    }

    func testNosePositionInTheFaceOutlineGivesTheTurn() throws {
        let contour = [CGPoint(x: 0.1, y: 0.5), CGPoint(x: 0.5, y: 0), CGPoint(x: 0.9, y: 0.5)]
        let forward = try XCTUnwrap(FaceTurn.outline(nose: [CGPoint(x: 0.5, y: 0.5)], contour: contour))
        XCTAssertEqual(forward, 0, accuracy: 0.0001)
        let left = try XCTUnwrap(FaceTurn.outline(nose: [CGPoint(x: 0.38, y: 0.5)], contour: contour))
        XCTAssertTrue(FaceTurn(outline: left).isLeft)
        XCTAssertNil(FaceTurn.outline(nose: [], contour: contour))
        XCTAssertNil(FaceTurn.outline(nose: [CGPoint(x: 0.5, y: 0.5)], contour: []))
    }

    func testBlurLimitRelaxesOnlyToTheUnlockLimit() {
        XCTAssertEqual(FaceSharpness.enrollmentThreshold(waited: 0), FaceSharpness.enrollment)
        XCTAssertEqual(FaceSharpness.enrollmentThreshold(waited: 60), FaceSharpness.unlock)
        XCTAssertGreaterThan(FaceSharpness.unlock, 0)
    }

    func testFrontPoseExplainsTheWrongDistance() {
        XCTAssertEqual(FacePoseBucket.center.hint(faceWidth: 0.5), FacePoseBucket.farther.hint)
        XCTAssertEqual(FacePoseBucket.center.hint(faceWidth: 0.05), FacePoseBucket.closer.hint)
        XCTAssertEqual(FacePoseBucket.center.hint(faceWidth: 0.2), FacePoseBucket.center.hint)
        XCTAssertEqual(FacePoseBucket.left.hint(faceWidth: 0.5), FacePoseBucket.left.hint)
    }
}

@MainActor
final class PermissionRecoveryTests: XCTestCase {
    func testLocalNetworkStatusNeverStaysDeniedWithoutProof() {
        XCTAssertEqual(LocalNetworkStatusPolicy.status(after: .granted, current: .denied), .granted)
        XCTAssertEqual(LocalNetworkStatusPolicy.status(after: .denied, current: .notRequested), .denied)
        XCTAssertEqual(LocalNetworkStatusPolicy.status(after: .undetermined, current: .denied), .notRequested)
        XCTAssertEqual(LocalNetworkStatusPolicy.status(after: .undetermined, current: .granted), .granted)
    }

    func testEveryPermissionOpensItsOwnSettingsPane() {
        let urls = PermissionType.allCases.map { SystemPreferencesPane(permission: $0).url }
        XCTAssertEqual(Set(urls).count, PermissionType.allCases.count)
        XCTAssertTrue(urls.allSatisfy { $0.scheme == "x-apple.systempreferences" })
    }
}
