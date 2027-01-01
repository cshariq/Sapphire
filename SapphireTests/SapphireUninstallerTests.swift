import XCTest
@testable import Sapphire

@MainActor
final class SapphireUninstallerTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("Uninstaller's \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func addFolder(_ name: String, tag: String?) throws {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        guard let tag else { return }
        XCTAssertEqual(setxattr(url.path, "com.apple.file-provider-domain-id", tag, tag.utf8.count, 0, 0), 0)
    }

    func testOnlySapphiresOwnDrivesCountAsStranded() throws {
        try addFolder("Sapphire-Shariq'sS25-Ultra", tag: "com.cshariq.sapphire.FileProvider/com.cshariq.sapphire.device.1")
        try addFolder("Sapphire-Lookalike", tag: "com.cshariq.sapphire.FileProviderOther/device.2")
        try addFolder("OneDrive-Personal", tag: "com.microsoft.OneDrive-mac.FileProvider/x")
        try addFolder("Sapphire-Untagged", tag: nil)

        let drives = SapphireUninstaller.strandedDrives(in: folder, provider: "com.cshariq.sapphire.FileProvider")
        XCTAssertEqual(drives.map(\.identifier), ["com.cshariq.sapphire.device.1"])
        XCTAssertEqual(drives.map(\.name), ["Shariq'sS25-Ultra"])
    }

    func testMissingFolderHasNoStrandedDrives() {
        XCTAssertTrue(SapphireUninstaller.strandedDrives(in: folder.appendingPathComponent("none"), provider: "x").isEmpty)
    }

    func testCommandRunsACopyOfTheScriptWithTheRightOptions() throws {
        let script = folder.appendingPathComponent("uninstall.sh")
        try "echo \"$0|$*\"\n".write(to: script, atomically: true, encoding: .utf8)
        for (mode, options) in [(SapphireUninstaller.Mode.uninstall, "--yes --app-is-quitting"),
                                (.reinstall, "--yes --app-is-quitting --reinstall")] {
            let command = try SapphireUninstaller.writeCommand(mode, script: script, in: folder)
            let process = Process()
            let output = Pipe()
            process.executableURL = command
            process.standardOutput = output
            try process.run()
            process.waitUntilExit()
            let printed = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let copy = command.deletingLastPathComponent().appendingPathComponent("uninstall.sh").path
            XCTAssertEqual(printed, "\(copy)|\(options)\n")
            XCTAssertNotEqual(copy, script.path)
        }
    }

    func testAStuckStepDoesNotHoldUpTheUninstall() async {
        let start = Date()
        await SapphireUninstaller.finishes(within: 0.3) { try? await Task.sleep(for: .seconds(5)) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        await SapphireUninstaller.finishes(within: 5) {}
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }
}
