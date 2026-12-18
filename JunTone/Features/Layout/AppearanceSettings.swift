import AppKit
import SwiftUI

struct AppearanceSettings: View {
    @Bindable var model: AppearanceModel
    let output: AudioOutputModel
    let playback: PlaybackModel
    let equalizer: EqualizerModel
    @Bindable var listening: ListeningPreferencesModel
    let onlineLyrics: OnlineLyricsSettings
    let recordings: RecordingSettings

    var body: some View {
        VStack(spacing: 0) {
            Picker("设置", selection: $model.page) {
                Text("外观").tag(AppearanceModel.Page.interface)
                Text("歌词").tag(AppearanceModel.Page.lyrics)
                Text("音频").tag(AppearanceModel.Page.audio)
                Text("均衡器").tag(AppearanceModel.Page.equalizer)
                Text("在线服务").tag(AppearanceModel.Page.online)
            }
            .labelsHidden().pickerStyle(.segmented).frame(width: 426).padding(.vertical, 18)
            Form {
                switch model.page {
                case .interface: interfaceSection
                case .lyrics: lyricsSection
                case .online:
                    Section("歌曲资料与封面") { RecordingSourceSettings(settings: recordings) }
                    Section("在线歌词") { OnlineLyricsSourceSettings(settings: onlineLyrics) }
                case .audio: OutputSettings(output: output, playback: playback)
                case .equalizer: EqualizerSettings(model: equalizer, sampleRate: playback.snapshot.sourceInfo?.sampleRate)
                }
            }.formStyle(.grouped)
            Divider()
            HStack {
                Button("恢复默认") {
                    if model.page == .online {
                        recordings.value = RecordingPreferences()
                        onlineLyrics.value = OnlineLyricsPreferences()
                    } else if model.page == .equalizer { equalizer.reset() }
                    else if model.page == .audio {
                        playback.replayGain?.select(.off)
                        if output.uid != nil { output.select(nil) }
                    } else {
                        if model.page == .lyrics { listening.resetDesktopStyle() }
                        model.reset(model.page)
                    }
                }
                    .disabled(isDefault)
                Spacer()
                Text(model.page == .online ? "修改地址后请点「保存地址」" : "更改自动保存").foregroundStyle(.secondary).font(.caption)
            }.padding(16)
        }
        .frame(width: model.page == .equalizer ? 550 : 500, height: model.page == .interface ? 490 : 658)
        .navigationTitle("设置")
        .preferredColorScheme(model.value.theme.colorScheme)
        .onChange(of: listening.value.desktopBackground) { previous, _ in
            if previous == .custom { closeDesktopColorPanel() }
        }
    }

    private var isDefault: Bool {
        switch model.page {
        case .online: recordings.value == RecordingPreferences() && onlineLyrics.value == OnlineLyricsPreferences()
        case .interface: model.value.theme == .system && model.value.interface == InterfaceStyle()
        case .lyrics: model.value.lyrics == LyricStyle()
            && listening.value.desktopTransparency == ListeningPreferences().desktopTransparency
            && listening.value.desktopFontSize == ListeningPreferences().desktopFontSize
            && listening.value.desktopWidth == ListeningPreferences().desktopWidth
            && listening.value.desktopLineMode == .single
            && listening.value.desktopBackground == .graphite
            && listening.value.desktopCustomTint == ListeningPreferences.defaultDesktopTint
        case .equalizer: equalizer.state == EqualizerState() && equalizer.selected == EqualizerPreset.builtIns.first
        case .audio: output.isChanging || (output.uid == nil && (playback.replayGain?.mode ?? .off) == .off)
        }
    }

