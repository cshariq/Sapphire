//
//  MusicSpectrum.swift
//  Sapphire
//

import Accelerate
import AVFoundation
import Combine
import os

/// The tap lends us its buffers only for the duration of the callback. Keep just
/// the latest window, skipping a write if the analysis queue is taking a snapshot.
final class MusicSpectrumAnalyzer {
    private static let size = 2048
    private struct Window {
        var left = [Float](repeating: 0, count: size)
        var right = [Float](repeating: 0, count: size)
        var sampleRate: Double = 0
        var hasNewSamples = false
    }

    private let input = OSAllocatedUnfairLock(initialState: Window())
    private let fft: FFTSetup
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
    private var real = [Float](repeating: 0, count: size)
    private var imaginary = [Float](repeating: 0, count: size)
    private var power = [Float](repeating: 0, count: size)
    private var levels: [Float]

    init?(barCount: Int) {
        guard (1...6).contains(barCount),
              let fft = vDSP_create_fftsetup(vDSP_Length(Self.size.trailingZeroBitCount), FFTRadix(kFFTRadix2)) else { return nil }
        self.fft = fft
        levels = Array(repeating: 0, count: barCount)
    }

    deinit { vDSP_destroy_fftsetup(fft) }

    func consume(_ buffer: AVAudioPCMBuffer) {
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frames > 0, channels > 0, let data = buffer.floatChannelData else { return }
        let stride = buffer.format.isInterleaved ? channels : 1
        let count = min(frames, Self.size)
        let offset = (frames - count) * stride
        let left = data[0] + offset
        let right = channels == 1 ? left : (buffer.format.isInterleaved ? left + 1 : data[1] + offset)

        func append(_ source: UnsafePointer<Float>, to samples: inout [Float]) {
            samples.withUnsafeMutableBufferPointer { samples in
                let base = samples.baseAddress!
                let kept = Self.size - count
                memmove(base, base + count, kept * MemoryLayout<Float>.stride)
                var gain: Float = 1
                vDSP_vsmul(source, vDSP_Stride(stride), &gain, base + kept, 1, vDSP_Length(count))
            }
        }
        _ = input.withLockIfAvailableUnchecked { samples in
            append(left, to: &samples.left)
            append(right, to: &samples.right)
            samples.sampleRate = buffer.format.sampleRate
            samples.hasNewSamples = true
        }
    }

    /// Called only on the analysis queue, at display cadence. Decay on missing
    /// callbacks too, so a stalled player cannot leave the bars frozen at a peak.
    func nextLevels(lowPower: Bool = false) -> [Float] {
        // Preserve the same decay time when rendering every other frame.
        let release: Float = lowPower ? 1 - 0.64 * 0.64 : 0.36
        let rate = input.withLock { samples -> Double in
            guard samples.hasNewSamples else { return 0 }
            samples.hasNewSamples = false
            real.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: samples.left, count: Self.size) }
            imaginary.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: samples.right, count: Self.size) }
            return samples.sampleRate
        }
        if rate.isFinite, rate > 80 {
            transform()
            let hzPerBin = rate / Double(Self.size)
            let ratio = pow(min(16_000, rate / 2) / 40, 1 / Double(levels.count))
            var start = Int(ceil(40 / hzPerBin))
            for bar in levels.indices {
                let end = min(Self.size / 2, Int(ceil(40 * pow(ratio, Double(bar + 1)) / hzPerBin)))
                var energy: Float = 0
                if end > start {
                    power.withUnsafeBufferPointer { bins in
                        vDSP_sve(bins.baseAddress! + start, 1, &energy, vDSP_Length(end - start))
                        var mirror: Float = 0
                        vDSP_sve(bins.baseAddress! + Self.size - end + 1, 1, &mirror, vDSP_Length(end - start))
                        energy += mirror
                    }
                }
                // Hann-windowed stereo power, scaled so a full-scale sine is 0 dB.
                let db = 10 * log10f(max(energy * (8.0 / 3.0) / Float(Self.size * Self.size), 1e-10))
                smooth(bar, target: Self.level(forDecibels: db), release: release)
                start = end
            }
        } else {
            for bar in levels.indices { smooth(bar, target: 0, release: release) }
        }
        return levels
    }

    static func level(forDecibels db: Float) -> Float {
        // Reserve full height for 0 dBFS peaks. The curve leaves headroom
        // for transients even in tracks with a loud, sustained bass line.
        guard db.isFinite else { return 0 }
        let normalized = min(1, max(0, (db + 52) / 52))
        return normalized * normalized
    }

    private func smooth(_ bar: Int, target: Float, release: Float) {
        levels[bar] += (target - levels[bar]) * (target > levels[bar] ? 0.85 : release)
        if levels[bar] < 0.001 { levels[bar] = 0 }
    }

    private func transform() {
        // Pack L and R into one complex FFT. Summing the energy of opposite
        // bins cancels the cross terms, preserving even out-of-phase stereo.
        let n = vDSP_Length(Self.size)
        real.withUnsafeMutableBufferPointer { re in
            imaginary.withUnsafeMutableBufferPointer { im in
                vDSP_vmul(re.baseAddress!, 1, window, 1, re.baseAddress!, 1, n)
                vDSP_vmul(im.baseAddress!, 1, window, 1, im.baseAddress!, 1, n)
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                vDSP_fft_zip(fft, &split, 1, vDSP_Length(Self.size.trailingZeroBitCount), FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &power, 1, n)
            }
        }
    }
}

