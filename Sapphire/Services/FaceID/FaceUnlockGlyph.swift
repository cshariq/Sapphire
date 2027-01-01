import AppKit
import SwiftUI

enum FaceUnlockPhase: Equatable {
    case hidden
    case scanning
    case recognized
    case awaitingKey
    case unlocked
    case rejected

    var showsRing: Bool {
        switch self {
        case .recognized, .awaitingKey, .unlocked: true
        case .hidden, .scanning, .rejected: false
        }
    }
}

struct FaceUnlockSpin: Equatable {
    static let speed = 6 * Double.pi
    static let rampDuration = 0.14
    static let minimumDuration = 0.36
    static let precessionPeriod = 1.1

    var start: CFTimeInterval

    func angle(at time: CFTimeInterval) -> Double {
        let elapsed = max(0, time - start)
        if elapsed < Self.rampDuration {
            return Self.speed * elapsed * elapsed / (2 * Self.rampDuration)
        }
        return Self.speed * (elapsed - Self.rampDuration / 2)
    }

    func velocity(at time: CFTimeInterval) -> Double {
        Self.speed * min(1, max(0, time - start) / Self.rampDuration)
    }

    func precession(at time: CFTimeInterval) -> Double {
        -0.35 + 2 * .pi * max(0, time - start) / Self.precessionPeriod
    }

    struct Landing: Equatable {
        var from: Double
        var to: Double
        var velocity: Double
        var duration: CFTimeInterval

        func angle(at progress: Double) -> Double {
            let t = min(max(progress, 0), 1)
            let t2 = t * t, t3 = t2 * t
            return (2 * t3 - 3 * t2 + 1) * from
                + (t3 - 2 * t2 + t) * velocity * duration
                + (3 * t2 - 2 * t3) * to
        }
    }

    func landing(at time: CFTimeInterval) -> Landing {
        let from = angle(at: time)
        let speed = max(velocity(at: time), Self.speed * 0.35)
        var turns = (from / .pi).rounded(.up)
        if turns * .pi - from < .pi * 0.45 { turns += 1 }
        let to = turns * .pi
        return Landing(from: from, to: to, velocity: speed, duration: min(0.4, 2.2 * (to - from) / speed))
    }
}

struct FaceUnlockGlyph: NSViewRepresentable {
    var phase: FaceUnlockPhase
    var attempt = 0
    var size: CGFloat = 22

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> FaceUnlockGlyphView {
        FaceUnlockGlyphView(side: size)
    }

    func updateNSView(_ view: FaceUnlockGlyphView, context: Context) {
        view.reduceMotion = reduceMotion
        view.update(phase: phase, attempt: attempt)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FaceUnlockGlyphView, context: Context) -> CGSize? {
        CGSize(width: size, height: size)
    }
}

struct FaceUnlockLock: NSViewRepresentable {
    var phase: FaceUnlockPhase
    var attempt = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> FaceUnlockLockView {
        FaceUnlockLockView()
    }

    func updateNSView(_ view: FaceUnlockLockView, context: Context) {
        view.reduceMotion = reduceMotion
        view.update(phase: phase, attempt: attempt)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FaceUnlockLockView, context: Context) -> CGSize? {
        FaceUnlockLockView.size
    }
}

enum FaceUnlockMotion {
    static let blue = NSColor(srgbRed: 0.33, green: 0.66, blue: 1.0, alpha: 1)
    static let green = NSColor(srgbRed: 0.25, green: 0.85, blue: 0.42, alpha: 1)
    static let red = NSColor(srgbRed: 1.0, green: 0.36, blue: 0.33, alpha: 1)
    static let orange = NSColor(srgbRed: 1.0, green: 0.62, blue: 0.22, alpha: 1)

    static let closeDuration = 0.17
    static let checkDuration = 0.26
    static let frameRate = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
    static let idleFrameRate = CAFrameRateRange(minimum: 20, maximum: 60, preferred: 30)

    static func shake(amplitude: CGFloat) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: "transform.translation.x")
        animation.values = [0, -1, 0.6, -0.55, 0.34, -0.14, 0].map { $0 * amplitude }
        animation.keyTimes = [0, 0.13, 0.3, 0.48, 0.66, 0.83, 1]
        animation.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 6)
        animation.duration = 0.52
        animation.preferredFrameRateRange = frameRate
        return animation
    }

    static func cornerPath(side: CGFloat, lineWidth: CGFloat, radius: CGFloat) -> CGPath {
        let high = side - lineWidth / 2
        let arc = radius >= 0.5 ? (side - lineWidth) / 2 : radius * side
        let handle = arc * 0.5523
        let path = CGMutablePath()
        path.move(to: CGPoint(x: side / 2, y: high))
        path.addLine(to: CGPoint(x: high - arc, y: high))
        path.addCurve(
            to: CGPoint(x: high, y: high - arc),
            control1: CGPoint(x: high - arc + handle, y: high),
            control2: CGPoint(x: high, y: high - arc + handle)
        )
        path.addLine(to: CGPoint(x: high, y: side / 2))
        return path
    }

    static func withoutActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }
}

