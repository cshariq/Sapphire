import Foundation
import ObjectiveC
import OSLog

private let nativeLimitLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Sapphire", category: "NativeChargeLimit")

enum NativeChargeLimit {
    static let supportedRange = 80...100

    private static let ownsKey = "sapphire.nativeChargeLimit.owned"
    private static let priorEnabledKey = "sapphire.nativeChargeLimit.priorEnabled"
    private static let priorLimitKey = "sapphire.nativeChargeLimit.priorLimit"

    private typealias ErrorPointer = AutoreleasingUnsafeMutablePointer<NSError?>?
    private typealias AllocFn = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
    private typealias InitFn = @convention(c) (AnyObject, Selector, NSString) -> Unmanaged<AnyObject>?
    private typealias BoolFn = @convention(c) (AnyObject, Selector) -> Bool
    private typealias EnabledFn = @convention(c) (AnyObject, Selector, ErrorPointer) -> UInt64
    private typealias ToggleFn = @convention(c) (AnyObject, Selector, ErrorPointer) -> Bool
    private typealias GetLimitFn = @convention(c) (AnyObject, Selector, ErrorPointer) -> UInt8
    private typealias SetLimitFn = @convention(c) (AnyObject, Selector, UInt8, ErrorPointer) -> Bool

    private static let queue = DispatchQueue(label: "com.shariq.sapphire.nativeChargeLimit")
    private static var client: AnyObject?
    private static var didAttemptLoad = false
    private static var rejectedLimit: Int?

    static var isSupported: Bool {
        get async { await run { supportedOnQueue() } }
    }

    static var isEnabled: Bool? {
        get async { await run { enabledOnQueue() } }
    }

    static var currentLimit: Int? {
        get async { await run { limitOnQueue() } }
    }

    static var sapphireOwnsLimit: Bool {
        UserDefaults.standard.bool(forKey: ownsKey)
    }

    @discardableResult
    static func apply(limit: Int) async -> Bool {
        await run { applyOnQueue(limit: limit) }
    }

    @discardableResult
    static func release() async -> Bool {
        await run { releaseOnQueue() }
    }

