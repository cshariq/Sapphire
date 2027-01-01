import AppKit
import Combine
import Darwin
import IOKit.hid

final class SudoFaceIDServer: @unchecked Sendable {
    static let shared = SudoFaceIDServer()

    static var socketPath: String {
        let home = getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return home + "/Library/Application Support/Sapphire/faceid-sudo.sock"
    }

    private static let requestTimeout: TimeInterval = 3
    private static let scanTimeout: TimeInterval = 12
    private static let touchIDTimeout: TimeInterval = 40
    private static let confirmTimeout: TimeInterval = 30

    private let ioQueue = DispatchQueue(label: "com.cshariq.sapphire.sudo-faceid")
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var settingsCancellable: AnyCancellable?

    private init() {}

    @MainActor
    func start() {
        guard settingsCancellable == nil else { return }
        SudoAuthController.shared.adoptBothDefaultOnce()
        SudoAuthController.shared.repairIfOutdated()
        settingsCancellable = SettingsModel.shared.$settings
            .map(\.faceIDSudoEnabled)
            .removeDuplicates()
            .sink { [weak self] enabled in
                guard let self else { return }
                self.ioQueue.async { enabled ? self.listen() : self.stopListening() }
            }
    }

    private func listen() {
        guard listenFD < 0 else { return }
        let path = Self.socketPath
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true)
        unlink(path)

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < capacity else {
            print("[SudoFaceID] Socket path too long: \(path)")
            return
        }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: path.utf8)
            buffer[path.utf8.count] = 0
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, Darwin.listen(fd, 4) == 0 else {
            print("[SudoFaceID] Couldn't listen on \(path): \(String(cString: strerror(errno)))")
            close(fd)
            return
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        source.setEventHandler { [weak self] in self?.acceptPending() }
        source.setCancelHandler { close(fd) }
        source.resume()
        listenFD = fd
        acceptSource = source
    }

    private func stopListening() {
        guard listenFD >= 0 else { return }
        acceptSource?.cancel()
        acceptSource = nil
        listenFD = -1
        unlink(Self.socketPath)
    }

    private func acceptPending() {
        while true {
            let client = accept(listenFD, nil, nil)
            guard client >= 0 else { return }
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.serve(client)
                close(client)
            }
        }
    }

    private func serve(_ fd: Int32) {
        guard Self.peerIsSudo(fd) else {
            print("[SudoFaceID] Refused a connection that isn't sudo running as root.")
            return
        }
        guard let request = readRequest(fd) else { return }

        let scan = waitForScan(request, fd: fd)
        switch scan {
        case .match(.touchID):
            send(fd, "OK")
            Self.mainAsync { SudoFaceIDCoordinator.shared.finish(.recognized) }
            return
        case .match(.faceID):
            break
        case .refused(let reason):
            send(fd, "NO \(reason)")
            return
        case .clientGone:
            return
        }

        if !onMain({ SettingsModel.shared.current.faceIDRequireKeyForSudo }) {
            send(fd, "OK")
            Self.mainAsync { SudoFaceIDCoordinator.shared.finish(.recognized) }
            return
        }

        let confirmKey = onMain { SettingsModel.shared.current.faceIDConfirmKey }
        let listener = onMain { () -> PhysicalConfirmKeyListener? in
            let listener = PhysicalConfirmKeyListener(accept: confirmKey)
            return listener.start() ? listener : nil
        }
        guard let listener else {
            Self.mainAsync { SudoFaceIDCoordinator.shared.finish(.typeYourself) }
            send(fd, "NO allow Input Monitoring for Sapphire to confirm sudo with \(confirmKey.keyNames).")
            return
        }
        defer { onMain { listener.stop() } }

        Self.mainAsync { SudoFaceIDCoordinator.shared.awaitReturn() }
        send(fd, "MATCH \(confirmKey.wireName)")
        let answer = readLine(fd, timeout: Self.confirmTimeout)
        guard answer == "CONFIRM" else {
            Self.mainAsync { SudoFaceIDCoordinator.shared.finish(nil) }
            return
        }
        let confirmedAt = CFAbsoluteTimeGetCurrent()
        var pressed = false
        for _ in 0..<10 {
            pressed = onMain { listener.lastKeyTime.map { $0 > confirmedAt - 1 } ?? false }
            if pressed { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        if pressed {
            send(fd, "OK")
            Self.mainAsync { SudoFaceIDCoordinator.shared.finish(.recognized) }
        } else {
            print("[SudoFaceID] sudo got Return or Space, but no keyboard pressed it; refusing.")
            send(fd, "NO the key didn't come from a keyboard.")
            Self.mainAsync { SudoFaceIDCoordinator.shared.finish(.typeYourself) }
        }
    }

    private enum ScanResult {
        case match(SudoMatchMethod)
        case refused(String)
        case clientGone
    }

    private struct Request {
        var command: String
        var touchID: Bool
    }

    private final class ResultBox: @unchecked Sendable {
        var result: SudoScanOutcome?
    }

    private func waitForScan(_ request: Request, fd: Int32) -> ScanResult {
        let done = DispatchSemaphore(value: 0)
        let box = ResultBox()
        let started = onMain {
            SudoFaceIDCoordinator.shared.beginScan(
                command: request.command,
                faceTimeout: Self.scanTimeout,
                overallTimeout: request.touchID ? Self.touchIDTimeout : Self.scanTimeout,
                touchID: request.touchID
            ) { result in
                box.result = result
                done.signal()
            }
        }
        if let refusal = started { return .refused(refusal) }

        while done.wait(timeout: .now() + 0.2) == .timedOut {
            if Self.peerHungUp(fd) {
                onMain { SudoFaceIDCoordinator.shared.cancelScan() }
                done.wait()
                return .clientGone
            }
        }
        switch box.result {
        case .match(let method): return .match(method)
        case .refused(let reason): return .refused(reason)
        case nil: return .refused("stopped.")
        }
    }

    private func readRequest(_ fd: Int32) -> Request? {
        guard readLine(fd, timeout: Self.requestTimeout) == "SAPPHIRE-SUDO 1" else { return nil }
        var request = Request(command: "", touchID: false)
        while let line = readLine(fd, timeout: Self.requestTimeout) {
            if line == "end" { return request }
            if line.hasPrefix("command ") { request.command = String(line.dropFirst("command ".count)) }
            if line == "touchid 1" { request.touchID = SystemTouchID.isAvailable }
        }
        return nil
    }

    private func readLine(_ fd: Int32, timeout: TimeInterval) -> String? {
        var bytes: [UInt8] = []
        let deadline = Date().addingTimeInterval(timeout)
        while bytes.count < 2048 {
            let remaining = Int32(max(0, deadline.timeIntervalSinceNow) * 1000)
            guard remaining > 0 else { return nil }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, remaining)
            if ready < 0, errno == EINTR { continue }
            guard ready > 0 else { return nil }
            var byte: UInt8 = 0
            let n = read(fd, &byte, 1)
            guard n == 1 else { return nil }
            if byte == UInt8(ascii: "\n") { return String(decoding: bytes, as: UTF8.self) }
            bytes.append(byte)
        }
        return nil
    }

    private func send(_ fd: Int32, _ line: String) {
        let data = Array((line + "\n").utf8)
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }

    private func onMain<T>(_ body: @MainActor () -> T) -> T {
        DispatchQueue.main.sync { MainActor.assumeIsolated(body) }
    }

    private static func mainAsync(_ body: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated(body) }
    }

    private static func peerHungUp(_ fd: Int32) -> Bool {
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&pfd, 1, 0) > 0 else { return false }
        if pfd.revents & Int16(POLLHUP | POLLERR) != 0 { return true }
        var byte: UInt8 = 0
        return recv(fd, &byte, 1, MSG_PEEK) <= 0
    }

    private static func peerIsSudo(_ fd: Int32) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == 0 else { return false }
        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0, pid > 0 else { return false }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
        return String(cString: buffer) == "/usr/bin/sudo"
    }
}

