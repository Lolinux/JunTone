import Foundation

enum LayoutPreset: String, CaseIterable {
    case standard = "默认"
    case listening = "专注听歌"
    case organizing = "整理曲库"

    var layout: WorkspaceLayout {
        switch self {
        case .standard: WorkspaceLayout()
        case .listening: WorkspaceLayout(sidebarVisible: false, lyricsWidth: 420, panel: .lyrics)
        case .organizing: WorkspaceLayout(sidebarWidth: 220, panel: .queue)
        }
    }
}

enum LayoutTemplateError: LocalizedError {
    case name, conflict, invalid, version, collection, limit, read, write

    var errorDescription: String? {
        switch self {
        case .name: "请使用 1 到 64 个字符的单行名称。"
        case .conflict: "已有同名布局，请换个名称。"
        case .invalid: "文件不是有效的钧天布局模板。"
        case .version: "当前版本无法打开此布局模板。"
        case .collection: "无法读取已保存的布局模板，原数据已保留。"
        case .limit: "最多可以保存 100 个模板，请先删除不再使用的模板。"
        case .read: "无法读取布局文件，请重新选择。"
        case .write: "无法保存布局文件，请选择其他位置。"
        }
    }
}

/// A single portable snapshot, independent of window geometry and personal library data.
struct LayoutTemplate: Codable, Equatable, Identifiable, Sendable {
    static let maximumBytes = 64 * 1024
    var version = 1
    let name: String
    let layout: WorkspaceLayout
    var id: String { name }

    static func validateName(_ name: String) throws {
        guard !name.isEmpty, name.count <= 64, name.utf8.count <= 512,
              name == name.trimmingCharacters(in: .whitespacesAndNewlines),
              name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
            throw LayoutTemplateError.name
        }
    }

    func validate() throws {
        guard version == 1, layout.version == 1 else { throw LayoutTemplateError.version }
        try Self.validateName(name)
        guard layout == layout.normalized() else { throw LayoutTemplateError.invalid }
    }

    func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes, let value = try? JSONDecoder().decode(Self.self, from: data) else {
            throw LayoutTemplateError.invalid
        }
        try value.validate()
        return value
    }

    static func read(from url: URL) throws -> Self {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw LayoutTemplateError.invalid
            }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            return try decode(file.read(upToCount: maximumBytes + 1) ?? Data())
        } catch let error as LayoutTemplateError { throw error }
        catch { throw LayoutTemplateError.read }
    }

    func write(to url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do { try encoded().write(to: url, options: .atomic) }
        catch { throw LayoutTemplateError.write }
    }
}

extension WorkspaceLayoutPreferences {
    static let templatesKey = "workspace.templates.v1"

    func loadTemplates() throws -> [LayoutTemplate] {
        guard let stored = defaults.object(forKey: Self.templatesKey) else { return [] }
        guard let data = stored as? Data,
              let items = try? JSONDecoder().decode([LayoutTemplate].self, from: data),
              items.count <= 100 else { throw LayoutTemplateError.collection }
        var names = Set(LayoutPreset.allCases.map { $0.rawValue.lowercased() })
        for item in items {
            try item.validate()
            guard names.insert(item.name.lowercased()).inserted else { throw LayoutTemplateError.collection }
        }
        return items
    }

    func saveTemplates(_ items: [LayoutTemplate]) throws {
        guard items.count <= 100 else { throw LayoutTemplateError.limit }
        defaults.set(try JSONEncoder().encode(items), forKey: Self.templatesKey)
    }
}
