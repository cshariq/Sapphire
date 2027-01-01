import Foundation

enum TerminalPanelSize: String, Codable, CaseIterable, Identifiable {
    case compact
    case standard
    case large

    var id: String { rawValue }

    var contentSize: CGSize {
        switch self {
        case .compact: CGSize(width: 560, height: 290)
        case .standard: CGSize(width: 720, height: 370)
        case .large: CGSize(width: 920, height: 490)
        }
    }

    func contentSize(fitting screen: CGSize?) -> CGSize {
        let size = contentSize
        guard let screen, screen.width > 0, screen.height > 0 else { return size }
        return CGSize(
            width: min(size.width, max(360, screen.width - 120)),
            height: min(size.height, max(200, screen.height - 160))
        )
    }
}

enum TerminalConfiguration {
    static let fontSizeRange: ClosedRange<Double> = 9...20
    static let defaultFontSize: Double = 12

    static func base(shell: String?, launcher: String?, followsUserFiles: Bool) -> String {
        var lines = followsUserFiles ? [] : [
            "background = 000000",
            "foreground = ffffff",
            "background-opacity = 0",
        ]
        lines += [
            "window-padding-x = 10",
            "window-padding-y = 6",
            "copy-on-select = false",
            "clipboard-read = deny",
        ]
        if let shell, let launcher {
            lines.append("command = \(shellQuoted(launcher)) \(shellQuoted(shell))")
            lines.append("shell-integration = \(shellIntegration(for: shell))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func overrides(fontSize: Double, followsUserFiles: Bool) -> String {
        let clamped = min(max(fontSize, fontSizeRange.lowerBound), fontSizeRange.upperBound)
        var lines = [
            "font-size = \(Int(clamped.rounded()))",
            "confirm-close-surface = false",
            "clipboard-paste-protection = true",
        ]
        if followsUserFiles { lines.append("background-opacity = 1") }
        return lines.joined(separator: "\n") + "\n"
    }

    static func shellIntegration(for shell: String) -> String {
        switch (shell as NSString).lastPathComponent {
        case "zsh": "zsh"
        case "fish": "fish"
        default: "none"
        }
    }

    static func userFiles(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> [URL] {
        let configHome = environment["XDG_CONFIG_HOME"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
            ?? home.appendingPathComponent(".config")
        let folders = [
            configHome.appendingPathComponent("ghostty"),
            home.appendingPathComponent("Library/Application Support/com.mitchellh.ghostty"),
        ]
        return folders
            .flatMap { [$0.appendingPathComponent("config"), $0.appendingPathComponent("config.ghostty")] }
            .filter(exists)
    }

    static func languageName(for locale: Locale = .current, isInstalled: (String) -> Bool = isInstalledLocale) -> String {
        let language = locale.language.languageCode?.identifier ?? "en"
        let region = locale.region?.identifier ?? "US"
        let name = "\(language)_\(region).UTF-8"
        return isInstalled(name) ? name : "en_US.UTF-8"
    }

    static func isInstalledLocale(_ name: String) -> Bool {
        let everyCategory = LC_COLLATE_MASK | LC_CTYPE_MASK | LC_MESSAGES_MASK
            | LC_MONETARY_MASK | LC_NUMERIC_MASK | LC_TIME_MASK
        guard let locale = newlocale(everyCategory, name, nil) else { return false }
        freelocale(locale)
        return true
    }

    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func pastedText(fileURLs: [URL], text: String?) -> String? {
        if !fileURLs.isEmpty {
            return fileURLs.map { shellQuoted($0.path) }.joined(separator: " ")
        }
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    enum LinkAction: Equatable {
        case open(URL)
        case reveal(URL)
        case ignore
    }

    static func linkAction(for link: String) -> LinkAction {
        if link.hasPrefix("/") || link.hasPrefix("~") {
            return .reveal(URL(fileURLWithPath: (link as NSString).expandingTildeInPath))
        }
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased() else { return .ignore }
        switch scheme {
        case "http", "https", "mailto": return .open(url)
        case "file": return .reveal(url)
        default: return .ignore
        }
    }
}
