import AppKit

enum SapphireUninstaller {
    enum Mode: Identifiable {
        case reinstall
        case uninstall

        var id: Self { self }
    }

    static var isAvailable: Bool {
        Bundle.main.url(forResource: "uninstall", withExtension: "sh") != nil
    }

    @discardableResult
    static func run(_ mode: Mode) -> Bool {
        guard let script = Bundle.main.url(forResource: "uninstall", withExtension: "sh"),
              let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            return false
        }
        let fileManager = FileManager.default
        let folder = fileManager.temporaryDirectory
            .appendingPathComponent("SapphireUninstaller-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appendingPathComponent("uninstall.sh")
            try fileManager.copyItem(at: script, to: copy)
            let name = mode == .reinstall ? "Reinstall Sapphire.command" : "Uninstall Sapphire.command"
            let command = folder.appendingPathComponent(name)
            let arguments = mode == .reinstall ? "--yes --reinstall" : "--yes"
            try "#!/bin/bash\nexec /bin/bash \(shellQuoted(copy.path)) \(arguments)\n"
                .write(to: command, atomically: true, encoding: .utf8)
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command.path)
            NSWorkspace.shared.open([command], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
            return true
        } catch {
            return false
        }
    }

    private static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
