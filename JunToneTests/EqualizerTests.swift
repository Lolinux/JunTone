import AVFoundation
import XCTest
@testable import JunTone

@MainActor final class EqualizerTests: XCTestCase {
    func testFlatDefaultPresetsAndLimits() throws {
        XCTAssertEqual(EqualizerCurve.frequencies.count, 10)
        XCTAssertEqual(EqualizerCurve().gains, [Float](repeating: 0, count: 10))
        for preset in EqualizerPreset.builtIns {
            XCTAssertEqual(preset.curve.gains.count, 10)
            XCTAssertLessThanOrEqual(preset.curve.preamp + (preset.curve.gains.max() ?? 0), 0)
        }
        var curve = EqualizerCurve()
        curve.setGain(40, at: 0)
        curve.setGain(.nan, at: 1)
        curve.setGain(1, at: 10)
        curve.setPreamp(-40)
        XCTAssertEqual(curve.gains[0], 12)
        XCTAssertEqual(curve.gains[1], 0)
        XCTAssertEqual(curve.preamp, -12)
        XCTAssertThrowsError(try JSONDecoder().decode(EqualizerCurve.self, from: Data(#"{"preamp":0,"gains":[1]}"#.utf8)))
    }

    func testPresetsCustomEditsBypassRestoreAndDelete() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let engine = NativeAudioEngine(volume: 0)
        let model = EqualizerModel(engine: engine, defaults: defaults)
        XCTAssertFalse(model.state.enabled)
        model.setEnabled(true)
        model.select(EqualizerPreset.builtIns[1])
        XCTAssertEqual(model.selected?.curve, EqualizerPreset.builtIns[1].curve)
        model.setGain(-2.5, at: 5)
        model.setPreamp(-3)
        XCTAssertNil(model.selected)
        XCTAssertThrowsError(try model.save("   "))
        try model.save("  Night  ")
        XCTAssertEqual(model.selected?.name, "Night")
        XCTAssertThrowsError(try model.save("night"))
        XCTAssertThrowsError(try model.save(EqualizerPreset.builtIns[0].name))
        model.setEnabled(false)
        await model.flush()
        let restored = EqualizerModel(engine: engine, defaults: defaults)
        XCTAssertEqual(restored.state, model.state)
        XCTAssertFalse(restored.state.enabled)
        let saved = try XCTUnwrap(restored.selected)
        restored.reset()
        XCTAssertEqual(restored.state.curve, EqualizerCurve())
        XCTAssertEqual(restored.custom.count, 1)
        restored.select(saved)
        restored.setEnabled(true)
        XCTAssertEqual(restored.state.curve.gains[5], -2.5)
        XCTAssertEqual(restored.state.curve.preamp, -3)
        restored.delete(saved)
        XCTAssertTrue(restored.custom.isEmpty)
        XCTAssertNil(restored.selected)
        XCTAssertEqual(restored.state.curve, saved.curve)
        for step in -24...24 { restored.setGain(Float(step) / 2, at: 4) }
        await restored.flush()
        let applied = await engine.equalizerState
        XCTAssertEqual(applied, restored.state)
    }

    func testUnavailableBandDoesNotChangeLowRateAudio() throws {
        let renderer = try EQTestRenderer(rate: 22050)
        var state = EqualizerState(enabled: true)
        state.curve.setGain(12, at: 9)
        renderer.node.apply(state)
        XCTAssertEqual(try renderer.response(8000), 0, accuracy: 0.01)
        state.curve.setGain(-4, at: 5)
        renderer.node.apply(state)
        XCTAssertEqual(try renderer.response(1000), -4, accuracy: 0.1)
    }

    func testBypassPreservesReplayGainAndPlayerVolume() throws {
        let renderer = try EQTestRenderer(rate: 48000)
        let gain = try XCTUnwrap(ReplayGainAdjustment(requested: -6, peak: 1))
        renderer.player.volume = 0.5
        var state = EqualizerState(enabled: true)
        state.curve.setPreamp(-5)
        state.curve.setGain(3, at: 5) // 1 kHz
        let baseline = gain.decibels + 20 * log10(Double(renderer.player.volume))
        for enabled in [true, false, true] {
            state.enabled = enabled
            renderer.node.apply(state)
            let measured = try renderer.response(1000, gain: gain)
            XCTAssertEqual(measured, baseline + (enabled ? -2.0 : 0), accuracy: 0.1)
        }
    }

    func testAllBandsAndLiveBypassOnSameGraph() throws {
        let renderer = try EQTestRenderer(rate: 48000)
        var state = EqualizerState()
        state.enabled = true
        for (index, frequency) in EqualizerCurve.frequencies.enumerated() {
            state.curve = EqualizerCurve()
            state.curve.setGain(6, at: index)
            renderer.node.apply(state)
            let boost = try renderer.response(frequency)
            XCTAssertEqual(boost, 6, accuracy: 0.35, "center \(frequency)")
        }
        state.curve = EqualizerCurve()
        state.curve.setPreamp(-5)
        renderer.node.apply(state)
        XCTAssertEqual(try renderer.response(1000), -5, accuracy: 0.1)
        renderer.player.volume = 0
        XCTAssertLessThan(try renderer.response(1000), -90)
        renderer.player.volume = 0.5
        XCTAssertEqual(try renderer.response(1000), -11.02, accuracy: 0.1)
        renderer.player.volume = 1
        state.enabled = false
        renderer.node.apply(state)
        XCTAssertEqual(try renderer.response(1000), 0, accuracy: 0.01)
        state.enabled = true
        renderer.node.apply(state)
        XCTAssertEqual(try renderer.response(1000), -5, accuracy: 0.1)
    }
}

/// Render calibration signals in memory without opening an output device.
private final class EQTestRenderer {
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    let node = EqualizerNode()
    let format: AVAudioFormat

    init(rate: Double) throws {
        format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        engine.attach(player)
        try node.connect(player, in: engine, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        try engine.start()
        if #available(macOS 27.0, *) { try player.playAudio() } else { player.play() }
    }

    deinit { player.stop(); engine.stop() }

    func response(_ frequency: Float, gain: ReplayGainAdjustment? = nil) throws -> Double {
        let count = Int(format.sampleRate)
        let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
        input.frameLength = input.frameCapacity
        let values = try XCTUnwrap(input.floatChannelData)[0]
        for i in 0..<count {
            values[i] = Float(0.1 * sin(2 * .pi * Double(frequency) * Double(i) / format.sampleRate))
        }
        if let gain {
            var processor = ReplayGainProcessor()
            processor.reset(to: gain.multiplier)
            processor.process(input)
        }
        player.scheduleBuffer(input)
        let output = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096))
        var rendered = 0, energy = 0.0
        while rendered < count {
            let frames = AVAudioFrameCount(min(4096, count - rendered))
            let status = try engine.renderOffline(frames, to: output)
            guard status == .success, output.frameLength == frames else { throw PlaybackError.cannotPlay }
            let samples = try XCTUnwrap(output.floatChannelData)[0]
            for i in 0..<Int(frames) where rendered + i >= count / 2 { energy += Double(samples[i] * samples[i]) }
            rendered += Int(frames)
        }
        return 10 * log10(energy / (Double(count / 2) * 0.005))
    }
}
