//
//  MusicSpectrumBars.swift
//  Sapphire
//

import AppKit
import Combine
import QuartzCore
import SwiftUI

struct MusicSpectrumBars: NSViewRepresentable, Equatable {
    let request: MusicSpectrum.Request?
    let count: Int
    let thickness: CGFloat
    let scale: CGFloat
    let colors: [Color]

    func makeNSView(context: Context) -> SpectrumLayerView {
        SpectrumLayerView(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
    }

    func updateNSView(_ view: SpectrumLayerView, context: Context) { view.configure(self) }

    static func dismantleNSView(_ view: SpectrumLayerView, coordinator: ()) {
        view.detach()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SpectrumLayerView, context: Context) -> CGSize? {
        CGSize(width: 22, height: 22)
    }
}

/// A parked notch can remain mounted in SwiftUI. Only retain a spectrum while
/// the actual AppKit host is visible, including across display and Space changes.
final class SpectrumLayerView: NSView {
    private var configuration: MusicSpectrumBars?
    private var bars: [CAGradientLayer] = []
    private var observers: Set<AnyCancellable> = []
    private var suspended = Set<Notification.Name>()
    private var spectrum: MusicSpectrum?
    private var frames: AnyCancellable?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(_ config: MusicSpectrumBars) {
        guard configuration != config else { return }
        let updateColors = configuration?.colors != config.colors || bars.count != config.count
        configuration = config
        wantsLayer = true
        if bars.count != config.count {
            bars.forEach { $0.removeFromSuperlayer() }
            bars = (0..<config.count).map { _ in
                let bar = CAGradientLayer()
                bar.startPoint = CGPoint(x: 0.5, y: 0)
                bar.endPoint = CGPoint(x: 0.5, y: 1)
                layer?.addSublayer(bar)
                return bar
            }
        }
        if updateColors {
            let colors = config.colors.map { NSColor($0).cgColor }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for bar in bars { bar.colors = colors.count == 1 ? colors + colors : colors }
            CATransaction.commit()
        }
        reconcile()
        render(spectrum?.frames.value ?? [])
    }

    override func layout() {
        super.layout()
        reconcile()
        render(spectrum?.frames.value ?? [])
    }

    override func viewDidHide() {
        super.viewDidHide()
        releaseSpectrum()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        reconcile()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.removeAll()
        suspended.removeAll()
        guard let window else {
            releaseSpectrum()
            return
        }
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didChangeScreenNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            NotificationCenter.default.publisher(for: name, object: window)
                .sink { [weak self] _ in self?.reconcile() }.store(in: &observers)
        }
        window.publisher(for: \.alphaValue, options: [.new])
            .sink { [weak self] _ in self?.reconcile() }.store(in: &observers)
        // Notch transitions can fade a retained host to zero without removing it.
        var parent = superview
        while let view = parent {
            if let layer = view.layer, view is NotchHostedContentView || view is NotchWidgetPlaneContainer {
                layer.publisher(for: \.opacity, options: [.new])
                    .map { $0 > 0 }.removeDuplicates()
                    .sink { [weak self] _ in self?.reconcile() }.store(in: &observers)
            }
            parent = view.superview
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for (pause, resume) in [(NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification),
                                (NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification),
                                (NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification)] {
            workspace.publisher(for: pause).sink { [weak self] _ in
                self?.suspended.insert(pause)
                self?.releaseSpectrum()
            }.store(in: &observers)
            workspace.publisher(for: resume).sink { [weak self] _ in
                self?.suspended.remove(pause)
                self?.reconcile()
            }.store(in: &observers)
        }
        reconcile()
    }

    func detach() {
        configuration = nil
        observers.removeAll()
        releaseSpectrum()
    }

    private var canRender: Bool {
        guard suspended.isEmpty, let window, window.isVisible, window.alphaValue > 0,
              window.occlusionState.contains(.visible), !window.isMiniaturized,
              !isHiddenOrHasHiddenAncestor, !visibleRect.isEmpty else { return false }
        if let notch = window as? DynamicFocusWindow, notch.isNotchHidden || notch.isDisplayDetached { return false }
        var parent = superview
        while let view = parent {
            if view is NotchHostedContentView || view is NotchWidgetPlaneContainer,
               view.layer?.opacity == 0 { return false }
            parent = view.superview
        }
        return true
    }

    private func reconcile() {
        guard let request = configuration?.request, canRender else {
            releaseSpectrum()
            return
        }
        guard spectrum?.request != request else { return }
        releaseSpectrum()
        let spectrum = MusicSpectrum.shared(for: request)
        self.spectrum = spectrum
        frames = spectrum.frames.sink { [weak self] in self?.render($0) }
    }

    private func releaseSpectrum() {
        guard spectrum != nil else { return }
        frames = nil
        spectrum = nil
        render([])
    }

    // Geometry and gradients are retained between FFT frames. Update only
    // height when levels change, with the capsule centered on the same axis.
    func render(_ levels: [Float]) {
        guard let config = configuration, !bars.isEmpty, !bounds.isEmpty else { return }
        let count = CGFloat(bars.count)
        let width = min(config.thickness, max(0, bounds.width - count + 1) / count)
        let spacing = min(3, (bounds.width - count * width) / max(1, count - 1))
        let start = bounds.midX - (count - 1) * (width + spacing) / 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in bars.enumerated() {
            let value = index < levels.count ? CGFloat(levels[index]) : 0
            let height = width + (bounds.height - width) * value * config.scale
            let position = CGPoint(x: start + CGFloat(index) * (width + spacing), y: bounds.midY)
            if bar.position != position { bar.position = position }
            if bar.cornerRadius != width / 2 { bar.cornerRadius = width / 2 }
            let size = CGSize(width: width, height: height)
            if bar.bounds.size != size { bar.bounds = CGRect(origin: .zero, size: size) }
        }
        CATransaction.commit()
    }
}