@MainActor
final class SudoFaceIDCoordinator {
    static let shared = SudoFaceIDCoordinator()

    private let badge = FaceIDPromptBadge()
    private var completion: ((SudoScanOutcome) -> Void)?
    private var timeout: DispatchWorkItem?
    private var faceTimeout: DispatchWorkItem?
    private var timedOut = false
    private var isBusy = false
    private var faceScanning = false
    private var touchPrompting = false

    fileprivate func beginScan(command: String, faceTimeout faceSeconds: TimeInterval, overallTimeout: TimeInterval,
                               touchID: Bool, completion: @escaping (SudoScanOutcome) -> Void) -> String? {
        guard !isBusy else { return "busy with another request." }
        faceScanning = AuthenticationManager.shared.startFaceIDForSystemPrompt { [weak self] result in
            Task { @MainActor in self?.faceFinished(result) }
        }
        touchPrompting = touchID && SystemTouchID.shared.authenticate(
            reason: String(localized: "run “\(Self.display(command))” with sudo")
        ) { [weak self] outcome in
            self?.touchFinished(outcome)
        }
        guard faceScanning || touchPrompting else {
            return touchID ? "neither Face ID nor Touch ID is available right now." : "Face ID isn't available right now."
        }
        isBusy = true
        self.completion = completion
        timedOut = false
        badge.showAtTop(faceScanning && touchPrompting ? .faceOrTouchID : faceScanning ? .scanning : .touchID,
                        detail: Self.display(command))
        if faceScanning, touchPrompting {
            let work = DispatchWorkItem {
                AuthenticationManager.shared.cancelFaceIDForSystemPrompt()
            }
            self.faceTimeout = work
            DispatchQueue.main.asyncAfter(deadline: .now() + faceSeconds, execute: work)
        }
        let work = DispatchWorkItem { [weak self] in
            self?.timedOut = true
            self?.stopScanning()
        }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + overallTimeout, execute: work)
        return nil
    }

    fileprivate func cancelScan() {
        stopScanning()
    }

    private func stopScanning() {
        if faceScanning { AuthenticationManager.shared.cancelFaceIDForSystemPrompt() }
        if touchPrompting { SystemTouchID.shared.cancel() }
    }

    private func faceFinished(_ result: FaceIDAuthResult) {
        faceScanning = false
        faceTimeout?.cancel()
        faceTimeout = nil
        guard completion != nil else { return }
        if result == .success { return resolve(.match(.faceID)) }
        if touchPrompting, !timedOut {
            badge.update(.touchID)
            return
        }
        fail(cancelled: result == .cancelled && !timedOut)
    }

    private func touchFinished(_ outcome: SystemTouchID.Outcome) {
        touchPrompting = false
        guard completion != nil else { return }
        switch outcome {
        case .success:
            resolve(.match(.touchID))
        case .userCancelled:
            fail(cancelled: true)
        case .failed:
            if faceScanning, !timedOut {
                badge.update(.scanning)
                return
            }
            fail(cancelled: false)
        }
    }

    private func resolve(_ outcome: SudoScanOutcome) {
        timeout?.cancel()
        timeout = nil
        faceTimeout?.cancel()
        faceTimeout = nil
        guard let completion else { return }
        self.completion = nil
        stopScanning()
        completion(outcome)
    }

    private func fail(cancelled: Bool) {
        resolve(.refused(cancelled ? "cancelled." : "not recognized."))
        finish(cancelled ? nil : .notRecognized)
    }

    func awaitReturn() {
        badge.update(.pressReturn)
    }

    func finish(_ state: FaceIDPromptBadge.State?) {
        isBusy = false
        guard let state else { return badge.hide() }
        badge.update(state)
        badge.hide(after: state == .recognized ? 1.2 : 2.5)
    }

    private static func display(_ command: String) -> String {
        command.count > 80 ? String(command.prefix(80)) + "…" : command
    }
}

