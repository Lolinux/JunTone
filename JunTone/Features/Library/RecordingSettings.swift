import SwiftUI

@MainActor @Observable
final class RecordingSettings {
    private static let key = "JunTone.RecordingSources.v1"
    private let defaults: UserDefaults
    let service: RecordingService
    var value: RecordingPreferences {
        didSet {
            guard oldValue != value else { return }
            do { defaults.set(try JSONEncoder().encode(value), forKey: Self.key) }
            catch { AppLog.persistence.error("Could not save recording preferences") }
        }
    }

    init(defaults: UserDefaults = .standard, service: RecordingService = RecordingService()) {
        self.defaults = defaults
        self.service = service
        if let data = defaults.data(forKey: Self.key) {
            do { value = try JSONDecoder().decode(RecordingPreferences.self, from: data) }
            catch {
                value = RecordingPreferences()
                AppLog.persistence.warning("Invalid recording preferences")
            }
        } else { value = RecordingPreferences() }
    }
}

struct RecordingSourceSettings: View {
    @Bindable var settings: RecordingSettings
    @State private var music = ""
    @State private var covers = ""
    @State private var checking = false
    @State private var notice = ""
    private var valid: Bool {
        RecordingPreferences.endpoint(music) != nil && RecordingPreferences.endpoint(covers) != nil
    }
    private var edited: Bool { music != settings.value.music || covers != settings.value.covers }

    var body: some View {
        Toggle("允许在线查找歌曲资料", isOn: $settings.value.enabled)
            .onAppear { reload() }
            .onChange(of: settings.value) { _, _ in reload() }
            .task(id: checking) { await test() }
        Text("搜索时发送歌名和艺术家。选中版本后，按专辑编号读取封面。")
            .font(.caption).foregroundStyle(.secondary)
        TextField("歌曲资料", text: $music, prompt: Text(RecordingPreferences.musicBrainz))
        TextField("专辑封面", text: $covers, prompt: Text(RecordingPreferences.coverArchive))
        Text(valid ? "可使用兼容 MusicBrainz 和 Cover Art Archive 的服务地址。" : "请输入 HTTPS 地址。本机服务可使用 HTTP。")
            .font(.caption).foregroundStyle(.secondary)
        HStack {
            Button("恢复内置地址") {
                music = RecordingPreferences.musicBrainz
                covers = RecordingPreferences.coverArchive
                save()
            }.disabled(music == RecordingPreferences.musicBrainz && covers == RecordingPreferences.coverArchive && !edited)
            Spacer()
            Button("测试连接") { checking = true }
                .disabled(checking || !settings.value.enabled || !valid || edited)
                .help("用固定的公开歌曲和专辑编号检查两个服务")
            Button("保存地址", action: save).disabled(!edited || !valid)
        }
        if checking { ProgressView("正在测试连接…").controlSize(.small) }
        if !notice.isEmpty { Text(notice).font(.caption).foregroundStyle(.secondary) }
    }

    private func save() {
        guard valid else { return }
        settings.value = RecordingPreferences(enabled: settings.value.enabled,
            music: music.trimmingCharacters(in: .whitespacesAndNewlines),
            covers: covers.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func reload() {
        music = settings.value.music
        covers = settings.value.covers
        checking = false
        notice = ""
    }

    private func test() async {
        guard checking else { return }
        let preferences = settings.value
        notice = ""
        let sample = RecordingContext(title: "外婆", artist: "周杰伦", album: "七里香", year: nil,
                                      artwork: nil, duration: 244.52, revision: "", supplement: nil)
        // Bypass the preview cache. Use public constants, never the user's current song.
        let probe = settings.service
        var text: [String] = []
        do {
            _ = try await probe.search(sample.title, artist: "周杰伦", context: sample, preferences: preferences, refresh: true)
            text.append("歌曲资料连接正常")
        } catch { text.append("歌曲资料连接失败") }
        guard !Task.isCancelled else { return }
        do {
            if let id = UUID(uuidString: "f13d05fa-0e8d-3731-be94-2ca5cfaf5dc0") {
                _ = try await probe.artwork(id, preferences: preferences, refresh: true)
                text.append("封面连接正常")
            }
        } catch { text.append("封面连接失败") }
        guard !Task.isCancelled, settings.value == preferences else { return }
        notice = text.joined(separator: "，")
        checking = false
    }
}
