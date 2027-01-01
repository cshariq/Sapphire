//
//  SpeakerProtectionTests.swift
//  Sapphire
//
//  Created by Shariq Charolia on 2026-12-21

import XCTest
@testable import Sapphire

final class SpeakerProtectionTests: XCTestCase {
    private let rate = 48000.0

    /// Runs stereo audio the way a tap does: source reading, gain, protection, limiter, in 512-frame buffers.
    private func render(
        _ source: [Float], gain: Float, sourceGain: Float = 1, level: SpeakerProtectionLevel, limiting: Bool = false,
        change: (at: Int, to: SpeakerProtectionLevel)? = nil
    ) -> [Float] {
        let protector = SpeakerProtector()
        let limiter = LookaheadLimiter(sampleRate: rate, lookaheadSeconds: 0.002)
        var output = source.map { $0 * gain }
        let frames = source.count / 2
        source.withUnsafeBufferPointer { input in
            output.withUnsafeMutableBufferPointer { out in
                var start = 0
                while start < frames {
                    let count = min(512, frames - start)
                    let current = change.map { start >= $0.at ? $0.to : level } ?? level
                    protector.observeSource(input.baseAddress! + start * 2, frames: count, channels: 2, gain: sourceGain)
                    protector.process(out.baseAddress! + start * 2, frames: count, channels: 2, level: current, sampleRate: rate)
                    if limiting {
                        limiter.ceiling = protector.ceiling
                        limiter.process(out.baseAddress! + start * 2, frames: count, channels: 2)
                    }
                    start += count
                }
            }
        }
        return output
    }

    private func sine(_ hz: Double, amplitude: Float, seconds: Double) -> [Float] {
        (0..<Int(seconds * rate)).flatMap { frame -> [Float] in
            let value = amplitude * Float(sin(2 * .pi * hz * Double(frame) / rate))
            return [value, value]
        }
    }

    private func rmsDB(_ samples: [Float], from seconds: Double) -> Double {
        let tail = samples.dropFirst(Int(seconds * rate) * 2)
        return 10 * log10(tail.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(tail.count))
    }

    func testOffLeavesAudioUntouched() {
        let source = sine(60, amplitude: 0.9, seconds: 0.5)
        XCTAssertEqual(render(source, gain: 1, level: .off), source)
    }

    func testStandardDoesNotTurnDownUnboostedAudio() {
        // A full-scale tone is louder than any song and is still the source's own level.
        for hz in [60.0, 1000] {
            let source = sine(hz, amplitude: 1, seconds: 6)
            let change = rmsDB(render(source, gain: 1, level: .standard), from: 3) - rmsDB(source, from: 3)
            // The rumble filter itself takes 0.13 dB at 60 Hz.
            XCTAssertEqual(change, 0, accuracy: 0.2, "\(hz) Hz")
        }
    }

    func testStandardLetsQuietAudioHaveTheWholeBoost() {
        let source = sine(1000, amplitude: 0.05, seconds: 4)
        let change = rmsDB(render(source, gain: 6, level: .standard), from: 2) - rmsDB(source, from: 2)
        XCTAssertEqual(change, 20 * log10(6), accuracy: 0.05)
    }

    func testStandardHoldsABoostToTheLevelOfALoudSong() {
        let source = sine(1000, amplitude: 0.3, seconds: 14)
        XCTAssertEqual(rmsDB(render(source, gain: 6, level: .standard), from: 12), -8, accuracy: 0.2)
    }

    func testStrongCapsSustainedLevelWithoutAnyBoost() {
        let source = sine(1000, amplitude: 1, seconds: 14)
        XCTAssertEqual(rmsDB(render(source, gain: 1, level: .strong), from: 12), -13, accuracy: 0.2)
    }

    func testSubsonicContentAndDCAreRemoved() {
        for level in [SpeakerProtectionLevel.standard, .strong] {
            let rumble = sine(10, amplitude: 0.2, seconds: 3)
            let limit = level == .strong ? -40.0 : -15
            XCTAssertLessThan(rmsDB(render(rumble, gain: 1, level: level), from: 1.5) - rmsDB(rumble, from: 1.5), limit)
            let offset = [Float](repeating: 0.3, count: Int(rate) * 4)
            XCTAssertLessThan(render(offset, gain: 1, level: level).suffix(1000).map(abs).max() ?? 1, 1e-3)
        }
    }

