import AppKit
import SwiftUI
import XCTest
@testable import Sapphire

@MainActor
final class FaceUnlockAnimationTests: XCTestCase {
    func testOriginalIsTheDefaultAndTheChoiceIsSaved() throws {
        var settings = Settings()
        XCTAssertEqual(settings.faceUnlockAnimation, .original)

        settings.faceUnlockAnimation = .animated
        let restored = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(restored.faceUnlockAnimation, .animated)
        XCTAssertTrue(SettingsField.all.contains { $0.differs(Settings(), settings) })
    }

    func testAssistantCanSwitchTheStyle() throws {
        let (updated, _) = try SettingsIndex.applying(key: "faceUnlockAnimation", rawValue: "animated", to: Settings()).get()
        XCTAssertEqual(updated.faceUnlockAnimation, .animated)
        XCTAssertTrue(SettingsIndex.search("face unlock animation").contains { $0.key == "faceUnlockAnimation" })
    }

    func testLockScreenStateMapsToOnePhase() {
        let state = LockScreenState()
        XCTAssertEqual(state.faceUnlockPhase, .hidden)
        state.isAuthenticating = true
        XCTAssertEqual(state.faceUnlockPhase, .hidden, "no face is drawn when Face ID is off")
        state.isFaceIDEnabled = true
        XCTAssertEqual(state.faceUnlockPhase, .scanning)
        state.faceIDRequiresPassword = true
        XCTAssertEqual(state.faceUnlockPhase, .rejected)
        state.faceIDRequiresPassword = false
        state.faceIDAwaitingConfirmation = true
        XCTAssertEqual(state.faceUnlockPhase, .awaitingKey)
        state.isFaceIDRecognized = true
        XCTAssertEqual(state.faceUnlockPhase, .recognized)
        state.isUnlocked = true
        XCTAssertEqual(state.faceUnlockPhase, .unlocked, "the check never waits on leftover Face ID flags")
    }

    func testSpinAlwaysLandsFlatWithoutTurningBack() {
        let spin = FaceUnlockSpin(start: 100)
        for step in 0..<240 {
            let time = 100 + Double(step) / 97
            let landing = spin.landing(at: time)
            XCTAssertEqual(landing.to, (landing.to / .pi).rounded() * .pi, accuracy: 1e-6, "the ring stops flat")
            XCTAssertEqual(landing.angle(at: 0), spin.angle(at: time), accuracy: 1e-9, "no jump when the landing starts")
            XCTAssertEqual(landing.angle(at: 1), landing.to, accuracy: 1e-9)
            XCTAssertLessThanOrEqual(landing.duration, 0.4)
            XCTAssertGreaterThan(landing.duration, 0.05)
            var previous = landing.from
            for progress in 1...40 {
                let angle = landing.angle(at: Double(progress) / 40)
                XCTAssertGreaterThanOrEqual(angle, previous - 1e-6, "the ring never reverses")
                previous = angle
            }
        }
    }

    func testGlyphSurvivesInterruptionsAndSettlesOnTheLastPhase() {
        let glyph = FaceUnlockGlyphView(side: 22)
        let window = NSWindow(contentRect: glyph.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = glyph
        defer { window.orderOut(nil) }

        let phases: [FaceUnlockPhase] = [
            .scanning, .recognized, .rejected, .scanning, .awaitingKey, .recognized, .unlocked, .hidden,
            .unlocked, .scanning, .rejected, .recognized, .unlocked,
        ]
        for phase in phases {
            glyph.update(phase: phase, attempt: 0)
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            XCTAssertEqual(glyph.phase, phase)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(1.4))
        XCTAssertEqual(glyph.restingAppearance, .init(face: false, ring: true, check: true, returnKey: false))

        glyph.update(phase: .scanning, attempt: 0)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertEqual(glyph.restingAppearance, .init(face: true, ring: false, check: false, returnKey: false))
    }

    func testReducedMotionShowsTheResultWithoutLoopingAnimations() {
        let glyph = FaceUnlockGlyphView(side: 22)
        glyph.reduceMotion = true
        glyph.update(phase: .scanning, attempt: 0)
        XCTAssertFalse(glyph.isLooping)
        glyph.update(phase: .recognized, attempt: 0)
        XCTAssertFalse(glyph.isLooping)
        glyph.update(phase: .unlocked, attempt: 0)
        XCTAssertEqual(glyph.restingAppearance, .init(face: false, ring: true, check: true, returnKey: false))
    }

    func testFullSizeIsSavedAndCanBeChosenByTheAssistant() throws {
        let (updated, _) = try SettingsIndex.applying(key: "faceUnlockAnimation", rawValue: "full", to: Settings()).get()
        XCTAssertEqual(updated.faceUnlockAnimation, .full)
        let restored = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(updated))
        XCTAssertEqual(restored.faceUnlockAnimation, .full)
    }