    @ViewBuilder private var lyricsSection: some View {
        let style = model.value.lyrics
        Section("歌词显示位置") {
            Toggle("菜单栏歌词", isOn: $listening.value.menuLyrics)
            Toggle("桌面歌词", isOn: $listening.value.desktopLyrics)
        }
        Section("桌面歌词样式") {
            Picker("行数", selection: $listening.value.desktopLineMode) {
                Text("单行").tag(ListeningPreferences.DesktopLineMode.single)
                Text("双行").tag(ListeningPreferences.DesktopLineMode.double)
            }.pickerStyle(.segmented)
            HStack {
                Slider(value: Binding(get: { listening.value.desktopWidth },
                                      set: { listening.value.desktopWidth = ($0 / 10).rounded() * 10 }),
                       in: ListeningPreferences.desktopWidths) {
                    Text("窗口宽度")
                }
                .accessibilityValue("\(Int(listening.value.desktopWidth)) 点")
                Text("\(Int(listening.value.desktopWidth)) 点")
                    .monospacedDigit().frame(width: 44, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            HStack {
                Slider(value: Binding(get: { listening.value.desktopFontSize },
                                      set: { listening.value.desktopFontSize = $0.rounded() }),
                       in: ListeningPreferences.fontSizes) {
                    Text("字号")
                }
                    .accessibilityValue("\(Int(listening.value.desktopFontSize)) 磅")
                Text("\(Int(listening.value.desktopFontSize)) 磅")
                    .monospacedDigit().frame(width: 44, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            Picker("背景颜色", selection: $listening.value.desktopBackground) {
                ForEach(DesktopLyricBackground.allCases, id: \.self) { background in
                    Text(background.title).tag(background)
                }
            }
            if listening.value.desktopBackground == .custom {
                ColorPicker("自定颜色", selection: desktopCustomColor, supportsOpacity: false)
                    .onDisappear(perform: closeDesktopColorPanel)
            }
            HStack {
                Slider(value: $listening.value.desktopTransparency, in: 0...1) {
                    Text("背景透明度")
                }
                    .accessibilityValue("\(Int((listening.value.desktopTransparency * 100).rounded()))%")
                Text("\(Int((listening.value.desktopTransparency * 100).rounded()))%")
                    .monospacedDigit().frame(width: 44, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            .disabled(listening.value.desktopBackground == .clear)
        }
        Section {
            VStack(spacing: CGFloat(style.spacing)) {
                LyricLineLabel(text: "上一行歌词", style: style, current: false)
                LyricLineLabel(text: style.hideBlanks ? "正在播放的这一行" : "", style: style, current: style.hideBlanks)
                LyricLineLabel(text: style.hideBlanks ? "下一行歌词" : "正在播放的这一行", style: style, current: !style.hideBlanks)
            }.padding(.horizontal, 8).frame(height: 180)
        }
        Section {
            Picker("字体", selection: $model.value.lyrics.face) {
                Text("系统字体").tag(LyricStyle.Face.system)
                Text("宋体").tag(LyricStyle.Face.song)
                Text("楷体").tag(LyricStyle.Face.kai)
            }
            measurement("字号", value: $model.value.lyrics.size, range: LyricStyle.sizes)
            Picker("字重", selection: $model.value.lyrics.weight) {
                Text("常规").tag(LyricStyle.Weight.regular)
                Text("中等").tag(LyricStyle.Weight.medium)
                Text("粗体").tag(LyricStyle.Weight.bold)
            }.pickerStyle(.segmented)
            measurement("行距", value: $model.value.lyrics.spacing, range: LyricStyle.spacings)
            Picker("对齐", selection: $model.value.lyrics.alignment) {
                Text("居左").tag(LyricStyle.Placement.leading)
                Text("居中").tag(LyricStyle.Placement.center)
                Text("居右").tag(LyricStyle.Placement.trailing)
            }.pickerStyle(.segmented)
            Picker("当前行高亮", selection: $model.value.lyrics.highlight) {
                Text("系统强调色").tag(LyricStyle.Highlight.accent)
                Text("正文色").tag(LyricStyle.Highlight.primary)
                Text("暖橙").tag(LyricStyle.Highlight.orange)
                Text("青绿").tag(LyricStyle.Highlight.teal)
            }
            Toggle("隐藏空行", isOn: $model.value.lyrics.hideBlanks)
        }
    }

    private var desktopCustomColor: Binding<Color> {
        Binding(get: { listening.value.desktopCustomTint.color }, set: { color in
            guard model.page == .lyrics, listening.value.desktopBackground == .custom,
                  let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            func byte(_ component: CGFloat) -> UInt8 {
                UInt8((min(1, max(0, component)) * 255).rounded())
            }
            listening.value.desktopCustomTint = DesktopLyricTint(red: byte(rgb.redComponent),
                                                                  green: byte(rgb.greenComponent),
                                                                  blue: byte(rgb.blueComponent))
        })
    }

    private func closeDesktopColorPanel() {
        guard NSColorPanel.sharedColorPanelExists, NSColorPanel.shared.isVisible else { return }
        NSColorPanel.shared.close()
    }

    private func measurement(_ label: String, value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        LabeledContent(label) {
            Slider(value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) }),
                   in: Double(range.lowerBound)...Double(range.upperBound)) { Text(label) }
                .labelsHidden().frame(width: 172).accessibilityValue("\(value.wrappedValue) 点")
            Text("\(value.wrappedValue) 点").monospacedDigit().frame(width: 46, alignment: .trailing)
            Stepper(label, value: value, in: range)
                .labelsHidden().accessibilityValue("\(value.wrappedValue) 点")
        }
    }

    @ViewBuilder private var interfaceSection: some View {
        Section {
            Picker("主题", selection: $model.value.theme) {
                Text("跟随系统").tag(AppearancePreferences.Theme.system)
                Text("浅色").tag(AppearancePreferences.Theme.light)
                Text("深色").tag(AppearancePreferences.Theme.dark)
            }.pickerStyle(.segmented)
            Picker("全局字号", selection: $model.value.interface.size) {
                Text("小").tag(InterfaceStyle.Size.small)
                Text("标准").tag(InterfaceStyle.Size.standard)
                Text("大").tag(InterfaceStyle.Size.large)
            }.pickerStyle(.segmented)
            Picker("列表行距", selection: $model.value.interface.density) {
                Text("紧凑").tag(InterfaceStyle.Density.compact)
                Text("标准").tag(InterfaceStyle.Density.standard)
                Text("宽松").tag(InterfaceStyle.Density.spacious)
            }.pickerStyle(.segmented)
        }
        Section("预览") {
            let style = model.value.interface
            VStack(spacing: 0) {
                ForEach(["清晨", "午后"], id: \.self) { title in
                    HStack(spacing: 10) {
                        Image(systemName: "music.note").foregroundStyle(.secondary)
                            .frame(width: 28, height: 28).background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                        Text(title)
                        Spacer()
                        Text("示例专辑").foregroundStyle(.secondary)
                    }.font(style.body).frame(height: style.rowHeight)
                }
            }
        }
    }
}
