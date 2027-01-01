import AppKit
import ApplicationServices
import Combine
import SwiftUI

@MainActor
final class SystemPromptFaceIDManager {
    static let shared = SystemPromptFaceIDManager()

    private static let agents: [String: String] = [
        "com.apple.SecurityAgent": "/System/Library/Frameworks/Security.framework/",
        "com.apple.LocalAuthentication.UIAgent": "/System/Library/Frameworks/LocalAuthentication.framework/",
    ]
    private static let pollInterval: TimeInterval = 0.25
    private static let firstPollInterval: TimeInterval = 0.05
    private static let windowGracePeriod: TimeInterval = 2
    private static let maxSessionLength: TimeInterval = 120

    private final class Session {
        let pid: pid_t
        let app: AXUIElement
        let startedAt = Date()
        var target: PasswordTarget?
        var window: AXUIElement?
        var handled = false
        var isFaceScanning = false
        var isTouchPrompting = false
        var matched = false
        var isFilling = false
        var isScanning: Bool { isFaceScanning || isTouchPrompting }
        var confirmListener: UnlockConfirmKeyListener?

        init(pid: pid_t) {
            self.pid = pid
            self.app = AXUIElementCreateApplication(pid)
        }
    }

    private struct Prompt {
        let window: AXUIElement
        let frame: CGRect
        let passwordField: AXUIElement?
        let usePasswordButton: AXUIElement?
        let userName: String?
        let offersTouchID: Bool
    }

    private var settingsCancellable: AnyCancellable?
    private var activationObserver: NSObjectProtocol?
    private var pollTimer: Timer?
    private var session: Session?
    private let badge = FaceIDPromptBadge()
    private let typer = SecurePasswordTyper()

    private init() {}

