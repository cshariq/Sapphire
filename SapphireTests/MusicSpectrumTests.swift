//
//  MusicSpectrumTests.swift
//  SapphireTests
//

import AppKit
import AVFoundation
import SwiftUI
import XCTest
@testable import Sapphire

final class MusicSpectrumTests: XCTestCase {
    func testCaptureRequiresSpectrumStyleAndPlayingLocalSource() throws {
        func request(_ style: MusicLiveActivityWaveformStyle, playing: Bool = true,
                     isStatic: Bool = false, pid: pid_t? = 123) -> MusicSpectrum.Request? {
            MusicSpectrum.Request(style: style, isPlaying: playing, isStatic: isStatic, barCount: 3, processID: pid)
        }
        XCTAssertNil(request(.classic))
        XCTAssertNil(request(.continuity))
        XCTAssertNil(request(.spectrum, playing: false))
        XCTAssertNil(request(.spectrum, isStatic: true))
        XCTAssertNil(request(.spectrum, pid: nil))
        XCTAssertNil(request(.spectrum, pid: 0))
        if #available(macOS 14.2, *) {
            XCTAssertEqual(try XCTUnwrap(request(.spectrum)).processID, 123)
        }
    }

    func testMissingStyleUsesDefaultAndSavedStylesArePreserved() throws {
        var payload = try XCTUnwrap(SettingsPersistence.encodeToDictionary(Settings()))
        payload.removeValue(forKey: "musicLiveActivityWaveformStyle")
        let data = try JSONSerialization.data(withJSONObject: payload)
        let restored = try XCTUnwrap(SettingsPersistence.decodeFromPayload(data))
        XCTAssertEqual(restored.musicLiveActivityWaveformStyle, Settings().musicLiveActivityWaveformStyle)

        for style in MusicLiveActivityWaveformStyle.allCases {
            payload["musicLiveActivityWaveformStyle"] = style.rawValue
            let saved = try JSONSerialization.data(withJSONObject: payload)
            XCTAssertEqual(try XCTUnwrap(SettingsPersistence.decodeFromPayload(saved)).musicLiveActivityWaveformStyle, style)
        }
    }

    private func tone(_ frequency: Double, rate: Double = 48_000, frames: Int = 2048,
                      amplitude: Float = 0.25, interleaved: Bool = false, right: Float = 1) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                                                  channels: 2, interleaved: interleaved))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = buffer.frameCapacity
        let data = try XCTUnwrap(buffer.floatChannelData)
        for i in 0..<frames {
            let sample = amplitude * Float(sin(2 * .pi * frequency * Double(i) / rate))
            data[0][interleaved ? 2 * i : i] = sample
            data[interleaved ? 0 : 1][interleaved ? 2 * i + 1 : i] = sample * right
        }
        return buffer
    }

    func testLowMidHighFrequenciesDriveDifferentBarsAtCommonSampleRates() throws {
        for rate in [44_100.0, 48_000, 96_000] {
            for (index, hz) in [120.0, 900, 6_000].enumerated() {
                let analyzer = try XCTUnwrap(MusicSpectrumAnalyzer(barCount: 3))
                analyzer.consume(try tone(hz, rate: rate))
                let levels = analyzer.nextLevels()
                XCTAssertEqual(levels.count, 3)
                XCTAssertGreaterThan(levels[index], 0.4)
                XCTAssertEqual(levels.firstIndex(of: levels.max()!), index)
            }
        }
    }

    func testInterleavedAntiPhaseAndShortBuffersKeepTheirEnergy() throws {
        let analyzer = try XCTUnwrap(MusicSpectrumAnalyzer(barCount: 6))
        for _ in 0..<4 {
            analyzer.consume(try tone(750, frames: 512, interleaved: true, right: -1))
        }
        let levels = analyzer.nextLevels()
        XCTAssertEqual(levels.count, 6)
        XCTAssertGreaterThan(levels[2], 0.5)
        XCTAssertLessThan(levels[5], 0.01)
    }

    func testSustainedLoudNotesLeaveHeadroomForPeaks() throws {
        let analyzer = try XCTUnwrap(MusicSpectrumAnalyzer(barCount: 6))
        let loud = try tone(750, amplitude: 0.5)
        var levels = [Float]()
        for _ in 0..<20 {
            analyzer.consume(loud)
            levels = analyzer.nextLevels()
        }
        XCTAssertEqual(levels[2], 0.78, accuracy: 0.02)
        analyzer.consume(try tone(750, amplitude: 1))
        XCTAssertGreaterThan(analyzer.nextLevels()[2], 0.94)
        analyzer.consume(try tone(750, amplitude: 0.1))
        XCTAssertLessThan(analyzer.nextLevels()[2], 0.8)
        XCTAssertEqual(MusicSpectrumAnalyzer.level(forDecibels: -12), 0.59, accuracy: 0.01)
        XCTAssertEqual(MusicSpectrumAnalyzer.level(forDecibels: -52), 0)
        XCTAssertEqual(MusicSpectrumAnalyzer.level(forDecibels: .nan), 0)
    }

    func testHeadphoneControlsAndMutedSpeakerDoNotShareVolume() {
        typealias Output = MusicWaveformOutput
        XCTAssertEqual(Output.resolveVolume(muted: true, virtual: 0.9, main: 0.9, left: nil, right: nil), 0)
        let bluetooth = Output.resolveVolume(muted: false, virtual: 0.413, main: nil, left: 0.413, right: 0.413)
        XCTAssertEqual(bluetooth, 0.413)
        XCTAssertEqual(Output.scale(for: bluetooth), 0.786, accuracy: 0.001)
        XCTAssertEqual(Output.resolveVolume(muted: false, virtual: nil, main: nil, left: 0, right: 0.4), 0.4)
        XCTAssertEqual(Output.resolveVolume(muted: false, virtual: nil, main: 0.25, left: nil, right: nil), 0.25)
        XCTAssertEqual(Output.resolveVolume(muted: false, virtual: .nan, main: nil, left: nil, right: nil), 1)
        XCTAssertEqual(Output.scale(for: 0), 0)
        XCTAssertGreaterThan(Output.scale(for: 0.05), 0.5)
        XCTAssertLessThan(Output.scale(for: 0.05), Output.scale(for: bluetooth))
        XCTAssertEqual(Output.scale(for: 1), 1)
    }

    func testOutputOrSampleRateChangeRefreshesCapture() throws {
        guard #available(macOS 14.2, *) else { return }
        typealias Output = MusicWaveformOutput
        XCTAssertEqual(Output.selectedDevice(outputs: [], primary: 1), 1)
        XCTAssertEqual(Output.selectedDevice(outputs: [2], primary: 1), 2)
        XCTAssertEqual(Output.selectedDevice(outputs: [1, 2], primary: 2), 2)
        XCTAssertNil(Output.selectedDevice(outputs: [0], primary: 0))
        func request(_ route: Output.Route) throws -> MusicSpectrum.Request {
            try XCTUnwrap(MusicSpectrum.Request(style: .spectrum, isPlaying: true, isStatic: false,
                                                barCount: 6, processID: 123, route: route))
        }
        let speaker = try request(.init(deviceID: 1, sampleRate: 48000))
        let headphones = try request(.init(deviceID: 2, sampleRate: 48000))
        XCTAssertNotEqual(speaker, headphones)
        XCTAssertNotEqual(headphones, try request(.init(deviceID: 2, sampleRate: 44100)))
        XCTAssertEqual(headphones, try request(.init(deviceID: 2, sampleRate: 48000)))
    }

    func testVolumeSilenceAndMissingCallbacks() throws {
        let analyzer = try XCTUnwrap(MusicSpectrumAnalyzer(barCount: 4))
        XCTAssertEqual(analyzer.nextLevels(), [0, 0, 0, 0])
        analyzer.consume(try tone(1_500, frames: 4096, amplitude: 0.01))
        let quiet = analyzer.nextLevels()[2]
        analyzer.consume(try tone(1_500, amplitude: 1))
        let loud = analyzer.nextLevels()[2]
        XCTAssertGreaterThan(quiet, 0)
        XCTAssertGreaterThan(loud, quiet)
        XCTAssertLessThanOrEqual(loud, 1)
        analyzer.consume(try tone(0))
        XCTAssertLessThan(analyzer.nextLevels()[2], loud)
        for _ in 0..<30 { _ = analyzer.nextLevels() }
        XCTAssertEqual(analyzer.nextLevels(), [0, 0, 0, 0])
    }

    func testWaveformDefaultsAndLegacyPointWidths() throws {
        let defaults = Settings()
        XCTAssertEqual(defaults.waveformBarCount, 6)
        XCTAssertEqual(defaults.waveformBarThickness, 2)
        XCTAssertTrue(defaults.waveformBarThicknessUsesPixels)
        var payload = try XCTUnwrap(SettingsPersistence.encodeToDictionary(defaults))
        payload["waveformBarCount"] = 4
        payload["waveformBarThickness"] = 1.98
        payload.removeValue(forKey: "waveformBarThicknessUsesPixels")
        let legacy = try XCTUnwrap(SettingsPersistence.decodeFromDictionary(payload))
        XCTAssertFalse(legacy.waveformBarThicknessUsesPixels)
        XCTAssertEqual(legacy.waveformBarThickness, 1.98)
        XCTAssertEqual(legacy.waveformBarCount, 4)
        let (edited, _) = try SettingsIndex.applying(key: "waveformBarThickness", rawValue: "2 px", to: legacy).get()
        XCTAssertTrue(edited.waveformBarThicknessUsesPixels)
        XCTAssertEqual(edited.waveformBarThickness, 2)
    }

    func testPowerSavingHalvesRateWithoutChangingDecayTime() throws {
        XCTAssertEqual(MusicSpectrum.framesPerSecond(lowPower: false), 30)
        XCTAssertEqual(MusicSpectrum.framesPerSecond(lowPower: true), 15)
        let normal = try XCTUnwrap(MusicSpectrumAnalyzer(barCount: 6))
        let saving = try XCTUnwrap(MusicSpectrumAnalyzer(barCount: 6))
        let signal = try tone(750, amplitude: 0.5)
        for analyzer in [normal, saving] {
            analyzer.consume(signal)
            _ = analyzer.nextLevels()
        }
        for _ in 0..<4 {
            _ = normal.nextLevels()
            XCTAssertEqual(normal.nextLevels()[2], saving.nextLevels(lowPower: true)[2], accuracy: 0.0001)
        }
    }

    func testLyricsAndWaveformsShareOneTapAndDrainIndependently() throws {
        guard #available(macOS 14.2, *) else { return }
        var opens = 0, stops = 0, lyrics = 0, spectra = 0
        var changes = [Bool]()
        var send: MusicAudioCapture.Consumer?
        let pool = MusicAudioCapture { _, _, queue, receive in
            opens += 1
            send = { buffer in queue.sync { receive(buffer) } }
            return MusicAudioCapture.Connection(setSpectrumActive: { changes.append($0) }, stop: { stops += 1 })
        }
        let timing = try pool.subscribe(processID: 7, purpose: .lyrics) { _ in lyrics += 1 }
        let meter = try pool.subscribe(processID: 7, purpose: .spectrum) { _ in spectra += 1 }
        let second = try pool.subscribe(processID: 7, purpose: .spectrum) { _ in spectra += 1 }
        let signal = try tone(750)
        send?(signal)
        XCTAssertEqual(opens, 1)
        XCTAssertEqual(spectra, 2)
        XCTAssertEqual(lyrics, 1)
        meter.cancel()
        meter.cancel()
        XCTAssertEqual(changes, [true])
        second.cancel()
        XCTAssertEqual(changes, [true, false])
        XCTAssertEqual(stops, 0)
        send?(signal)
        XCTAssertEqual(spectra, 2)
        XCTAssertEqual(lyrics, 2)
        timing.cancel()
        XCTAssertEqual(stops, 1)
        send?(signal)
        XCTAssertEqual(lyrics, 2)
    }

    func testMutedCaptureAndOtherPlayersStayIsolatedAndFailedOpenCanRetry() throws {
        guard #available(macOS 14.2, *) else { return }
        var attempts = 0, stops = 0
        let pool = MusicAudioCapture { _, _, _, _ in
            attempts += 1
            if attempts == 1 { throw LyricsAudioTap.TapError.unsupportedFormat }
            return MusicAudioCapture.Connection(setSpectrumActive: { _ in }, stop: { stops += 1 })
        }
        XCTAssertThrowsError(try pool.subscribe(processID: 1, purpose: .spectrum) { _ in })
        let first = try pool.subscribe(processID: 1, purpose: .spectrum) { _ in }
        let timing = try pool.subscribe(processID: 1, purpose: .lyrics) { _ in }
        let other = try pool.subscribe(processID: 2, purpose: .spectrum) { _ in }
        let muted = try pool.subscribe(processID: 1, muted: true, purpose: .lyrics) { _ in }
        XCTAssertEqual(attempts, 4)
        timing.cancel()
        XCTAssertEqual(stops, 0)
        first.cancel()
        other.cancel()
        muted.cancel()
        XCTAssertEqual(stops, 3)
    }

    @MainActor
    func testFramesReuseCenteredGradientLayersWithoutImplicitAnimation() throws {
        let view = SpectrumLayerView(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
        view.configure(.init(request: nil, count: 6, thickness: 1, scale: 1, colors: [.red, .blue]))
        let layers = try XCTUnwrap(view.layer?.sublayers as? [CAGradientLayer])
        XCTAssertEqual(layers.count, 6)
        view.render([0, 0.5, 1, 0, 0.8, 0])
        XCTAssertEqual(layers[0].bounds.height, 1)
        XCTAssertEqual(layers[1].bounds.height, 11.5)
        XCTAssertEqual(layers[2].bounds.height, 22)
        XCTAssertEqual(layers[2].cornerRadius, 0.5)
        XCTAssertTrue(layers.allSatisfy { $0.frame.midY == 11 && $0.frame.minX >= 0 && $0.frame.maxX <= 22 })
        XCTAssertTrue(layers.allSatisfy { $0.colors?.count == 2 && ($0.animationKeys() ?? []).isEmpty })
        view.render([1, 0, 0, 0, 0, 1])
        XCTAssertTrue(view.layer?.sublayers?.first === layers[0])
        XCTAssertEqual(layers[0].bounds.height, 22)
        view.configure(.init(request: nil, count: 3, thickness: 2, scale: 0, colors: [.green]))
        view.render([1, 1, 1])
        XCTAssertEqual(view.layer?.sublayers?.count, 3)
        XCTAssertEqual(view.layer?.sublayers?.first?.bounds.height, 2)
        view.detach()
    }
}

