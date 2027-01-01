import AppKit
import CoreGraphics
import Darwin
import Security

@_silgen_name("CGSessionCopyCurrentDictionary")
private func CGSessionCopyCurrentDictionary() -> CFDictionary?

final class PasswordBuffer {
    private var units: [UInt16]

    init?(units: [UInt16]) {
        guard !units.isEmpty else { return nil }
        self.units = units
    }

    init?(utf8 data: Data) {
        var decoded: [UInt16] = []
        decoded.reserveCapacity(data.count)
        let failed = transcode(data.makeIterator(), from: UTF8.self, to: UTF16.self, stoppingOnError: true) {
            decoded.append($0)
        }
        guard !failed, !decoded.isEmpty else {
            Self.zero(&decoded)
            return nil
        }
        units = decoded
    }

    deinit { wipe() }

    var count: Int { units.count }
    var isWiped: Bool { units.isEmpty }

    func keystroke(at index: Int) -> [UInt16]? {
        guard units.indices.contains(index) else { return nil }
        if UTF16.isLeadSurrogate(units[index]), index + 1 < units.count, UTF16.isTrailSurrogate(units[index + 1]) {
            return [units[index], units[index + 1]]
        }
        return [units[index]]
    }

    func wipe() {
        Self.zero(&units)
        units.removeAll()
    }

    static func zero(_ values: inout [UInt16]) {
        values.withUnsafeMutableBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            _ = memset_s(base, bytes.count, 0, bytes.count)
        }
    }
}

enum PasswordKeystroke: Equatable {
    case deleteBackward
    case text([UInt16])
    case submit
}

struct PasswordTarget: Equatable {
    let pid: pid_t
    let startedAt: UInt64

    fileprivate init(verifiedPID pid: pid_t, startedAt: UInt64) {
        self.pid = pid
        self.startedAt = startedAt
    }

    #if DEBUG
    static func unverifiedForTesting(pid: pid_t, startedAt: UInt64) -> PasswordTarget {
        PasswordTarget(verifiedPID: pid, startedAt: startedAt)
    }
    #endif
}

@MainActor
protocol PasswordKeystrokeSink: AnyObject {
    func send(_ keystroke: PasswordKeystroke, to target: PasswordTarget) -> Bool
}

@MainActor
final class ProcessKeystrokeSink: PasswordKeystrokeSink {
    private lazy var source = CGEventSource(stateID: .privateState)

    func send(_ keystroke: PasswordKeystroke, to target: PasswordTarget) -> Bool {
        guard target.pid > 0, SystemProcessVerifier.isRunning(target), let source else { return false }
        let code: CGKeyCode
        var text: [UInt16] = []
        switch keystroke {
        case .deleteBackward: code = 51
        case .text(let units): (code, text) = (0, units)
        case .submit: code = 36
        }
        defer { PasswordBuffer.zero(&text) }
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else { return false }
        down.flags = []
        up.flags = []
        if !text.isEmpty { down.keyboardSetUnicodeString(stringLength: text.count, unicodeString: &text) }
        down.postToPid(target.pid)
        up.postToPid(target.pid)
        return true
    }
}

@MainActor
final class SecurePasswordTyper {
    enum Outcome: Equatable {
        case finished
        case cancelled
        case targetLost
    }

    private let sink: PasswordKeystrokeSink
    private let keysPerPause: Int
    private let pause: @MainActor () async -> Void
    private var password: PasswordBuffer?
    private var run = 0

    init(sink: PasswordKeystrokeSink? = nil, keysPerPause: Int = 8, pause: (@MainActor () async -> Void)? = nil) {
        self.sink = sink ?? ProcessKeystrokeSink()
        self.keysPerPause = max(1, keysPerPause)
        self.pause = pause ?? { await Task.yield() }
    }

    var isTyping: Bool { password != nil }

    func cancel() {
        run += 1
        password?.wipe()
        password = nil
    }

    func type(_ password: PasswordBuffer, into target: PasswordTarget, clearing: Int, submit: Bool,
              isTargetValid: @MainActor () -> Bool) async -> Outcome {
        cancel()
        let current = run
        self.password = password
        defer {
            password.wipe()
            if run == current { self.password = nil }
        }

        @MainActor func send(_ keystroke: PasswordKeystroke) -> Outcome? {
            guard run == current, !Task.isCancelled else { return .cancelled }
            guard isTargetValid() else { return .targetLost }
            guard run == current else { return .cancelled }
            return sink.send(keystroke, to: target) ? nil : .targetLost
        }

        var sent = 0
        for _ in 0..<clearing {
            if let stopped = send(.deleteBackward) { return stopped }
            sent += 1
            if sent.isMultiple(of: keysPerPause) { await pause() }
        }
        var index = 0
        while run == current, let units = password.keystroke(at: index) {
            if let stopped = send(.text(units)) { return stopped }
            index += units.count
            sent += 1
            if sent.isMultiple(of: keysPerPause) { await pause() }
        }
        guard run == current else { return .cancelled }
        guard submit else { return .finished }
        if !sent.isMultiple(of: keysPerPause) { await pause() }
        return send(.submit) ?? .finished
    }
}

