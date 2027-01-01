import AppKit
import Darwin
import FileProvider
import os
import ServiceManagement

@MainActor
enum SapphireUninstaller {
    enum Mode: Identifiable {
        case reinstall
        case uninstall

        var id: Self { self }

        var commandName: String {
            self == .reinstall ? "Reinstall Sapphire.command" : "Uninstall Sapphire.command"
        }

        var arguments: String {
            self == .reinstall ? "--yes --app-is-quitting --reinstall" : "--yes --app-is-quitting"
        }
    }

    nonisolated static let removeDrivesArgument = "--remove-drives"

    private static var removalInProgress: Mode?

    static var isAvailable: Bool {
        Bundle.main.url(forResource: "uninstall", withExtension: "sh") != nil
    }

    static func run(_ mode: Mode) async -> Bool {
        guard let script = Bundle.main.url(forResource: "uninstall", withExtension: "sh"),
              let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            return false
        }
        do {
            let command = try writeCommand(mode, script: script, in: FileManager.default.temporaryDirectory)
            _ = try await NSWorkspace.shared.open(
                [command],
                withApplicationAt: terminal,
                configuration: NSWorkspace.OpenConfiguration()
            )
        } catch {
            return false
        }

        removalInProgress = mode
        await finishes(within: 15) { await removeDrives() }
        await finishes(within: 5) { await PowerStateController.shared.releaseForRemoval() }
        NSApp.terminate(nil)
        return true
    }

    static func unregisterServicesIfRemoving() {
        guard let mode = removalInProgress else { return }
        XPCClient.shared.stop()
        HelperManager.unregisterDaemonNow()
        if mode == .uninstall {
            try? SMAppService.mainApp.unregister()
        }
    }

    static func writeCommand(_ mode: Mode, script: URL, in parent: URL) throws -> URL {
        let fileManager = FileManager.default
        let folder = parent.appendingPathComponent("SapphireUninstaller-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent("uninstall.sh")
        try fileManager.copyItem(at: script, to: copy)
        let command = folder.appendingPathComponent(mode.commandName)
        try "#!/bin/bash\nexec /bin/bash \(shellQuoted(copy.path)) \(mode.arguments)\n"
            .write(to: command, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command.path)
        return command
    }

    nonisolated static func removeDrivesAndExitIfAsked() {
        guard CommandLine.arguments.contains(removeDrivesArgument) else { return }
        Task.detached {
            await finishes(within: 15) { await removeDrives() }
            exit(0)
        }
        dispatchMain()
    }

    nonisolated static func removeDrives() async {
        try? await NSFileProviderManager.removeAllDomains()
        let stranded = strandedDrives(
            in: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/CloudStorage"),
            provider: (Bundle.main.bundleIdentifier ?? "com.cshariq.sapphire") + ".FileProvider"
        )
        guard !stranded.isEmpty else { return }
        for drive in stranded {
            try? await NSFileProviderManager.add(NSFileProviderDomain(
                identifier: NSFileProviderDomainIdentifier(rawValue: drive.identifier),
                displayName: drive.name
            ))
        }
        try? await NSFileProviderManager.removeAllDomains()
    }

    nonisolated static func strandedDrives(in folder: URL, provider: String) -> [(identifier: String, name: String)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted().compactMap { name in
            let path = folder.appendingPathComponent(name).path
            guard let tag = extendedAttribute("com.apple.file-provider-domain-id", at: path),
                  tag.hasPrefix(provider + "/") else { return nil }
            let displayName = name.split(separator: "-", maxSplits: 1).last.map(String.init) ?? name
            return (String(tag.dropFirst(provider.count + 1)), displayName)
        }
    }

    nonisolated private static func extendedAttribute(_ name: String, at path: String) -> String? {
        let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        let read = getxattr(path, name, &bytes, size, 0, XATTR_NOFOLLOW)
        guard read > 0 else { return nil }
        return String(decoding: bytes.prefix(read).prefix { $0 != 0 }, as: UTF8.self)
    }

    nonisolated static func finishes(within seconds: Double, _ work: @escaping @Sendable () async -> Void) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let pending = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: continuation)
            let resume: @Sendable () -> Void = {
                let waiting = pending.withLock { stored in
                    defer { stored = nil }
                    return stored
                }
                waiting?.resume()
            }
            Task.detached {
                await work()
                resume()
            }
            Task.detached {
                try? await Task.sleep(for: .seconds(seconds))
                resume()
            }
        }
    }

    nonisolated private static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
