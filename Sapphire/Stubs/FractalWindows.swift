#if !SAPPHIRE_FULL_BUILD
import Foundation

enum SettingsPane: String, Sendable {
    case general
}

@MainActor enum FractalAppHooks {
    static func didFinishLaunching() {}
    static func bootstrapMainApp(openSettings: @escaping (SettingsPane?) -> Void) {}
    static func stopMainApp() {}
    static func willTerminate() {}
    @discardableResult static func handle(url: URL) -> Bool { false }
    static var isRunning: Bool { false }
}
#endif
