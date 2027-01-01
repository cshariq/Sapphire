import AppKit
import XCTest
@testable import Sapphire

@MainActor
final class NotchTerminalTests: XCTestCase {
    func testTerminalIsOffByDefaultAndSurvivesSaving() throws {
        var settings = Settings()
        XCTAssertFalse(settings.terminalIconEnabled)
        XCTAssertFalse(NotchIslandBar.isShown(.terminal, settings: settings))
        XCTAssertTrue(settings.terminalShortcut.key.isEmpty)
        settings.terminalIconEnabled = true
        settings.terminalPanelSize = .large
        settings.terminalFontSize = 15
        settings.terminalUsesGhosttyConfig = false
        let restored = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(settings))
        XCTAssertTrue(restored.terminalIconEnabled)
        XCTAssertEqual(restored.terminalPanelSize, .large)
        XCTAssertEqual(restored.terminalFontSize, 15)
        XCTAssertFalse(restored.terminalUsesGhosttyConfig)
        XCTAssertTrue(NotchIslandBar.isShown(.terminal, settings: restored))
    }

    func testTerminalTabMapsToItsButton() {
        XCTAssertEqual(NotchIslandBar.destination(of: .terminal), .terminal)
        XCTAssertEqual(NotchIslandBar.selection(for: [.defaultWidgets, .terminal]), .button(.terminal))
        XCTAssertTrue(NotchButtonType.allCases.contains(.terminal))
        XCTAssertNotEqual(NotchWidgetMode.terminal, .clipboardPlayer)
    }

    func testSettingsSearchFindsTheTerminal() throws {
        XCTAssertTrue(SettingsIndex.search("terminal in the notch").contains { $0.key == "terminalIconEnabled" })
        let (updated, _) = try SettingsIndex.applying(key: "terminalPanelSize", rawValue: "compact", to: Settings()).get()
        XCTAssertEqual(updated.terminalPanelSize, .compact)
    }

    func testPanelFitsSmallScreens() {
        for size in TerminalPanelSize.allCases {
            XCTAssertEqual(size.contentSize(fitting: nil), size.contentSize)
            XCTAssertEqual(size.contentSize(fitting: CGSize(width: 1800, height: 1169)), size.contentSize)
            let small = size.contentSize(fitting: CGSize(width: 800, height: 500))
            XCTAssertLessThanOrEqual(small.width, 680)
            XCTAssertLessThanOrEqual(small.height, 340)
        }
    }

    func testBaseConfigurationUsesTheLauncherAndQuotesPaths() {
        let text = TerminalConfiguration.base(shell: "/bin/zsh", launcher: "/Applications/My App's/shell", followsUserFiles: false)
        XCTAssertTrue(text.contains("command = '/Applications/My App'\\''s/shell' '/bin/zsh'\n"))
        XCTAssertTrue(text.contains("shell-integration = zsh\n"))
        XCTAssertTrue(text.contains("clipboard-read = deny\n"))
        XCTAssertFalse(TerminalConfiguration.base(shell: "/bin/zsh", launcher: nil, followsUserFiles: false).contains("command ="))
        XCTAssertEqual(TerminalConfiguration.shellIntegration(for: "/opt/homebrew/bin/fish"), "fish")
        XCTAssertEqual(TerminalConfiguration.shellIntegration(for: "/bin/bash"), "none")
    }

    func testOwnColorsStepAsideForTheUsersTheme() {
        let own = TerminalConfiguration.base(shell: nil, launcher: nil, followsUserFiles: false)
        let theirs = TerminalConfiguration.base(shell: nil, launcher: nil, followsUserFiles: true)
        for key in ["background = ", "foreground = ", "background-opacity = "] {
            XCTAssertTrue(own.contains(key), key)
            XCTAssertFalse(theirs.contains(key), key)
        }
        XCTAssertTrue(theirs.contains("clipboard-read = deny\n"))
    }

    func testOverridesClampTextSizeAndKeepPasteProtection() {
        XCTAssertTrue(TerminalConfiguration.overrides(fontSize: 400, followsUserFiles: false).contains("font-size = 20\n"))
        XCTAssertTrue(TerminalConfiguration.overrides(fontSize: 1, followsUserFiles: false).contains("font-size = 9\n"))
        XCTAssertTrue(TerminalConfiguration.overrides(fontSize: 12, followsUserFiles: false).contains("clipboard-paste-protection = true\n"))
        XCTAssertFalse(TerminalConfiguration.overrides(fontSize: 12, followsUserFiles: false).contains("background-opacity"))
        XCTAssertTrue(TerminalConfiguration.overrides(fontSize: 12, followsUserFiles: true).contains("background-opacity = 1\n"))
    }

    func testOnlyExistingGhosttyFilesAreRead() {
        let home = URL(fileURLWithPath: "/Users/someone")
        XCTAssertTrue(TerminalConfiguration.userFiles(home: home, environment: [:], exists: { _ in false }).isEmpty)
        XCTAssertEqual(
            TerminalConfiguration.userFiles(home: home, environment: [:], exists: { _ in true }).map(\.path),
            [
                "/Users/someone/.config/ghostty/config",
                "/Users/someone/.config/ghostty/config.ghostty",
                "/Users/someone/Library/Application Support/com.mitchellh.ghostty/config",
                "/Users/someone/Library/Application Support/com.mitchellh.ghostty/config.ghostty",
            ]
        )
        XCTAssertEqual(
            TerminalConfiguration.userFiles(home: home, environment: ["XDG_CONFIG_HOME": "/cfg"], exists: { $0.path.hasPrefix("/cfg") }).map(\.path),
            ["/cfg/ghostty/config", "/cfg/ghostty/config.ghostty"]
        )
    }

    func testLinksOnlyOpenSafeKinds() {
        XCTAssertEqual(TerminalConfiguration.linkAction(for: "https://example.com/a?b=c"), .open(URL(string: "https://example.com/a?b=c")!))
        XCTAssertEqual(TerminalConfiguration.linkAction(for: "/Applications/Calculator.app"), .reveal(URL(fileURLWithPath: "/Applications/Calculator.app")))
        XCTAssertEqual(TerminalConfiguration.linkAction(for: "file:///tmp/run.command"), .reveal(URL(string: "file:///tmp/run.command")!))
        for link in ["x-apple.systempreferences:com.apple.preference", "javascript:alert(1)", "ssh://host", "not a link", ""] {
            XCTAssertEqual(TerminalConfiguration.linkAction(for: link), .ignore, link)
        }
    }

    func testPastingFilesQuotesTheirPaths() {
        let files = [URL(fileURLWithPath: "/tmp/a b.txt"), URL(fileURLWithPath: "/tmp/it's $(x).txt")]
        XCTAssertEqual(TerminalConfiguration.pastedText(fileURLs: files, text: "ignored"), "'/tmp/a b.txt' '/tmp/it'\\''s $(x).txt'")
        XCTAssertEqual(TerminalConfiguration.pastedText(fileURLs: [], text: "ls"), "ls")
        XCTAssertNil(TerminalConfiguration.pastedText(fileURLs: [], text: ""))
        XCTAssertNil(TerminalConfiguration.pastedText(fileURLs: [], text: nil))
    }

    func testLanguageFallsBackWhenNotInstalled() {
        XCTAssertEqual(TerminalConfiguration.languageName(for: Locale(identifier: "de_DE")) { _ in true }, "de_DE.UTF-8")
        XCTAssertEqual(TerminalConfiguration.languageName(for: Locale(identifier: "en_AQ")) { _ in false }, "en_US.UTF-8")
        XCTAssertTrue(TerminalConfiguration.isInstalledLocale("en_US.UTF-8"))
        XCTAssertFalse(TerminalConfiguration.isInstalledLocale("xx_YY.UTF-8"))
    }

    func testTabNumbersWrapAndClamp() {
        XCTAssertEqual(NotchTerminalManager.tabIndex(for: -1, selected: 0, count: 3), 2)
        XCTAssertEqual(NotchTerminalManager.tabIndex(for: -2, selected: 2, count: 3), 0)
        XCTAssertEqual(NotchTerminalManager.tabIndex(for: -3, selected: 0, count: 3), 2)
        XCTAssertEqual(NotchTerminalManager.tabIndex(for: 2, selected: 0, count: 3), 1)
        XCTAssertEqual(NotchTerminalManager.tabIndex(for: 9, selected: 0, count: 3), 2)
        XCTAssertNil(NotchTerminalManager.tabIndex(for: 0, selected: 0, count: 3))
        XCTAssertNil(NotchTerminalManager.tabIndex(for: 1, selected: nil, count: 0))
    }

    func testANewRequestDeclinesTheOneItReplaces() {
        let session = TerminalSession(directory: nil)
        var answers: [String] = []
        session.ask(.init(kind: .paste, text: "one") { answers.append("one \($0)") })
        session.ask(.init(kind: .paste, text: "two") { answers.append("two \($0)") })
        session.answer(true)
        session.answer(true)
        XCTAssertEqual(answers, ["one false", "two true"])
        XCTAssertNil(session.confirmation)
    }

    func testNoTerminalStartsWhileLocked() {
        let manager = NotchTerminalManager.shared
        manager.screenLockChanged(true)
        defer { manager.screenLockChanged(false) }
        manager.newSession()
        XCTAssertTrue(manager.sessions.isEmpty)
    }

    func testOnlyTheNotchThatOpenedTheTerminalCanCloseIt() {
        let manager = NotchTerminalManager.shared
        let first = NSWindow(), second = NSWindow()
        first.isReleasedWhenClosed = false
        second.isReleasedWhenClosed = false
        XCTAssertFalse(manager.isPresented(in: nil))
        manager.setPresented(true, in: first)
        manager.setPresented(false, in: second)
        XCTAssertTrue(manager.isPresented(in: first))
        XCTAssertFalse(manager.isPresented(in: second))
        manager.setPresented(false, in: first)
        XCTAssertFalse(manager.isPresented(in: first))
    }

    func testControlInputIsHeldBackWhileComposing() {
        XCTAssertTrue(TerminalSurfaceView.isControlInputWhileComposing("\r", composing: true))
        XCTAssertFalse(TerminalSurfaceView.isControlInputWhileComposing("\r", composing: false))
        XCTAssertFalse(TerminalSurfaceView.isControlInputWhileComposing("你", composing: true))
        XCTAssertEqual(TerminalSurfaceView.scrollModifiers(isPrecise: true, momentum: .changed), 7)
        XCTAssertEqual(TerminalSurfaceView.scrollModifiers(isPrecise: false, momentum: []), 0)
    }
}
