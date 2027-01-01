import AppKit
import SwiftUI

struct FaceUnlockFullSymbol: NSViewRepresentable {
    var phase: FaceUnlockPhase
    var attempt = 0
    var size: CGFloat
    var confirmsWithSpace = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> FaceUnlockFullSymbolView {
        FaceUnlockFullSymbolView(side: size)
    }

    func updateNSView(_ view: FaceUnlockFullSymbolView, context: Context) {
        view.reduceMotion = reduceMotion
        view.side = size
        view.confirmsWithSpace = confirmsWithSpace
        view.update(phase: phase, attempt: attempt)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FaceUnlockFullSymbolView, context: Context) -> CGSize? {
        CGSize(width: size, height: size)
    }
}

enum FaceUnlockRingMotion {
    static let spinStart = 0.09
    static let spinEnd = 0.62
    static let settled = 0.8
    static let edge = 1.45
    static let restingAxis = 72 * Double.pi / 180

    enum Ring: CaseIterable { case first, second }

    static func turn(_ ring: Ring, at time: Double) -> (axis: Double, angle: Double) {
        let p = min(max((time - spinStart) / (spinEnd - spinStart), 0), 1)
        let e = 0.5 * p + 0.5 * p * p * (3 - 2 * p)
        let opening = edge * opened(at: time)
        switch ring {
        case .first:
            let start = 20 * Double.pi / 180
            return (start + (restingAxis - start) * e, (3 * .pi - edge) * e + opening)
        case .second:
            let start = 110 * Double.pi / 180
            return (start + (restingAxis + .pi - start) * e, -(3 * .pi + edge) * e + opening)
        }
    }

    static func faceTurn(at time: Double) -> (axis: Double, angle: Double) {
        (restingAxis, edge * (opened(at: time) - 1))
    }

    static func transform(_ turn: (axis: Double, angle: Double)) -> CATransform3D {
        let level = CATransform3DMakeRotation(-turn.axis, 0, 0, 1)
        let tipped = CATransform3DConcat(level, CATransform3DMakeRotation(turn.angle, 1, 0, 0))
        return CATransform3DConcat(tipped, CATransform3DMakeRotation(turn.axis, 0, 0, 1))
    }

    private static func opened(at time: Double) -> Double {
        let q = min(max((time - spinEnd) / (settled - spinEnd), 0), 1)
        return 1 - (1 - q) * (1 - q)
    }
}

final class FaceUnlockFullSymbolView: NSView {
    private enum Result { case face, returnKey }

    private struct Ghost {
        let layer = CAShapeLayer()
        let ring: FaceUnlockRingMotion.Ring
        let lag: CFTimeInterval
        let opacity: Float
    }

    static let idle = NSColor(white: 1, alpha: 0.68)
    static let green = NSColor(srgbRed: 0.44, green: 0.97, blue: 0.47, alpha: 1)

    var reduceMotion = false
    var side: CGFloat {
        didSet {
            guard side != oldValue else { return }
            setFrameSize(NSSize(width: side, height: side))
            invalidateIntrinsicContentSize()
            layOutShapes()
            settle(into: phase)
        }
    }

    var confirmsWithSpace = false {
        didSet {
            guard confirmsWithSpace != oldValue else { return }
            FaceUnlockMotion.withoutActions { returnKey.path = confirmPath() }
        }
    }

    private(set) var phase: FaceUnlockPhase = .hidden
    private var attempt = 0
    private var hasUpdated = false

    private let stage = CALayer()
    private let depth = CALayer()
    private let corners = CAReplicatorLayer()
    private let corner = CAShapeLayer()
    private let face = CAShapeLayer()
    private let resultFace = CAShapeLayer()
    private let returnKey = CAShapeLayer()
    private let ghosts: [Ghost] = FaceUnlockRingMotion.Ring.allCases.flatMap { ring in
        [(0, 1), (0.011, 0.5), (0.022, 0.34), (0.034, 0.22), (0.047, 0.12)].map { lag, opacity in
            Ghost(ring: ring, lag: lag, opacity: Float(opacity))
        }
    }

    private static let openCornerRadius: CGFloat = 0.21
    private static let gapStart: CGFloat = 0.26

    private var lineWidth: CGFloat { side * 0.06 }
    private var ringRadius: CGFloat { (side - lineWidth) / 2 }
    private var restingRing: CAShapeLayer { ghosts[0].layer }
    private var shapes: [CAShapeLayer] { [corner, face, resultFace, returnKey] + ghosts.map(\.layer) }

