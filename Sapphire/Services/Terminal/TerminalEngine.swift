import AppKit
import Carbon.HIToolbox
import GhosttyKit
import os

@MainActor
final class TerminalEngine {
    static let shared = TerminalEngine()

    private(set) var app: ghostty_app_t?
    private var config: ghostty_config_t?
    private var observers: [NSObjectProtocol] = []

    nonisolated private static let log = Logger(subsystem: "com.cshariq.sapphire", category: "Terminal")
    private static var inheritedLanguage: String?

    static var shellLanguage: String { inheritedLanguage ?? TerminalConfiguration.languageName() }

    private static let isLibraryReady: Bool = {
        guard let resources = Bundle.main.privateFrameworksURL?
            .appendingPathComponent("GhosttyKit.framework/Resources/ghostty", isDirectory: true),
            FileManager.default.fileExists(atPath: resources.path) else {
            log.error("Terminal resources are missing from the app")
            return false
        }
        setenv("GHOSTTY_RESOURCES_DIR", resources.path, 1)
        if let language = getenv("LANG").map({ String(cString: $0) }), !language.isEmpty {
            inheritedLanguage = language
        } else {
            setenv("LANG", "en_US.UTF-8", 1)
        }
        let previousLocale = setlocale(LC_ALL, nil).map { String(cString: $0) }
        let result = ghostty_init(1, CommandLine.unsafeArgv)
        if let previousLocale { setlocale(LC_ALL, previousLocale) }
        guard result == GHOSTTY_SUCCESS else {
            log.error("ghostty_init failed: \(result, privacy: .public)")
            return false
        }
        return true
    }()

    private init() {}

    func start() -> Bool {
        if app != nil { return true }
        guard Self.isLibraryReady, let config = makeConfig() else { return false }
        var runtime = ghostty_runtime_config_s(
            userdata: nil,
            supports_selection_clipboard: false,
            wakeup_cb: { _ in DispatchQueue.main.async { TerminalEngine.shared.tick() } },
            action_cb: { _, target, action in TerminalEngine.perform(action, on: target) },
            read_clipboard_cb: { userdata, location, state, mimes, count, list in
                TerminalEngine.readClipboard(userdata, location: location, state: state, mimes: mimes, count: count, list: list)
            },
            confirm_read_clipboard_cb: { userdata, request, state, kind in
                TerminalEngine.confirmRead(userdata, request: request, state: state, kind: kind)
            },
            write_clipboard_cb: { userdata, location, contents, count, confirm in
                TerminalEngine.writeClipboard(userdata, location: location, contents: contents, count: count, confirm: confirm)
            },
            close_surface_cb: { userdata, _ in TerminalEngine.closeSurface(userdata) }
        )
        guard let app = ghostty_app_new(&runtime, config) else {
            ghostty_config_free(config)
            Self.log.error("ghostty_app_new failed")
            return false
        }
        self.app = app
        self.config = config
        ghostty_app_set_color_scheme(app, GHOSTTY_COLOR_SCHEME_DARK)
        ghostty_app_set_focus(app, NSApp.isActive)
        observe(NSApplication.didBecomeActiveNotification) { ghostty_app_set_focus($0, true) }
        observe(NSApplication.didResignActiveNotification) { ghostty_app_set_focus($0, false) }
        observe(NSTextInputContext.keyboardSelectionDidChangeNotification) { ghostty_app_keyboard_changed($0) }
        return true
    }

    func reloadConfiguration() {
        guard let app, let updated = makeConfig() else { return }
        ghostty_app_update_config(app, updated)
        if let config { ghostty_config_free(config) }
        config = updated
    }

