import Foundation
import LocalAuthentication

@MainActor
enum SecureSettingsGate {
    private static let gracePeriod: TimeInterval = 120
    private static var lastApproval: Date?

    private(set) static var isPrompting = false

    static var isWithinGracePeriod: Bool {
        lastApproval.map { Date().timeIntervalSince($0) < gracePeriod } ?? false
    }

    static func authorize(_ reason: String, then change: @escaping @MainActor () -> Void) {
        if isWithinGracePeriod { return change() }
        guard !isPrompting else { return }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            print("[SecureSettingsGate] Can't ask for authentication: \(error?.localizedDescription ?? "unknown")")
            return change()
        }
        isPrompting = true
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, _ in
            Task { @MainActor in
                isPrompting = false
                guard success else { return }
                lastApproval = Date()
                change()
            }
        }
    }
}