    func start() {
        guard settingsCancellable == nil else { return }
        settingsCancellable = SettingsModel.shared.$settings
            .map(\.faceIDSystemPromptsEnabled)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in
                enabled ? self?.beginWatching() : self?.stopWatching()
            }
    }

    private var settings: Settings { SettingsModel.shared.current }

    private func beginWatching() {
        guard activationObserver == nil else { return }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { if let app { self?.applicationDidActivate(app) } }
        }
        if let front = NSWorkspace.shared.frontmostApplication { applicationDidActivate(front) }
    }

    private func stopWatching() {
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
        endSession()
    }

    private func applicationDidActivate(_ app: NSRunningApplication) {
        guard Self.isPromptAgent(app) else { return }
        if SystemTouchID.shared.isPrompting || SecureSettingsGate.isPrompting,
           app.bundleIdentifier == "com.apple.LocalAuthentication.UIAgent" { return }
        if let session, session.pid == app.processIdentifier { return }
        endSession()
        session = Session(pid: app.processIdentifier)
        schedulePolling(every: Self.firstPollInterval)
        tick()
    }

    private func schedulePolling(every interval: TimeInterval) {
        guard pollTimer?.timeInterval != interval else { return }
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private static func isPromptAgent(_ app: NSRunningApplication) -> Bool {
        guard let bundleID = app.bundleIdentifier, let folder = agents[bundleID],
              let path = app.executableURL?.resolvingSymlinksInPath().path else { return false }
        return path.hasPrefix(folder)
    }

    private func endSession() {
        typer.cancel()
        pollTimer?.invalidate()
        pollTimer = nil
        if let session { stopScanning(session) }
        session?.confirmListener?.stop()
        session = nil
        badge.hide()
    }

    private func tick() {
        guard let session else { return }
        guard let app = NSRunningApplication(processIdentifier: session.pid), !app.isTerminated,
              Date().timeIntervalSince(session.startedAt) < Self.maxSessionLength else {
            return endSession()
        }
        guard let prompt = readPrompt(session) else {
            if session.window != nil || Date().timeIntervalSince(session.startedAt) > Self.windowGracePeriod {
                endSession()
            }
            return
        }
        schedulePolling(every: Self.pollInterval)

        if let current = session.window, CFEqual(current, prompt.window) {
            badge.follow(promptFrame: prompt.frame)
        } else {
            typer.cancel()
            stopScanning(session)
            session.confirmListener?.stop()
            session.confirmListener = nil
            session.window = prompt.window
            session.handled = false
            session.matched = false
            session.isFilling = false
            badge.hide()
        }

        guard !session.handled, !session.isScanning, !session.isFilling else { return }
        beginAuthentication(for: prompt, in: session)
    }

    private func stopScanning(_ session: Session) {
        if session.isFaceScanning {
            session.isFaceScanning = false
            AuthenticationManager.shared.cancelFaceIDForSystemPrompt()
        }
        if session.isTouchPrompting {
            session.isTouchPrompting = false
            SystemTouchID.shared.cancel()
        }
    }

    private enum Method { case faceID, touchID }

    private func beginAuthentication(for prompt: Prompt, in session: Session) {
        session.handled = true
        guard prompt.passwordField != nil || prompt.usePasswordButton != nil else { return }
        if let userName = prompt.userName, !Self.isCurrentUser(userName) {
            print("[SystemPromptFaceID] Prompt asks for another user's password; leaving it alone.")
            return
        }
        if prompt.offersTouchID, prompt.passwordField == nil, settings.preferSystemTouchID {
            print("[SystemPromptFaceID] The prompt offers Touch ID itself; letting macOS handle it.")
            return
        }
        guard AXIsProcessTrusted() else {
            print("[SystemPromptFaceID] Accessibility isn't allowed; can't read or fill the prompt.")
            return
        }
        let method = settings.passwordPromptAuthMethod
        let window = prompt.window
        if method.usesFaceID {
            session.isFaceScanning = AuthenticationManager.shared.startFaceIDForSystemPrompt { [weak self] result in
                Task { @MainActor in
                    self?.methodFinished(.faceID, success: result == .success, cancelled: result == .cancelled, window: window)
                }
            }
        }
        if method.usesTouchID, !prompt.offersTouchID {
            session.isTouchPrompting = SystemTouchID.shared.authenticate(
                reason: String(localized: "fill in your password")
            ) { [weak self] success in
                self?.methodFinished(.touchID, success: success, cancelled: false, window: window)
            }
        }
        guard session.isScanning else {
            print("[SystemPromptFaceID] Neither Face ID nor Touch ID is available right now.")
            return
        }
        let state: FaceIDPromptBadge.State = session.isFaceScanning && session.isTouchPrompting ? .faceOrTouchID
            : session.isFaceScanning ? .scanning : .touchID
        badge.show(state, promptFrame: prompt.frame)
        if session.target == nil { session.target = Self.verifiedTarget(pid: session.pid) }
    }

    private func methodFinished(_ method: Method, success: Bool, cancelled: Bool, window: AXUIElement) {
        guard let session, let current = session.window, CFEqual(current, window) else { return }
        switch method {
        case .faceID: session.isFaceScanning = false
        case .touchID: session.isTouchPrompting = false
        }
        guard !session.matched else { return }
        if success {
            session.matched = true
            stopScanning(session)
            session.isFilling = true
            badge.update(.recognized)
            let confirm = method == .faceID && settings.faceIDRequireKeyForPrompts
            Task { await fillPassword(in: session, window: window, confirmWithKey: confirm) }
            return
        }
        guard !session.isScanning else { return }
        if cancelled {
            badge.hide()
        } else {
            badge.update(.notRecognized)
            badge.hide(after: 2)
        }
    }

    private func fillPassword(in session: Session, window: AXUIElement, confirmWithKey requireKey: Bool) async {
        defer { session.isFilling = false }
        @MainActor func stillCurrent() -> Bool {
            self.session === session && session.window.map { CFEqual($0, window) } == true
        }

        guard stillCurrent(), var prompt = readPrompt(session), CFEqual(prompt.window, window) else { return }

        if prompt.passwordField == nil, let button = prompt.usePasswordButton {
            AXUIElementPerformAction(button, kAXPressAction as CFString)
            for _ in 0..<80 {
                try? await Task.sleep(for: .milliseconds(25))
                guard stillCurrent() else { return }
                if let next = readPrompt(session), CFEqual(next.window, window), next.passwordField != nil {
                    prompt = next
                    break
                }
            }
        }
        guard let field = prompt.passwordField else {
            return failFill("The prompt has no password field.")
        }

        if !isTyping(into: session.pid) {
            AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            NSRunningApplication(processIdentifier: session.pid)?.activate()
            for _ in 0..<30 where !isTyping(into: session.pid) {
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        guard stillCurrent(), isTyping(into: session.pid) else {
            return failFill("The password field doesn't have keyboard focus.")
        }

        guard await typePassword(into: session, submit: !requireKey, stillCurrent: stillCurrent) else { return }
        guard requireKey else {
            badge.update(.recognized)
            badge.hide(after: 1.2)
            return
        }
        try? await Task.sleep(for: .milliseconds(800))
        guard stillCurrent() else { return }
        armConfirmKey(in: session, window: window)
    }

    private func typePassword(into session: Session, submit: Bool, stillCurrent: @MainActor () -> Bool) async -> Bool {
        guard let target = session.target ?? Self.verifiedTarget(pid: session.pid) else {
            failFill("The prompt's process couldn't be verified.")
            return false
        }
        guard let password = AuthenticationManager.shared.loadLoginPassword() else {
            failFill("No saved password.")
            return false
        }
        let outcome = await typer.type(password, into: target, clearing: password.count + 32, submit: submit) {
            stillCurrent() && !LockScreenSession.isLocked && SystemProcessVerifier.isRunning(target)
                && self.isTyping(into: target.pid)
        }
        guard outcome == .finished else {
            if stillCurrent() { failFill("Focus left the prompt while typing.") }
            return false
        }
        return true
    }

    private static func verifiedTarget(pid: pid_t) -> PasswordTarget? {
        for (identifier, folder) in agents {
            if let target = SystemProcessVerifier.target(pid: pid, identifier: identifier, folder: folder) { return target }
        }
        return nil
    }

    private func armConfirmKey(in session: Session, window: AXUIElement) {
        badge.update(.pressReturn)
        let listener = UnlockConfirmKeyListener(accept: settings.faceIDConfirmKey) { [weak self] isReturn in
            Task { @MainActor in self?.confirmKeyPressed(isReturn: isReturn, session: session, window: window) }
        }
        guard listener.start() else { return badge.hide(after: 8) }
        session.confirmListener = listener
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak session, weak self] in
            guard let session, let listener = session.confirmListener else { return }
            listener.stop()
            session.confirmListener = nil
            self?.badge.hide()
        }
    }

    private func confirmKeyPressed(isReturn: Bool, session: Session, window: AXUIElement) {
        guard session.confirmListener != nil else { return }
        session.confirmListener = nil
        @MainActor func stillCurrent() -> Bool {
            self.session === session && session.window.map { CFEqual($0, window) } == true
        }
        guard stillCurrent() else { return }
        if isReturn {
            badge.update(.recognized)
            badge.hide(after: 1.2)
            return
        }
        guard isTyping(into: session.pid) else {
            return failFill("The password field doesn't have keyboard focus.")
        }
        session.isFilling = true
        Task {
            defer { session.isFilling = false }
            guard await typePassword(into: session, submit: true, stillCurrent: stillCurrent) else { return }
            badge.update(.recognized)
            badge.hide(after: 1.2)
        }
    }

    private func failFill(_ reason: String) {
        print("[SystemPromptFaceID] Not filled: \(reason)")
        badge.update(.typeYourself)
        badge.hide(after: 3)
    }

    private func isTyping(into pid: pid_t) -> Bool {
        let systemWide = AXUIElementCreateSystemWide()
        guard let focused: AXUIElement = Self.value(systemWide, kAXFocusedUIElementAttribute) else { return false }
        var focusedPID: pid_t = 0
        guard AXUIElementGetPid(focused, &focusedPID) == .success, focusedPID == pid else { return false }
        return (Self.value(focused, kAXSubroleAttribute) as String?) == (kAXSecureTextFieldSubrole as String)
    }

    private func readPrompt(_ session: Session) -> Prompt? {
        guard let windows: [AXUIElement] = Self.value(session.app, kAXWindowsAttribute) else { return nil }
        for window in windows {
            var passwordField: AXUIElement?
            var usePasswordButton: AXUIElement?
            var userName: String?
            var offersTouchID = false
            Self.walk(window, depth: 0) { element in
                let role: String? = Self.value(element, kAXRoleAttribute)
                let subrole: String? = Self.value(element, kAXSubroleAttribute)
                if role == kAXImageRole as String || role == kAXStaticTextRole as String {
                    let identifier: String? = Self.value(element, "AXIdentifier")
                    let text: String? = Self.value(element, kAXDescriptionAttribute) ?? Self.value(element, kAXValueAttribute)
                    if identifier?.lowercased() == "touchid" || text?.contains("Touch ID") == true { offersTouchID = true }
                }
                if subrole == kAXSecureTextFieldSubrole as String {
                    if passwordField == nil { passwordField = element }
                } else if role == kAXTextFieldRole as String {
                    if userName == nil { userName = Self.value(element, kAXValueAttribute) }
                } else if role == kAXButtonRole as String {
                    let label: String? = Self.value(element, kAXDescriptionAttribute) ?? Self.value(element, kAXTitleAttribute)
                    if Self.isUsePasswordLabel(label) { usePasswordButton = element }
                }
            }
            guard passwordField != nil || usePasswordButton != nil else { continue }
            guard let position: AXValue = Self.value(window, kAXPositionAttribute),
                  let size: AXValue = Self.value(window, kAXSizeAttribute) else { continue }
            var origin = CGPoint.zero, extent = CGSize.zero
            AXValueGetValue(position, .cgPoint, &origin)
            AXValueGetValue(size, .cgSize, &extent)
            return Prompt(window: window, frame: CGRect(origin: origin, size: extent),
                          passwordField: passwordField, usePasswordButton: usePasswordButton, userName: userName,
                          offersTouchID: offersTouchID)
        }
        return nil
    }

    private static func walk(_ element: AXUIElement, depth: Int, _ visit: (AXUIElement) -> Void) {
        guard depth < 10 else { return }
        visit(element)
        for child in (value(element, kAXChildrenAttribute) as [AXUIElement]?) ?? [] {
            walk(child, depth: depth + 1, visit)
        }
    }

    private static func value<T>(_ element: AXUIElement, _ attribute: String) -> T? {
        var raw: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success else { return nil }
        return raw as? T
    }

    private static let usePasswordLabels: Set<String> = {
        var labels: Set<String> = ["Use Password…", "Use Password..."]
        let bundlePath = "/System/Library/Frameworks/LocalAuthentication.framework/Support/coreautha.bundle"
        if let bundle = Bundle(path: bundlePath) {
            for key in ["USE_PASSWORD", "USE_PASSWORD_BUTTON", "Use Password…"] {
                let localized = bundle.localizedString(forKey: key, value: nil, table: nil)
                if localized != key { labels.insert(localized) }
            }
        }
        return labels
    }()

    private static func isUsePasswordLabel(_ label: String?) -> Bool {
        guard let label = label?.trimmingCharacters(in: .whitespaces), !label.isEmpty else { return false }
        return usePasswordLabels.contains(label) || label.hasPrefix("Use Password")
    }

    private static func isCurrentUser(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return [NSUserName(), NSFullUserName()].contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
    }
}

