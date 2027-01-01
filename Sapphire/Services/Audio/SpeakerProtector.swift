import Foundation

struct SpeakerProtectionLimits {
    var subsonicHz: Double
    var subsonicIsSteep: Bool
    var bassHz: Double
    var bassPeak: Double
    var sustainedRMS: Double
    var ceiling: Float
    var followsSource: Bool

    static let standard = SpeakerProtectionLimits(
        subsonicHz: 25, subsonicIsSteep: false, bassHz: 90, bassPeak: 0.85, sustainedRMS: 0.398, ceiling: 0.97, followsSource: true)
    static let strong = SpeakerProtectionLimits(
        subsonicHz: 40, subsonicIsSteep: true, bassHz: 110, bassPeak: 0.5, sustainedRMS: 0.224, ceiling: 0.891, followsSource: false)

    static func limits(for level: SpeakerProtectionLevel) -> SpeakerProtectionLimits? {
        switch level {
        case .off: nil
        case .standard: .standard
        case .strong: .strong
        }
    }
}

final class SpeakerProtector {
    private typealias Frame = SIMD2<Double>

    private struct Biquad {
        var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
        var z1 = Frame.zero, z2 = Frame.zero

        static func highpass(_ hz: Double, q: Double, rate: Double) -> Biquad {
            let w = 2 * Double.pi * hz / rate, c = cos(w), alpha = sin(w) / (2 * q), a0 = 1 + alpha
            return Biquad(b0: (1 + c) / 2 / a0, b1: -(1 + c) / a0, b2: (1 + c) / 2 / a0, a1: -2 * c / a0, a2: (1 - alpha) / a0)
        }

        static func lowpass(_ hz: Double, q: Double, rate: Double) -> Biquad {
            let w = 2 * Double.pi * hz / rate, c = cos(w), alpha = sin(w) / (2 * q), a0 = 1 + alpha
            return Biquad(b0: (1 - c) / 2 / a0, b1: (1 - c) / a0, b2: (1 - c) / 2 / a0, a1: -2 * c / a0, a2: (1 - alpha) / a0)
        }

        @inline(__always)
        mutating func process(_ x: Frame) -> Frame {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }

        mutating func reset() { z1 = .zero; z2 = .zero }
    }

    private struct PeakHold {
        var value = 0.0
        var held = 0

        @inline(__always)
        mutating func update(_ peak: Double, holdChunks: Int, decay: Double) {
            if peak >= value {
                value = peak
                held = 0
            } else if held < holdChunks {
                held += 1
            } else {
                value = max(peak, value * decay)
            }
        }

        mutating func reset() { value = 0; held = 0 }
    }

    private static let chunk = 32
    private static let minimumBassGain = 0.1
    private static let sustainedSeconds = 3.0
    private static let fadeSeconds = 0.03

    private var limits: SpeakerProtectionLimits?
    private var activeLevel = SpeakerProtectionLevel.off
    private var rate = 0.0
    private var mix = 0.0

    private var subsonic1 = Biquad(), subsonic2 = Biquad(), bassMeter = Biquad(), sourceBassMeter = Biquad()
    private var bassPeak = PeakHold(), sourceBassPeak = PeakHold()
    private var power = 0.0
    private var sourcePower = 0.0
    private var holdChunks = 0
    private var bassDecay = 1.0
    private var shelfTangent = 0.0
    private var shelfState1 = Frame.zero, shelfState2 = Frame.zero
    private(set) var bassGain = 1.0
    private(set) var sustainedGain = 1.0

    private let scratch: UnsafeMutablePointer<SIMD2<Double>>

    init() {
        scratch = .allocate(capacity: Self.chunk)
        scratch.initialize(repeating: .zero, count: Self.chunk)
    }

    deinit { scratch.deallocate() }

    var ceiling: Float { limits?.ceiling ?? SpeakerProtectionLimits.standard.ceiling }

    @_optimize(speed)
    func observeSource(_ samples: UnsafePointer<Float>, frames: Int, channels: Int, gain: Float) {
        guard let limits, limits.followsSource, rate > 0, channels == 1 || channels == 2 else { return }
        let gain = Double(gain)
        var start = 0
        while start < frames {
            let count = min(Self.chunk, frames - start)
            var sum = 0.0, peak = 0.0
            for frame in start..<(start + count) {
                let x = Self.load(samples, frame: frame, channels: channels) * gain
                sum += (x * x).sum()
                peak = max(peak, abs(sourceBassMeter.process(x)).max())
            }
            if sum.isFinite, peak.isFinite {
                sourcePower += (sum / Double(2 * count) - sourcePower) * powerCoefficient(count)
                sourceBassPeak.update(peak, holdChunks: holdChunks, decay: bassDecay)
            } else {
                sourceBassMeter.reset()
            }
            start += count
        }
    }

