import AppKit
import Carbon.HIToolbox
import GhosttyKit
import os

enum TerminalKeyboardFocus {
    private static let state = OSAllocatedUnfairLock(initialState: false)

    static var isActive: Bool { state.withLock { $0 } }

    static func set(_ isActive: Bool) { state.withLock { $0 = isActive } }
}

final class TerminalSurfaceView: NSView, NSTextInputClient, NotchScrollClaiming, NSMenuItemValidation {
    private(set) var surface: ghostty_surface_t?
    private(set) weak var session: TerminalSession?

    private var isClosed = false
    private var isFocused = false
    private var wantsSecureInput = false
    private var cursor: NSCursor = .iBeam
    private var cellSize = NSSize(width: 8, height: 16)
    private var markedText = NSMutableAttributedString()
    private var keyText: [String]?
    private var lastKeyEquivalent: TimeInterval?
    private var leadSurrogate: unichar?
    private var windowObservers: [NSObjectProtocol] = []

    init(session: TerminalSession) {
        self.session = session
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { !isClosed }
    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func close() {
        isClosed = true
        setFocused(false)
        wantsSecureInput = false
        removeFromSuperview()
        if let surface {
            self.surface = nil
            ghostty_surface_free(surface)
        }
    }

    func takeKeyboardFocus() {
        guard let window, !isClosed else { return }
        (NSApp.delegate as? AppDelegate)?.makeNotchWindowFocusable(window)
        window.makeFirstResponder(self)
        updateFocus()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
        guard let window else {
            NotchScrollClaims.remove(self)
            setFocused(false)
            if let surface { ghostty_surface_set_occlusion(surface, false) }
            return
        }
        NotchScrollClaims.add(self)
        observe(NSWindow.didBecomeKeyNotification, of: window) { $0.updateFocus() }
        observe(NSWindow.didResignKeyNotification, of: window) { $0.updateFocus() }
        observe(NSWindow.didChangeScreenNotification, of: window) { $0.updateDisplay() }
        updateSurface()
        if let surface { ghostty_surface_set_occlusion(surface, true) }
        takeKeyboardFocusIfPresented()
    }

    override func viewDidHide() {
        super.viewDidHide()
        setFocused(false)
        if let surface { ghostty_surface_set_occlusion(surface, false) }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        guard window != nil else { return }
        if let surface { ghostty_surface_set_occlusion(surface, true) }
        takeKeyboardFocusIfPresented()
    }

    private func takeKeyboardFocusIfPresented() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isHiddenOrHasHiddenAncestor,
                  NotchTerminalManager.shared.isPresented(in: self.window) else { return }
            self.takeKeyboardFocus()
        }
    }

    private func observe(_ name: Notification.Name, of window: NSWindow, _ body: @escaping @MainActor (TerminalSurfaceView) -> Void) {
        windowObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { body(self) }
            }
        })
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateSurface()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateSurface()
    }

    private func updateSurface() {
        guard let window, bounds.width > 1, bounds.height > 1, !isClosed else { return }
        if surface == nil { createSurface(in: window) }
        guard let surface else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contentsScale = window.backingScaleFactor
        CATransaction.commit()
        let backing = convertToBacking(bounds.size)
        ghostty_surface_set_content_scale(surface, backing.width / bounds.width, backing.height / bounds.height)
        ghostty_surface_set_size(surface, UInt32(backing.width), UInt32(backing.height))
        updateDisplay()
    }

    private func updateDisplay() {
        guard let surface, let screen = window?.screen,
              let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return }
        ghostty_surface_set_display_id(surface, display)
    }

    private func createSurface(in window: NSWindow) {
        guard let app = TerminalEngine.shared.app else { return }
        var configuration = ghostty_surface_config_new()
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        configuration.platform_tag = GHOSTTY_PLATFORM_MACOS
        configuration.platform = ghostty_platform_u(macos: ghostty_platform_macos_s(nsview: pointer))
        configuration.userdata = pointer
        configuration.scale_factor = window.backingScaleFactor
        configuration.context = GHOSTTY_SURFACE_CONTEXT_TAB
        let directory = session?.directory ?? NSHomeDirectory()
        directory.withCString { directory in
            "LANG".withCString { key in
                TerminalEngine.shellLanguage.withCString { language in
                    var variable = ghostty_env_var_s(key: key, value: language)
                    withUnsafeMutablePointer(to: &variable) { variable in
                        configuration.working_directory = directory
                        configuration.env_vars = variable
                        configuration.env_var_count = 1
                        surface = ghostty_surface_new(app, &configuration)
                    }
                }
            }
        }
        if let surface { ghostty_surface_set_color_scheme(surface, GHOSTTY_COLOR_SCHEME_DARK) }
    }

    func cellSizeChanged(width: UInt32, height: UInt32) {
        cellSize = convertFromBacking(NSSize(width: Int(width), height: Int(height)))
    }

    private var ownsKeyboard: Bool {
        guard let window, window.firstResponder === self, !isHiddenOrHasHiddenAncestor else { return false }
        if let window = window as? DynamicFocusWindow, !window.isFocusable { return false }
        return window.isKeyWindow
    }

    private func updateFocus() { setFocused(ownsKeyboard) }

    private func setFocused(_ focused: Bool) {
        if focused != isFocused {
            isFocused = focused
            TerminalKeyboardFocus.set(focused)
            if let surface { ghostty_surface_set_focus(surface, focused) }
        }
        TerminalSecureInput.set(isFocused && wantsSecureInput)
    }

    func updateSecureInput(_ request: ghostty_action_secure_input_e) {
        switch request {
        case GHOSTTY_SECURE_INPUT_ON: wantsSecureInput = true
        case GHOSTTY_SECURE_INPUT_OFF: wantsSecureInput = false
        default: wantsSecureInput.toggle()
        }
        if isFocused { TerminalSecureInput.set(wantsSecureInput) }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { DispatchQueue.main.async { [weak self] in self?.updateFocus() } }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { setFocused(false) }
        return accepted
    }

    func claimsScroll(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, !isHiddenOrHasHiddenAncestor else { return false }
        return bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeAlways],
            owner: self
        ))
        super.updateTrackingAreas()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    func setCursor(_ shape: ghostty_action_mouse_shape_e) {
        switch shape {
        case GHOSTTY_MOUSE_SHAPE_TEXT: cursor = .iBeam
        case GHOSTTY_MOUSE_SHAPE_POINTER: cursor = .pointingHand
        case GHOSTTY_MOUSE_SHAPE_CROSSHAIR, GHOSTTY_MOUSE_SHAPE_CELL: cursor = .crosshair
        case GHOSTTY_MOUSE_SHAPE_VERTICAL_TEXT: cursor = .iBeamCursorForVerticalLayout
        case GHOSTTY_MOUSE_SHAPE_GRAB: cursor = .openHand
        case GHOSTTY_MOUSE_SHAPE_GRABBING: cursor = .closedHand
        case GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED, GHOSTTY_MOUSE_SHAPE_NO_DROP: cursor = .operationNotAllowed
        case GHOSTTY_MOUSE_SHAPE_EW_RESIZE, GHOSTTY_MOUSE_SHAPE_COL_RESIZE: cursor = .resizeLeftRight
        case GHOSTTY_MOUSE_SHAPE_NS_RESIZE, GHOSTTY_MOUSE_SHAPE_ROW_RESIZE: cursor = .resizeUpDown
        default: cursor = .arrow
        }
        window?.invalidateCursorRects(for: self)
    }

    private func sendButton(_ state: ghostty_input_mouse_state_e, _ button: ghostty_input_mouse_button_e, _ event: NSEvent) -> Bool {
        guard let surface else { return false }
        return ghostty_surface_mouse_button(surface, state, button, Self.modifiers(event.modifierFlags))
    }

    override func mouseDown(with event: NSEvent) {
        if !ownsKeyboard { takeKeyboardFocus() }
        sendPosition(event)
        _ = sendButton(GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, event)
    }

    override func mouseUp(with event: NSEvent) {
        _ = sendButton(GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, event)
    }

    override func rightMouseDown(with event: NSEvent) {
        if !sendButton(GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, event) { super.rightMouseDown(with: event) }
    }

    override func rightMouseUp(with event: NSEvent) {
        if !sendButton(GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, event) { super.rightMouseUp(with: event) }
    }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { _ = sendButton(GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_MIDDLE, event) }
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { _ = sendButton(GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_MIDDLE, event) }
    }

    private func sendPosition(_ event: NSEvent) {
        guard let surface else { return }
        let point = convert(event.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(surface, point.x, bounds.height - point.y, Self.modifiers(event.modifierFlags))
    }

    override func mouseMoved(with event: NSEvent) { sendPosition(event) }
    override func mouseDragged(with event: NSEvent) { sendPosition(event) }
    override func rightMouseDragged(with event: NSEvent) { sendPosition(event) }
    override func otherMouseDragged(with event: NSEvent) { sendPosition(event) }
    override func mouseEntered(with event: NSEvent) { sendPosition(event) }

    override func mouseExited(with event: NSEvent) {
        guard let surface, NSEvent.pressedMouseButtons == 0 else { return }
        ghostty_surface_mouse_pos(surface, -1, -1, Self.modifiers(event.modifierFlags))
    }

    override func scrollWheel(with event: NSEvent) {
        guard let surface else { return }
        let isPrecise = event.hasPreciseScrollingDeltas
        let scale: CGFloat = isPrecise ? 2 : 1
        ghostty_surface_mouse_scroll(
            surface,
            event.scrollingDeltaX * scale,
            event.scrollingDeltaY * scale,
            Self.scrollModifiers(isPrecise: isPrecise, momentum: event.momentumPhase)
        )
    }

    static func scrollModifiers(isPrecise: Bool, momentum: NSEvent.Phase) -> ghostty_input_scroll_mods_t {
        let phase: ghostty_input_mouse_momentum_e
        switch momentum {
        case .began: phase = GHOSTTY_MOUSE_MOMENTUM_BEGAN
        case .stationary: phase = GHOSTTY_MOUSE_MOMENTUM_STATIONARY
        case .changed: phase = GHOSTTY_MOUSE_MOMENTUM_CHANGED
        case .ended: phase = GHOSTTY_MOUSE_MOMENTUM_ENDED
        case .cancelled: phase = GHOSTTY_MOUSE_MOMENTUM_CANCELLED
        case .mayBegin: phase = GHOSTTY_MOUSE_MOMENTUM_MAY_BEGIN
        default: phase = GHOSTTY_MOUSE_MOMENTUM_NONE
        }
        return Int32(phase.rawValue) << 1 | (isPrecise ? 1 : 0)
    }

    static func modifiers(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
        var value = GHOSTTY_MODS_NONE.rawValue
        if flags.contains(.shift) { value |= GHOSTTY_MODS_SHIFT.rawValue }
        if flags.contains(.control) { value |= GHOSTTY_MODS_CTRL.rawValue }
        if flags.contains(.option) { value |= GHOSTTY_MODS_ALT.rawValue }
        if flags.contains(.command) { value |= GHOSTTY_MODS_SUPER.rawValue }
        if flags.contains(.capsLock) { value |= GHOSTTY_MODS_CAPS.rawValue }
        let raw = flags.rawValue
        if raw & UInt(NX_DEVICERSHIFTKEYMASK) != 0 { value |= GHOSTTY_MODS_SHIFT_RIGHT.rawValue }
        if raw & UInt(NX_DEVICERCTLKEYMASK) != 0 { value |= GHOSTTY_MODS_CTRL_RIGHT.rawValue }
        if raw & UInt(NX_DEVICERALTKEYMASK) != 0 { value |= GHOSTTY_MODS_ALT_RIGHT.rawValue }
        if raw & UInt(NX_DEVICERCMDKEYMASK) != 0 { value |= GHOSTTY_MODS_SUPER_RIGHT.rawValue }
        return ghostty_input_mods_e(value)
    }

    private static func appKitFlags(_ mods: ghostty_input_mods_e) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if mods.rawValue & GHOSTTY_MODS_SHIFT.rawValue != 0 { flags.insert(.shift) }
        if mods.rawValue & GHOSTTY_MODS_CTRL.rawValue != 0 { flags.insert(.control) }
        if mods.rawValue & GHOSTTY_MODS_ALT.rawValue != 0 { flags.insert(.option) }
        if mods.rawValue & GHOSTTY_MODS_SUPER.rawValue != 0 { flags.insert(.command) }
        return flags
    }

    private static var keyboardLayoutID: String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let id = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String
    }

    private func keyEvent(
        _ action: ghostty_input_action_e,
        _ event: NSEvent,
        translation: NSEvent.ModifierFlags? = nil
    ) -> ghostty_input_key_s {
        var key = ghostty_input_key_s()
        key.action = action
        key.keycode = UInt32(event.keyCode)
        key.mods = Self.modifiers(event.modifierFlags)
        key.consumed_mods = Self.modifiers((translation ?? event.modifierFlags).subtracting([.control, .command]))
        if event.type == .keyDown || event.type == .keyUp,
           let scalar = event.characters(byApplyingModifiers: [])?.unicodeScalars.first {
            key.unshifted_codepoint = scalar.value
        }
        return key
    }

    @discardableResult
    private func send(
        _ action: ghostty_input_action_e,
        _ event: NSEvent,
        translation: NSEvent? = nil,
        text: String? = nil,
        composing: Bool = false
    ) -> Bool {
        guard let surface else { return false }
        var key = keyEvent(action, event, translation: translation?.modifierFlags)
        key.composing = composing
        guard let text, let first = text.utf8.first, first >= 0x20 else { return ghostty_surface_key(surface, key) }
        return text.withCString { pointer in
            key.text = pointer
            return ghostty_surface_key(surface, key)
        }
    }

    private func sendCommitted(_ text: String, action: ghostty_input_action_e = GHOSTTY_ACTION_PRESS) {
        guard let surface else { return }
        var key = ghostty_input_key_s()
        key.action = action
        key.mods = GHOSTTY_MODS_NONE
        key.consumed_mods = GHOSTTY_MODS_NONE
        text.withCString { pointer in
            key.text = pointer
            _ = ghostty_surface_key(surface, key)
        }
    }

    private static func text(for event: NSEvent) -> String? {
        guard let characters = event.characters else { return nil }
        guard characters.count == 1, let scalar = characters.unicodeScalars.first else { return characters }
        if scalar.value < 0x20 {
            return event.characters(byApplyingModifiers: event.modifierFlags.subtracting(.control))
        }
        return (0xF700...0xF8FF).contains(scalar.value) ? nil : characters
    }

    static func isControlInputWhileComposing(_ text: String?, composing: Bool) -> Bool {
        guard composing, let text, text.unicodeScalars.count == 1, let scalar = text.unicodeScalars.first else { return false }
        return scalar.value < 0x20
    }

    override func keyDown(with event: NSEvent) {
        guard let surface else { return interpretKeyEvents([event]) }
        let wanted = Self.appKitFlags(ghostty_surface_key_translation_mods(surface, Self.modifiers(event.modifierFlags)))
        var flags = event.modifierFlags
        for flag in [NSEvent.ModifierFlags.shift, .control, .option, .command] {
            if wanted.contains(flag) { flags.insert(flag) } else { flags.remove(flag) }
        }
        var translated = event
        if flags != event.modifierFlags {
            translated = NSEvent.keyEvent(
                with: event.type,
                location: event.locationInWindow,
                modifierFlags: flags,
                timestamp: event.timestamp,
                windowNumber: event.windowNumber,
                context: nil,
                characters: event.characters(byApplyingModifiers: flags) ?? "",
                charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
                isARepeat: event.isARepeat,
                keyCode: event.keyCode
            ) ?? event
        }
        let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
        let wasComposing = markedText.length > 0
        let layout = wasComposing ? nil : Self.keyboardLayoutID

        keyText = []
        defer { keyText = nil }
        lastKeyEquivalent = nil
        interpretKeyEvents([translated])
        if !wasComposing, layout != Self.keyboardLayoutID { return }

        syncPreedit(clearIfNeeded: wasComposing)
        let isComposing = markedText.length > 0 || wasComposing
        let committed = keyText ?? []

        if wasComposing, !committed.isEmpty {
            for text in committed where !Self.isControlInputWhileComposing(text, composing: isComposing) {
                sendCommitted(text, action: action)
            }
            let arrows = [kVK_DownArrow, kVK_RightArrow, kVK_UpArrow].map(UInt16.init)
            let modifiedLeft = event.keyCode == UInt16(kVK_LeftArrow)
                && !event.modifierFlags.isDisjoint(with: [.shift, .control, .option, .command])
            if arrows.contains(event.keyCode) || modifiedLeft { send(action, event, translation: translated) }
        } else if !committed.isEmpty {
            for text in committed where !Self.isControlInputWhileComposing(text, composing: isComposing) {
                send(action, event, translation: translated, text: text)
            }
        } else if !Self.isControlInputWhileComposing(event.characters, composing: isComposing) {
            send(action, event, translation: translated, text: Self.text(for: translated), composing: isComposing)
        }
    }

    override func keyUp(with event: NSEvent) {
        send(GHOSTTY_ACTION_RELEASE, event)
    }

    override func flagsChanged(with event: NSEvent) {
        guard !hasMarkedText() else { return }
        let modifier: ghostty_input_mods_e
        var side: Int32 = 0
        switch Int(event.keyCode) {
        case kVK_CapsLock: modifier = GHOSTTY_MODS_CAPS
        case kVK_Shift: modifier = GHOSTTY_MODS_SHIFT
        case kVK_RightShift: modifier = GHOSTTY_MODS_SHIFT; side = NX_DEVICERSHIFTKEYMASK
        case kVK_Control: modifier = GHOSTTY_MODS_CTRL
        case kVK_RightControl: modifier = GHOSTTY_MODS_CTRL; side = NX_DEVICERCTLKEYMASK
        case kVK_Option: modifier = GHOSTTY_MODS_ALT
        case kVK_RightOption: modifier = GHOSTTY_MODS_ALT; side = NX_DEVICERALTKEYMASK
        case kVK_Command: modifier = GHOSTTY_MODS_SUPER
        case kVK_RightCommand: modifier = GHOSTTY_MODS_SUPER; side = NX_DEVICERCMDKEYMASK
        default: return
        }
        let isHeld = Self.modifiers(event.modifierFlags).rawValue & modifier.rawValue != 0
            && (side == 0 || event.modifierFlags.rawValue & UInt(side) != 0)
        send(isHeld ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE, event)
    }

    private func isBinding(_ event: NSEvent) -> Bool {
        guard let surface else { return false }
        var key = keyEvent(GHOSTTY_ACTION_PRESS, event)
        return (event.characters ?? "").withCString { pointer in
            key.text = pointer
            return ghostty_surface_key_is_binding(surface, key, nil)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, ownsKeyboard else { return false }
        if isBinding(event) {
            keyDown(with: event)
            return true
        }
        let equivalent: String
        switch event.charactersIgnoringModifiers {
        case "\r":
            guard event.modifierFlags.contains(.control) else { return false }
            equivalent = "\r"
        case "/":
            guard event.modifierFlags.contains(.control),
                  event.modifierFlags.isDisjoint(with: [.shift, .command, .option]) else { return false }
            equivalent = "_"
        default:
            guard event.timestamp != 0 else { return false }
            guard !event.modifierFlags.isDisjoint(with: [.command, .control]) else {
                lastKeyEquivalent = nil
                return false
            }
            guard lastKeyEquivalent == event.timestamp else {
                lastKeyEquivalent = event.timestamp
                return false
            }
            lastKeyEquivalent = nil
            equivalent = event.characters ?? ""
        }
        guard let replay = NSEvent.keyEvent(
            with: .keyDown,
            location: event.locationInWindow,
            modifierFlags: event.modifierFlags,
            timestamp: event.timestamp,
            windowNumber: event.windowNumber,
            context: nil,
            characters: equivalent,
            charactersIgnoringModifiers: equivalent,
            isARepeat: event.isARepeat,
            keyCode: event.keyCode
        ) else { return false }
        keyDown(with: replay)
        return true
    }

    override func doCommand(by selector: Selector) {
        if let lastKeyEquivalent, let current = NSApp.currentEvent, lastKeyEquivalent == current.timestamp {
            NSApp.sendEvent(current)
        }
    }

    func hasMarkedText() -> Bool { markedText.length > 0 }

    func markedRange() -> NSRange {
        markedText.length > 0 ? NSRange(location: 0, length: markedText.length) : NSRange(location: NSNotFound, length: 0)
    }

    func selectedRange() -> NSRange {
        guard let surface else { return NSRange() }
        var text = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &text) else { return NSRange() }
        defer { ghostty_surface_free_text(surface, &text) }
        return NSRange(location: Int(text.offset_start), length: Int(text.offset_len))
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        switch string {
        case let value as NSAttributedString: markedText = NSMutableAttributedString(attributedString: value)
        case let value as String: markedText = NSMutableAttributedString(string: value)
        default: return
        }
        if keyText == nil { syncPreedit() }
    }

    func unmarkText() {
        guard markedText.length > 0 else { return }
        markedText.mutableString.setString("")
        syncPreedit()
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard range.length > 0, let text = selectedText else { return nil }
        return NSAttributedString(string: text)
    }

    func characterIndex(for point: NSPoint) -> Int { 0 }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        var x = 0.0, y = 0.0, width = Double(cellSize.width), height = Double(cellSize.height)
        if let surface { ghostty_surface_ime_point(surface, &x, &y, &width, &height) }
        let rect = NSRect(
            x: x,
            y: bounds.height - y,
            width: range.length == 0 ? 0 : width,
            height: max(height, cellSize.height)
        )
        let inWindow = convert(rect, to: nil)
        return window?.convertToScreen(inWindow) ?? inWindow
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        guard NSApp.currentEvent != nil else { return }
        let text: String
        switch string {
        case let value as NSAttributedString: text = value.string
        case let value as NSString: text = completedText(value)
        default: return
        }
        unmarkText()
        if keyText != nil {
            keyText?.append(text)
        } else if !text.isEmpty {
            sendCommitted(text)
        }
    }

    private func completedText(_ value: NSString) -> String {
        let pending = leadSurrogate
        leadSurrogate = nil
        guard value.length == 1 else { return value as String }
        let unit = value.character(at: 0)
        if UTF16.isLeadSurrogate(unit) {
            leadSurrogate = unit
            return ""
        }
        if UTF16.isTrailSurrogate(unit) {
            return pending.map { String(decoding: [$0, unit], as: UTF16.self) } ?? ""
        }
        return value as String
    }

    private func syncPreedit(clearIfNeeded: Bool = true) {
        guard let surface else { return }
        if markedText.length > 0 {
            let text = markedText.string
            text.withCString { ghostty_surface_preedit(surface, $0, UInt(text.utf8.count)) }
        } else if clearIfNeeded {
            ghostty_surface_preedit(surface, nil, 0)
        }
    }

    private var selectedText: String? {
        guard let surface else { return nil }
        var text = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        return text.text.map { String(cString: $0) }
    }

    var visibleText: String {
        guard let surface else { return "" }
        let selection = ghostty_selection_s(
            top_left: ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
            bottom_right: ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0),
            rectangle: false
        )
        var text = ghostty_text_s()
        guard ghostty_surface_read_text(surface, selection, &text) else { return "" }
        defer { ghostty_surface_free_text(surface, &text) }
        return text.text.map { String(cString: $0) } ?? ""
    }

    @discardableResult
    private func run(_ binding: String) -> Bool {
        guard let surface else { return false }
        return binding.withCString { ghostty_surface_binding_action(surface, $0, UInt(binding.utf8.count)) }
    }

    @objc func copy(_ sender: Any?) { run("copy_to_clipboard") }
    @objc func paste(_ sender: Any?) { run("paste_from_clipboard") }
    @objc override func selectAll(_ sender: Any?) { run("select_all") }
    @objc private func clearTerminal(_ sender: Any?) { run("clear_screen") }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let surface else { return false }
        return menuItem.action == #selector(copy(_:)) ? ghostty_surface_has_selection(surface) : true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let surface, !ghostty_surface_mouse_captured(surface) else { return nil }
        let menu = NSMenu()
        for (title, action) in [
            (String(localized: "Copy"), #selector(copy(_:))),
            (String(localized: "Paste"), #selector(paste(_:))),
            (String(localized: "Select All"), #selector(selectAll(_:))),
            (String(localized: "Clear"), #selector(clearTerminal(_:))),
        ] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        return menu
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
    override func accessibilityLabel() -> String? { String(localized: "Terminal") }
    override func accessibilityValue() -> Any? { visibleText }
    override func accessibilitySelectedText() -> String? { selectedText }
}