    private func observe(_ name: Notification.Name, _ body: @escaping (ghostty_app_t) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if let app = TerminalEngine.shared.app { body(app) }
            }
        })
    }

    private func tick() {
        guard let app else { return }
        ghostty_app_tick(app)
    }

    private func makeConfig() -> ghostty_config_t? {
        guard let config = ghostty_config_new() else { return nil }
        let settings = SettingsModel.shared.settings
        let userFiles = settings.terminalUsesGhosttyConfig ? TerminalConfiguration.userFiles() : []
        load(
            TerminalConfiguration.base(
                shell: Self.loginShell,
                launcher: Self.launcherPath,
                followsUserFiles: !userFiles.isEmpty
            ),
            into: config
        )
        userFiles.forEach { ghostty_config_load_file(config, $0.path) }
        if !userFiles.isEmpty { ghostty_config_load_recursive_files(config) }
        load(
            TerminalConfiguration.overrides(fontSize: settings.terminalFontSize, followsUserFiles: !userFiles.isEmpty),
            into: config
        )
        ghostty_config_finalize(config)
        for index in 0..<ghostty_config_diagnostics_count(config) {
            guard let message = ghostty_config_get_diagnostic(config, index).message else { continue }
            Self.log.notice("Terminal config: \(String(cString: message), privacy: .public)")
        }
        return config
    }

    private func load(_ text: String, into config: ghostty_config_t) {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("sapphire-terminal-\(UUID().uuidString).conf")
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            try Data(text.utf8).write(to: file, options: .withoutOverwriting)
            ghostty_config_load_file(config, file.path)
        } catch {
            Self.log.error("Could not write terminal config: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static var loginShell: String? {
        guard let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell else { return nil }
        let path = String(cString: shell)
        return path.isEmpty ? nil : path
    }

    private static var launcherPath: String? {
        guard let url = Bundle.main.url(forResource: "sapphire-terminal-shell", withExtension: nil),
              FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return url.path
    }

    nonisolated private static func view(_ userdata: UnsafeMutableRawPointer?) -> TerminalSurfaceView? {
        userdata.map { Unmanaged<TerminalSurfaceView>.fromOpaque($0).takeUnretainedValue() }
    }

    nonisolated private static func perform(_ action: ghostty_action_s, on target: ghostty_target_s) -> Bool {
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated {
            var source: TerminalSurfaceView?
            if target.tag == GHOSTTY_TARGET_SURFACE, let surface = target.target.surface {
                source = view(ghostty_surface_userdata(surface))
            }
            return shared.handle(action, from: source)
        }
    }

    private func handle(_ action: ghostty_action_s, from view: TerminalSurfaceView?) -> Bool {
        let manager = NotchTerminalManager.shared
        switch action.tag {
        case GHOSTTY_ACTION_SET_TITLE:
            guard let title = action.action.set_title.title else { return false }
            view?.session?.updateTitle(String(cString: title))
        case GHOSTTY_ACTION_PWD:
            guard let path = action.action.pwd.pwd else { return false }
            view?.session?.directory = String(cString: path)
        case GHOSTTY_ACTION_CELL_SIZE:
            view?.cellSizeChanged(width: action.action.cell_size.width, height: action.action.cell_size.height)
        case GHOSTTY_ACTION_MOUSE_SHAPE:
            view?.setCursor(action.action.mouse_shape)
        case GHOSTTY_ACTION_MOUSE_VISIBILITY:
            NSCursor.setHiddenUntilMouseMoves(action.action.mouse_visibility == GHOSTTY_MOUSE_HIDDEN)
        case GHOSTTY_ACTION_OPEN_URL:
            openLink(action.action.open_url)
        case GHOSTTY_ACTION_NEW_TAB, GHOSTTY_ACTION_NEW_WINDOW:
            manager.newSession()
        case GHOSTTY_ACTION_CLOSE_TAB, GHOSTTY_ACTION_CLOSE_WINDOW:
            guard let session = view?.session else { return false }
            DispatchQueue.main.async { manager.close(session) }
        case GHOSTTY_ACTION_GOTO_TAB:
            manager.select(tab: Int(action.action.goto_tab.rawValue))
        case GHOSTTY_ACTION_SECURE_INPUT:
            view?.updateSecureInput(action.action.secure_input)
        case GHOSTTY_ACTION_RELOAD_CONFIG:
            reloadConfiguration()
        case GHOSTTY_ACTION_OPEN_CONFIG:
            (NSApp.delegate as? AppDelegate)?.openSettingsWindow()
        case GHOSTTY_ACTION_QUIT, GHOSTTY_ACTION_CLOSE_ALL_WINDOWS:
            return true
        default:
            return false
        }
        return true
    }

    private func openLink(_ link: ghostty_action_open_url_s) {
        guard let pointer = link.url else { return }
        let text = String(decoding: UnsafeRawBufferPointer(start: pointer, count: Int(link.len)), as: UTF8.self)
        switch TerminalConfiguration.linkAction(for: text) {
        case .open(let url): NSWorkspace.shared.open(url)
        case .reveal(let url): NSWorkspace.shared.activateFileViewerSelecting([url])
        case .ignore: break
        }
    }

    nonisolated private static func closeSurface(_ userdata: UnsafeMutableRawPointer?) {
        guard let view = view(userdata) else { return }
        DispatchQueue.main.async {
            if let session = view.session { NotchTerminalManager.shared.close(session) }
        }
    }

    nonisolated private static func readClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        location: ghostty_clipboard_e,
        state: UnsafeMutableRawPointer?,
        mimes: UnsafePointer<UnsafePointer<CChar>?>?,
        count: Int,
        list: Bool
    ) -> ghostty_clipboard_read_result_e {
        guard Thread.isMainThread, location == GHOSTTY_CLIPBOARD_STANDARD else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
        return MainActor.assumeIsolated {
            guard let surface = view(userdata)?.surface else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
            let pasteboard = NSPasteboard.general
            let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            let text = TerminalConfiguration.pastedText(fileURLs: files ?? [], text: pasteboard.string(forType: .string))
            let wantsText = (0..<count).contains { index in
                mimes?[index].map { String(cString: $0) } == "text/plain"
            }
            guard let text, wantsText || list else { return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE }
            complete(surface, text: wantsText ? text : nil, state: state, confirmed: false)
            return GHOSTTY_CLIPBOARD_READ_STARTED
        }
    }

    private static func complete(
        _ surface: ghostty_surface_t,
        text: String?,
        state: UnsafeMutableRawPointer?,
        confirmed: Bool
    ) {
        let bytes = Array((text ?? "").utf8CString)
        "text/plain".withCString { mime in
            bytes.withUnsafeBufferPointer { buffer in
                let contents = [ghostty_clipboard_content_s(mime: mime, data: buffer.baseAddress, len: buffer.count - 1)]
                let available: [UnsafePointer<CChar>?] = [mime]
                contents.withUnsafeBufferPointer { contents in
                    available.withUnsafeBufferPointer { available in
                        var response = ghostty_clipboard_complete_s(
                            contents: contents.baseAddress,
                            contents_len: text == nil ? 0 : contents.count,
                            available: available.baseAddress,
                            available_len: available.count,
                            confirmed: confirmed,
                            remember: false
                        )
                        ghostty_surface_complete_clipboard_request(surface, &response, state)
                    }
                }
            }
        }
    }

    nonisolated private static func plainText(_ contents: UnsafePointer<ghostty_clipboard_content_s>?, count: Int) -> String? {
        guard let contents else { return nil }
        for index in 0..<count {
            let entry = contents[index]
            guard let mime = entry.mime, String(cString: mime) == "text/plain", let data = entry.data else { continue }
            return String(decoding: UnsafeRawBufferPointer(start: data, count: entry.len), as: UTF8.self)
        }
        return nil
    }

    nonisolated private static func confirmRead(
        _ userdata: UnsafeMutableRawPointer?,
        request: UnsafePointer<ghostty_clipboard_confirm_s>?,
        state: UnsafeMutableRawPointer?,
        kind: ghostty_clipboard_request_e
    ) {
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated {
            guard let view = view(userdata), let surface = view.surface else { return }
            guard kind == GHOSTTY_CLIPBOARD_REQUEST_PASTE, let session = view.session, let request,
                  let text = plainText(request.pointee.contents, count: request.pointee.contents_len) else {
                ghostty_surface_deny_clipboard_request(surface, state)
                return
            }
            session.ask(.init(kind: .paste, text: text) { [weak view] isAllowed in
                guard let surface = view?.surface else { return }
                if isAllowed {
                    complete(surface, text: text, state: state, confirmed: true)
                } else {
                    ghostty_surface_deny_clipboard_request(surface, state)
                }
            })
        }
    }

    nonisolated private static func writeClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        location: ghostty_clipboard_e,
        contents: UnsafePointer<ghostty_clipboard_content_s>?,
        count: Int,
        confirm: Bool
    ) {
        guard location == GHOSTTY_CLIPBOARD_STANDARD, let text = plainText(contents, count: count) else { return }
        let write: @MainActor () -> Void = {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        let view = view(userdata)
        DispatchQueue.main.async {
            guard confirm else { return write() }
            view?.session?.ask(.init(kind: .copy, text: text) { if $0 { write() } })
        }
    }
}

@MainActor
enum TerminalSecureInput {
    private static var isEnabled = false

    static func set(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        let status = enabled ? EnableSecureEventInput() : DisableSecureEventInput()
        if status == noErr { isEnabled = enabled }
    }
}
