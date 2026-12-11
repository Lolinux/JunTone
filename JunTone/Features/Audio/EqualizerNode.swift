import AVFoundation

/// Confined to the playback actor. Keep the graph connected while switching
/// curves or bypassing, including when the player has queued audio.
final class EqualizerNode {
    private let unit = AVAudioUnitEQ(numberOfBands: EqualizerCurve.frequencies.count)
    private var available = Set<Int>()
    private var previous: EqualizerState?

    func connect(_ player: AVAudioPlayerNode, in graph: AVAudioEngine, format: AVAudioFormat) throws {
        graph.attach(unit)
        if #available(macOS 27.0, *) {
            try graph.connectNode(player, to: unit, format: format)
            try graph.connectNode(unit, to: graph.mainMixerNode, format: format)
        } else {
            graph.connect(player, to: unit, format: format)
            graph.connect(unit, to: graph.mainMixerNode, format: format)
        }
        unit.bypass = true
        for (index, band) in unit.bands.enumerated() {
            let center = EqualizerCurve.frequencies[index]
            band.bypass = true
            guard Double(center) < format.sampleRate / 2 else { continue }
            available.insert(index)
            band.filterType = .parametric
            band.frequency = center
            band.bandwidth = 1
        }
    }

    func apply(_ state: EqualizerState) {
        guard state != previous else { return }
        let curve = state.curve
        let bypass = !state.enabled || curve == EqualizerCurve()
        if bypass { unit.bypass = true }
        if curve.preamp != previous?.curve.preamp { unit.globalGain = curve.preamp }
        for index in available where curve.gains[index] != previous?.curve.gains[index] {
            let band = unit.bands[index]
            band.gain = curve.gains[index]
            band.bypass = curve.gains[index] == 0
        }
        if !bypass { unit.bypass = false }
        previous = state
    }

    func reset() { unit.reset() }
    func detach(from graph: AVAudioEngine) { graph.detach(unit) }
}
