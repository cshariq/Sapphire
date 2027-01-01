import CoreGraphics
import XCTest
@testable import Sapphire

@MainActor
private final class FakeKeystrokeSink: PasswordKeystrokeSink {
    private(set) var sent: [PasswordKeystroke] = []
    private(set) var targets: [PasswordTarget] = []
    var beforeSend: ((PasswordKeystroke) -> Void)?
    var accepts = true

    func send(_ keystroke: PasswordKeystroke, to target: PasswordTarget) -> Bool {
        beforeSend?(keystroke)
        guard accepts else { return false }
        sent.append(keystroke)
        targets.append(target)
        return true
    }

    var typedText: String {
        String(decoding: sent.flatMap { keystroke -> [UInt16] in
            if case .text(let units) = keystroke { return units }
            return []
        }, as: UTF16.self)
    }

    var submits: Int { sent.filter { $0 == .submit }.count }
    var deletes: Int { sent.filter { $0 == .deleteBackward }.count }
}

@MainActor
private final class FakeLockScreen: LockScreenEnvironment {
    var locked = true
    var target: PasswordTarget? = PasswordTarget.unverifiedForTesting(pid: 4242, startedAt: 1)
    var frontmostApp = "com.apple.loginwindow"

    func isSessionLocked() -> Bool { locked }
    func lockScreenTarget() -> PasswordTarget? { target }
}

@MainActor
final class SecurePasswordTyperTests: XCTestCase {
    private static let madeUpPassword = "made-up-Pä55"

    private let loginwindow = PasswordTarget.unverifiedForTesting(pid: 4242, startedAt: 1)
    private var sink: FakeKeystrokeSink!
    private var screen: FakeLockScreen!
    private var pauses = 0
    private var onPause: ((Int) -> Void)?

    override func setUp() async throws {
        sink = FakeKeystrokeSink()
        screen = FakeLockScreen()
        pauses = 0
        onPause = nil
    }

    private func makeTyper(keysPerPause: Int = 1) -> SecurePasswordTyper {
        SecurePasswordTyper(sink: sink, keysPerPause: keysPerPause) { [weak self] in
            guard let self else { return }
            self.pauses += 1
            self.onPause?(self.pauses)
            await Task.yield()
        }
    }

    private func makeEntry(keysPerPause: Int = 1) -> LockScreenPasswordEntry {
        LockScreenPasswordEntry(environment: screen, typer: makeTyper(keysPerPause: keysPerPause))
    }

    private func buffer(_ text: String = madeUpPassword) -> PasswordBuffer {
        PasswordBuffer(utf8: Data(text.utf8))!
    }

    func testTypesTheWholePasswordThenReturnIntoLoginwindow() async {
        let outcome = await makeEntry().enter(clearing: 16) { self.buffer() }
        XCTAssertEqual(outcome, .submitted)
        XCTAssertEqual(sink.deletes, 16)
        XCTAssertEqual(sink.typedText, Self.madeUpPassword)
        XCTAssertEqual(sink.submits, 1)
        XCTAssertEqual(sink.sent.last, .submit)
        XCTAssertTrue(sink.targets.allSatisfy { $0 == loginwindow })
    }

    func testUnlockBeforeTypingSendsNothingAndNeverReadsThePassword() async {
        screen.locked = false
        var reads = 0
        let outcome = await makeEntry().enter(clearing: 16) { reads += 1; return self.buffer() }
        XCTAssertEqual(outcome, .notLocked)
        XCTAssertTrue(sink.sent.isEmpty)
        XCTAssertEqual(reads, 0)
    }

    func testUnlockWhileThePasswordLoadsSendsNothing() async {
        let password = buffer()
        let outcome = await makeEntry().enter(clearing: 0) {
            self.screen.locked = false
            return password
        }
        XCTAssertEqual(outcome, .interrupted)
        XCTAssertTrue(sink.sent.isEmpty)
        XCTAssertTrue(password.isWiped)
    }

    func testTouchIDUnlockWhileTheLockScreenFadesOutSendsNothing() async {
        screen.locked = false
        screen.frontmostApp = "com.tinyspeck.slackmacgap"
        XCTAssertNotNil(screen.target)
        let outcome = await makeEntry().enter(clearing: 0) { self.buffer() }
        XCTAssertEqual(outcome, .notLocked)
        XCTAssertTrue(sink.sent.isEmpty)
    }

    func testUnlockBetweenAnyTwoCharactersStopsThereWithoutReturn() async {
        for stop in 1..<Self.madeUpPassword.utf16.count {
            sink = FakeKeystrokeSink()
            screen = FakeLockScreen()
            pauses = 0
            onPause = { [unowned self] in if $0 == stop { self.screen.locked = false } }
            let password = buffer()
            let outcome = await makeEntry().enter(clearing: 0) { password }
            XCTAssertEqual(outcome, .interrupted)
            XCTAssertEqual(sink.sent.count, stop)
            XCTAssertEqual(sink.submits, 0)
            XCTAssertTrue(password.isWiped)
        }
    }