    private static func run<T>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async {
                loadClientIfNeeded()
                continuation.resume(returning: work())
            }
        }
    }

    private static func applyOnQueue(limit: Int) -> Bool {
        guard supportedOnQueue() else { return false }
        guard supportedRange.contains(limit) else { return false }
        if limit >= 100 { return releaseOnQueue() }
        if rejectedLimit == limit { return false }
        rejectedLimit = nil

        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: ownsKey) {
            defaults.set(enabledOnQueue() ?? false, forKey: priorEnabledKey)
            defaults.set(limitOnQueue() ?? 0, forKey: priorLimitKey)
            defaults.set(true, forKey: ownsKey)
        }

        if enabledOnQueue() == true, limitOnQueue() == limit { return true }

        guard setLimitOnQueue(limit), setEnabledOnQueue(true) else { return false }

        for attempt in 0..<5 {
            if limitOnQueue() == limit {
                nativeLimitLogger.info("[NativeChargeLimit] Applied native charge limit \(limit)%")
                return true
            }
            if attempt < 4 { Thread.sleep(forTimeInterval: 0.2) }
        }
        nativeLimitLogger.error("[NativeChargeLimit] setMCLLimit(\(limit)) reported success but the limit did not change")
        rejectedLimit = limit
        _ = releaseOnQueue()
        return false
    }

    private static func releaseOnQueue() -> Bool {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: ownsKey) else { return true }
        guard supportedOnQueue() else { return false }

        let priorEnabled = defaults.bool(forKey: priorEnabledKey)
        let priorLimit = defaults.integer(forKey: priorLimitKey)
        var ok = true
        if priorEnabled, supportedRange.contains(priorLimit) {
            ok = setLimitOnQueue(priorLimit) && setEnabledOnQueue(true)
        } else if priorEnabled {
            ok = setEnabledOnQueue(true)
        } else {
            ok = setEnabledOnQueue(false)
        }

        guard ok else { return false }
        defaults.set(false, forKey: ownsKey)
        defaults.removeObject(forKey: priorEnabledKey)
        defaults.removeObject(forKey: priorLimitKey)
        nativeLimitLogger.info("[NativeChargeLimit] Released native charge limit (restored user setting)")
        return true
    }

    private static func supportedOnQueue() -> Bool {
        guard let client, let fn: BoolFn = function(on: client, "isMCLSupported") else { return false }
        return fn(client, NSSelectorFromString("isMCLSupported"))
    }

    private static func enabledOnQueue() -> Bool? {
        guard let client, let fn: EnabledFn = function(on: client, "isMCLCurrentlyEnabled:") else { return nil }
        var error: NSError?
        let value = fn(client, NSSelectorFromString("isMCLCurrentlyEnabled:"), &error)
        if let error {
            nativeLimitLogger.error("[NativeChargeLimit] isMCLCurrentlyEnabled failed: \(error.localizedDescription)")
            return nil
        }
        return value != 0
    }

    private static func limitOnQueue() -> Int? {
        guard let client, let fn: GetLimitFn = function(on: client, "getMCLLimitWithError:") else { return nil }
        var error: NSError?
        let value = fn(client, NSSelectorFromString("getMCLLimitWithError:"), &error)
        if let error {
            nativeLimitLogger.error("[NativeChargeLimit] getMCLLimit failed: \(error.localizedDescription)")
            return nil
        }
        return Int(value)
    }

    private static func setLimitOnQueue(_ limit: Int) -> Bool {
        guard let client, let fn: SetLimitFn = function(on: client, "setMCLLimit:error:") else { return false }
        var error: NSError?
        let ok = fn(client, NSSelectorFromString("setMCLLimit:error:"), UInt8(clamping: limit), &error)
        if !ok {
            nativeLimitLogger.error("[NativeChargeLimit] setMCLLimit(\(limit)) failed: \(error?.localizedDescription ?? "unknown")")
        }
        return ok
    }

    private static func setEnabledOnQueue(_ enabled: Bool) -> Bool {
        let name = enabled ? "enableMCL:" : "disableMCL:"
        guard let client, let fn: ToggleFn = function(on: client, name) else { return false }
        var error: NSError?
        let ok = fn(client, NSSelectorFromString(name), &error)
        if !ok {
            nativeLimitLogger.error("[NativeChargeLimit] \(name) failed: \(error?.localizedDescription ?? "unknown")")
        }
        return ok
    }

    private static func function<T>(on client: AnyObject, _ selector: String) -> T? {
        guard let method = class_getInstanceMethod(object_getClass(client), NSSelectorFromString(selector)) else { return nil }
        return unsafeBitCast(method_getImplementation(method), to: T.self)
    }

    private static func loadClientIfNeeded() {
        guard !didAttemptLoad else { return }
        didAttemptLoad = true

        guard Bundle(path: "/System/Library/PrivateFrameworks/PowerUI.framework")?.load() == true,
              let cls = NSClassFromString("PowerUISmartChargeClient") as? NSObject.Type else {
            nativeLimitLogger.info("[NativeChargeLimit] PowerUISmartChargeClient unavailable")
            return
        }

        let initSel = NSSelectorFromString("initWithClientName:")
        let allocSel = NSSelectorFromString("alloc")
        guard let initMethod = class_getInstanceMethod(cls, initSel),
              let allocMethod = class_getClassMethod(cls, allocSel),
              let allocated = unsafeBitCast(method_getImplementation(allocMethod), to: AllocFn.self)(cls, allocSel)?.takeRetainedValue() else {
            nativeLimitLogger.info("[NativeChargeLimit] alloc/initWithClientName: unavailable")
            return
        }
        _ = Unmanaged.passRetained(allocated)

        let initFn = unsafeBitCast(method_getImplementation(initMethod), to: InitFn.self)
        client = initFn(allocated, initSel, "Sapphire")?.takeRetainedValue()
    }
}