enum SystemProcessVerifier {
    static func target(pid: pid_t, identifier: String, folder: String) -> PasswordTarget? {
        guard pid > 0, let startedAt = startTime(of: pid),
              let path = executablePath(of: pid), path.hasPrefix(folder),
              isSignedByApple(pid: pid, identifier: identifier),
              startTime(of: pid) == startedAt else { return nil }
        return PasswordTarget(verifiedPID: pid, startedAt: startedAt)
    }

    static func isRunning(_ target: PasswordTarget) -> Bool {
        startTime(of: target.pid) == target.startedAt
    }

    private static func startTime(of pid: pid_t) -> UInt64? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var query: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&query, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        let started = info.kp_proc.p_un.__p_starttime
        return UInt64(started.tv_sec) * 1_000_000 + UInt64(started.tv_usec)
    }

    private static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    private static func isSignedByApple(pid: pid_t, identifier: String) -> Bool {
        var code: SecCode?
        var requirement: SecRequirement?
        let attributes = [kSecGuestAttributePid: pid] as CFDictionary
        let text = "identifier \"\(identifier)\" and anchor apple" as CFString
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(text, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}

enum LockScreenSession {
    static func isLocked(_ session: [String: Any]?, userID: uid_t) -> Bool {
        guard let session,
              session["CGSSessionScreenIsLocked"] as? Bool == true,
              session["kCGSSessionOnConsoleKey"] as? Bool == true,
              (session["kCGSSessionUserIDKey"] as? NSNumber)?.uint32Value == userID else { return false }
        return true
    }

    static func lockWindowOwners(in windows: [[String: Any]], minimumLayer: Int) -> Set<pid_t> {
        Set(windows.compactMap { info in
            guard info[kCGWindowOwnerName as String] as? String == "loginwindow",
                  let layer = info[kCGWindowLayer as String] as? Int, layer >= minimumLayer,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { return nil }
            return pid
        })
    }

    static var isLocked: Bool {
        isLocked(CGSessionCopyCurrentDictionary() as? [String: Any], userID: getuid())
    }
}

@MainActor
protocol LockScreenEnvironment: AnyObject {
    func isSessionLocked() -> Bool
    func lockScreenTarget() -> PasswordTarget?
}

@MainActor
final class LiveLockScreenEnvironment: LockScreenEnvironment {
    private var verified: PasswordTarget?

    func isSessionLocked() -> Bool { LockScreenSession.isLocked }

    func lockScreenTarget() -> PasswordTarget? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        let owners = LockScreenSession.lockWindowOwners(
            in: windows, minimumLayer: Int(CGWindowLevelForKey(.screenSaverWindow)))
        guard owners.count == 1, let pid = owners.first else { return nil }
        if let verified, verified.pid == pid, SystemProcessVerifier.isRunning(verified) { return verified }
        verified = SystemProcessVerifier.target(
            pid: pid, identifier: "com.apple.loginwindow", folder: "/System/Library/CoreServices/loginwindow.app/")
        return verified
    }
}

@MainActor
final class LockScreenPasswordEntry {
    enum Outcome: Equatable {
        case submitted
        case notLocked
        case noLockScreen
        case noPassword
        case interrupted
        case cancelled
    }

    private let environment: LockScreenEnvironment
    private let typer: SecurePasswordTyper

    init(environment: LockScreenEnvironment? = nil, typer: SecurePasswordTyper? = nil) {
        self.environment = environment ?? LiveLockScreenEnvironment()
        self.typer = typer ?? SecurePasswordTyper()
    }

    var isSessionLocked: Bool { environment.isSessionLocked() }
    var isTyping: Bool { typer.isTyping }

    func cancel() { typer.cancel() }

    func prepare() { _ = environment.lockScreenTarget() }

    func enter(clearing: Int, isWanted: @escaping @MainActor () -> Bool = { true },
               password: @MainActor () -> PasswordBuffer?) async -> Outcome {
        guard isWanted() else { return .cancelled }
        guard environment.isSessionLocked() else { return .notLocked }
        guard let target = environment.lockScreenTarget() else { return .noLockScreen }
        guard let password = password() else { return .noPassword }
        let environment = environment
        let outcome = await typer.type(password, into: target, clearing: clearing, submit: true) {
            isWanted() && environment.isSessionLocked() && environment.lockScreenTarget() == target
        }
        switch outcome {
        case .finished: return .submitted
        case .cancelled: return .cancelled
        case .targetLost: return .interrupted
        }
    }
}