    func testUnlockStopsAtTheNextKeyEvenBetweenPauses() async {
        let total = 16 + Self.madeUpPassword.utf16.count
        for stop in 1...total {
            sink = FakeKeystrokeSink()
            screen = FakeLockScreen()
            var seen = 0
            sink.beforeSend = { [unowned self] _ in
                seen += 1
                if seen == stop { self.screen.locked = false }
            }
            let outcome = await makeEntry(keysPerPause: 8).enter(clearing: 16) { self.buffer() }
            XCTAssertEqual(outcome, .interrupted)
            XCTAssertEqual(sink.sent.count, stop)
            XCTAssertEqual(sink.submits, 0)
        }
    }

    func testCancelIsAlwaysNoticedBeforeReturn() async {
        for keysPerPause in [1, 3, 8, 100] {
            sink = FakeKeystrokeSink()
            let entry = makeEntry(keysPerPause: keysPerPause)
            onPause = { [unowned self] _ in
                if self.sink.typedText == Self.madeUpPassword { entry.cancel() }
            }
            let outcome = await entry.enter(clearing: 0) { self.buffer() }
            XCTAssertEqual(outcome, .cancelled)
            XCTAssertEqual(sink.submits, 0)
        }
    }

    func testTypingDoesNotWaitBetweenKeys() async {
        let started = ContinuousClock.now
        let typer = SecurePasswordTyper(sink: sink)
        let outcome = await typer.type(buffer(), into: loginwindow, clearing: 48, submit: true) { true }
        XCTAssertEqual(outcome, .finished)
        XCTAssertLessThan(ContinuousClock.now - started, .milliseconds(100))
    }

    func testUnlockJustBeforeReturnNeverSendsReturn() async {
        let characters = Self.madeUpPassword.utf16.count
        onPause = { [unowned self] in if $0 == characters { self.screen.locked = false } }
        let outcome = await makeEntry().enter(clearing: 0) { self.buffer() }
        XCTAssertEqual(outcome, .interrupted)
        XCTAssertEqual(sink.typedText, Self.madeUpPassword)
        XCTAssertEqual(sink.submits, 0)
    }

    func testUnlockWhileClearingTheFieldNeverTypesThePassword() async {
        onPause = { [unowned self] in if $0 == 5 { self.screen.locked = false } }
        let outcome = await makeEntry().enter(clearing: 16) { self.buffer() }
        XCTAssertEqual(outcome, .interrupted)
        XCTAssertEqual(sink.deletes, 5)
        XCTAssertEqual(sink.typedText, "")
    }

    func testUnlockNotificationDropsThePasswordAtEveryStep() async {
        let characters = Self.madeUpPassword.utf16.count
        for stop in 1...characters {
            sink = FakeKeystrokeSink()
            pauses = 0
            let entry = makeEntry()
            let password = buffer()
            onPause = { pause in
                guard pause == stop else { return }
                entry.cancel()
                XCTAssertTrue(password.isWiped)
                XCTAssertFalse(entry.isTyping)
            }
            let outcome = await entry.enter(clearing: 0) { password }
            XCTAssertEqual(outcome, .cancelled)
            XCTAssertEqual(sink.sent.count, stop)
            XCTAssertEqual(sink.submits, 0)
        }
    }

    func testAbandonedAttemptSendsNothing() async {
        var wanted = true
        onPause = { if $0 == 3 { wanted = false } }
        let outcome = await makeEntry().enter(clearing: 0, isWanted: { wanted }) { self.buffer() }
        XCTAssertEqual(outcome, .interrupted)
        XCTAssertEqual(sink.sent.count, 3)
        XCTAssertEqual(sink.submits, 0)
    }

    func testAnotherAppComingForwardNeverChangesWhereKeysGo() async {
        onPause = { [unowned self] in if $0 == 4 { self.screen.frontmostApp = "com.tinyspeck.slackmacgap" } }
        _ = await makeEntry().enter(clearing: 0) { self.buffer() }
        XCTAssertEqual(screen.frontmostApp, "com.tinyspeck.slackmacgap")
        XCTAssertFalse(sink.targets.isEmpty)
        XCTAssertTrue(sink.targets.allSatisfy { $0 == loginwindow })
    }

    func testAnotherAppComingForwardAsTheScreenUnlocksStopsTyping() async {
        onPause = { [unowned self] in
            guard $0 == 4 else { return }
            self.screen.frontmostApp = "com.tinyspeck.slackmacgap"
            self.screen.locked = false
        }
        let outcome = await makeEntry().enter(clearing: 0) { self.buffer() }
        XCTAssertEqual(outcome, .interrupted)
        XCTAssertEqual(sink.sent.count, 4)
        XCTAssertEqual(sink.submits, 0)
    }

