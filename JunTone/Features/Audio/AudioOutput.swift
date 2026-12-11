import CoreAudio
import Foundation
import Observation

struct OutputDevice: Identifiable, Equatable, Sendable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let rate: Double
    var source: UInt32?
    var rates: [ClosedRange<Double>] = []

    func supports(_ sampleRate: Double) -> Bool? {
        rates.isEmpty ? nil : rates.contains { $0.contains(sampleRate) }
    }
}

struct OutputInventory: Equatable, Sendable {
    var devices: [OutputDevice] = []
    var defaultID: AudioDeviceID?

    func resolve(_ uid: String?) -> OutputDevice? {
        if let uid { return devices.first { $0.uid == uid } }
        return devices.first { $0.id == defaultID }
    }

    static let dataSource = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource,
        mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)

    static func read() throws -> Self {
        let system = AudioHardwareSystem.shared
        let devices = try system.devices.compactMap { device -> OutputDevice? in
            do {
                guard try device.isAlive, try !device.isHidden,
                      try device.outputStreamConfiguration.contains(where: { $0.mNumberChannels > 0 }) else { return nil }
                // Core Audio may create a process-private aggregate for the
                // default route. Keep user-created public aggregate devices.
                if try device.classID == kAudioAggregateDeviceClassID {
                    let composition = try AudioHardwareAggregateDevice(id: device.id).composition
                    if composition[kAudioAggregateDeviceIsPrivateKey] as? Bool == true { return nil }
                }
                var result = try OutputDevice(id: device.id, uid: device.uid, name: device.name, rate: device.nominalSampleRate)
                if device.hasProperty(address: dataSource),
                   let bytes = try? device.propertyData(address: dataSource), bytes.count == MemoryLayout<UInt32>.size {
                    result.source = bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
                }
                result.rates = ((try? device.availableNominalSampleRates) ?? []).compactMap {
                    guard $0.mMinimum > 0, $0.mMaximum >= $0.mMinimum else { return nil }
                    return $0.mMinimum...$0.mMaximum
                }
                return result
            } catch {
                AppLog.audio.warning("Skipped inaccessible audio device")
                return nil
            }
        }
        return Self(devices: devices, defaultID: try system.defaultOutputDevice?.id)
    }
}

@MainActor struct OutputPreferences {
    let defaults: UserDefaults
    private let key = "audio.outputUID"
    var uid: String? {
        get { defaults.string(forKey: key) }
        nonmutating set { defaults.set(newValue, forKey: key) }
    }
}

/// Keep the exact block used for registration so a disconnected device cannot retain the workspace.
private final class OutputListener {
    let id: AudioObjectID
    private var address: AudioObjectPropertyAddress
    private let handler: AudioObjectPropertyListenerBlock
    init?(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress, change: @escaping @Sendable () -> Void) {
        self.id = id
        self.address = address
        handler = { _, _ in change() }
        guard AudioObjectHasProperty(id, &self.address) else { return nil }
        guard AudioObjectAddPropertyListenerBlock(id, &self.address, .main, handler) == noErr else {
            AppLog.audio.error("Could not observe audio output changes")
            return nil
        }
    }
    deinit { AudioObjectRemovePropertyListenerBlock(id, &address, .main, handler) }
}

@MainActor @Observable final class AudioOutputModel {
    private(set) var inventory = OutputInventory()
    private(set) var uid: String?
    private(set) var isChanging = true
    private(set) var warning: String?
    var selected: OutputDevice? { inventory.resolve(uid) }
    @ObservationIgnored private let engine: NativeAudioEngine
    @ObservationIgnored private let preferences: OutputPreferences
    @ObservationIgnored private var systemListeners: [OutputListener] = []
    @ObservationIgnored private var deviceListeners: [OutputListener] = []
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var pendingSelection = false

    init(engine: NativeAudioEngine, preferences: OutputPreferences = OutputPreferences(defaults: .standard)) {
        self.engine = engine
        self.preferences = preferences
        uid = preferences.uid
        systemListeners = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice].compactMap {
            listen(AudioObjectID(kAudioObjectSystemObject), $0)
        }
        refresh()
    }

    func select(_ value: String?) {
        uid = value
        preferences.uid = value
        pendingSelection = true
        refresh()
    }

    private func listen(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> OutputListener? {
        let address = selector == kAudioDevicePropertyDataSource ? OutputInventory.dataSource :
            AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                       mElement: kAudioObjectPropertyElementMain)
        return OutputListener(id, address) { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        revision &+= 1
        guard refreshTask == nil else { return }
        isChanging = true
        refreshTask = Task { [weak self, engine] in
            while let self {
                let version = self.revision
                let result = await Task.detached(priority: .userInitiated) { Result { try OutputInventory.read() } }.value
                guard version == self.revision else { continue }
                let devices: OutputInventory
                switch result {
                case .success(let value): devices = value
                case .failure:
                    AppLog.audio.error("Could not enumerate output devices")
                    devices = OutputInventory()
                }
                let next = devices.resolve(self.uid)
                if self.deviceListeners.first?.id != next?.id {
                    self.deviceListeners = []
                    if let next {
                        self.deviceListeners = [kAudioDevicePropertyNominalSampleRate, kAudioDevicePropertyDataSource,
                                                kAudioDevicePropertyDeviceIsAlive].compactMap { self.listen(next.id, $0) }
                    }
                }
                self.inventory = devices
                let manual = self.pendingSelection
                self.pendingSelection = false
                do {
                    try await engine.changeOutput(to: next, resume: manual)
                    self.warning = next == nil ? (self.uid == nil ? "暂时没有可用的音频输出。" : "所选设备已离线，请重新连接或切换输出。") : nil
                } catch {
                    self.warning = "无法切换音频输出，请选择其他设备或重试。"
                    AppLog.audio.error("Could not apply audio output")
                }
                if version == self.revision { break }
            }
            self?.isChanging = false
            self?.refreshTask = nil
        }
    }
}
