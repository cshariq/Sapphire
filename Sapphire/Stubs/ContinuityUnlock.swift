#if !SAPPHIRE_FULL_BUILD
import Combine
import Foundation

@MainActor
final class ContinuityUnlockController: ObservableObject {
    static let shared = ContinuityUnlockController()

    enum Proximity: Equatable {
        case unknown, near, between, far
    }

    enum Phase: Equatable {
        case off
        case idle
        case waitingForPhone
        case waitingForApproval
        case declined
        case ready
        case unlocking
        case unlocked(TimeInterval)
    }

    @Published private(set) var proximity: Proximity = .unknown
    @Published private(set) var filteredRSSI: Double?
    @Published private(set) var phase: Phase = .off
    @Published private(set) var isCalibrating = false
    @Published private(set) var lastRSSI: Int?

    var peerID: String? { nil }
    var isActive: Bool { false }
    var isLinked: Bool { false }

    func start() {}
    func setPreviewing(_ on: Bool) {}
    func startCalibration() {}
}
#endif