@MainActor
final class FaceIDPromptStatus: ObservableObject {
    static let shared = FaceIDPromptStatus()

    @Published private(set) var state: FaceIDPromptBadge.State?
    @Published private(set) var showsFace = false
    private var owner: ObjectIdentifier?
    private lazy var expansion = FaceUnlockExpansion { [weak self] expanded in self?.showsFace = expanded }

    private init() {}

    func set(_ state: FaceIDPromptBadge.State, by badge: FaceIDPromptBadge) {
        owner = ObjectIdentifier(badge)
        if self.state != state { self.state = state }
        expansion.update(state == .recognized ? .recognized : state.facePhase ?? .hidden)
    }

    func clear(by badge: FaceIDPromptBadge) {
        guard owner == ObjectIdentifier(badge) else { return }
        owner = nil
        state = nil
        expansion.update(.hidden)
    }
}

@MainActor
final class FaceIDPromptBadge {
    enum State: Equatable {
        case scanning, touchID, faceOrTouchID, recognized, pressReturn, notRecognized, typeYourself

        var symbol: String {
            switch self {
            case .scanning, .faceOrTouchID: "faceid"
            case .touchID: "touchid"
            case .recognized: "checkmark.circle.fill"
            case .pressReturn: "return"
            case .notRecognized: "xmark.circle.fill"
            case .typeYourself: "keyboard"
            }
        }