/// Never order a window onscreen or tap an actual player in a unit test.
private final class SpectrumTestPanel: NSPanel {
    var covered = false
    override var isVisible: Bool { true }
    override var occlusionState: NSWindow.OcclusionState { covered ? [] : .visible }
}

extension MusicSpectrumTests {
    @MainActor
    func testHiddenOrOccludedHostsReleaseTheLastSpectrumAndResume() throws {
        guard #available(macOS 14.2, *) else { return }
        let frame = NSRect(x: 0, y: 0, width: 22, height: 22)
        let panel = SpectrumTestPanel(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSView(frame: frame)
        let first = SpectrumLayerView(frame: frame)
        let second = SpectrumLayerView(frame: frame)
        panel.contentView = host
        host.addSubview(first)
        host.addSubview(second)
        defer {
            first.detach()
            second.detach()
            panel.contentView = nil
        }
        let request = try XCTUnwrap(MusicSpectrum.Request(
            style: .spectrum, isPlaying: true, isStatic: false, barCount: 6, processID: pid_t.max))
        let style = MusicSpectrumBars(request: request, count: 6, thickness: 1, scale: 1, colors: [.blue])
        first.configure(style)
        second.configure(style)
        weak var active = MusicSpectrum.shared(for: request)
        XCTAssertNotNil(active)
        active?.frames.send([1, 0, 0, 0, 0, 0])
        XCTAssertEqual(first.layer?.sublayers?.first?.bounds.height, 22)
        XCTAssertEqual(second.layer?.sublayers?.first?.bounds.height, 22)
        first.isHidden = true
        XCTAssertNotNil(active)
        host.isHidden = true
        XCTAssertNil(active)
        host.isHidden = false
        active = MusicSpectrum.shared(for: request)
        XCTAssertNotNil(active)
        panel.covered = true
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: panel)
        XCTAssertNil(active)
        panel.covered = false
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: panel)
        active = MusicSpectrum.shared(for: request)
        XCTAssertNotNil(active)
        second.removeFromSuperview()
        XCTAssertNil(active)
    }
}
