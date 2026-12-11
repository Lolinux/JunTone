import Foundation
import Observation

struct EqualizerCurve: Codable, Equatable, Sendable {
    static let frequencies: [Float] = [31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let range: ClosedRange<Float> = -12...12
    private(set) var gains: [Float]
    private(set) var preamp: Float

    init(preamp: Float = 0, gains: [Float] = Array(repeating: 0, count: frequencies.count)) {
        precondition(gains.count == Self.frequencies.count)
        self.preamp = Self.bounded(preamp)
        self.gains = gains.map(Self.bounded)
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let gains = try values.decode([Float].self, forKey: .gains)
        guard gains.count == Self.frequencies.count else {
            throw DecodingError.dataCorruptedError(forKey: .gains, in: values, debugDescription: "Expected ten EQ bands")
        }
        self.init(preamp: try values.decode(Float.self, forKey: .preamp), gains: gains)
    }

    private static func bounded(_ value: Float) -> Float {
        guard value.isFinite else { return 0 }
        return (min(max(value, range.lowerBound), range.upperBound) * 2).rounded() / 2
    }

    mutating func setGain(_ value: Float, at index: Int) {
        guard gains.indices.contains(index), value.isFinite else { return }
        gains[index] = Self.bounded(value)
    }

    mutating func setPreamp(_ value: Float) {
        if value.isFinite { preamp = Self.bounded(value) }
    }
}

struct EqualizerState: Codable, Equatable, Sendable {
    var enabled = false
    var curve = EqualizerCurve()
}

struct EqualizerPreset: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let curve: EqualizerCurve

    static let builtIns: [Self] = [
        Self(id: "flat", name: "平直", curve: EqualizerCurve()),
        Self(id: "bass", name: "增强低音", curve: .init(preamp: -6, gains: [4, 4, 2, 1, 0, 0, 0, 0, 0, 0])),
        Self(id: "voice", name: "突出人声", curve: .init(preamp: -4, gains: [-2, -2, -1, 0, 1, 2, 3, 1, 0, -1])),
        Self(id: "bright", name: "明亮清晰", curve: .init(preamp: -4, gains: [-1, -1, 0, 0, 0, 0, 1, 2, 3, 2])),
        Self(id: "soft", name: "柔和高音", curve: .init(gains: [0, 0, 0, 0, 0, 0, -1, -2, -3, -4]))
    ]
}

enum PresetNameError: LocalizedError {
    case invalid, duplicate
    var errorDescription: String? {
        switch self {
        case .invalid: "请输入 1 到 32 个字符的名称。"
        case .duplicate: "这个名称已被使用，请换一个名称。"
        }
    }
}

@MainActor @Observable final class EqualizerModel {
    private struct Preferences: Codable {
        var state = EqualizerState()
        var custom = [EqualizerPreset]()
        var selectedID: String? = EqualizerPreset.builtIns.first?.id
    }
    private static let key = "audio.equalizer.v1"
    private var preferences: Preferences
    @ObservationIgnored private let engine: NativeAudioEngine
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var pending: Task<Void, Never>?

    var state: EqualizerState { preferences.state }
    var custom: [EqualizerPreset] { preferences.custom }
    var selected: EqualizerPreset? {
        (EqualizerPreset.builtIns + custom).first { $0.id == preferences.selectedID && $0.curve == state.curve }
    }

    init(engine: NativeAudioEngine, defaults: UserDefaults = .standard) {
        self.engine = engine
        self.defaults = defaults
        var saved = Preferences()
        if let data = defaults.data(forKey: Self.key) {
            do { saved = try JSONDecoder().decode(Preferences.self, from: data) }
            catch { AppLog.persistence.warning("Invalid equalizer settings, using bypass") }
        }
        preferences = saved
        apply()
    }

    func setEnabled(_ enabled: Bool) {
        guard state.enabled != enabled else { return }
        preferences.state.enabled = enabled
        persist()
    }

    func setGain(_ value: Float, at index: Int) {
        var curve = state.curve
        curve.setGain(value, at: index)
        edit(curve)
    }

    func setPreamp(_ value: Float) {
        var curve = state.curve
        curve.setPreamp(value)
        edit(curve)
    }

    private func edit(_ curve: EqualizerCurve) {
        guard curve != state.curve else { return }
        preferences.state.curve = curve
        preferences.selectedID = nil
        persist()
    }

    func select(_ preset: EqualizerPreset) {
        preferences.state.curve = preset.curve
        preferences.selectedID = preset.id
        persist()
    }

    func save(_ text: String) throws {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...32).contains(name.count), !name.contains(where: \.isNewline) else { throw PresetNameError.invalid }
        guard !(EqualizerPreset.builtIns + custom).contains(where: {
            $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }) else { throw PresetNameError.duplicate }
        let preset = EqualizerPreset(id: UUID().uuidString, name: name, curve: state.curve)
        preferences.custom.append(preset)
        preferences.selectedID = preset.id
        persist()
    }

    func delete(_ preset: EqualizerPreset) {
        guard custom.contains(preset) else { return }
        preferences.custom.removeAll { $0.id == preset.id }
        if preferences.selectedID == preset.id { preferences.selectedID = nil }
        persist()
    }

    func reset() {
        preferences.state = EqualizerState()
        preferences.selectedID = EqualizerPreset.builtIns.first?.id
        persist()
    }

    private func persist() {
        do { defaults.set(try JSONEncoder().encode(preferences), forKey: Self.key) }
        catch { AppLog.persistence.error("Could not encode equalizer preferences") }
        apply()
    }

    // Allow only one outstanding engine update; a rapid drag always ends at the
    // most recent value and never leaves a backlog of obsolete parameters.
    private func apply() {
        guard pending == nil else { return }
        pending = Task { [weak self, engine] in
            while let value = self?.state {
                await engine.setEqualizer(value)
                if self?.state == value { break }
            }
            self?.pending = nil
        }
    }

    func flush() async { await pending?.value }
}