final class FaceUnlockGlyphView: NSView {
    private struct Trail {
        let pivot = CALayer()
        let ring = CAShapeLayer()
        let lag: CFTimeInterval
        let opacity: Float
    }

    var reduceMotion = false

    private let side: CGFloat
    private let stage = CALayer()
    private let corners = CAReplicatorLayer()
    private let corner = CAShapeLayer()
    private let face = CALayer()
    private let leftEye = CAShapeLayer()
    private let rightEye = CAShapeLayer()
    private let nose = CAShapeLayer()
    private let mouth = CAShapeLayer()
    private let mark = CAShapeLayer()
    private let returnKey = CAShapeLayer()
    private let trails = [
        Trail(lag: 0, opacity: 1),
        Trail(lag: 0.014, opacity: 0.5),
        Trail(lag: 0.028, opacity: 0.34),
        Trail(lag: 0.044, opacity: 0.22),
        Trail(lag: 0.062, opacity: 0.12),
    ]

    private(set) var phase: FaceUnlockPhase = .hidden
    private var attempt = 0
    private var hasUpdated = false
    private var spin: FaceUnlockSpin?
    private var pendingLanding: DispatchWorkItem?
    private var nextGlance: DispatchWorkItem?
    private var wakeObserver: NSObjectProtocol?

    private static let openCornerRadius: CGFloat = 0.27
    private static let gapStart: CGFloat = 0.27
    private static let lookPath = "transform.translation.x"
    private static let lookCycles = 12
    private static let glances: [(turn: CGFloat, duration: CFTimeInterval, hold: CFTimeInterval, blinks: Bool)] = [
        (1, 0.34, 0.65, false), (-1, 0.48, 0.65, true), (0, 0.44, 0.84, false),
    ]

    private var lineWidth: CGFloat { side * 0.085 }
    private var ringRadius: CGFloat { (side - lineWidth) / 2 }

