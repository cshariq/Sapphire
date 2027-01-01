import AppKit
import Combine

extension Notification.Name {
    static let sapphireToggleTerminal = Notification.Name("sapphireToggleTerminal")
}

struct TerminalConfirmation: Identifiable {
    enum Kind { case paste, copy }

    let id = UUID()
    let kind: Kind
    let text: String
    let resolve: @MainActor (Bool) -> Void
}

@MainActor
final class TerminalSession: ObservableObject, Identifiable {
    let id = UUID()
    @Published private(set) var title: String?
    @Published private(set) var confirmation: TerminalConfirmation?
    var directory: String?

    private(set) lazy var view = TerminalSurfaceView(session: self)

    init(directory: String?) {
        self.directory = directory
    }

    func updateTitle(_ title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = trimmed.isEmpty ? nil : trimmed
    }

    func ask(_ request: TerminalConfirmation) {
        confirmation?.resolve(false)
        confirmation = request
    }

    func answer(_ isAllowed: Bool) {
        let request = confirmation
        confirmation = nil
        request?.resolve(isAllowed)
        view.takeKeyboardFocus()
    }

    func close() {
        confirmation = nil
        view.close()
    }
}

@MainActor
final class NotchTerminalManager: ObservableObject {
    static let shared = NotchTerminalManager()
    static let maximumSessions = 6

    @Published private(set) var sessions: [TerminalSession] = []
    @Published private(set) var selectedID: UUID?
    @Published private(set) var isLocked = false
    @Published private(set) var isUnavailable = false

    private struct EngineSettings: Equatable {
        var fontSize: Double
        var usesGhosttyConfig: Bool

        init(_ settings: Settings) {
            fontSize = settings.terminalFontSize
            usesGhosttyConfig = settings.terminalUsesGhosttyConfig
        }
    }

    private var cancellables = Set<AnyCancellable>()
    private weak var presentingWindow: NSWindow?

    private init() {
        SettingsModel.shared.changes(of: EngineSettings.init)
            .debounce(for: .seconds(0.3), scheduler: DispatchQueue.main)
            .sink { _ in TerminalEngine.shared.reloadConfiguration() }
            .store(in: &cancellables)
    }

    var selected: TerminalSession? { sessions.first { $0.id == selectedID } }

    func start() {
        KeyboardShortcutManager.shared.registerExternalShortcutProvider(.init(
            shortcuts: { settings in
                guard settings.terminalIconEnabled, !settings.terminalShortcut.key.isEmpty,
                      settings.terminalShortcut.significantModifiers.rawValue != 0 else { return [] }
                return [.init(identifier: ShortcutIdentifier.terminal, shortcut: settings.terminalShortcut) {
                    NotificationCenter.default.post(name: .sapphireToggleTerminal, object: nil)
                }]
            },
            reportUnavailable: { _ in }
        ), named: "terminal")
    }

    func prepare() {
        isLocked = Self.isSessionLocked || (NSApp.delegate as? AppDelegate)?.isScreenLocked == true
        guard !isLocked else { return }
        if sessions.isEmpty { newSession() }
    }

    func setPresented(_ isPresented: Bool, in window: NSWindow?) {
        if isPresented {
            presentingWindow = window
            if let view = selected?.view, view.window === window { view.takeKeyboardFocus() }
        } else if presentingWindow === window {
            presentingWindow = nil
            (NSApp.delegate as? AppDelegate)?.revertNotchWindowFocus(window)
        }
    }

    func isPresented(in window: NSWindow?) -> Bool {
        window != nil && presentingWindow === window
    }

    func newSession() {
        guard !isLocked, sessions.count < Self.maximumSessions else { return }
        guard TerminalEngine.shared.start() else {
            isUnavailable = true
            return
        }
        isUnavailable = false
        let session = TerminalSession(directory: selected?.directory)
        sessions.append(session)
        selectedID = session.id
    }

    func select(_ session: TerminalSession) {
        guard sessions.contains(where: { $0.id == session.id }) else { return }
        selectedID = session.id
    }

    func select(tab: Int) {
        guard let index = Self.tabIndex(for: tab, selected: sessions.firstIndex { $0.id == selectedID }, count: sessions.count) else { return }
        selectedID = sessions[index].id
    }

    nonisolated static func tabIndex(for request: Int, selected: Int?, count: Int) -> Int? {
        guard count > 0 else { return nil }
        let current = selected ?? 0
        switch request {
        case -1: return (current - 1 + count) % count
        case -2: return (current + 1) % count
        case -3: return count - 1
        case 1...: return min(request, count) - 1
        default: return nil
        }
    }

    func close(_ session: TerminalSession) {
        guard let index = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        sessions.remove(at: index)
        if selectedID == session.id {
            selectedID = sessions.isEmpty ? nil : sessions[min(index, sessions.count - 1)].id
        }
        session.close()
    }

    func screenLockChanged(_ locked: Bool) {
        isLocked = locked
        if locked { TerminalSecureInput.set(false) }
    }

    func shutdown() {
        let closing = sessions
        sessions = []
        selectedID = nil
        closing.forEach { $0.close() }
    }

    private static var isSessionLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session["CGSSessionScreenIsLocked"] as? Bool == true
    }
}