        var facePhase: FaceUnlockPhase? {
            switch self {
            case .scanning, .faceOrTouchID: .scanning
            case .recognized: .unlocked
            case .pressReturn: .awaitingKey
            case .notRecognized: .rejected
            case .touchID, .typeYourself: nil
            }
        }

        var tint: Color {
            switch self {
            case .scanning, .touchID, .faceOrTouchID: .white
            case .recognized, .pressReturn: .green
            case .notRecognized: .red
            case .typeYourself: .orange
            }
        }

        var text: String {
            switch self {
            case .scanning: String(localized: "Looking for your face…")
            case .touchID: String(localized: "Use Touch ID to fill in your password")
            case .faceOrTouchID: String(localized: "Look at your Mac or use Touch ID")
            case .recognized: String(localized: "Face ID recognized you")
            case .pressReturn: String(localized: "Press \(SettingsModel.shared.current.faceIDConfirmKey.keyNames) to continue")
            case .notRecognized: String(localized: "Face not recognized")
            case .typeYourself: String(localized: "Type your password")
            }
        }

        var shortText: String {
            switch self {
            case .scanning: String(localized: "Face ID")
            case .touchID: String(localized: "Touch ID")
            case .faceOrTouchID: String(localized: "Face or Touch ID")
            case .recognized: String(localized: "Recognized")
            case .pressReturn: SettingsModel.shared.current.faceIDConfirmKey.keyNames
            case .notRecognized: String(localized: "Not recognized")
            case .typeYourself: String(localized: "Use password")
            }
        }
    }

