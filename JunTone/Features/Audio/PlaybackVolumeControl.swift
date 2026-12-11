import SwiftUI

struct PlaybackVolumeControl: View {
    let model: PlaybackModel
    let output: AudioOutputModel
    let openAudioSettings: (AppearanceModel.Page) -> Void
    @State private var isPresented = false

    var body: some View {
        Button { isPresented.toggle() } label: {
            Label("音量", systemImage: model.volume.symbol)
                .labelStyle(.iconOnly).font(.system(size: 16))
                .frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(model.volume.isMuted ? "音量：已静音" : "音量：\(model.volume.percent)%")
        .accessibilityLabel("音量")
        .accessibilityValue(model.volume.isMuted ? "已静音" : "\(model.volume.percent)%")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(spacing: 12) {
                HStack {
                    Text("音量").font(.headline)
                    Spacer()
                    Text(model.volume.isMuted ? "已静音" : "\(model.volume.percent)%")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                HStack(spacing: 10) {
                    Button { model.toggleMute() } label: {
                        Label(model.volume.isMuted ? "取消静音" : "静音", systemImage: model.volume.symbol)
                            .labelStyle(.iconOnly).frame(width: 28, height: 28)
                    }
                    .buttonStyle(.borderless)
                    .help(model.volume.isMuted ? "恢复音量（\(Int((model.volume.level * 100).rounded()))%）" : "静音")
                    .accessibilityLabel(model.volume.isMuted ? "取消静音" : "静音")
                    // Keep percentage-sized changes without asking the system
                    // slider to render a tick for every percentage point.
                    Slider(value: Binding(
                        get: { model.volume.sliderValue },
                        set: { model.setVolume(($0 * 100).rounded() / 100) }
                    ), in: 0...1)
                        .accessibilityLabel("音量调节")
                        .accessibilityValue("\(model.volume.percent)%")
                        .accessibilityAdjustableAction { direction in
                            switch direction {
                            case .increment: model.setVolume(min(1, model.volume.sliderValue + 0.01))
                            case .decrement: model.setVolume(max(0, model.volume.sliderValue - 0.01))
                            @unknown default: break
                            }
                        }
                }
                Divider()
                OutputPicker(output: output)
                if let target = output.selected {
                    Text(verbatim: target.name + " · " + SupportedAudioFormat.Info.rateLabel(target.rate))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Divider()
                HStack {
                    Button("均衡器…", systemImage: "slider.vertical.3") {
                        isPresented = false
                        openAudioSettings(.equalizer)
                    }
                    Spacer()
                    Button("音频设置…", systemImage: "gearshape") {
                        isPresented = false
                        openAudioSettings(.audio)
                    }
                }
                .buttonStyle(.borderless)
            }
            .padding(16).frame(width: 280)
        }
    }
}
