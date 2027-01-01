import AppKit
import Darwin
import os

final class MixerExternalSource: @unchecked Sendable {
    struct Reader {
        fileprivate var position: Double = -1
        fileprivate var fill: Double = 0
        fileprivate var generation = -1
    }

    let bundleID: String
    let symbolName: String

    private let lock: UnsafeMutablePointer<os_unfair_lock_s>
    private static let capacity = 1 << 17
    private static let mask = capacity - 1
    private let ring: UnsafeMutablePointer<Float>
    private var written = 0
    private var sourceRate: Double = 44_100
    private var generation = 0
    private var active = false
    private var name: String
    private var lastReadNanos: UInt64 = 0

    var onActiveChanged: (@MainActor () -> Void)?

    init(bundleID: String, name: String, symbolName: String) {
        self.bundleID = bundleID
        self.name = name
        self.symbolName = symbolName
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock_s())
        ring = .allocate(capacity: Self.capacity * 2)
        ring.initialize(repeating: 0, count: Self.capacity * 2)
    }

    deinit {
        ring.deallocate()
        lock.deinitialize(count: 1)
        lock.deallocate()
    }

    var isActive: Bool {
        os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }
        return active
    }

    var displayName: String {
        os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }
        return name
    }

    var hasActiveReader: Bool {
        os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }
        guard lastReadNanos != 0 else { return false }
        return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- lastReadNanos < 400_000_000
    }

    @MainActor
    func setActive(_ isActive: Bool, name: String? = nil) {
        os_unfair_lock_lock(lock)
        let changed = active != isActive
        active = isActive
        if let name, !name.isEmpty { self.name = name }
        if !isActive {
            written = 0
            generation &+= 1
            lastReadNanos = 0
        }
        os_unfair_lock_unlock(lock)
        if changed { onActiveChanged?() }
    }

    func write(int16 pcm: Data, channels: Int, sampleRate: Double) {
        let channels = max(1, min(channels, 2))
        let frames = pcm.count / (2 * channels)
        guard frames > 0, sampleRate > 0 else { return }
        pcm.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            let samples = base.assumingMemoryBound(to: Int16.self)
            let scale: Float = 1.0 / 32768.0
            os_unfair_lock_lock(lock)
            defer { os_unfair_lock_unlock(lock) }
            guard active else { return }
            if sampleRate != sourceRate {
                sourceRate = sampleRate
                written = 0
                generation &+= 1
            }
            for frame in 0..<frames {
                let slot = ((written + frame) & Self.mask) * 2
                if channels == 2 {
                    ring[slot] = Float(Int16(littleEndian: samples[frame * 2])) * scale
                    ring[slot + 1] = Float(Int16(littleEndian: samples[frame * 2 + 1])) * scale
                } else {
                    let value = Float(Int16(littleEndian: samples[frame])) * scale
                    ring[slot] = value
                    ring[slot + 1] = value
                }
            }
            written += frames
        }
    }

    @_optimize(speed)
    func read(into output: UnsafeMutablePointer<Float>, frames: Int, outputRate: Double, reader: inout Reader) {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        lastReadNanos = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)

        guard active, frames > 0, outputRate > 0 else {
            output.update(repeating: 0, count: frames * 2)
            return
        }
        if reader.generation != generation {
            reader.generation = generation
            reader.position = -1
        }
        let target = sourceRate * 0.09
        let writtenFrames = Double(written)
        var available = writtenFrames - reader.position
        if reader.position < 0 || available < 0 || available > Double(Self.capacity - 8192) {
            guard writtenFrames >= target + 4 else {
                output.update(repeating: 0, count: frames * 2)
                return
            }
            reader.position = writtenFrames - target
            reader.fill = target
            available = target
        }

        reader.fill += (available - reader.fill) * 0.02
        let correction = min(max((reader.fill - target) / target * 0.01, -0.005), 0.005)
        let step = sourceRate / outputRate * (1 + correction)
        guard available >= Double(frames) * step + 3 else {
            output.update(repeating: 0, count: frames * 2)
            reader.position = -1
            return
        }

        var position = reader.position
        for frame in 0..<frames {
            let index = Int(position)
            let t = Float(position - Double(index))
            let s0 = ((index - 1) & Self.mask) * 2
            let s1 = (index & Self.mask) * 2
            let s2 = ((index + 1) & Self.mask) * 2
            let s3 = ((index + 2) & Self.mask) * 2
            output[frame * 2] = Self.hermite(ring[s0], ring[s1], ring[s2], ring[s3], t)
            output[frame * 2 + 1] = Self.hermite(ring[s0 + 1], ring[s1 + 1], ring[s2 + 1], ring[s3 + 1], t)
            position += step
        }
        reader.position = position
    }

    @inline(__always)
    private static func hermite(_ xm1: Float, _ x0: Float, _ x1: Float, _ x2: Float, _ t: Float) -> Float {
        let c = (x1 - xm1) * 0.5
        let v = x0 - x1
        let w = c + v
        let a = w + v + (x2 - x0) * 0.5
        let b = w + a
        return ((a * t - b) * t + c) * t + x0
    }
}

enum MixerExternalSources {
    static let phone = MixerExternalSource(
        bundleID: "com.shariq.sapphire.virtual.phone-audio",
        name: String(localized: "Phone Audio"),
        symbolName: "iphone.gen3"
    )

    static let all: [MixerExternalSource] = [phone]

    static func source(for bundleID: String) -> MixerExternalSource? {
        all.first { $0.bundleID == bundleID }
    }

    static func isExternal(_ bundleID: String) -> Bool { source(for: bundleID) != nil }

    @MainActor
    static func icon(for source: MixerExternalSource) -> NSImage {
        if let cached = iconCache[source.bundleID] { return cached }
        let size = NSSize(width: 64, height: 64)
        let image = NSImage(size: size, flipped: false) { rect in
            let tile = NSBezierPath(roundedRect: rect.insetBy(dx: 2, dy: 2), xRadius: 14, yRadius: 14)
            NSGradient(colors: [NSColor.systemGreen, NSColor.systemGreen.blended(withFraction: 0.35, of: .black) ?? .systemGreen])?
                .draw(in: tile, angle: -90)
            let config = NSImage.SymbolConfiguration(pointSize: 32, weight: .semibold)
                .applying(.init(paletteColors: [.white]))
            if let symbol = NSImage(systemSymbolName: source.symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(config) {
                let symbolSize = symbol.size
                symbol.draw(in: NSRect(
                    x: rect.midX - symbolSize.width / 2, y: rect.midY - symbolSize.height / 2,
                    width: symbolSize.width, height: symbolSize.height))
            }
            return true
        }
        iconCache[source.bundleID] = image
        return image
    }

    @MainActor private static var iconCache: [String: NSImage] = [:]
}