    func testFullSizeStaysAboveTheLockScreenClock() throws {
        for available in stride(from: CGFloat(70), through: 200, by: 1) {
            for hasCamera in [true, false] {
                guard let layout = FaceUnlockFullLayout(
                    placement: .lockScreen, bandHeight: 32, hasCamera: hasCamera, available: available
                ) else {
                    XCTAssertLessThan(available, 80, "it only stays small when there is really no room")
                    continue
                }
                XCTAssertLessThanOrEqual(32 + layout.height, available + 1)
                XCTAssertGreaterThanOrEqual(32 + layout.symbolTop, hasCamera ? 32 : 0, "the camera never covers the symbol")
                XCTAssertLessThanOrEqual(layout.symbolTop + layout.symbol, layout.height)
                XCTAssertGreaterThanOrEqual(layout.width, layout.symbol)
            }
        }
        let prompt = try XCTUnwrap(FaceUnlockFullLayout(placement: .prompt, bandHeight: 32, hasCamera: true, available: .infinity))
        XCTAssertEqual(prompt.symbol, FaceUnlockFullLayout.largestSymbol)
        XCTAssertLessThanOrEqual(try XCTUnwrap(prompt.captionTop) + FaceUnlockFullLayout.captionHeight, prompt.height)
    }

    func testOnlyAFaceUnlockKeepsTheNotchOpen() {
        var changes: [Bool] = []
        let expansion = FaceUnlockExpansion { changes.append($0) }
        expansion.update(.scanning)
        expansion.update(.unlocked)
        XCTAssertEqual(changes, [true, false], "typing the password while it scans is not a face unlock")

        expansion.update(.hidden)
        for phase in [FaceUnlockPhase.scanning, .recognized, .unlocked] { expansion.update(phase) }
        XCTAssertTrue(expansion.isExpanded)
        expansion.update(.hidden)
        XCTAssertFalse(expansion.isExpanded)

        expansion.update(.rejected)
        XCTAssertTrue(expansion.isExpanded)
        RunLoop.main.run(until: Date().addingTimeInterval(1.9))
        XCTAssertFalse(expansion.isExpanded, "the notch closes again after a miss")
    }

    func testFullSizeSymbolSettlesOnTheLastPhase() {
        let symbol = FaceUnlockFullSymbolView(side: 60)
        let window = NSWindow(contentRect: symbol.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = symbol
        defer { window.orderOut(nil) }
        for phase in [
            FaceUnlockPhase.scanning, .recognized, .rejected, .scanning, .awaitingKey, .recognized, .unlocked, .hidden,
            .unlocked, .scanning, .rejected, .recognized, .unlocked,
        ] {
            symbol.update(phase: phase, attempt: 0)
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            XCTAssertEqual(symbol.phase, phase)
        }
        XCTAssertEqual(symbol.restingAppearance, .init(brackets: false, ring: true, face: true, returnKey: false))
        XCTAssertFalse(symbol.isLooping)

        symbol.update(phase: .awaitingKey, attempt: 0)
        XCTAssertEqual(symbol.restingAppearance, .init(brackets: false, ring: true, face: false, returnKey: true))
        symbol.update(phase: .scanning, attempt: 0)
        XCTAssertEqual(symbol.restingAppearance, .init(brackets: true, ring: false, face: true, returnKey: false))
        symbol.reduceMotion = true
        symbol.update(phase: .unlocked, attempt: 0)
        XCTAssertEqual(symbol.restingAppearance, .init(brackets: false, ring: true, face: true, returnKey: false))
    }

    func testRingsEndFlatWithTheFaceUpright() {
        for turn in [
            FaceUnlockRingMotion.turn(.first, at: FaceUnlockRingMotion.settled),
            FaceUnlockRingMotion.turn(.second, at: FaceUnlockRingMotion.settled),
            FaceUnlockRingMotion.faceTurn(at: FaceUnlockRingMotion.settled),
        ] {
            XCTAssertEqual(turn.angle, (turn.angle / .pi).rounded() * .pi, accuracy: 1e-9)
        }
        let rest = FaceUnlockRingMotion.transform(FaceUnlockRingMotion.faceTurn(at: FaceUnlockRingMotion.settled))
        XCTAssertEqual(rest.m11, 1, accuracy: 1e-9)
        XCTAssertEqual(rest.m22, 1, accuracy: 1e-9)
    }

    func testOnlyFullSizeActivitiesOpenTheBottomOfTheNotch() {
        XCTAssertNil(NotchActivityRegions.bottomKind(for: .lockScreen()))
        XCTAssertNil(NotchActivityRegions.bottomKind(for: .unlocked()))
        XCTAssertNil(NotchActivityRegions.bottomKind(for: .faceIDPrompt(state: .scanning)))
        XCTAssertNil(NotchActivityRegions.bottomKind(for: .faceIDPrompt(state: .touchID, showsFace: true)))
        XCTAssertNotNil(NotchActivityRegions.bottomKind(for: .lockScreen(showsFace: true)))
        XCTAssertNotNil(NotchActivityRegions.bottomKind(for: .faceIDPrompt(state: .scanning, showsFace: true)))
        XCTAssertNotEqual(StandardActivityData.lockScreen(), .lockScreen(showsFace: true))
    }

    func testEveryStyleKeepsTheNotchPiecesSmallEnoughForTheClosedNotch() {
        for style in FaceUnlockAnimationStyle.allCases {
            let state = LockScreenState()
            state.isFaceIDEnabled = true
            state.isAuthenticating = true
            for piece in [
                AnyView(LockScreenLiveActivityView.left(style: style)), AnyView(LockScreenLiveActivityView.right(style: style)),
            ] {
                let host = NSHostingView(rootView: piece.fixedSize().environmentObject(state))
                XCTAssertGreaterThan(host.fittingSize.width, 8)
                XCTAssertLessThanOrEqual(host.fittingSize.height, 24)
                XCTAssertLessThanOrEqual(host.fittingSize.width, 26)
            }
        }
    }
}
