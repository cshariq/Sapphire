import Foundation
import LocalAuthentication

@MainActor
final class SystemTouchID {
    static let shared = SystemTouchID()

    private(set) var isPrompting = false
    private var context: LAContext?

    private init() {}

    nonisolated static var isAvailable: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    enum Outcome: Equatable {
        case success
        case userCancelled
        case failed
    }

    func authenticate(reason: String, completion: @escaping (Bool) -> Void) -> Bool {
        authenticate(reason: reason) { (outcome: Outcome) in completion(outcome == .success) }
    }

    func authenticate(reason: String, outcome completion: @escaping (Outcome) -> Void) -> Bool {
        guard !isPrompting else { return false }
        let context = LAContext()
        context.localizedFallbackTitle = ""
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return false }
        self.context = context
        isPrompting = true
        context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { success, error in
            let code = (error as? LAError)?.code
            Task { @MainActor in
                guard self.context === context else { return }
                self.context = nil
                self.isPrompting = false
                if success {
                    completion(.success)
                } else if code == .userCancel || code == .userFallback {
                    completion(.userCancelled)
                } else {
                    completion(.failed)
                }
            }
        }
        return true
    }

    func cancel() {
        context?.invalidate()
    }
}
