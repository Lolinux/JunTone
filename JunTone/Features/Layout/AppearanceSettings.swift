import SwiftUI

struct AppearanceSettings: View {
    @Bindable var model: AppearanceModel

    var body: some View {
        VStack(spacing: 0) {
            Form {
                interfaceSection
            }.formStyle(.grouped)
            Divider()
            HStack {
                Button("恢复默认") { model.reset(model.page) }
                    .disabled(model.value == AppearancePreferences())
                Spacer()
                Text("更改自动保存").foregroundStyle(.secondary).font(.caption)
            }.padding(16)
        }
        .frame(width: 480, height: 440)
        .preferredColorScheme(model.value.theme.colorScheme)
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
