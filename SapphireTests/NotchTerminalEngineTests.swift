import AppKit
import SwiftUI
import XCTest
@testable import Sapphire

@MainActor
final class NotchTerminalEngineTests: XCTestCase {
    private var window: NSWindow!

    override func setUp() async throws {
        window = NSWindow(contentRect: CGRect(x: 200, y: 300, width: 720, height: 370), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.title = "Terminal test"
    }

    override func tearDown() async throws {
        NotchTerminalManager.shared.shutdown()
        window.close()
        window = nil
    }

    func testShellRunsKeepsItsPlaceAndCloses() async throws {
        let manager = NotchTerminalManager.shared
        manager.prepare()
        let session = try XCTUnwrap(manager.selected)
        show(session.view)
        try await waitForPrompt(session)

        try await run("printf 'sum=%s\\n' $((40+2)); printf 'term=%s lang=%s arg0=%s\\n' \"$TERM\" \"$LANG\" \"$0\"", in: session)
        try await wait("the command output") { session.view.visibleText.contains("sum=42") && session.view.visibleText.contains("term=xterm-ghostty") }
        XCTAssertTrue(session.view.visibleText.contains(".UTF-8"), session.view.visibleText)

        try await run("cd /usr/share && echo moved", in: session)
        try await wait("the folder to be reported") { session.directory == "/usr/share" }

        session.view.removeFromSuperview()
        try await Task.sleep(for: .milliseconds(200))
        show(session.view)
        XCTAssertTrue(session.view.visibleText.contains("sum=42"))

        manager.newSession()
        XCTAssertEqual(manager.sessions.count, 2)
        let second = try XCTUnwrap(manager.selected)
        show(second.view)
        try await waitForPrompt(second)
        try await run("pwd", in: second)
        try await wait("the new tab to start in the same folder") { second.view.visibleText.contains("/usr/share") }

        try await run("exit", in: second)
        try await wait("the tab to close after exit") { manager.sessions.count == 1 }
        XCTAssertEqual(manager.selected?.id, session.id)
    }

    func testControlCAndHistoryKeysReachTheShell() async throws {
        let manager = NotchTerminalManager.shared
        manager.prepare()
        let session = try XCTUnwrap(manager.selected)
        show(session.view)
        try await waitForPrompt(session)
        try await run("echo again-$((6*7))", in: session)
        try await wait("the first command") { session.view.visibleText.contains("again-42") }
        try await run("sleep 60", in: session)
        try await Task.sleep(for: .milliseconds(500))
        try post("\u{3}", ignoringModifiers: "c", keyCode: 8, flags: .control)
        try await Task.sleep(for: .milliseconds(500))
        for _ in 0..<2 { try post("\u{F700}", ignoringModifiers: "\u{F700}", keyCode: 126, flags: [.function, .numericPad]) }
        try post("\r", ignoringModifiers: "\r", keyCode: 36)
        try await wait("the recalled command to run again") {
            session.view.visibleText.components(separatedBy: "\n").filter { $0.hasPrefix("again-42") }.count == 2
        }
    }

    func testEmojiArrivesWholeEvenInHalves() async throws {
        let manager = NotchTerminalManager.shared
        manager.prepare()
        let session = try XCTUnwrap(manager.selected)
        show(session.view)
        try await waitForPrompt(session)
        try await run("cat", in: session)
        let anywhere = NSRange(location: NSNotFound, length: 0)
        session.view.insertText("🚀 whole", replacementRange: anywhere)
        for unit in "🎈".utf16 {
            session.view.insertText(NSString(characters: [unit], length: 1), replacementRange: anywhere)
        }
        try await wait("both emoji") { session.view.visibleText.contains("🚀 whole🎈") }
    }

    func testMultiLinePasteAsksFirst() async throws {
        let manager = NotchTerminalManager.shared
        manager.prepare()
        let session = try XCTUnwrap(manager.selected)
        show(session.view)
        try await waitForPrompt(session)
        try await run("cat > /dev/null", in: session)
        try await Task.sleep(for: .milliseconds(400))

        let pasteboard = NSPasteboard.general
        let saved = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        defer {
            pasteboard.clearContents()
            pasteboard.writeObjects(saved.map { entries in
                let item = NSPasteboardItem()
                entries.forEach { item.setData($1, forType: $0) }
                return item
            })
        }
        pasteboard.clearContents()
        pasteboard.setString("first line\nsecond line\n", forType: .string)

        session.view.paste(nil)
        try await wait("the paste question") { session.confirmation != nil }
        XCTAssertEqual(session.confirmation?.text, "first line\nsecond line\n")
        XCTAssertFalse(session.view.visibleText.contains("second line"))
        session.answer(false)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(session.view.visibleText.contains("second line"))

        session.view.paste(nil)
        try await wait("the paste question again") { session.confirmation != nil }
        session.answer(true)
        try await wait("the pasted text") { session.view.visibleText.contains("second line") }
    }

    func testShellIsItsOwnResponsibleProcess() async throws {
        let manager = NotchTerminalManager.shared
        manager.prepare()
        let session = try XCTUnwrap(manager.selected)
        show(session.view)
        try await waitForPrompt(session)
        try await run("echo shell=$$=", in: session)
        var shell: pid_t?
        try await wait("the shell's process number") {
            shell = session.view.visibleText.components(separatedBy: "shell=").compactMap { pid_t($0.prefix { $0.isNumber }) }.last
            return shell != nil
        }
        typealias Lookup = @convention(c) (pid_t) -> pid_t
        let symbol = try XCTUnwrap(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid"))
        let responsible = unsafeBitCast(symbol, to: Lookup.self)(try XCTUnwrap(shell))
        XCTAssertEqual(responsible, shell)
        XCTAssertNotEqual(responsible, getpid())
    }

    private func show(_ view: TerminalSurfaceView) {
        guard let content = window.contentView else { return XCTFail("no content view") }
        content.subviews.forEach { $0.removeFromSuperview() }
        view.frame = content.bounds
        content.addSubview(view)
        window.makeKeyAndOrderFront(nil)
    }

    private func waitForPrompt(_ session: TerminalSession) async throws {
        try await wait("the shell prompt") {
            !session.view.visibleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        try await Task.sleep(for: .milliseconds(600))
    }

    private func run(_ command: String, in session: TerminalSession) async throws {
        window.makeFirstResponder(session.view)
        for character in command + "\r" {
            let text = String(character)
            try post(text, ignoringModifiers: text, keyCode: character == "\r" ? 36 : 0)
        }
        try await Task.sleep(for: .milliseconds(100))
    }

    private func post(_ characters: String, ignoringModifiers: String, keyCode: UInt16, flags: NSEvent.ModifierFlags = []) throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: type,
                location: .zero,
                modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: ignoringModifiers,
                isARepeat: false,
                keyCode: keyCode
            ))
            NSApp.postEvent(event, atStart: false)
        }
    }

    private func wait(_ what: String, seconds: Double = 10, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < deadline else {
                let text = NotchTerminalManager.shared.selected?.view.visibleText ?? "no terminal"
                XCTFail("Timed out waiting for \(what). On screen:\n\(text)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