/// All visible copies of the current player's waveform share one unmuted tap.
/// Releasing the last view stops capture, including when playback is paused.
@MainActor
final class MusicSpectrum {
    struct Request: Equatable {
        let processID: pid_t
        let barCount: Int
        let route: MusicWaveformOutput.Route?

        init?(style: MusicLiveActivityWaveformStyle, isPlaying: Bool, isStatic: Bool,
              barCount: Int, processID: pid_t?, route: MusicWaveformOutput.Route? = nil) {
            guard #available(macOS 14.2, *), style == .spectrum, isPlaying, !isStatic,
                  (1...6).contains(barCount), let pid = processID, pid > 0 else { return nil }
            self.processID = pid
            self.barCount = barCount
            self.route = route
        }
    }

    private static weak var current: MusicSpectrum?
    nonisolated private static let queue = DispatchQueue(label: "com.shariq.sapphire.music-spectrum", qos: .userInitiated)

    static func shared(for request: Request) -> MusicSpectrum {
        if let current, current.request == request { return current }
        let result = MusicSpectrum(request)
        current = result
        return result
    }

    nonisolated static func framesPerSecond(lowPower: Bool) -> Int { lowPower ? 15 : 30 }

    let request: Request
    // Only the layer views subscribe. No frame data participates in SwiftUI observation.
    let frames = CurrentValueSubject<[Float], Never>([])
    private let worker = Worker()
    private var powerObserver: AnyCancellable?

    private init(_ request: Request) {
        self.request = request
        let worker = self.worker
        let queue = Self.queue
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        queue.async { worker.setLowPower(lowPower) }
        powerObserver = NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
            .map { _ in ProcessInfo.processInfo.isLowPowerModeEnabled }
            .removeDuplicates()
            .sink { [weak worker] lowPower in
                queue.async { [weak worker] in worker?.setLowPower(lowPower) }
            }
        // Metadata can precede Core Audio registration. Don't open a tap for
        // transient views that have already left the screen by the deadline.
        queue.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak worker, weak self] in
            worker?.start(request, queue: queue) { [weak self] frame in
                guard let self, self.frames.value != frame else { return }
                self.frames.send(frame)
            }
        }
    }

    deinit {
        let worker = worker
        Self.queue.async { worker.stop() }
    }

    /// Confined to the analysis queue, including cancellation and changes in cadence.
    private final class Worker: @unchecked Sendable {
        private var lowPower = false
        private var stopped = false
        private var timer: DispatchSourceTimer?
        private var subscription: AnyCancellable?

        func start(_ request: Request, queue: DispatchQueue, deliver: @escaping @MainActor ([Float]) -> Void) {
            guard #available(macOS 14.2, *), !stopped,
                  let analyzer = MusicSpectrumAnalyzer(barCount: request.barCount) else { return }
            do {
                subscription = try MusicAudioCapture.shared.subscribe(
                    processID: request.processID, purpose: .spectrum, onBuffer: analyzer.consume
                )
            } catch {
                Logger(subsystem: "com.shariq.sapphire", category: "music-spectrum")
                    .info("Music spectrum unavailable: \(error.localizedDescription, privacy: .public)")
                return
            }

            let timer = DispatchSource.makeTimerSource(queue: queue)
            self.timer = timer
            // Skip stale work instead of queueing frames when the UI is busy.
            let ready = DispatchSemaphore(value: 1)
            timer.setEventHandler { [weak self] in
                guard let self, !self.stopped, ready.wait(timeout: .now()) == .success else { return }
                let frame = analyzer.nextLevels(lowPower: self.lowPower)
                DispatchQueue.main.async {
                    defer { ready.signal() }
                    deliver(frame)
                }
            }
            schedule()
            timer.activate()
        }

        func setLowPower(_ enabled: Bool) {
            guard enabled != lowPower else { return }
            lowPower = enabled
            schedule()
        }

        private func schedule() {
            let interval = 1_000_000_000 / MusicSpectrum.framesPerSecond(lowPower: lowPower)
            timer?.schedule(deadline: .now(), repeating: .nanoseconds(interval),
                            leeway: .milliseconds(lowPower ? 6 : 3))
        }

        func stop() {
            stopped = true
            timer?.cancel()
            timer = nil
            subscription?.cancel()
            subscription = nil
        }
    }
}