    func testDeepBassIsHeldBackWhileTheRestKeepsPlaying() {
        // 0.95 peak of 60 Hz bass under a quieter 3 kHz tone.
        let bass = sine(60, amplitude: 0.95, seconds: 2), treble = sine(3000, amplitude: 0.05, seconds: 2)
        let mixed = render(zip(bass, treble).map(+), gain: 1, level: .strong)
        let bassOnly = render(bass, gain: 1, level: .strong)
        let peak = bassOnly.dropFirst(Int(rate)).map(abs).max() ?? 0
        XCTAssertLessThan(peak, 0.56)
        XCTAssertGreaterThan(peak, 0.35)
        XCTAssertLessThanOrEqual(mixed.dropFirst(Int(rate)).map(abs).max() ?? 1, 0.62)
    }

    func testAHardBoostKeepsTheBassOfALoudSong() {
        // Once the sustained limit has undone the boost, the bass guard has nothing left to cut.
        let bass = sine(60, amplitude: 0.45, seconds: 16), rest = sine(1200, amplitude: 0.45, seconds: 16)
        let output = render(zip(bass, rest).map(+), gain: 6, level: .standard)
        func level(of hz: Double, in samples: [Float]) -> Double {
            var real = 0.0, imaginary = 0.0
            for frame in Int(14 * rate)..<Int(16 * rate) {
                let angle = 2 * Double.pi * hz * Double(frame) / rate
                real += Double(samples[frame * 2]) * cos(angle)
                imaginary += Double(samples[frame * 2]) * sin(angle)
            }
            return 20 * log10((real * real + imaginary * imaginary).squareRoot() / rate)
        }
        XCTAssertEqual(level(of: 60, in: output), level(of: 1200, in: output), accuracy: 1)
        XCTAssertGreaterThanOrEqual(level(of: 60, in: output), level(of: 60, in: bass) - 0.5)
    }

    func testStrongLeavesNormalMusicLevelsAlone() {
        let source = zip(sine(80, amplitude: 0.2, seconds: 5), sine(900, amplitude: 0.15, seconds: 5)).map(+)
        let change = rmsDB(render(source, gain: 1, level: .strong), from: 2) - rmsDB(source, from: 2)
        XCTAssertEqual(change, 0, accuracy: 0.1)
    }

    func testChangingTheLevelMidPlaybackDoesNotClick() {
        let source = sine(200, amplitude: 0.5, seconds: 2)
        let steepest = zip(source.dropFirst(2), source).map { abs($0 - $1) }.max() ?? 0
        for (from, to) in [(SpeakerProtectionLevel.off, SpeakerProtectionLevel.strong), (.strong, .off), (.standard, .strong)] {
            let output = render(source, gain: 1, level: from, change: (48000, to))
            XCTAssertLessThan(zip(output.dropFirst(2), output).map { abs($0 - $1) }.max() ?? 1, steepest * 1.15)
        }
        XCTAssertEqual(Array(render(source, gain: 1, level: .strong, change: (48000, .off)).suffix(2000)), Array(source.suffix(2000)))
    }

    func testStrongKeepsPeaksUnderTheLowerCeiling() {
        let source = sine(1000, amplitude: 0.8, seconds: 3)
        let output = render(source, gain: 6, level: .strong, limiting: true)
        XCTAssertLessThanOrEqual(output.dropFirst(2000).map(abs).max() ?? 1, SpeakerProtectionLimits.strong.ceiling + 1e-3)
    }

    func testBrokenSamplesAreSilencedAndPlaybackRecovers() {
        var source = sine(500, amplitude: 0.3, seconds: 3)
        source[48000] = .nan
        source[48001] = .infinity
        let output = render(source, gain: 2, level: .standard)
        XCTAssertTrue(output.allSatisfy(\.isFinite))
        XCTAssertEqual(rmsDB(output, from: 2), rmsDB(source.map { $0.isFinite ? $0 : 0 }, from: 2) + 6.02, accuracy: 0.1)
    }

    func testOutputKinds() {
        func kind(_ name: String, bluetooth: Bool = true, minor: UInt32? = nil, jack: Bool = false) -> SpeakerOutputKind {
            .classify(name: name, isBluetooth: bluetooth, bluetoothMinorClass: minor, dataSourceIsHeadphones: jack)
        }
        XCTAssertEqual(kind("BMW 01234", minor: 8), .car)
        XCTAssertEqual(kind("My Car"), .car)
        XCTAssertEqual(kind("Oscar's AirPods Pro"), .headphones)
        XCTAssertEqual(kind("JBL Flip 6", minor: 5), .speaker)
        XCTAssertEqual(kind("WH-1000XM4", minor: 6), .headphones)
        XCTAssertEqual(kind("MacBook Pro Speakers", bluetooth: false), .speaker)
        XCTAssertEqual(kind("External Headphones", bluetooth: false, jack: true), .headphones)
        XCTAssertEqual(SpeakerOutputKind.car.automaticProtection, .strong)
        XCTAssertEqual(SpeakerOutputKind.headphones.automaticProtection, .off)
    }
}