fileprivate enum SudoMatchMethod {
    case faceID
    case touchID
}

fileprivate enum SudoScanOutcome {
    case match(SudoMatchMethod)
    case refused(String)
}

final class PhysicalConfirmKeyListener {
    private let usages: [Int]
    private var manager: IOHIDManager?

    init(accept: FaceIDConfirmKey) {
        var usages: [Int] = []
        if accept.acceptsReturn { usages += [kHIDUsage_KeyboardReturnOrEnter, kHIDUsage_KeypadEnter] }
        if accept.acceptsSpace { usages.append(kHIDUsage_KeyboardSpacebar) }
        self.usages = usages
    }

    private(set) var lastKeyTime: CFAbsoluteTime?

    func start() -> Bool {
        guard IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted else { return false }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [
            kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
            kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard,
        ] as CFDictionary)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterInputValueCallback(manager, { context, _, _, value in
            let element = IOHIDValueGetElement(value)
            guard IOHIDElementGetUsagePage(element) == kHIDPage_KeyboardOrKeypad,
                  let context else { return }
            let listener = Unmanaged<PhysicalConfirmKeyListener>.fromOpaque(context).takeUnretainedValue()
            guard listener.usages.contains(Int(IOHIDElementGetUsage(element))) else { return }
            listener.lastKeyTime = CFAbsoluteTimeGetCurrent()
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            return false
        }
        self.manager = manager
        return true
    }

    func stop() {
        guard let manager else { return }
        IOHIDManagerRegisterInputValueCallback(manager, nil, nil)
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = nil
    }
}

enum SudoFaceIDInstaller {
    static let modulePath = "/Library/Sapphire/pam_sapphire_faceid.so"
    static let pamConfigPath = "/etc/pam.d/sudo_local"
    private static let pamLine = "auth       sufficient     \(modulePath)"
    private static let pamLineWithTouchID = "\(pamLine) touchid"

    enum Status: Equatable {
        case notInstalled
        case installed
        case outdated
    }

    static var hasFullDiskAccess: Bool {
        FileManager.default.isReadableFile(atPath: "/Library/Application Support/com.apple.TCC/TCC.db")
    }

    static var bundledModuleURL: URL? {
        Bundle.main.url(forResource: "pam_sapphire_faceid", withExtension: "so")
    }

    private static var activeLines: [Substring] {
        let config = (try? String(contentsOfFile: pamConfigPath, encoding: .utf8)) ?? ""
        return config.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
    }

