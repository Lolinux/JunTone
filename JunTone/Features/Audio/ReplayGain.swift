import Accelerate
import AVFoundation

enum ReplayGainMode: String, CaseIterable, Sendable {
    case off, track, album
    var title: String {
        switch self {
        case .off: "关闭"
        case .track: "按歌曲"
        case .album: "按专辑"
        }
    }
}

struct ReplayGainAdjustment: Equatable, Sendable {
    let requested: Double
    let peak: Double
    var decibels: Double { min(requested, -20 * log10(peak), 24) }
    var limited: Bool { decibels < requested - 0.0001 }
    var multiplier: Float { Float(pow(10, decibels / 20)) }

    init?(requested: Double, peak: Double) {
        guard requested.isFinite, (-100...100).contains(requested), peak.isFinite, peak > 0, peak <= 64 else { return nil }
        self.requested = requested
        self.peak = peak
    }
}

struct ReplayGainTags: Sendable {
    let trackGain: Double?
    let albumGain: Double?
    let track: ReplayGainAdjustment?
    let album: ReplayGainAdjustment?

    init(_ fields: [String: String]) {
        let values = Dictionary(fields.map { ($0.key.uppercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        func number(_ key: String) -> Double? {
            guard var text = values["REPLAYGAIN_" + key]?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
            if key.hasSuffix("_GAIN"), text.lowercased().hasSuffix("db") {
                text = text.dropLast(2).trimmingCharacters(in: .whitespaces)
            }
            guard let value = Double(text), value.isFinite, (-100...100).contains(value) else { return nil }
            return value
        }
        trackGain = number("TRACK_GAIN")
        albumGain = number("ALBUM_GAIN")
        track = trackGain.flatMap { ReplayGainAdjustment(requested: $0, peak: number("TRACK_PEAK") ?? 0) }
        album = albumGain.flatMap { ReplayGainAdjustment(requested: $0, peak: number("ALBUM_PEAK") ?? 0) }
    }

    static func read(_ url: URL) async throws -> Self {
        var fields = [String: String]()
        for item in try await AVURLAsset(url: url).load(.metadata) {
            try Task.checkCancellation()
            guard let key = (item.key as? String)?.uppercased(), key.hasPrefix("REPLAYGAIN_") else { continue }
            fields[key] = try await item.load(.stringValue)
        }
        return Self(fields)
    }
}

/// Only decoded, unscheduled buffers are changed. The user's volume and mute
/// remain on the player node. Ramp live changes over 20 ms to avoid clicks.
struct ReplayGainProcessor {
    private(set) var current: Float = 1
    var target: Float = 1
    mutating func reset(to multiplier: Float) {
        current = multiplier
        target = multiplier
    }

    mutating func process(_ buffer: AVAudioPCMBuffer) {
        guard (current != 1 || target != 1), let channels = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        let ramp = current == target ? 0 : min(frames, Int(buffer.format.sampleRate * 0.02))
        for channel in 0..<Int(buffer.format.channelCount) {
            let samples = channels[channel]
            if ramp > 0 {
                var start = current
                var delta = (target - current) / Float(ramp)
                vDSP_vrampmul(samples, 1, &start, &delta, samples, 1, vDSP_Length(ramp))
            }
            if frames > ramp {
                var scale = target
                vDSP_vsmul(samples + ramp, 1, &scale, samples + ramp, 1, vDSP_Length(frames - ramp))
            }
            // A malformed tag can understate the peak. Never send an over-range
            // sample to the mixer as a result of applying ReplayGain.
            var low: Float = -1, high: Float = 1
            vDSP_vclip(samples, 1, &low, &high, samples, 1, vDSP_Length(frames))
        }
        current = target
    }
}
