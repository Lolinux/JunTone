import SwiftUI

struct EqualizerSettings: View {
    let model: EqualizerModel
    let sampleRate: Double?
    @State private var isSaving = false
    @State private var removing: EqualizerPreset?

    private var curve: EqualizerCurve { model.state.curve }
    private var enabled: Bool { model.state.enabled }
    private var selected: EqualizerPreset? { model.selected }

    var body: some View {
        Section {
            Toggle("启用均衡器", isOn: Binding(get: { enabled }, set: model.setEnabled))
                .toggleStyle(.switch)
                .help("关闭后跳过均衡器和前置增益，保留当前设置（旁路）。")
            HStack {
                Picker("预设", selection: Binding(
                    get: { selected?.id ?? "" },
                    set: { id in
                        if let preset = (EqualizerPreset.builtIns + model.custom).first(where: { $0.id == id }) {
                            model.select(preset)
                        }
                    }
                )) {
                    if selected == nil { Text("自定义").tag(""); Divider() }
                    ForEach(EqualizerPreset.builtIns) { Text($0.name).tag($0.id) }
                    if !model.custom.isEmpty {
                        Divider()
                        ForEach(model.custom) { Text(verbatim: $0.name).tag($0.id) }
                    }
                }
                .lineLimit(1)
                Menu {
                    Button("保存为新预设…") { isSaving = true }
                    if let selected, model.custom.contains(selected) {
                        Divider()
                        Button("删除此预设…", role: .destructive) { removing = selected }
                    }
                } label: { Label("管理预设", systemImage: "ellipsis.circle").labelStyle(.iconOnly) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("管理预设").help("管理预设")
            }.disabled(!enabled)
        } footer: {
            Text(enabled ? "调整会立即生效。关闭均衡器可对比原声，设置会保留。" : "开启后可选择预设，或自己调整低音、中音和高音。")
        }
        .sheet(isPresented: $isSaving) { EqualizerNameSheet(model: model) }
        .alert("删除预设？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { preset in
            Button("删除", role: .destructive) { model.delete(preset) }
            Button("取消", role: .cancel) {}
        } message: { preset in
            Text("删除“\(preset.name)”后，当前音效保持不变。")
        }

        Section {
            HStack(spacing: 14) {
                Text("前置增益")
                Slider(value: Binding(get: { curve.preamp }, set: model.setPreamp), in: EqualizerCurve.range)
                    .accessibilityLabel("前置增益").accessibilityValue(Self.level(curve.preamp) + " dB")
                Text(Self.level(curve.preamp) + " dB").monospacedDigit().frame(width: 75, alignment: .trailing)
            }
            .disabled(!enabled)
        } footer: {
            Text("调整整体音量。如果声音失真，请调低前置增益。")
        }

        Section {
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 0) {
                    Text("+12")
                    Spacer()
                    Text("0")
                    Spacer()
                    Text("−12")
                }
                .frame(width: 26, height: 154).padding(.vertical, 6)
                .foregroundStyle(.secondary)
                ForEach(EqualizerCurve.frequencies.indices, id: \.self) { index in
                    let frequency = EqualizerCurve.frequencies[index]
                    let available = sampleRate.map { Double(frequency) < $0 / 2 } ?? true
                    VStack(spacing: 7) {
                        BandSlider(level: curve.gains[index], frequency: frequency,
                                   change: { model.setGain($0, at: index) })
                            .frame(width: 28, height: 166)
                            .help(available ? "双击恢复到 0 dB" : "当前音源的采样率不支持这个频段")
                        Text(Self.frequencyLabels[index]).fontWeight(.medium)
                        Text(Self.level(curve.gains[index])).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .disabled(!enabled || !available)
                    .opacity(available ? 1 : 0.45)
                }
            }
            .font(.caption.monospacedDigit())
            .background(alignment: .top) {
                Rectangle().fill(.separator).frame(height: 1)
                    .padding(.top, 82.5).padding(.leading, 30)
            }
            .padding(.vertical, 6)
        } header: {
            HStack {
                Text("频段调节")
                Spacer()
                Text("频率 (Hz)  /  增益 (dB)").font(.caption).foregroundStyle(.secondary)
            }
        } footer: {
            Text("从左到右依次是低音、中音和高音。双击滑块可将该频段归零。")
        }
    }

    private static let frequencyLabels = ["31", "63", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]
    private static func level(_ value: Float) -> String {
        if value == 0 { return "0" }
        return String(format: value.rounded() == value ? "%+.0f" : "%+.1f", value)
    }
}

private struct EqualizerNameSheet: View {
    let model: EqualizerModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("保存为新预设").font(.headline)
            TextField("预设名称", text: $name).onSubmit(save)
            if let message { Text(message).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存", action: save).keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 340)
    }

    private func save() {
        do { try model.save(name); dismiss() }
        catch { message = error.localizedDescription }
    }
}

/// AppKit provides a true vertical slider with keyboard and VoiceOver support.
private struct BandSlider: NSViewRepresentable {
    let level: Float
    let frequency: Float
    let change: (Float) -> Void
    @Environment(\.isEnabled) private var isEnabled

    final class Slider: NSSlider {
        var change: ((Float) -> Void)?
        @objc func adjust() {
            floatValue = (floatValue * 2).rounded() / 2
            change?(floatValue)
        }

        override func mouseDown(with event: NSEvent) {
            guard isEnabled else { return }
            if event.clickCount == 2 { floatValue = 0; adjust() }
            else { super.mouseDown(with: event) }
        }
    }

    func makeNSView(context: Context) -> Slider {
        let slider = Slider(frame: NSRect(x: 0, y: 0, width: 28, height: 166))
        slider.isVertical = true
        slider.isContinuous = true
        slider.minValue = Double(EqualizerCurve.range.lowerBound)
        slider.maxValue = Double(EqualizerCurve.range.upperBound)
        slider.target = slider
        slider.action = #selector(Slider.adjust)
        slider.setAccessibilityLabel("\(frequency.formatted()) Hz")
        return slider
    }

    func updateNSView(_ slider: Slider, context: Context) {
        slider.change = change
        slider.isEnabled = isEnabled
        if slider.floatValue != level { slider.floatValue = level }
        slider.setAccessibilityValueDescription("\(level.formatted()) dB")
    }
}