    func testMissingLoginwindowSendsNothing() async {
        screen.target = nil
        var reads = 0
        let outcome = await makeEntry().enter(clearing: 16) { reads += 1; return self.buffer() }
        XCTAssertEqual(outcome, .noLockScreen)
        XCTAssertTrue(sink.sent.isEmpty)
        XCTAssertEqual(reads, 0)
    }

    func testLoginwindowDisappearingOrChangingStopsTyping() async {
        let replacements: [PasswordTarget?] = [
            nil, PasswordTarget.unverifiedForTesting(pid: 4243, startedAt: 1), PasswordTarget.unverifiedForTesting(pid: 4242, startedAt: 2),
        ]
        for replacement in replacements {
            sink = FakeKeystrokeSink()
            screen = FakeLockScreen()
            pauses = 0
            onPause = { [unowned self] in if $0 == 2 { self.screen.target = replacement } }
            let outcome = await makeEntry().enter(clearing: 0) { self.buffer() }
            XCTAssertEqual(outcome, .interrupted)
            XCTAssertEqual(sink.sent.count, 2)
            XCTAssertTrue(sink.targets.allSatisfy { $0 == loginwindow })
        }
    }

    func testRefusedKeystrokeStopsTyping() async {
        sink.accepts = false
        let outcome = await makeEntry().enter(clearing: 0) { self.buffer() }
        XCTAssertEqual(outcome, .interrupted)
        XCTAssertTrue(sink.sent.isEmpty)
    }

    func testStartingAgainWipesTheEarlierPassword() async {
        let typer = makeTyper()
        let first = buffer()
        let second = buffer("other-made-up")
        var restarted: Task<SecurePasswordTyper.Outcome, Never>?
        onPause = { pause in
            guard pause == 2 else { return }
            restarted = Task { await typer.type(second, into: self.loginwindow, clearing: 0, submit: true) { true } }
            typer.cancel()
        }
        let outcome = await typer.type(first, into: loginwindow, clearing: 0, submit: true) { true }
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertTrue(first.isWiped)
        let secondOutcome = await restarted?.value
        XCTAssertEqual(secondOutcome, .finished)
        XCTAssertEqual(sink.submits, 1)
    }

    func testFillWithoutSubmitNeverSendsReturn() async {
        let password = buffer()
        let outcome = await makeTyper().type(password, into: loginwindow, clearing: 0, submit: false) { true }
        XCTAssertEqual(outcome, .finished)
        XCTAssertEqual(sink.typedText, Self.madeUpPassword)
        XCTAssertEqual(sink.submits, 0)
        XCTAssertTrue(password.isWiped)
    }

    func testPasswordBufferKeepsPairsTogetherAndWipes() {
        let password = buffer("a😀b")
        XCTAssertEqual(password.keystroke(at: 0), Array("a".utf16))
        XCTAssertEqual(password.keystroke(at: 1), Array("😀".utf16))
        XCTAssertEqual(password.keystroke(at: 3), Array("b".utf16))
        XCTAssertNil(password.keystroke(at: 4))
        password.wipe()
        XCTAssertTrue(password.isWiped)
        XCTAssertNil(password.keystroke(at: 0))
        XCTAssertNil(PasswordBuffer(utf8: Data()))
        XCTAssertNil(PasswordBuffer(utf8: Data([0xFF, 0xFE])))
    }

    func testSessionCountsAsLockedOnlyWhenMacOSSaysSo() {
        let user: uid_t = 501
        var session: [String: Any] = [
            "CGSSessionScreenIsLocked": true, "kCGSSessionOnConsoleKey": true, "kCGSSessionUserIDKey": 501,
        ]
        XCTAssertTrue(LockScreenSession.isLocked(session, userID: user))
        XCTAssertFalse(LockScreenSession.isLocked(session, userID: 502))
        session["CGSSessionScreenIsLocked"] = false
        XCTAssertFalse(LockScreenSession.isLocked(session, userID: user))
        session["CGSSessionScreenIsLocked"] = nil
        XCTAssertFalse(LockScreenSession.isLocked(session, userID: user))
        session["CGSSessionScreenIsLocked"] = true
        session["kCGSSessionOnConsoleKey"] = nil
        XCTAssertFalse(LockScreenSession.isLocked(session, userID: user))
        XCTAssertFalse(LockScreenSession.isLocked(nil, userID: user))
    }

