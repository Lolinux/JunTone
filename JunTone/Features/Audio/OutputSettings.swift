import SwiftUI

struct OutputPicker: View {
    let output: AudioOutputModel

    var body: some View {
        Picker("输出设备", selection: Binding(get: { output.uid }, set: output.select)) {
            Text("跟随系统").tag(String?.none)
            if let uid = output.uid, output.selected == nil {
                Text("所选设备已离线").tag(Optional(uid)).disabled(true)
            }
            Divider()
            ForEach(output.inventory.devices) { device in
                Text(verbatim: device.name).tag(Optional(device.uid))
            }
        }
        .disabled(output.isChanging)
        .accessibilityLabel("输出设备")
    }
}

struct OutputSettings: View {
    let output: AudioOutputModel
    let playback: PlaybackModel

    var body: some View {
        let snapshot = playback.snapshot
        let active = snapshot.outputID.flatMap { id in output.inventory.devices.first { $0.id == id } }
        Section("音频输出") {
            OutputPicker(output: output)
            if let warning = output.warning {
                HStack {
                    Text(warning).foregroundStyle(.secondary)
                    Spacer()
                    Button("重试") { output.refresh() }
                }
            } else if let selected = active ?? output.selected {
                LabeledContent(active == nil ? "目标设备" : "当前设备", value: selected.name)
                LabeledContent("输出采样率", value: SupportedAudioFormat.Info.rateLabel(snapshot.outputRate ?? selected.rate))
            }
        }
        if let gain = playback.replayGain { ReplayGainSettings(model: gain) }
        Section {
            if let info = snapshot.sourceInfo {
                LabeledContent("格式", value: info.codecName)
                LabeledContent("音源采样率", value: info.sampleRateText)
                if let depth = info.depthText { LabeledContent("位深", value: depth) }
                LabeledContent("声道", value: info.channelText)
                if let rate = info.bitRateText { LabeledContent("平均码率", value: rate) }
            } else {
                Text("播放歌曲后显示音源信息。").foregroundStyle(.secondary)
            }
        } header: {
            Text("当前音源")
        } footer: {
            if let info = snapshot.sourceInfo, let target = active ?? output.selected,
               info.sampleRate != (snapshot.outputRate ?? target.rate) {
                Text(target.supports(info.sampleRate) == false
                     ? "设备未列出该音源采样率，播放时会转换采样率。"
                     : "音源与输出采样率不同，播放时会转换采样率。")
            }
        }
    }
}

private struct ReplayGainSettings: View {
    let model: ReplayGainModel
    private let helpText = "自动音量平衡（ReplayGain）只调整播放时的音量，不会修改音乐文件。"

    var body: some View {
        Section {
            Picker("调整方式", selection: Binding(get: { model.mode }, set: model.select)) {
                ForEach(ReplayGainMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .help(helpText)
            if model.mode != .off {
                switch model.status {
                case .idle:
                    Text("播放歌曲后可查看音量调整幅度。").foregroundStyle(.secondary)
                case .measuring(let fraction):
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("正在分析音量", value: fraction.formatted(.percent.precision(.fractionLength(0))))
                        ProgressView(value: fraction).progressViewStyle(.linear)
                    }
                case .applied(let result):
                    let db = String(format: "%+.2f dB", result.adjustment.decibels)
                    LabeledContent("音量调整幅度", value: db)
                    Text([result.source.rawValue, result.fallback ? "缺少专辑信息，已按歌曲调整" : nil,
                          result.adjustment.limited ? "已限制音量提升幅度" : nil].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                case .unavailable, .incompleteAlbum:
                    HStack {
                        Text(model.status == .incompleteAlbum ? "无法分析整张专辑，保留原音量。" : "无法分析这首歌，保留原音量。")
                        Spacer()
                        Button("重试") { model.refresh() }
                    }
                }
            }
        } header: {
            Text("自动音量平衡").help(helpText)
        } footer: {
            switch model.mode {
            case .off: Text("保留歌曲原始音量。")
            case .track: Text("自动平衡不同歌曲的音量，避免切歌时忽大忽小。")
            case .album: Text("平衡不同专辑的音量，保留同一专辑内歌曲的强弱变化。")
            }
        }
    }
}