    init(side: CGFloat) {
        self.side = side
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        layer?.masksToBounds = false
        buildLayers()
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        pendingLanding?.cancel()
        nextGlance?.cancel()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: side, height: side) }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        FaceUnlockMotion.withoutActions {
            stage.position = CGPoint(x: bounds.midX, y: bounds.midY)
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        applyScale()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyScale()
        guard window != nil else {
            if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
            wakeObserver = nil
            return
        }
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resumeLooking() }
        }
    }

    func update(phase newPhase: FaceUnlockPhase, attempt newAttempt: Int) {
        let missedAttempt = hasUpdated && newAttempt > attempt
        attempt = newAttempt
        let previous = phase
        guard hasUpdated, newPhase != previous else {
            if !hasUpdated {
                hasUpdated = true
                phase = newPhase
                if newPhase == .unlocked {
                    settle(into: .hidden)
                    transition(from: .hidden, to: .unlocked)
                } else {
                    settle(into: newPhase)
                    if newPhase != .hidden { appear() }
                }
            } else if missedAttempt, newPhase == .scanning {
                shakeOff(staysRejected: false)
            }
            return
        }
        phase = newPhase
        transition(from: previous, to: newPhase)
    }

    #if DEBUG
    struct RestingAppearance: Equatable {
        var face = false
        var ring = false
        var check = false
        var returnKey = false
    }

    var restingAppearance: RestingAppearance {
        let closed = corners.opacity > 0 && corner.strokeStart == 0
        return RestingAppearance(
            face: face.opacity > 0 && corners.opacity > 0 && !closed,
            ring: trails[0].pivot.opacity > 0 || closed,
            check: mark.opacity > 0,
            returnKey: returnKey.opacity > 0
        )
    }

    var isLooping: Bool {
        nextGlance != nil || trails.contains { $0.ring.animation(forKey: "turn") != nil }
    }
    #endif

    private func buildLayers() {
        guard let root = layer else { return }
        let box = CGRect(x: 0, y: 0, width: side, height: side)
        let center = CGPoint(x: side / 2, y: side / 2)
        var perspective = CATransform3DIdentity
        perspective.m34 = -1 / (side * 3.2)

        FaceUnlockMotion.withoutActions {
            stage.bounds = box
            stage.position = center
            root.addSublayer(stage)

            for trail in trails.reversed() {
                trail.pivot.frame = box
                trail.pivot.sublayerTransform = perspective
                trail.ring.frame = box
                trail.ring.path = CGPath(
                    ellipseIn: CGRect(
                        x: center.x - ringRadius, y: center.y - ringRadius,
                        width: ringRadius * 2, height: ringRadius * 2
                    ),
                    transform: nil
                )
                style(trail.ring)
                trail.pivot.opacity = 0
                trail.pivot.addSublayer(trail.ring)
                stage.addSublayer(trail.pivot)
            }

            corners.frame = box
            corners.instanceCount = 4
            corners.instanceTransform = CATransform3DMakeRotation(.pi / 2, 0, 0, 1)
            corner.frame = box
            style(corner)
            corners.addSublayer(corner)
            stage.addSublayer(corners)

            face.frame = box
            stage.addSublayer(face)
            for (layer, path) in [
                (leftEye, linePath([(0.33, 0.66), (0.33, 0.56)])),
                (rightEye, linePath([(0.67, 0.66), (0.67, 0.56)])),
                (nose, nosePath()),
                (mouth, mouthPath(bend: 0.13)),
            ] {
                layer.frame = box
                layer.path = path
                style(layer)
                face.addSublayer(layer)
            }

            mark.frame = box
            mark.path = linePath([(0.305, 0.49), (0.44, 0.355), (0.7, 0.635)])
            style(mark)
            mark.lineWidth = lineWidth * 1.1
            mark.strokeEnd = 0
            mark.opacity = 0
            stage.addSublayer(mark)

            returnKey.frame = box
            returnKey.path = returnPath()
            style(returnKey)
            returnKey.strokeEnd = 0
            returnKey.opacity = 0
            stage.addSublayer(returnKey)
        }
    }

    private func style(_ shape: CAShapeLayer) {
        shape.fillColor = nil
        shape.strokeColor = FaceUnlockMotion.blue.cgColor
        shape.lineWidth = lineWidth
        shape.lineCap = .round
        shape.lineJoin = .round
    }

    private var shapes: [CAShapeLayer] {
        [corner, leftEye, rightEye, nose, mouth, mark, returnKey] + trails.map(\.ring)
    }

    private func applyScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        FaceUnlockMotion.withoutActions {
            shapes.forEach { $0.contentsScale = scale }
        }
    }

    private func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: x * side, y: y * side)
    }

    private func linePath(_ points: [(CGFloat, CGFloat)]) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: points.map { point($0.0, $0.1) })
        return path
    }

    private func nosePath() -> CGPath {
        let path = CGMutablePath()
        path.move(to: point(0.515, 0.65))
        path.addLine(to: point(0.515, 0.49))
        path.addQuadCurve(to: point(0.45, 0.425), control: point(0.515, 0.425))
        return path
    }

    private func mouthPath(bend: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let level: CGFloat = 0.3 + max(0, -bend) * -0.35
        path.move(to: point(0.345, level))
        path.addQuadCurve(to: point(0.655, level), control: point(0.5, level - bend))
        return path
    }

    private func returnPath() -> CGPath {
        let path = CGMutablePath()
        path.move(to: point(0.68, 0.65))
        path.addLine(to: point(0.68, 0.46))
        path.addLine(to: point(0.32, 0.46))
        path.move(to: point(0.45, 0.6))
        path.addLine(to: point(0.31, 0.46))
        path.addLine(to: point(0.45, 0.32))
        return path
    }

    private func cornerPath(radius: CGFloat) -> CGPath {
        FaceUnlockMotion.cornerPath(side: side, lineWidth: lineWidth, radius: radius)
    }

    private func settle(into phase: FaceUnlockPhase) {
        cancelMotion()
        stopLooking()
        FaceUnlockMotion.withoutActions {
            let isRing = phase.showsRing
            stage.opacity = phase == .hidden ? 0 : phase == .rejected ? 0.55 : 1
            corners.opacity = isRing ? 0 : 1
            setCorner(open: !isRing)
            face.opacity = isRing ? 0 : 1
            face.transform = CATransform3DIdentity
            mouth.path = mouthPath(bend: phase == .rejected ? -0.1 : 0.13)
            for (index, trail) in trails.enumerated() {
                trail.pivot.opacity = isRing && index == 0 ? 1 : 0
            }
            mark.strokeEnd = phase == .unlocked ? 1 : 0
            mark.opacity = phase == .unlocked ? 1 : 0
            returnKey.strokeEnd = phase == .awaitingKey ? 1 : 0
            returnKey.opacity = phase == .awaitingKey ? 1 : 0
            tint(color(for: phase), duration: 0)
        }
        setAccessibilityLabel(label(for: phase))
        if phase == .scanning { look(after: 0.5) }
        if phase == .recognized { startSpin(at: CACurrentMediaTime()) }
    }

    private func color(for phase: FaceUnlockPhase) -> NSColor {
        switch phase {
        case .hidden, .scanning, .recognized: FaceUnlockMotion.blue
        case .awaitingKey, .unlocked: FaceUnlockMotion.green
        case .rejected: FaceUnlockMotion.orange
        }
    }

    private func label(for phase: FaceUnlockPhase) -> String {
        switch phase {
        case .hidden: ""
        case .scanning: String(localized: "Looking for your face…")
        case .recognized, .awaitingKey: String(localized: "Face ID recognized you")
        case .unlocked: String(localized: "Unlocked")
        case .rejected: String(localized: "Face not recognized")
        }
    }

    private func transition(from previous: FaceUnlockPhase, to next: FaceUnlockPhase) {
        setAccessibilityLabel(label(for: next))
        if reduceMotion {
            crossfade { self.settle(into: next) }
            return
        }
        switch next {
        case .hidden:
            cancelMotion()
            animate(stage, "opacity", to: 0, duration: 0.2)
            animate(stage, "transform.scale", to: 0.7, duration: 0.2, resets: true)
        case .scanning:
            if previous == .hidden {
                settle(into: .scanning)
                appear()
            } else {
                recoverFace(from: previous)
            }
        case .recognized:
            if previous.showsRing {
                animate(returnKey, "opacity", to: 0, duration: 0.12)
                animate(mark, "opacity", to: 0, duration: 0.12)
                tint(FaceUnlockMotion.blue, duration: 0.2)
                startSpin(at: CACurrentMediaTime())
            } else {
                closeRing(from: previous)
                startSpin(at: CACurrentMediaTime() + FaceUnlockMotion.closeDuration * 0.75)
            }
        case .awaitingKey, .unlocked:
            if previous == .hidden {
                closeRing(from: previous)
                drawResult(next, at: CACurrentMediaTime() + FaceUnlockMotion.closeDuration * 0.9, hidingReturnKey: false)
                return
            }
            if !previous.showsRing {
                closeRing(from: previous)
                startSpin(at: CACurrentMediaTime() + FaceUnlockMotion.closeDuration * 0.75)
            }
            finish(from: previous, to: next)
        case .rejected:
            if previous == .hidden {
                settle(into: .scanning)
                stopLooking()
            } else if previous.showsRing {
                reopenFace()
            }
            shakeOff(staysRejected: true, delay: previous.showsRing ? 0.12 : 0)
        }
    }

    private func crossfade(_ change: () -> Void) {
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.25
        layer?.add(fade, forKey: "crossfade")
        change()
    }

    private func appear() {
        guard !reduceMotion else {
            animate(stage, "opacity", from: 0, to: stage.opacity, duration: 0.25)
            return
        }
        animate(stage, "opacity", from: 0, to: stage.opacity, duration: 0.18)
        spring(stage, "transform.scale", from: 0.55, to: 1, response: 0.42, damping: 0.66)
        guard phase == .scanning || phase == .rejected else { return }
        animate(corner, "strokeStart", from: 0.5, to: Self.gapStart, duration: 0.3, delay: 0.05)
        animate(corner, "strokeEnd", from: 0.5, to: 1 - Self.gapStart, duration: 0.3, delay: 0.05)
    }

    private func setCorner(open: Bool) {
        corner.path = cornerPath(radius: open ? Self.openCornerRadius : 0.5)
        corner.strokeStart = open ? Self.gapStart : 0
        corner.strokeEnd = open ? 1 - Self.gapStart : 1
    }

    private func resumeLooking() {
        guard phase == .scanning, window != nil else { return }
        look(after: 0.4)
    }

    private var features: [(layer: CAShapeLayer, reach: CGFloat)] {
        [(leftEye, 0.07), (rightEye, 0.07), (nose, 0.1), (mouth, 0.055)]
    }

    private func stopLooking(over duration: CFTimeInterval = 0) {
        nextGlance?.cancel()
        nextGlance = nil
        for (layer, _) in features {
            let offset = layer.presentation()?.value(forKeyPath: Self.lookPath) as? CGFloat ?? 0
            layer.removeAnimation(forKey: Self.lookPath)
            layer.removeAnimation(forKey: "blink")
            FaceUnlockMotion.withoutActions { layer.setValue(0, forKeyPath: Self.lookPath) }
            if duration > 0, abs(offset) > 0.01 {
                animate(layer, Self.lookPath, from: offset, to: 0, duration: duration)
            }
        }
    }

    private func look(after delay: CFTimeInterval) {
        guard !reduceMotion else { return }
        scheduleGlance(0, after: delay)
    }

    private func scheduleGlance(_ index: Int, after delay: CFTimeInterval) {
        nextGlance?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.glance(index) }
        nextGlance = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func glance(_ index: Int) {
        nextGlance = nil
        guard phase == .scanning, !reduceMotion, index < Self.glances.count * Self.lookCycles else { return }
        let glance = Self.glances[index % Self.glances.count]
        for (layer, reach) in features {
            animate(
                layer, Self.lookPath, to: glance.turn * reach * side, duration: glance.duration,
                timing: CAMediaTimingFunction(controlPoints: 0.5, 0, 0.2, 1), frameRate: FaceUnlockMotion.idleFrameRate
            )
        }
        if glance.blinks {
            blink(leftEye, x: 0.33)
            blink(rightEye, x: 0.67)
        }
        scheduleGlance(index + 1, after: glance.duration + glance.hold)
    }

    private func blink(_ eye: CAShapeLayer, x: CGFloat) {
        guard let open = eye.path else { return }
        let animation = CAKeyframeAnimation(keyPath: "path")
        animation.values = [open, linePath([(x, 0.612), (x, 0.608)]), open]
        animation.keyTimes = [0, 0.42, 1]
        animation.duration = 0.2
        animation.beginTime = CACurrentMediaTime() + 0.2
        animation.preferredFrameRateRange = FaceUnlockMotion.idleFrameRate
        eye.add(animation, forKey: "blink")
    }

    private func closeRing(from previous: FaceUnlockPhase) {
        cancelMotion()
        let close = FaceUnlockMotion.closeDuration
        stopLooking(over: close)
        animate(stage, "opacity", to: 1, duration: 0.1)
        FaceUnlockMotion.withoutActions { corners.opacity = 1 }
        guard previous != .hidden else {
            FaceUnlockMotion.withoutActions {
                face.opacity = 0
                corner.path = cornerPath(radius: 0.5)
            }
            tint(FaceUnlockMotion.blue, duration: 0)
            animate(corner, "strokeStart", from: 0.5, to: 0, duration: close)
            animate(corner, "strokeEnd", from: 0.5, to: 1, duration: close)
            spring(stage, "transform.scale", from: 0.55, to: 1, response: 0.42, damping: 0.66)
            return
        }
        tint(FaceUnlockMotion.blue, duration: 0.1)
        animate(face, "opacity", to: 0, duration: close * 0.8)
        animate(face, "transform.scale", to: 0.72, duration: close, resets: true)
        animate(corner, "path", to: cornerPath(radius: 0.5), duration: close)
        animate(corner, "strokeStart", to: 0, duration: close)
        animate(corner, "strokeEnd", to: 1, duration: close)
    }

    private func reopenFace() {
        let open = FaceUnlockMotion.closeDuration
        pendingLanding?.cancel()
        pendingLanding = nil
        spin = nil
        stage.removeAnimation(forKey: "pop")
        trails.forEach { animate($0.pivot, "opacity", to: 0, duration: open * 0.7) }
        [mark, returnKey].forEach { animate($0, "opacity", to: 0, duration: open * 0.7) }
        animate(corners, "opacity", to: 1, duration: open * 0.5)
        animate(corner, "path", to: cornerPath(radius: Self.openCornerRadius), duration: open)
        animate(corner, "strokeStart", to: Self.gapStart, duration: open)
        animate(corner, "strokeEnd", to: 1 - Self.gapStart, duration: open)
        animate(face, "opacity", to: 1, duration: open)
        animate(face, "transform.scale", from: 0.72, to: 1, duration: open)
    }

    private func startSpin(at start: CFTimeInterval) {
        guard !reduceMotion else { return }
        let spin = FaceUnlockSpin(start: start)
        self.spin = spin
        animate(corners, "opacity", from: 1, to: 0, duration: 0.05, begin: start)
        for trail in trails {
            let begin = start + trail.lag
            let ramp = keyframes("transform.rotation.x", count: 10) { spin.angle(at: start + $0 * FaceUnlockSpin.rampDuration) }
            ramp.duration = FaceUnlockSpin.rampDuration
            ramp.beginTime = begin
            trail.ring.add(ramp, forKey: "ramp")

            let settled = spin.angle(at: start + FaceUnlockSpin.rampDuration)
            let turn = CABasicAnimation(keyPath: "transform.rotation.x")
            turn.fromValue = settled
            turn.toValue = settled + 2 * .pi
            turn.duration = 2 * .pi / FaceUnlockSpin.speed
            turn.repeatCount = .infinity
            turn.beginTime = begin + FaceUnlockSpin.rampDuration
            turn.preferredFrameRateRange = FaceUnlockMotion.frameRate
            trail.ring.add(turn, forKey: "turn")

            let precess = CABasicAnimation(keyPath: "transform.rotation.z")
            precess.fromValue = spin.precession(at: start)
            precess.toValue = spin.precession(at: start) + 2 * .pi
            precess.duration = FaceUnlockSpin.precessionPeriod
            precess.repeatCount = .infinity
            precess.beginTime = begin
            precess.preferredFrameRateRange = FaceUnlockMotion.frameRate
            trail.pivot.add(precess, forKey: "precess")

            animate(trail.pivot, "opacity", from: 0, to: trail.opacity, duration: 0.05, begin: begin)
        }
    }

    private func finish(from previous: FaceUnlockPhase, to next: FaceUnlockPhase) {
        guard let spin else {
            drawResult(next, at: CACurrentMediaTime(), hidingReturnKey: previous == .awaitingKey)
            return
        }
        let landAt = max(CACurrentMediaTime(), spin.start + FaceUnlockSpin.minimumDuration)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.phase == next else { return }
            self.land(spin, into: next)
        }
        pendingLanding?.cancel()
        pendingLanding = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, landAt - CACurrentMediaTime()), execute: work)
    }

    private func land(_ spin: FaceUnlockSpin, into next: FaceUnlockPhase) {
        let now = CACurrentMediaTime()
        let landing = spin.landing(at: now)
        let turnFrom = spin.precession(at: now)
        self.spin = nil
        for (index, trail) in trails.enumerated() {
            trail.ring.removeAnimation(forKey: "ramp")
            trail.ring.removeAnimation(forKey: "turn")
            trail.pivot.removeAnimation(forKey: "precess")

            let roll = keyframes("transform.rotation.x", count: 28) { landing.angle(at: $0) }
            roll.duration = landing.duration
            roll.beginTime = now + trail.lag
            roll.fillMode = .backwards
            trail.ring.add(roll, forKey: "land")

            let drift = CABasicAnimation(keyPath: "transform.rotation.z")
            drift.fromValue = turnFrom
            drift.toValue = turnFrom + .pi * landing.duration / FaceUnlockSpin.precessionPeriod
            drift.duration = landing.duration + trail.lag
            drift.timingFunction = CAMediaTimingFunction(name: .easeOut)
            trail.pivot.add(drift, forKey: "drift")

            if index > 0 { animate(trail.pivot, "opacity", to: 0, duration: landing.duration * 0.9) }
        }
        drawResult(next, at: now + landing.duration * 0.72, hidingReturnKey: false)
    }

    private func drawResult(_ next: FaceUnlockPhase, at begin: CFTimeInterval, hidingReturnKey: Bool) {
        if hidingReturnKey {
            animate(returnKey, "opacity", to: 0, duration: 0.12)
        }
        let result = next == .awaitingKey ? returnKey : mark
        FaceUnlockMotion.withoutActions { result.opacity = 1 }
        animate(result, "opacity", from: 0, to: 1, duration: 0.03, begin: begin)
        animate(
            result, "strokeEnd", from: 0, to: 1, duration: FaceUnlockMotion.checkDuration, begin: begin,
            timing: CAMediaTimingFunction(controlPoints: 0.3, 0.1, 0.2, 1)
        )
        tint(FaceUnlockMotion.green, duration: 0.2, begin: begin)
        let pop = CAKeyframeAnimation(keyPath: "transform.scale")
        pop.values = [1, 0.93, 1.09, 0.985, 1]
        pop.keyTimes = [0, 0.18, 0.5, 0.78, 1]
        pop.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 4)
        pop.duration = 0.46
        pop.beginTime = begin
        pop.preferredFrameRateRange = FaceUnlockMotion.frameRate
        stage.add(pop, forKey: "pop")
    }

    private func recoverFace(from previous: FaceUnlockPhase) {
        if previous.showsRing { reopenFace() }
        stage.removeAnimation(forKey: "shake")
        animate(stage, "opacity", to: 1, duration: 0.25)
        animate(mouth, "path", to: mouthPath(bend: 0.13), duration: 0.25)
        tint(FaceUnlockMotion.blue, duration: 0.25)
        look(after: 0.6)
    }

    private func shakeOff(staysRejected: Bool, delay: CFTimeInterval = 0) {
        stage.removeAnimation(forKey: "pop")
        stopLooking(over: 0.12)
        let now = CACurrentMediaTime()
        let sad = mouthPath(bend: -0.1)
        let happy = mouthPath(bend: 0.13)
        flash(FaceUnlockMotion.red, settlingOn: staysRejected ? FaceUnlockMotion.orange : FaceUnlockMotion.blue)
        guard !reduceMotion else { return }
        let shake = FaceUnlockMotion.shake(amplitude: side * 0.2)
        shake.beginTime = now + delay
        stage.add(shake, forKey: "shake")
        if staysRejected {
            animate(mouth, "path", to: sad, duration: 0.14)
            animate(stage, "opacity", from: 1, to: 0.55, duration: 0.45, begin: now + delay + 0.55)
        } else {
            let frown = CAKeyframeAnimation(keyPath: "path")
            frown.values = [happy, sad, sad, happy]
            frown.keyTimes = [0, 0.16, 0.72, 1]
            frown.duration = 0.85
            mouth.add(frown, forKey: "path")
            look(after: 0.95)
        }
    }

    private func flash(_ color: NSColor, settlingOn final: NSColor) {
        for shape in shapes {
            let animation = CAKeyframeAnimation(keyPath: "strokeColor")
            let current = shape.presentation()?.strokeColor ?? shape.strokeColor ?? final.cgColor
            animation.values = [current, color.cgColor, color.cgColor, final.cgColor]
            animation.keyTimes = [0, 0.09, 0.6, 1]
            animation.duration = 0.9
            FaceUnlockMotion.withoutActions { shape.strokeColor = final.cgColor }
            shape.add(animation, forKey: "strokeColor")
        }
    }

    private func cancelMotion() {
        pendingLanding?.cancel()
        pendingLanding = nil
        spin = nil
        [corners, corner, face].forEach { $0.removeAllAnimations() }
        mouth.removeAnimation(forKey: "path")
        stage.removeAnimation(forKey: "pop")
        stage.removeAnimation(forKey: "shake")
        for trail in trails {
            trail.ring.removeAllAnimations()
            trail.pivot.removeAllAnimations()
        }
        FaceUnlockMotion.withoutActions {
            trails.forEach { $0.pivot.opacity = 0 }
        }
    }

    private func tint(_ color: NSColor, duration: CFTimeInterval, begin: CFTimeInterval? = nil) {
        for shape in shapes {
            guard duration > 0 else {
                shape.removeAnimation(forKey: "strokeColor")
                shape.strokeColor = color.cgColor
                continue
            }
            animate(shape, "strokeColor", to: color.cgColor, duration: duration, begin: begin)
        }
    }

    private func keyframes(_ keyPath: String, count: Int, value: (Double) -> Double) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = (0...count).map { value(Double($0) / Double(count)) }
        animation.calculationMode = .linear
        animation.preferredFrameRateRange = FaceUnlockMotion.frameRate
        return animation
    }

    private func animate(
        _ layer: CALayer, _ keyPath: String, from: Any? = nil, to: Any, duration: CFTimeInterval,
        delay: CFTimeInterval = 0, begin: CFTimeInterval? = nil, resets: Bool = false,
        timing: CAMediaTimingFunction = CAMediaTimingFunction(name: .easeOut),
        frameRate: CAFrameRateRange = FaceUnlockMotion.frameRate
    ) {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from ?? layer.presentation()?.value(forKeyPath: keyPath) ?? layer.value(forKeyPath: keyPath)
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = timing
        animation.preferredFrameRateRange = frameRate
        if let begin {
            animation.beginTime = begin
        } else if delay > 0 {
            animation.beginTime = CACurrentMediaTime() + delay
        }
        animation.fillMode = .backwards
        if !resets {
            FaceUnlockMotion.withoutActions { layer.setValue(to, forKeyPath: keyPath) }
        }
        layer.add(animation, forKey: keyPath)
    }

    private func spring(
        _ layer: CALayer, _ keyPath: String, from: CGFloat, to: CGFloat, response: Double, damping: Double
    ) {
        let animation = CASpringAnimation(keyPath: keyPath)
        animation.mass = 1
        animation.stiffness = pow(2 * .pi / response, 2)
        animation.damping = 4 * .pi * damping / response
        animation.fromValue = from
        animation.toValue = to
        animation.duration = animation.settlingDuration
        animation.preferredFrameRateRange = FaceUnlockMotion.frameRate
        layer.add(animation, forKey: keyPath)
    }
}