    func testOnlyLoginwindowsLockWindowCounts() {
        func window(_ owner: String, layer: Int, pid: Int) -> [String: Any] {
            [kCGWindowOwnerName as String: owner, kCGWindowLayer as String: layer, kCGWindowOwnerPID as String: pid]
        }
        let windows = [
            window("loginwindow", layer: 1001, pid: 10), window("loginwindow", layer: 0, pid: 11),
            window("Slack", layer: 2000, pid: 12),
        ]
        XCTAssertEqual(LockScreenSession.lockWindowOwners(in: windows, minimumLayer: 1000), [10])
        XCTAssertTrue(LockScreenSession.lockWindowOwners(in: [], minimumLayer: 1000).isEmpty)
    }

    func testOnlyApplesLoginwindowIsVerified() throws {
        let folder = "/System/Library/CoreServices/loginwindow.app/"
        XCTAssertNil(SystemProcessVerifier.target(pid: getpid(), identifier: "com.apple.loginwindow", folder: folder))
        XCTAssertNil(SystemProcessVerifier.target(pid: getpid(), identifier: "com.apple.loginwindow", folder: "/"))
        XCTAssertNil(SystemProcessVerifier.target(pid: 0, identifier: "com.apple.loginwindow", folder: "/"))
        let running = try XCTUnwrap(
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.loginwindow").first)
        let target = try XCTUnwrap(SystemProcessVerifier.target(
            pid: running.processIdentifier, identifier: "com.apple.loginwindow", folder: folder))
        XCTAssertTrue(SystemProcessVerifier.isRunning(target))
        XCTAssertFalse(SystemProcessVerifier.isRunning(PasswordTarget.unverifiedForTesting(pid: target.pid, startedAt: target.startedAt + 1)))
    }

    func testVerifiesSystemProcessesThatBelongToAnotherUser() throws {
        let windows = try XCTUnwrap(CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]])
        let owner = try XCTUnwrap(windows.first { $0[kCGWindowOwnerName as String] as? String == "Window Server" })
        let pid = try XCTUnwrap(owner[kCGWindowOwnerPID as String] as? NSNumber).int32Value
        let target = try XCTUnwrap(SystemProcessVerifier.target(
            pid: pid, identifier: "com.apple.WindowServer", folder: "/System/Library/"))
        XCTAssertTrue(SystemProcessVerifier.isRunning(target))
        XCTAssertNil(SystemProcessVerifier.target(pid: pid, identifier: "com.apple.SecurityAgent", folder: "/System/Library/"))
    }

    func testUnlockedMacIsNeverATarget() throws {
        try XCTSkipIf(LockScreenSession.isLocked, "The Mac is locked right now.")
        let environment = LiveLockScreenEnvironment()
        XCTAssertFalse(environment.isSessionLocked())
        XCTAssertNil(environment.lockScreenTarget())
    }

    func testRealSinkRefusesToSendWithoutAProcess() {
        XCTAssertFalse(ProcessKeystrokeSink().send(.deleteBackward, to: PasswordTarget.unverifiedForTesting(pid: 0, startedAt: 0)))
        XCTAssertFalse(ProcessKeystrokeSink().send(.deleteBackward, to: PasswordTarget.unverifiedForTesting(pid: -1, startedAt: 0)))
    }

    func testRealSinkRefusesAProcessThatWasReplaced() {
        XCTAssertFalse(ProcessKeystrokeSink().send(
            .deleteBackward, to: PasswordTarget.unverifiedForTesting(pid: getpid(), startedAt: 1)))
    }

    func testOnlyTheUnlockCodeCanReachThePassword() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sapphire")
        let allowed: [String: Set<String>] = [
            "loadLoginPassword": ["AuthenticationManager.swift", "SystemPromptFaceID.swift"],
            "withSavedLoginPassword": ["AuthenticationManager.swift", "SudoFaceID.swift"],
            "\"SapphireUserPassword\"": ["AuthenticationManager.swift"],
            "PasswordBuffer(": ["AuthenticationManager.swift", "SecurePasswordTyper.swift"],
            "PasswordTarget(verifiedPID": ["SecurePasswordTyper.swift"],
            "unverifiedForTesting": ["SecurePasswordTyper.swift"],
            "ProcessKeystrokeSink": ["SecurePasswordTyper.swift"],
        ]
        var scanned = 0
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            scanned += 1
            let source = try String(contentsOf: file, encoding: .utf8)
            for (name, places) in allowed where source.contains(name) {
                XCTAssertTrue(places.contains(file.lastPathComponent), "\(file.lastPathComponent) uses \(name)")
            }
        }
        XCTAssertGreaterThan(scanned, 100)
    }

    func testPasswordCodeNeverPostsToTheGlobalEventStream() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sapphire/Services/Auth")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 5)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for banned in [".post(tap", "cghidEventTap", "cgSessionEventTap", "cgAnnotatedSessionEventTap", "CGEventPost("] {
                XCTAssertFalse(source.contains(banned), "\(file.lastPathComponent) uses \(banned)")
            }
        }
    }
}
