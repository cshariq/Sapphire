import Foundation
import ServiceManagement
import AppKit
import SwiftUI
import OSLog

private let helperLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Sapphire", category: "HelperManager")
private let sapphireHelperPlistName = "com.shariq.sapphireHelper.plist"

enum HelperLaunchReport {
    static let resetCommand = "sfltool resetbtm"

    static func showsUnusableRecord(_ report: String) -> Bool {
        let lines = report.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let isRunning = lines.contains { $0.hasPrefix("pid = ") }
        return !isRunning && lines.contains { $0.hasPrefix("last exit code = 78") }
    }
}

enum HelperIssue: Equatable {
    case spawnFailed
    case recordDamaged
    case needsApproval
    case notFound

    var code: String {
        switch self {
        case .spawnFailed: return "SAP-H1"
        case .needsApproval: return "SAP-H2"
        case .notFound: return "SAP-H3"
        case .recordDamaged: return "SAP-H4"
        }
    }

    var title: String {
        switch self {
        case .spawnFailed: return String(localized: "Helper cannot start")
        case .needsApproval: return String(localized: "Login Items approval required")
        case .notFound: return String(localized: "Helper registration missing")
        case .recordDamaged: return String(localized: "Helper record is damaged")
        }
    }

    var shortSummary: String {
        switch self {
        case .spawnFailed:
            return String(localized: "Permission is granted, but macOS still will not launch the helper.")
        case .needsApproval:
            return String(localized: "Turn on Sapphire and Sapphire Helper in Login Items.")
        case .notFound:
            return String(localized: "macOS lost the helper (status 3). Reset the helper; Sapphire will relaunch if it stays stuck.")
        case .recordDamaged:
            return String(localized: "Resetting the helper didn’t fix it. Clear macOS’s record of the helper with a Terminal command.")
        }
    }

    var instructions: String {
        switch self {
        case .notFound:
            return String(localized: """
            Error code: SAP-H3

            macOS can't find the helper.

            To fix this:
            1. Click “Reset Helper” below. Sapphire will unregister the helper with SMAppService and register it again.
            2. If the helper still does not start, Sapphire will relaunch itself. You can also click “Relaunch Sapphire”.
            3. When Sapphire opens, click Install if asked.
            4. In System Settings → General → Login Items, enable Sapphire Helper under Allow in the Background.

            Try Reset Helper first. Only relaunch the app if the helper is still stuck after that.
            """)
        case .needsApproval:
            return String(localized: """
            Error code: SAP-H2

            macOS registered the helper but is waiting for your permission (SMAppService status 2).

            Do this:
            1. Click “Open Login Items” below.
            2. Under Allow in the Background, turn on Sapphire.
            3. Authenticate if macOS asks for your password.
            4. Return to Sapphire and click Install / Activate.
            """)
        case .spawnFailed:
            return String(localized: """
            Error code: SAP-H1

            Login Items permission is already granted (status 1), but macOS still will not start the helper. This usually means Sapphire’s own helper registration is stuck.

            Click “Reset Helper” below. Sapphire will unregister the helper and register it again, then relaunch if the helper is still having issues.
            """)
        case .recordDamaged:
            return String(localized: """
            Error code: SAP-H4

            macOS has a damaged record of the helper, so “Reset Helper” can’t fix this on its own.

            To clear the record:
            1. Click “Copy Command” below. Open Terminal, paste the command and press Return. Enter your password if macOS asks.
            2. Go to Sapphire Settings → Battery and click “Reset Helper”.
            3. In System Settings → General → Login Items, turn on Sapphire under Allow in the Background.
            4. If the helper still isn’t running, click “Reset Helper” once more.

            This resets background permissions for every app on your Mac, so other apps may ask for approval again. If these steps don’t work, restart your Mac and repeat step 2.
            """)
        }
    }
}

struct HelperStatusBanner: View {
    @ObservedObject var helperManager: HelperManager