    init(side: CGFloat) {
        self.side = side
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        layer?.masksToBounds = false
        FaceUnlockMotion.withoutActions {
            layer?.addSublayer(stage)
            stage.addSublayer(depth)
            for ghost in ghosts.reversed() { depth.addSublayer(ghost.layer) }
            depth.addSublayer(resultFace)
            stage.addSublayer(corners)
            corners.instanceCount = 4
            corners.instanceTransform = CATransform3DMakeRotation(.pi / 2, 0, 0, 1)
            corners.addSublayer(corner)
            stage.addSublayer(face)
            stage.addSublayer(returnKey)
        }
        layOutShapes()
        settle(into: .hidden)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: side, height: side) }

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

    #if DEBUG
    struct RestingAppearance: Equatable {
        var brackets = false
        var ring = false
        var face = false
        var returnKey = false
    }

    var restingAppearance: RestingAppearance {
        RestingAppearance(
            brackets: corners.opacity > 0,
            ring: restingRing.opacity > 0,
            face: face.opacity > 0 || resultFace.opacity > 0,
            returnKey: returnKey.opacity > 0
        )
    }

    var isLooping: Bool {
        shapes.contains { shape in
            (shape.animationKeys() ?? []).contains { (shape.animation(forKey: $0)?.repeatCount ?? 0) > 1 }
        }
    }
    #endif

    static func label(for phase: FaceUnlockPhase) -> String {
        switch phase {
        case .hidden: ""
        case .scanning: String(localized: "Looking for your face…")
        case .recognized, .awaitingKey: String(localized: "Face ID recognized you")
        case .unlocked: String(localized: "Unlocked")
        case .rejected: String(localized: "Face not recognized")
        }
    }

    func update(phase newPhase: FaceUnlockPhase, attempt newAttempt: Int) {
        let missedAttempt = hasUpdated && newAttempt > attempt
        attempt = newAttempt
        let previous = phase
        phase = newPhase
        setAccessibilityLabel(Self.label(for: newPhase))
        guard hasUpdated else {
            hasUpdated = true
            if newPhase.showsRing, !reduceMotion {
                settle(into: .scanning)
                spin(into: newPhase == .awaitingKey ? .returnKey : .face)
            } else {
                settle(into: newPhase)
            }
            if newPhase != .hidden { appear() }
            return
        }
        if newPhase != previous {
            transition(from: previous, to: newPhase)
        } else if missedAttempt, newPhase == .scanning {
            shake()
        }
    }

    private func applyScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        FaceUnlockMotion.withoutActions { shapes.forEach { $0.contentsScale = scale } }
    }

    private func layOutShapes() {
        let box = CGRect(x: 0, y: 0, width: side, height: side)
        var perspective = CATransform3DIdentity
        perspective.m34 = -1 / (side * 3.4)
        FaceUnlockMotion.withoutActions {
            stage.bounds = box
            stage.position = CGPoint(x: bounds.midX, y: bounds.midY)
            depth.frame = box
            depth.sublayerTransform = perspective
            corners.frame = box
            for shape in shapes {
                shape.bounds = box
                shape.position = CGPoint(x: side / 2, y: side / 2)
                shape.fillColor = nil
                shape.lineWidth = lineWidth
                shape.lineCap = .round
                shape.lineJoin = .round
            }
            let circle = CGPath(
                ellipseIn: box.insetBy(dx: lineWidth / 2, dy: lineWidth / 2), transform: nil
            )
            ghosts.forEach { $0.layer.path = circle }
            face.path = facePath()
            resultFace.path = facePath()
            returnKey.path = confirmPath()
        }
    }

    private func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * side, y: y * side) }

    private func facePath() -> CGPath {
        let path = CGMutablePath()
        for x in [0.31, 0.69] as [CGFloat] {
            path.move(to: point(x, 0.665))
            path.addLine(to: point(x, 0.575))
        }
        path.move(to: point(0.515, 0.665))
        path.addLine(to: point(0.515, 0.49))
        path.addQuadCurve(to: point(0.46, 0.435), control: point(0.515, 0.435))
        path.move(to: point(0.345, 0.32))
        path.addQuadCurve(to: point(0.655, 0.32), control: point(0.5, 0.19))
        return path
    }

    private func confirmPath() -> CGPath {
        let path = CGMutablePath()
        if confirmsWithSpace {
            path.addLines(between: [point(0.27, 0.55), point(0.27, 0.42), point(0.73, 0.42), point(0.73, 0.55)])
            return path
        }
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

    private func setCorner(open: Bool) {
        corner.path = cornerPath(radius: open ? Self.openCornerRadius : 0.5)
        corner.strokeStart = open ? Self.gapStart : 0
        corner.strokeEnd = open ? 1 - Self.gapStart : 1
    }

    private func settle(into phase: FaceUnlockPhase) {
        let isRing = phase.showsRing
        FaceUnlockMotion.withoutActions {
            removeMotion()
            stage.opacity = phase == .hidden ? 0 : phase == .rejected ? 0.55 : 1
            corners.opacity = isRing ? 0 : 1
            setCorner(open: !isRing)
            face.opacity = isRing ? 0 : 1
            for (index, ghost) in ghosts.enumerated() {
                ghost.layer.opacity = isRing && index == 0 ? 1 : 0
                ghost.layer.transform = CATransform3DIdentity
            }
            resultFace.opacity = isRing && phase != .awaitingKey ? 1 : 0
            resultFace.transform = CATransform3DIdentity
            returnKey.opacity = phase == .awaitingKey ? 1 : 0
            shapes.forEach { $0.strokeColor = (isRing ? Self.green : Self.idle).cgColor }
        }
    }

    private func removeMotion() {
        stage.removeAllAnimations()
        corners.removeAllAnimations()
        shapes.forEach { $0.removeAllAnimations() }
    }

    private func appear() {
        animate(stage, "opacity", from: 0, to: stage.opacity, duration: 0.3, delay: reduceMotion ? 0 : 0.08)
        guard !reduceMotion else { return }
        animate(stage, "transform.scale", from: 0.86, to: 1, duration: 0.42, delay: 0.08)
    }

    private func transition(from previous: FaceUnlockPhase, to next: FaceUnlockPhase) {
        if reduceMotion {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.25
            layer?.add(fade, forKey: "crossfade")
            settle(into: next)
            return
        }
        switch next {
        case .hidden:
            animate(stage, "opacity", to: 0, duration: 0.2)
        case .scanning:
            if previous == .hidden {
                settle(into: .scanning)
                appear()
            } else {
                if previous.showsRing { reopen() }
                stage.removeAnimation(forKey: "shake")
                animate(stage, "opacity", to: 1, duration: 0.2)
            }
        case .recognized, .awaitingKey, .unlocked:
            let result: Result = next == .awaitingKey ? .returnKey : .face
            if previous.showsRing {
                show(result)
            } else {
                if previous == .hidden { settle(into: .scanning) }
                spin(into: result)
            }
        case .rejected:
            if previous == .hidden {
                settle(into: .scanning)
                appear()
            } else if previous.showsRing {
                reopen()
            }
            shake(delay: previous.showsRing || previous == .hidden ? 0.16 : 0)
            animate(stage, "opacity", from: 1, to: 0.55, duration: 0.4, delay: 0.75)
        }
    }

    private func spin(into result: Result) {
        let now = CACurrentMediaTime()
        let close = 0.13
        stage.removeAnimation(forKey: "shake")
        animate(stage, "opacity", to: 1, duration: 0.1)
        tint(Self.green, duration: 0.12)

        animate(face, "opacity", to: 0, duration: close)
        FaceUnlockMotion.withoutActions {
            corners.opacity = 1
            returnKey.opacity = 0
        }
        animate(corner, "path", to: cornerPath(radius: 0.5), duration: close)
        animate(corner, "strokeStart", to: 0, duration: close)
        animate(corner, "strokeEnd", to: 1, duration: close)
        animate(corners, "opacity", from: 1, to: 0, duration: 0.07, begin: now + FaceUnlockRingMotion.spinStart)

        let end = FaceUnlockRingMotion.settled
        for (index, ghost) in ghosts.enumerated() {
            let begin = now + ghost.lag
            let turn = CAKeyframeAnimation(keyPath: "transform")
            turn.values = (0...72).map {
                NSValue(caTransform3D: FaceUnlockRingMotion.transform(
                    FaceUnlockRingMotion.turn(ghost.ring, at: end * Double($0) / 72)
                ))
            }
            turn.duration = end
            turn.beginTime = begin
            turn.fillMode = .both
            turn.calculationMode = .linear
            turn.preferredFrameRateRange = FaceUnlockMotion.frameRate
            ghost.layer.add(turn, forKey: "transform")

            let staysForLanding = ghost.ring == .first
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            let last: Float = index == 0 ? 1 : 0
            let leave = staysForLanding ? FaceUnlockRingMotion.spinEnd : FaceUnlockRingMotion.spinEnd - 0.12
            fade.values = [0, 0, ghost.opacity, ghost.opacity, last, last]
            fade.keyTimes = [
                0, FaceUnlockRingMotion.spinStart / end, (FaceUnlockRingMotion.spinStart + 0.05) / end,
                leave / end, min(1, (leave + 0.12) / end), 1,
            ].map { NSNumber(value: $0) }
            fade.duration = end
            fade.beginTime = begin
            fade.fillMode = .backwards
            FaceUnlockMotion.withoutActions { ghost.layer.opacity = last }
            ghost.layer.add(fade, forKey: "opacity")
        }

        FaceUnlockMotion.withoutActions { resultFace.opacity = 0 }
        let landing = now + FaceUnlockRingMotion.spinEnd
        switch result {
        case .face:
            let turn = CAKeyframeAnimation(keyPath: "transform")
            let duration = FaceUnlockRingMotion.settled - FaceUnlockRingMotion.spinEnd
            turn.values = (0...24).map {
                NSValue(caTransform3D: FaceUnlockRingMotion.transform(
                    FaceUnlockRingMotion.faceTurn(at: FaceUnlockRingMotion.spinEnd + duration * Double($0) / 24)
                ))
            }
            turn.duration = duration
            turn.beginTime = landing
            turn.fillMode = .backwards
            turn.preferredFrameRateRange = FaceUnlockMotion.frameRate
            resultFace.add(turn, forKey: "transform")
            animate(resultFace, "opacity", from: 0, to: 1, duration: 0.1, begin: landing)
        case .returnKey:
            animate(returnKey, "opacity", from: 0, to: 1, duration: 0.16, begin: landing + 0.06)
        }
    }

    private func show(_ result: Result) {
        animate(resultFace, "opacity", to: result == .face ? 1 : 0, duration: 0.18, onlyIfChanged: true)
        animate(returnKey, "opacity", to: result == .returnKey ? 1 : 0, duration: 0.18, onlyIfChanged: true)
    }

    private func reopen() {
        let duration = 0.17
        ghosts.forEach { animate($0.layer, "opacity", to: 0, duration: duration * 0.7) }
        animate(resultFace, "opacity", to: 0, duration: duration * 0.7)
        animate(returnKey, "opacity", to: 0, duration: duration * 0.7)
        animate(corners, "opacity", to: 1, duration: duration * 0.6)
        animate(corner, "path", to: cornerPath(radius: Self.openCornerRadius), duration: duration)
        animate(corner, "strokeStart", to: Self.gapStart, duration: duration)
        animate(corner, "strokeEnd", to: 1 - Self.gapStart, duration: duration)
        animate(face, "opacity", to: 1, duration: duration)
        tint(Self.idle, duration: duration)
    }

    private func shake(delay: CFTimeInterval = 0) {
        guard !reduceMotion else { return }
        let animation = FaceUnlockMotion.shake(amplitude: side * 0.16)
        animation.beginTime = CACurrentMediaTime() + delay
        stage.add(animation, forKey: "shake")
    }

    private func tint(_ color: NSColor, duration: CFTimeInterval) {
        shapes.forEach { animate($0, "strokeColor", to: color.cgColor, duration: duration) }
    }

    private func animate(
        _ layer: CALayer, _ keyPath: String, from: Any? = nil, to: Any, duration: CFTimeInterval,
        delay: CFTimeInterval = 0, begin: CFTimeInterval? = nil, onlyIfChanged: Bool = false
    ) {
        if onlyIfChanged, let target = to as? Int, let current = layer.value(forKeyPath: keyPath) as? NSNumber,
           current.doubleValue == Double(target) { return }
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from ?? layer.presentation()?.value(forKeyPath: keyPath) ?? layer.value(forKeyPath: keyPath)
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        animation.preferredFrameRateRange = FaceUnlockMotion.frameRate
        animation.fillMode = .backwards
        if let begin {
            animation.beginTime = begin
        } else if delay > 0 {
            animation.beginTime = CACurrentMediaTime() + delay
        }
        FaceUnlockMotion.withoutActions { layer.setValue(to, forKeyPath: keyPath) }
        layer.add(animation, forKey: keyPath)
    }
}
