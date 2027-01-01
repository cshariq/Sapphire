import AppKit
import XCTest
@testable import Sapphire

@MainActor
final class HelperIssueTests: XCTestCase {
    private let damaged = """
    system/com.shariq.sapphireHelper = {
    \tactive count = 0
    \tstate = spawn scheduled
    \truns = 40
    \tlast exit code = 78: EX_CONFIG
    \tjob state = spawn failed
    }
    """

    func testDamagedRecordIsRecognised() {
        XCTAssertTrue(HelperLaunchReport.showsUnusableRecord(damaged))
    }

    func testOtherStatesAreNotMistakenForIt() {
        let running = "\tstate = running\n\truns = 2\n\tpid = 88210\n\tlast exit code = 78: EX_CONFIG"
        let neverStarted = "\tstate = not running\n\truns = 0\n\tlast exit code = (never exited)"
        let crashed = "\tstate = spawn scheduled\n\tlast exit code = 1"
        for report in ["", "Could not find service", running, neverStarted, crashed] {
            XCTAssertFalse(HelperLaunchReport.showsUnusableRecord(report), report)
        }
    }

    func testEveryIssueHasItsOwnCodeAndMentionsItInTheSteps() {
        let issues: [HelperIssue] = [.spawnFailed, .needsApproval, .notFound, .recordDamaged]
        XCTAssertEqual(Set(issues.map(\.code)).count, issues.count)
        for issue in issues {
            XCTAssertTrue(issue.instructions.contains(issue.code), issue.code)
            XCTAssertFalse(issue.title.isEmpty)
            XCTAssertFalse(issue.shortSummary.isEmpty)
        }
    }

    func testRepairStepsNameTheRealButtonsInEveryLanguage() throws {
        let app = Bundle(for: HelperManager.self)
        let key = try XCTUnwrap(stepsKey(in: app))
        let languages = app.localizations.filter { $0 != "Base" }
        XCTAssertGreaterThanOrEqual(languages.count, 30)
        for language in languages {
            let path = try XCTUnwrap(app.path(forResource: language, ofType: "lproj"), language)
            let bundle = try XCTUnwrap(Bundle(path: path), language)
            let steps = bundle.localizedString(forKey: key, value: nil, table: nil)
            if language != "en" { XCTAssertNotEqual(steps, key, language) }
            for button in ["Reset Helper", "Copy Command", "Battery"] {
                let title = bundle.localizedString(forKey: button, value: nil, table: nil)
                XCTAssertTrue(steps.contains(title), "\(language): \(title)")
            }
        }
    }

    func testCopyCommandPutsOnlyTheCommandOnTheClipboard() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("sapphire-helper-issue-tests"))
        defer { pasteboard.releaseGlobally() }
        HelperManager.copyResetCommand(to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "sfltool resetbtm")
    }

    private func stepsKey(in app: Bundle) throws -> String? {
        let path = try XCTUnwrap(app.path(forResource: "en", ofType: "lproj"))
        let table = NSDictionary(contentsOfFile: path + "/Localizable.strings") as? [String: String]
        return table?.keys.first { $0.contains("SAP-H4") && $0.contains("Copy Command") }
    }
}