    private static var sapphireLine: Substring? {
        activeLines.first { $0.contains("pam_sapphire_faceid") }
    }

    private static var hasSystemTouchIDLine: Bool {
        activeLines.contains { $0.contains("pam_tid.so") }
    }

    private static var sapphireLineAddsTouchID: Bool {
        sapphireLine?.split(whereSeparator: \.isWhitespace).contains("touchid") ?? false
    }

    static var status: Status {
        guard sapphireLine != nil, let installed = FileManager.default.contents(atPath: modulePath) else { return .notInstalled }
        if hasSystemTouchIDLine { return .outdated }
        guard let bundled = bundledModuleURL.flatMap({ try? Data(contentsOf: $0) }) else { return .installed }
        return installed == bundled ? .installed : .outdated
    }

    private static let touchIDLine = "auth       sufficient     pam_tid.so"

    static var isTouchIDEnabled: Bool {
        hasSystemTouchIDLine || sapphireLineAddsTouchID
    }

    static var currentMethod: BiometricAuthMethod? {
        switch (status != .notInstalled, isTouchIDEnabled) {
        case (true, true): .both
        case (true, false): .faceID
        case (false, true): .touchID
        case (false, false): nil
        }
    }

    @MainActor
    static func setMethod(_ method: BiometricAuthMethod?, completion: @escaping (String?) -> Void) {
        configure(faceID: method?.usesFaceID ?? false, touchID: method?.usesTouchID ?? false, completion: completion)
    }

    @MainActor
    private static func configure(faceID: Bool, touchID: Bool, completion: @escaping (String?) -> Void) {
        var lines: [String] = []
        var steps = ["set -e", "umask 022"]
        if faceID {
            guard let source = bundledModuleURL?.path else { return completion(String(localized: "The sudo module is missing from this build.")) }
            steps += [
                "mkdir -p /Library/Sapphire",
                "chown root:wheel /Library/Sapphire",
                "chmod 755 /Library/Sapphire",
                "install -m 444 -o root -g wheel \(shellQuoted(source)) \(modulePath)",
            ]
            lines.append(touchID ? pamLineWithTouchID : pamLine)
        } else if touchID {
            lines.append(touchIDLine)
        }
        let printLines = lines.map { "printf '%s\\n' \(shellQuoted($0))" }.joined(separator: "; ")
        steps += [
            "touch \(pamConfigPath)",
            "tmp=$(mktemp)",
            "{ \(printLines.isEmpty ? ":" : printLines); grep -v -e pam_sapphire_faceid -e pam_tid.so \(pamConfigPath) || true; } > \"$tmp\"",
            "install -m 444 -o root -g wheel \"$tmp\" \(pamConfigPath)",
            "rm -f \"$tmp\"",
        ]
        if !faceID {
            steps += ["rm -f \(modulePath)", "rmdir /Library/Sapphire 2>/dev/null || true"]
        }
        runAsAdministrator(steps.joined(separator: "\n"), completion: completion)
    }

    static let skipEnvironmentKey = "SAPPHIRE_SUDO_FACEID_SKIP"

    @MainActor
    private static func runAsAdministrator(_ script: String, completion: @escaping (String?) -> Void) {
        guard var password = AuthenticationManager.shared.withSavedLoginPassword({ units in
            Data(String(decoding: units, as: UTF16.self).utf8)
        }) else {
            return completion(String(localized: "Save your login password in Sapphire's Face ID settings first."))
        }
        defer { password.resetBytes(in: 0..<password.count) }
        password.append(0x0A)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        process.arguments = ["-S", "-k", "-p", "", "/bin/sh", "-c", script]
        var environment = ProcessInfo.processInfo.environment
        environment[skipEnvironmentKey] = "1"
        process.environment = environment
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = output
        process.terminationHandler = { process in
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let failure: String?
            if process.terminationStatus == 0 {
                failure = nil
            } else if text.contains("incorrect password") || text.contains("no password was provided") {
                failure = String(localized: "sudo didn't accept the login password saved in Sapphire. Save your current password again, then retry.")
            } else if text.contains("not in the sudoers") || text.contains("not allowed to run sudo") {
                failure = String(localized: "Your account isn't an administrator, so it can't change sudo's settings.")
            } else {
                failure = text.isEmpty ? String(localized: "sudo exited with \(process.terminationStatus).") : text
            }
            if let failure { NSLog("[SudoFaceID] Administrator script failed: %@", failure) } else { NSLog("[SudoFaceID] Administrator script finished") }
            DispatchQueue.main.async { completion(failure) }
        }
        do {
            try process.run()
            input.fileHandleForWriting.write(password)
            try? input.fileHandleForWriting.close()
        } catch {
            completion(error.localizedDescription)
        }
    }

    private static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