final class FaceUnlockLockView: NSView {
    static let size = CGSize(width: 16, height: 20)

    var reduceMotion = false

    private let stage = CALayer()
    private let body = CAShapeLayer()
    private let shackle = CAShapeLayer()
    private var isOpen: Bool?
    private var isRejected = false
    private var attempt = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        wantsLayer = true
        layer?.masksToBounds = false
        let box = CGRect(origin: .zero, size: Self.size)
        FaceUnlockMotion.withoutActions {
            stage.frame = box
            layer?.addSublayer(stage)
            shackle.frame = box
            shackle.fillColor = nil
            shackle.lineWidth = 1.9
            shackle.lineCap = .butt
            stage.addSublayer(shackle)
            body.frame = box
            body.path = CGPath(
                roundedRect: CGRect(x: 2, y: 3, width: 12, height: 8.6), cornerWidth: 2.3, cornerHeight: 2.3, transform: nil
            )
            stage.addSublayer(body)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { Self.size }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        FaceUnlockMotion.withoutActions { stage.position = CGPoint(x: bounds.midX, y: bounds.midY) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyScale()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        applyScale()
    }

    private func applyScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        FaceUnlockMotion.withoutActions { [body, shackle].forEach { $0.contentsScale = scale } }
    }

    private func shacklePath(open: Bool) -> CGPath {
        let lift: CGFloat = open ? 2.6 : 0
        let left: CGFloat = 4.6, right: CGFloat = 11.4
        let shoulder: CGFloat = 13 + lift
        let radius = (right - left) / 2
        let path = CGMutablePath()
        path.move(to: CGPoint(x: left, y: open ? shoulder - 0.4 : 11))
        path.addLine(to: CGPoint(x: left, y: shoulder))
        path.addCurve(
            to: CGPoint(x: left + radius, y: shoulder + radius),
            control1: CGPoint(x: left, y: shoulder + radius * 0.5523),
            control2: CGPoint(x: left + radius * 0.4477, y: shoulder + radius)
        )
        path.addCurve(
            to: CGPoint(x: right, y: shoulder),
            control1: CGPoint(x: right - radius * 0.4477, y: shoulder + radius),
            control2: CGPoint(x: right, y: shoulder + radius * 0.5523)
        )
        path.addLine(to: CGPoint(x: right, y: 11))
        return path
    }

