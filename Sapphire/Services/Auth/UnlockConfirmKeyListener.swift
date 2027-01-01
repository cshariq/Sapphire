import Carbon.HIToolbox
import CoreGraphics
import Foundation
import IOKit.hid

final class UnlockConfirmKeyListener {
    private static let returnKeyCodes: [CGKeyCode] = [
        CGKeyCode(kVK_Return),
        CGKeyCode(kVK_ANSI_KeypadEnter),
    ]
    private static let pollInterval: DispatchTimeInterval = .milliseconds(8)

    private let onConfirm: (_ isReturn: Bool) -> Void
    private let accept: FaceIDConfirmKey
    private var lastReturnSeen: CFAbsoluteTime = 0
    private var pollTimer: DispatchSourceTimer?
    private var hasFired = false
    private var returnDown = Set<CGKeyCode>()
    private var heldAtStart = Set<CGKeyCode>()
    private var lastKeyDownAge: CFTimeInterval = 0

    static var hasPermission: Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    @discardableResult
    static func requestPermission() -> Bool {
        IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    init(accept: FaceIDConfirmKey = .either, onConfirm: @escaping (_ isReturn: Bool) -> Void) {
        self.accept = accept
        self.onConfirm = onConfirm
    }

    deinit { stop() }

    @discardableResult
    func start() -> Bool {
        guard pollTimer == nil else { return true }
        guard Self.hasPermission else { return false }
        hasFired = false
        returnDown.removeAll()
        heldAtStart = Set(Self.returnKeyCodes.filter { CGEventSource.keyState(.hidSystemState, key: $0) })
        lastKeyDownAge = Self.keyDownAge()

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + Self.pollInterval, repeating: Self.pollInterval, leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.poll() }
        pollTimer = timer
        timer.resume()
        return true
    }

    func stop() {
        pollTimer?.cancel()
        pollTimer = nil
        returnDown.removeAll()
        heldAtStart.removeAll()
    }

    private static func keyDownAge() -> CFTimeInterval {
        CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)
    }

    private func poll() {
        guard !hasFired else { return }

        let now = CFAbsoluteTimeGetCurrent()
        for key in Self.returnKeyCodes {
            if CGEventSource.keyState(.hidSystemState, key: key) {
                lastReturnSeen = now
                if !heldAtStart.contains(key) { returnDown.insert(key) }
            } else {
                heldAtStart.remove(key)
                if returnDown.remove(key) != nil, accept.acceptsReturn { return fire(isReturn: true) }
            }
        }

        let age = Self.keyDownAge()
        defer { lastKeyDownAge = age }
        if age < lastKeyDownAge, accept.acceptsSpace, now - lastReturnSeen > 0.7 { fire(isReturn: false) }
    }

    private func fire(isReturn: Bool) {
        guard !hasFired else { return }
        hasFired = true
        stop()
        onConfirm(isReturn)
    }
}
