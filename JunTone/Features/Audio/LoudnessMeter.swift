import Accelerate
import AVFoundation

struct LoudnessMeasurement: Codable, Sendable {
    let blocks: [Double]
    let peak: Double

    // Gate the pooled energy blocks once for an album. Averaging track gains
    // would give a quiet interlude the same influence as a long, loud track.
    static func combined(_ measurements: [Self]) -> ReplayGainAdjustment? {
        let absoluteGate = pow(10.0, (-70 + 0.691) / 10)
        func mean(above threshold: Double) -> Double? {
            var sum = 0.0, count = 0
            for measurement in measurements {
                for energy in measurement.blocks where energy > threshold {
                    sum += energy
                    count += 1
                }
            }
            return count == 0 ? nil : sum / Double(count)
        }
        guard let ungated = mean(above: absoluteGate),
              let energy = mean(above: max(absoluteGate, ungated / 10)),
              let peak = measurements.map(\.peak).max() else { return nil }
        let loudness = -0.691 + 10 * log10(energy)
        return ReplayGainAdjustment(requested: -18 - loudness, peak: peak)
    }
}

/// BS.1770 K weighting and 400 ms blocks with 75% overlap. The two biquads
/// retain independent double-precision delay lines for each channel.
final class LoudnessMeter {
    private let filter: vDSP_biquad_SetupD
    private var delays: [[Double]]
    private let hop: Int
    private var input = [Double](repeating: 0, count: Int(PCMFileReader.bufferFrames))
    private var output = [Double](repeating: 0, count: Int(PCMFileReader.bufferFrames))
    private var filled = 0
    private var energy = 0.0
    private var window = [Double]()
    private var blocks = [Double]()
    private var peak = 0.0

    init(format: AVAudioFormat) throws {
        let rate = format.sampleRate
        guard (1...2).contains(format.channelCount), (8000...768000).contains(rate),
              let setup = vDSP_biquad_CreateSetupD(Self.coefficients(rate), 2) else {
            throw PlaybackError.cannotDecode
        }
        filter = setup
        delays = Array(repeating: Array(repeating: 0, count: 6), count: Int(format.channelCount))
        hop = Int((rate / 10).rounded())
    }

    deinit { vDSP_biquad_DestroySetupD(filter) }

    private static func coefficients(_ rate: Double) -> [Double] {
        let shelf = tan(.pi * 1681.974450955533 / rate)
        let q = shelf / 0.7071752369554196
        let square = shelf * shelf
        let high = pow(10.0, 3.999843853973347 / 20)
        let mid = pow(high, 0.4996667741545416)
        let a = 1 + q + square
        let k = tan(.pi * 38.13547087602444 / rate)
        let r = k / 0.5003270373238773
        let b = 1 + r + k * k
        return [(high + mid * q + square) / a, 2 * (square - high) / a, (high - mid * q + square) / a,
                2 * (square - 1) / a, (1 - q + square) / a,
                1, -2, 1, 2 * (k * k - 1) / b, (1 - r + k * k) / b]
    }

    func append(_ buffer: AVAudioPCMBuffer) throws {
        let frames = Int(buffer.frameLength)
        guard frames > 0, frames <= input.count, let channels = buffer.floatChannelData,
              buffer.format.channelCount == delays.count else { throw PlaybackError.cannotDecode }
        var offset = 0
        while offset < frames {
            let count = min(hop - filled, frames - offset)
            let length = vDSP_Length(count)
            for channel in delays.indices {
                let samples = channels[channel] + offset
                var maximum: Float = 0
                vDSP_maxmgv(samples, 1, &maximum, length)
                peak = max(peak, Double(maximum))
                vDSP_vspdp(samples, 1, &input, 1, length)
                vDSP_biquadD(filter, &delays[channel], input, 1, &output, 1, length)
                var sum = 0.0
                vDSP_svesqD(output, 1, &sum, length)
                guard sum.isFinite else { throw PlaybackError.cannotDecode }
                energy += sum
            }
            filled += count
            offset += count
            if filled == hop {
                window.append(energy / Double(hop))
                filled = 0
                energy = 0
                if window.count == 4 {
                    blocks.append(window.reduce(0, +) / 4)
                    window.removeFirst()
                }
            }
        }
    }

    var measurement: LoudnessMeasurement { LoudnessMeasurement(blocks: blocks, peak: peak) }
}