    func update(phase: FaceUnlockPhase, attempt newAttempt: Int) {
        let newOpen = switch phase {
        case .awaitingKey, .unlocked: true
        case .recognized: isOpen ?? false
        case .hidden, .scanning, .rejected: false
        }
        let newRejected = phase == .rejected
        let isFirst = isOpen == nil
        let opened = isOpen != newOpen
        let shakes = !isFirst && ((newRejected && !isRejected) || (newAttempt > attempt && !newOpen))
        let tintChanged = isRejected != newRejected || isFirst
        isOpen = newOpen
        isRejected = newRejected
        attempt = newAttempt

        if opened {
            let path = shacklePath(open: newOpen)
            let from = shackle.presentation()?.path ?? shackle.path
            FaceUnlockMotion.withoutActions { shackle.path = path }
            if !isFirst, let from {
                let animation = CASpringAnimation(keyPath: "path")
                animation.mass = 1
                animation.stiffness = 260
                animation.damping = reduceMotion ? 33 : 17
                animation.fromValue = from
                animation.toValue = path
                animation.duration = animation.settlingDuration
                animation.preferredFrameRateRange = FaceUnlockMotion.frameRate
                shackle.add(animation, forKey: "path")
            }
        }
        if tintChanged {
            let color = (newRejected ? FaceUnlockMotion.orange : NSColor(white: 1, alpha: 0.85)).cgColor
            CATransaction.begin()
            CATransaction.setDisableActions(isFirst)
            CATransaction.setAnimationDuration(0.3)
            body.fillColor = color
            shackle.strokeColor = color
            CATransaction.commit()
        }
        if shakes, !reduceMotion {
            stage.add(FaceUnlockMotion.shake(amplitude: 3.2), forKey: "shake")
        }
        setAccessibilityLabel(newOpen ? String(localized: "Unlocked") : String(localized: "Locked"))
    }
}
