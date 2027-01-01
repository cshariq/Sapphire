import Foundation

enum ChargeLimitPolicy {
    static func awakeDecision(charge: Int, limit: Int, sailingEnabled: Bool, sailingLowerLimit: Int, isCharging: Bool) -> (shouldCharge: Bool, state: ManagementState) {
        guard limit < 100 else { return (true, .charging) }
        if charge >= limit { return (false, .inhibited) }
        if sailingEnabled && charge >= limit - sailingLowerLimit && !isCharging { return (false, .sailing) }
        return (true, .charging)
    }

    static func shouldInhibitForSleep(charge: Int, limit: Int, isCharging: Bool, stopChargingWhenSleeping: Bool) -> Bool {
        stopChargingWhenSleeping || (limit < 100 && (charge >= limit || isCharging))
    }

    static func usesNativeLimit(mode: ChargeControlMode, limit: Int, manualChargePaused: Bool) -> Bool {
        (mode == .adapter || mode == .unsupported)
            && !manualChargePaused
            && NativeChargeLimit.supportedRange.contains(limit)
            && limit < 100
    }

    static func displayedState(_ state: ManagementState, isCharging: Bool) -> ManagementState {
        state == .inhibited && isCharging ? .charging : state
    }

    static func leavesChargingToMacOS(mode: ChargeControlMode, limit: Int, shouldCharge: Bool, holdApplied: Bool) -> Bool {
        mode != .adapter && limit >= 100 && shouldCharge && !holdApplied
    }
}