    @_optimize(speed)
    func process(_ samples: UnsafeMutablePointer<Float>, frames: Int, channels: Int, level: SpeakerProtectionLevel, sampleRate: Double) {
        guard channels == 1 || channels == 2, frames > 0 else { return }
        if mix == 0, activeLevel != level || rate != sampleRate { activate(level, sampleRate: sampleRate) }
        guard let limits else { return }

        let target = activeLevel == level && rate == sampleRate ? 1.0 : 0.0
        let mixStep = 1 / (rate * Self.fadeSeconds)
        var start = 0
        while start < frames {
            let count = min(Self.chunk, frames - start)
            var bass = 0.0
            for index in 0..<count {
                let x = Self.load(samples, frame: start + index, channels: channels)
                let filtered = subsonic2.process(subsonic1.process(x))
                scratch[index] = filtered
                bass = max(bass, abs(bassMeter.process(filtered)).max())
            }
            guard bass.isFinite else {
                recover()
                (samples + start * channels).update(repeating: 0, count: count * channels)
                start += count
                continue
            }
            bassPeak.update(bass, holdChunks: holdChunks, decay: bassDecay)

            let allowedBass = limits.followsSource ? max(limits.bassPeak, sourceBassPeak.value) : limits.bassPeak
            let playedBass = bassPeak.value * sustainedGain
            let wantedBass = playedBass > allowedBass ? max(allowedBass / playedBass, Self.minimumBassGain) : 1
            bassGain += (wantedBass - bassGain) * 0.35
            if abs(bassGain - wantedBass) < 1e-5 { bassGain = wantedBass }
            var sum = shelve(count)

            if !sum.isFinite { recover(); sum = 0 }
            power += (sum / Double(2 * count) - power) * powerCoefficient(count)
            let allowedPower = limits.followsSource
                ? max(limits.sustainedRMS * limits.sustainedRMS, sourcePower)
                : limits.sustainedRMS * limits.sustainedRMS
            let nextGain = power > allowedPower ? (allowedPower / power).squareRoot() : 1
            let gainStep = (nextGain - sustainedGain) / Double(count)

            for index in 0..<count {
                sustainedGain += gainStep
                mix = target > mix ? min(mix + mixStep, 1) : max(mix - mixStep, target)
                let dry = Self.load(samples, frame: start + index, channels: channels)
                let wet = scratch[index] * sustainedGain
                Self.store(dry + (wet - dry) * mix, to: samples, frame: start + index, channels: channels)
            }
            sustainedGain = nextGain
            start += count
        }
    }

    @inline(__always)
    private func shelve(_ count: Int) -> Double {
        let amplitude = bassGain.squareRoot()
        let g = shelfTangent / amplitude.squareRoot()
        let k = 2.0.squareRoot()
        let a1 = 1 / (1 + g * (g + k)), a2 = g * a1, a3 = g * a2
        let m1 = k * (amplitude - 1), m2 = amplitude * amplitude - 1
        var sum = 0.0
        for index in 0..<count {
            let x = scratch[index]
            let v3 = x - shelfState2
            let v1 = a1 * shelfState1 + a2 * v3
            let v2 = shelfState2 + a2 * shelfState1 + a3 * v3
            shelfState1 = 2 * v1 - shelfState1
            shelfState2 = 2 * v2 - shelfState2
            let y = x + m1 * v1 + m2 * v2
            scratch[index] = y
            sum += (y * y).sum()
        }
        return sum
    }

    private func activate(_ level: SpeakerProtectionLevel, sampleRate: Double) {
        activeLevel = level
        rate = sampleRate
        limits = sampleRate >= 8000 ? SpeakerProtectionLimits.limits(for: level) : nil
        reset()
        guard let limits else { return }
        if limits.subsonicIsSteep {
            subsonic1 = .highpass(limits.subsonicHz, q: 0.5411961, rate: rate)
            subsonic2 = .highpass(limits.subsonicHz, q: 1.3065630, rate: rate)
        } else {
            subsonic1 = .highpass(limits.subsonicHz, q: 0.7071068, rate: rate)
            subsonic2 = Biquad()
        }
        bassMeter = .lowpass(limits.bassHz, q: 0.7071068, rate: rate)
        sourceBassMeter = bassMeter
        shelfTangent = tan(.pi * limits.bassHz * 1.8 / rate)
        let chunkSeconds = Double(Self.chunk) / rate
        holdChunks = Int(0.05 / chunkSeconds)
        bassDecay = exp(-chunkSeconds / 0.3)
    }

    private func recover() {
        subsonic1.reset(); subsonic2.reset(); bassMeter.reset()
        shelfState1 = .zero; shelfState2 = .zero
        scratch.update(repeating: .zero, count: Self.chunk)
    }

    private func reset() {
        recover()
        sourceBassMeter.reset()
        bassPeak.reset(); sourceBassPeak.reset()
        power = 0
        sourcePower = 0
        bassGain = 1
        sustainedGain = 1
    }

    @inline(__always)
    private func powerCoefficient(_ count: Int) -> Double { Double(count) / (rate * Self.sustainedSeconds) }

    @inline(__always)
    private static func load(_ samples: UnsafePointer<Float>, frame: Int, channels: Int) -> Frame {
        channels == 2
            ? Frame(Double(samples[frame * 2]), Double(samples[frame * 2 + 1]))
            : Frame(repeating: Double(samples[frame]))
    }

    @inline(__always)
    private static func store(_ value: Frame, to samples: UnsafeMutablePointer<Float>, frame: Int, channels: Int) {
        if channels == 2 {
            samples[frame * 2] = Float(value.x)
            samples[frame * 2 + 1] = Float(value.y)
        } else {
            samples[frame] = Float(value.x)
        }
    }
}

private func abs(_ value: SIMD2<Double>) -> SIMD2<Double> {
    SIMD2(Swift.abs(value.x), Swift.abs(value.y))
}