    private final class Model: ObservableObject {
        @Published var state: State = .scanning
        @Published var detail: String?
    }

    private struct BadgeView: View {
        @ObservedObject var model: Model

        var body: some View {
            HStack(spacing: 8) {
                FaceIDPromptIcon(state: model.state)
                Text(model.state.text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .fixedSize()
                if let detail = model.detail {
                    Text(detail)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(Capsule().fill(.black.opacity(0.85)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
            .animation(.easeInOut(duration: 0.2), value: model.state.text)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private static let size = CGSize(width: 520, height: 40)
    private let model = Model()
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private var isShowing = false

    private var display: FaceIDStatusDisplay { SettingsModel.shared.current.faceIDStatusDisplay }

    func show(_ state: State, promptFrame: CGRect?) {
        hideWork?.cancel()
        model.state = state
        if promptFrame != nil { model.detail = nil }
        present()
        if let promptFrame { follow(promptFrame: promptFrame) }
    }

    func showAtTop(_ state: State, detail: String?) {
        hideWork?.cancel()
        model.state = state
        model.detail = detail
        present()
        guard let panel, panel.isVisible else { return }
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main {
            let area = screen.visibleFrame
            panel.setFrameOrigin(CGPoint(x: area.midX - Self.size.width / 2, y: area.maxY - Self.size.height - 10))
        }
    }

    func update(_ state: State) {
        hideWork?.cancel()
        model.state = state
        if isShowing { present() }
    }

    func follow(promptFrame: CGRect) {
        guard let panel, panel.isVisible, let primary = NSScreen.screens.first else { return }
        let promptTop = primary.frame.maxY - promptFrame.minY
        let origin = CGPoint(x: promptFrame.midX - Self.size.width / 2, y: promptTop + 8)
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
    }

    func hide(after delay: TimeInterval = 0) {
        hideWork?.cancel()
        guard delay > 0 else { return dismiss() }
        let work = DispatchWorkItem { [weak self] in self?.dismiss() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func present() {
        isShowing = true
        let display = display
        if display.showsPopup {
            (panel ?? makePanel()).orderFrontRegardless()
        } else {
            panel?.orderOut(nil)
        }
        if display.showsNotch {
            FaceIDPromptStatus.shared.set(model.state, by: self)
        } else {
            FaceIDPromptStatus.shared.clear(by: self)
        }
    }

    private func dismiss() {
        isShowing = false
        panel?.orderOut(nil)
        FaceIDPromptStatus.shared.clear(by: self)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: Self.size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: BadgeView(model: model))
        self.panel = panel
        return panel
    }
}