    var body: some View {
        HStack(alignment: .top, spacing: 15) {
            Image(systemName: helperManager.bannerSymbol)
                .font(.title2)
                .foregroundColor(helperManager.bannerColor)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(helperManager.bannerTitle)
                        .font(.headline)
                    if let issue = helperManager.lastIssue {
                        Text(issue.code)
                            .font(.caption.weight(.semibold).monospaced())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(helperManager.bannerColor.opacity(0.18))
                            .clipShape(Capsule())
                    }
                }
                Text(helperManager.bannerSubtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                if helperManager.lastIssue == .recordDamaged {
                    Button("Instructions") {
                        HelperAlertPresenter.present(.recordDamaged)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                } else if let issue = helperManager.lastIssue {
                    Button("Instructions") {
                        HelperAlertPresenter.present(issue)
                    }
                    .buttonStyle(.bordered)
                }

                if !helperManager.isRunning {
                    if helperManager.lastIssue == .recordDamaged {
                        Button(helperManager.isResettingHelper ? "Resetting…" : "Reset Helper") {
                            helperManager.resetOwnBackgroundActivity()
                        }
                        .disabled(helperManager.isResettingHelper)
                        .buttonStyle(.bordered)
                    } else if helperManager.status == .enabled {
                        Button(helperManager.isResettingHelper ? "Resetting…" : "Reset Helper") {
                            helperManager.resetOwnBackgroundActivity()
                        }
                        .disabled(helperManager.isResettingHelper)
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                    } else if helperManager.status == .notFound {
                        Button(helperManager.isResettingHelper ? "Resetting…" : "Reset Helper") {
                            helperManager.resetOwnBackgroundActivity()
                        }
                        .disabled(helperManager.isResettingHelper)
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        Button("Relaunch") {
                            HelperManager.relaunchApp()
                        }
                        .buttonStyle(.bordered)
                    } else if helperManager.status == .requiresApproval {
                        Button("Open Login Items") {
                            SMAppService.openSystemSettingsLoginItems()
                            helperManager.beginInstallation()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                    } else if helperManager.status != .enabled {
                        Button("Install") {
                            helperManager.beginInstallation()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.accentColor)
                    }
                }
            }
        }
    }
}

@MainActor
class HelperManager: ObservableObject {
    static let shared = HelperManager()

    let helperToolIdentifier = "com.shariq.sapphireHelper"

    @Published var status: SMAppService.Status = .notRegistered
    @Published var isRunning: Bool = false
    @Published var lastIssue: HelperIssue?
    @Published var isResettingHelper = false

    private var isRegistering = false
    private var healthCheckInFlight = false
    private var recordIsDamaged = false
    private var connectionObservers: [NSObjectProtocol] = []
    private var lastHealthCheck = Date.distantPast
    private let healthCheckMinimumInterval: TimeInterval = 5
    private var lastRegisterAttempt: Date?
    private var consecutiveMissedPings = 0
    private var presentedIssuesThisSession = Set<String>()
    private let registerCooldown: TimeInterval = 8

    private static var bundledPlistURL: URL {
        Bundle.main.bundleURL
            .appendingPathComponent("Contents/Library/LaunchDaemons", isDirectory: true)
            .appendingPathComponent(sapphireHelperPlistName, isDirectory: false)
    }

    var bannerTitle: String {
        if isRunning { return String(localized: "Helper Active") }
        return lastIssue?.title ?? String(localized: "Helper Not Installed")
    }

    var bannerSubtitle: String {
        if isRunning {
            return String(localized: "Privileged helper is running.")
        }
        return lastIssue?.shortSummary ?? String(localized: "Install the helper to enable battery management and system integrations.")
    }

    var bannerSymbol: String {
        if isRunning { return "checkmark.circle.fill" }
        switch lastIssue {
        case .spawnFailed, .recordDamaged: return "exclamationmark.octagon.fill"
        case .needsApproval: return "exclamationmark.triangle.fill"
        case .notFound: return "arrow.triangle.2.circlepath.circle.fill"
        case nil: return "xmark.circle.fill"
        }
    }

    var bannerColor: Color {
        if isRunning { return .green }
        switch lastIssue {
        case .spawnFailed, .recordDamaged: return .red
        case .needsApproval: return .yellow
        case .notFound: return .orange
        case nil: return .red
        }
    }

    private init() {
        let plistURL = Self.bundledPlistURL
        let plistExists = FileManager.default.fileExists(atPath: plistURL.path)
        helperLogger.info("[HelperManager] Initialized bundle=\(Bundle.main.bundlePath, privacy: .public) plist=\(plistURL.path, privacy: .public) exists=\(plistExists)")

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(updateStatus),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )

        let center = NotificationCenter.default
        connectionObservers = [
            center.addObserver(forName: .sapphireHelperConnectionLost, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.helperConnectionDidFail() }
            },
            center.addObserver(forName: .sapphireHelperConnectionRestored, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.helperConnectionDidRecover() }
            }
        ]

        Task { _ = await refreshStatus() }
    }

    deinit {
        connectionObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    private func helperConnectionDidFail() {
        consecutiveMissedPings = 3
        isRunning = false
        refreshIssue()
    }

    private func helperConnectionDidRecover() {
        consecutiveMissedPings = 0
        isRunning = true
        refreshIssue()
    }

    nonisolated static func copyResetCommand(to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(HelperLaunchReport.resetCommand, forType: .string)
    }

    nonisolated static func relaunchApp() {
        let path = Bundle.main.bundlePath.replacingOccurrences(of: "\"", with: "\\\"")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/zsh")
        task.arguments = ["-c", "sleep 0.7; /usr/bin/open -n \"\(path)\""]
        try? task.run()
        DispatchQueue.main.async {
            NSApplication.shared.terminate(nil)
        }
    }

    @objc func updateStatus() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.refreshStatus()
            if self.status == .enabled {
                self.checkIfRunning(force: false)
            }
        }
    }

    private func bundledPlistIsReadable() -> Bool {
        let url = Self.bundledPlistURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            helperLogger.error("[HelperManager] Bundled LaunchDaemon plist is missing at \(url.path, privacy: .public)")
            return false
        }
        guard let data = try? Data(contentsOf: url),
              (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) != nil else {
            helperLogger.error("[HelperManager] Bundled LaunchDaemon plist is not a readable property list at \(url.path, privacy: .public)")
            return false
        }
        return true
    }

    private func refreshStatus() async -> SMAppService.Status {
        guard bundledPlistIsReadable() else {
            applyStatus(.notFound)
            return .notFound
        }
        let newStatus = await Self.fetchDaemonStatus()
        applyStatus(newStatus)
        return newStatus
    }

    private func applyStatus(_ newStatus: SMAppService.Status) {
        if status != newStatus {
            helperLogger.info("[HelperManager] Status changed: \(String(describing: self.status)) -> \(String(describing: newStatus))")
            status = newStatus
        }
        refreshIssue()
    }

    nonisolated private static func fetchDaemonStatus() async -> SMAppService.Status {
        await Task.detached(priority: .utility) {
            SMAppService.daemon(plistName: sapphireHelperPlistName).status
        }.value
    }

    nonisolated private static func registerDaemon() async -> String? {
        await Task.detached(priority: .utility) {
            let service = SMAppService.daemon(plistName: sapphireHelperPlistName)
            do {
                try service.register()
                return nil
            } catch {
                let status = service.status
                if status == .enabled || status == .requiresApproval {
                    return nil
                }
                return error.localizedDescription
            }
        }.value
    }

    nonisolated private static func unregisterDaemon() async -> String? {
        await Task.detached(priority: .utility) { unregisterDaemonNow() }.value
    }

    @discardableResult
    nonisolated static func unregisterDaemonNow() -> String? {
        let service = SMAppService.daemon(plistName: sapphireHelperPlistName)
        do {
            try service.unregister()
            return nil
        } catch {
            let status = service.status
            if status == .notRegistered || status == .notFound {
                return nil
            }
            return error.localizedDescription
        }
    }

    nonisolated private static func launchReport() async -> String {
        await Task.detached(priority: .utility) {
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            process.arguments = ["print", "system/com.shariq.sapphireHelper"]
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                return ""
            }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        }.value
    }

    private func checkForDamagedRecord() async {
        guard status == .enabled, !isRunning else { return }
        recordIsDamaged = HelperLaunchReport.showsUnusableRecord(await Self.launchReport())
        helperLogger.info("[HelperManager] Helper still down after reinstall, damaged record=\(self.recordIsDamaged)")
        refreshIssue()
    }

    func checkIfRunning(force: Bool = false) {
        guard !isRegistering, !healthCheckInFlight else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastHealthCheck) >= healthCheckMinimumInterval else { return }
        healthCheckInFlight = true
        lastHealthCheck = now

        Task { @MainActor [weak self] in
            guard let self else { return }
            let running = await XPCClient.shared.ping(timeout: 2)
            self.healthCheckInFlight = false
            helperLogger.info("[HelperManager] Ping result: \(running ? "running" : "NOT running"), current status: \(String(describing: self.status))")
            self.applyPingResult(running)
        }
    }

    func reactivateHelper() {
        Task { await registerHelper(userInitiated: true, forceReinstall: true) }
    }

    func resetOwnBackgroundActivity() {
        guard !isResettingHelper else { return }
        Task { await performOwnBackgroundActivityReset() }
    }

    func beginInstallation() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let currentStatus = await self.refreshStatus()
            helperLogger.info("[HelperManager] beginInstallation status=\(String(describing: currentStatus))")
            _ = await self.registerHelper(userInitiated: true, forceReinstall: false)
        }
    }

    func installIfNeeded() {
        guard !OnboardingLaunchPolicy.shouldShowOnboarding else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let currentStatus = await self.refreshStatus()
            helperLogger.info("[HelperManager] installIfNeeded daemon=\(String(describing: currentStatus)) issue=\(self.lastIssue?.code ?? "none")")

            switch currentStatus {
            case .notFound:
                _ = await self.registerHelper(userInitiated: false, forceReinstall: true, presentsUI: false)
            case .notRegistered:
                _ = await self.registerHelper(userInitiated: false, forceReinstall: false, presentsUI: false)
            case .enabled:
                if await self.helperIsRunningAndCurrent() {
                    self.applyPingResult(true)
                    return
                }
                helperLogger.info("[HelperManager] Helper enabled but down or stale; rebuilding registration")
                _ = await self.registerHelper(userInitiated: false, forceReinstall: true, presentsUI: false)
            case .requiresApproval:
                self.refreshIssue()
            @unknown default:
                break
            }
        }
    }

    private func helperIsRunningAndCurrent() async -> Bool {
        XPCClient.shared.start(force: false)
        for attempt in 1...4 {
            if await XPCClient.shared.ping(timeout: 2) {
                let current = await helperProtocolVersionMatches()
                helperLogger.info("[HelperManager] Helper ping ok on attempt \(attempt), current=\(current)")
                return current
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        helperLogger.info("[HelperManager] Helper did not respond during startup reconciliation")
        return false
    }

    private func helperProtocolVersionMatches() async -> Bool {
        guard let running = await XPCClient.shared.helperProtocolVersion(timeout: 2) else {
            helperLogger.info("[HelperManager] Helper protocol version query failed")
            return false
        }
        helperLogger.info("[HelperManager] Helper protocol version: running=\(running) expected=\(SapphireHelperProtocolVersion)")
        return running == SapphireHelperProtocolVersion
    }

    func uninstall() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            XPCClient.shared.stop()
            if let errorDescription = await Self.unregisterDaemon() {
                helperLogger.error("[HelperManager] Helper unregistration failed: \(errorDescription)")
            } else {
                helperLogger.info("[HelperManager] Helper unregistration successful")
            }
            _ = await self.refreshStatus()
        }
    }

    private func performOwnBackgroundActivityReset() async {
        isResettingHelper = true
        isRegistering = true
        defer {
            isRegistering = false
            isResettingHelper = false
        }

        helperLogger.info("[HelperManager] Resetting helper via SMAppService unregister/register")
        XPCClient.shared.stop()

        if let errorDescription = await Self.unregisterDaemon() {
            helperLogger.error("[HelperManager] Helper unregister failed: \(errorDescription)")
        } else {
            helperLogger.info("[HelperManager] Unregistered privileged helper")
        }

        try? await Task.sleep(for: .milliseconds(800))
        _ = await submitRegistration()
        let newStatus = await refreshStatus()

        if newStatus == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
            return
        }

        if await pingUntilRunning() {
            helperLogger.info("[HelperManager] Helper recovered after SMAppService reset")
            return
        }

        await checkForDamagedRecord()
        if recordIsDamaged {
            presentIssue(.recordDamaged, force: true)
            return
        }

        helperLogger.info("[HelperManager] Helper still not running; relaunching Sapphire to rebuild BTM")
        HelperManager.relaunchApp()
    }

    @discardableResult
    private func registerHelper(userInitiated: Bool, forceReinstall: Bool, presentsUI: Bool = true) async -> Bool {
        if isRegistering { return false }
        if let last = lastRegisterAttempt, Date().timeIntervalSince(last) < registerCooldown, !userInitiated, !forceReinstall {
            return false
        }

        isRegistering = true
        lastRegisterAttempt = Date()
        defer { isRegistering = false }

        guard bundledPlistIsReadable() else {
            if presentsUI { presentIssue(.notFound, force: userInitiated) }
            return false
        }

        helperLogger.info("[HelperManager] register() status=\(String(describing: self.status)), bundle=\(Bundle.main.bundlePath, privacy: .public), forceReinstall=\(forceReinstall)")

        var didReinstall = forceReinstall
        if forceReinstall {
            _ = await reinstallHelper()
        } else {
            _ = await submitRegistration()
        }

        _ = await refreshStatus()
        refreshIssue()

        if status == .requiresApproval {
            if presentsUI {
                SMAppService.openSystemSettingsLoginItems()
                presentIssue(.needsApproval, force: true)
            }
            return false
        }

        if status == .notFound {
            if await pingUntilRunning() {
                return true
            }
            if presentsUI { presentIssue(.notFound, force: userInitiated) }
            return false
        }

        if await pingUntilRunning() {
            if await helperProtocolVersionMatches() {
                return true
            }
            helperLogger.info("[HelperManager] Running helper is an old build; reinstalling")
            _ = await reinstallHelper()
            didReinstall = true
            if await pingUntilRunning(), await helperProtocolVersionMatches() {
                return true
            }
        }

        if didReinstall {
            await checkForDamagedRecord()
        }
        refreshIssue()
        if presentsUI, let issue = lastIssue {
            presentIssue(issue, force: userInitiated || issue == .notFound)
        }
        return isRunning
    }

    private func submitRegistration() async -> Bool {
        if let errorDescription = await Self.registerDaemon() {
            helperLogger.error("[HelperManager] register() failed: \(errorDescription)")
            _ = await refreshStatus()
            return false
        }
        helperLogger.info("[HelperManager] register() returned success")
        return true
    }

    @discardableResult
    private func reinstallHelper() async -> Bool {
        helperLogger.info("[HelperManager] unregister() then register() to rebuild the SMAppService job")
        if let errorDescription = await Self.unregisterDaemon() {
            helperLogger.error("[HelperManager] unregister() failed: \(errorDescription)")
        } else {
            helperLogger.info("[HelperManager] unregister() succeeded")
        }

        XPCClient.shared.stop()
        try? await Task.sleep(for: .milliseconds(800))
        return await submitRegistration()
    }

    private func pingUntilRunning() async -> Bool {
        XPCClient.shared.start(force: true)
        try? await Task.sleep(for: .milliseconds(600))

        for attempt in 1...5 {
            let running = await XPCClient.shared.ping(timeout: 2)
            helperLogger.info("[HelperManager] Post-register ping \(attempt)/5: \(running ? "running" : "not running")")
            if running {
                applyPingResult(true)
                BatteryManager.shared.helperDidBecomeReachable()
                return true
            }
            XPCClient.shared.start(force: true)
            try? await Task.sleep(for: .milliseconds(700))
        }
        applyPingResult(false)
        return false
    }

    private func applyPingResult(_ running: Bool) {
        if running {
            consecutiveMissedPings = 0
            isRunning = true
        } else if isRunning {
            consecutiveMissedPings += 1
            if consecutiveMissedPings >= 3 {
                isRunning = false
            }
        } else {
            consecutiveMissedPings += 1
            isRunning = false
        }
        refreshIssue()
    }

    private func refreshIssue() {
        if isRunning || status != .enabled {
            recordIsDamaged = false
        }
        if isRunning {
            lastIssue = nil
            return
        }
        switch status {
        case .notFound:
            lastIssue = .notFound
        case .requiresApproval:
            lastIssue = .needsApproval
        case .enabled:
            lastIssue = recordIsDamaged ? .recordDamaged : .spawnFailed
        case .notRegistered:
            lastIssue = nil
        @unknown default:
            lastIssue = .notFound
        }
    }

    private func presentIssue(_ issue: HelperIssue, force: Bool) {
        if !force, presentedIssuesThisSession.contains(issue.code) { return }
        presentedIssuesThisSession.insert(issue.code)
        HelperAlertPresenter.present(issue)
    }
}

extension SMAppService.Status: CustomStringConvertible {
    public var description: String {
        switch self {
        case .notRegistered: return String(localized: "Not Registered")
        case .enabled: return String(localized: "Enabled")
        case .requiresApproval: return String(localized: "Requires Approval")
        case .notFound: return String(localized: "Not Found")
        @unknown default: return String(localized: "Unknown")
        }
    }
}