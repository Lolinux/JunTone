import Foundation

struct RecordingContext: Identifiable, Sendable {
    let id = UUID()
    let title: String
    let artist: String?
    let album: String?
    let year: Int?
    let artwork: Data?
    let duration: Double?
    let revision: String
    let supplement: SongSupplement?
}

enum RecordingText {
    static func base(_ value: String) -> String {
        value.replacingOccurrences(of: #"(?i)\s*[（(](?:feat\.?|with)\s+[^)）]*[)）]\s*$"#,
                                   with: "", options: .regularExpression)
    }

    static func normalized(_ text: String) -> String {
        let clean = base(text).precomposedStringWithCompatibilityMapping
        let simplified = clean.applyingTransform(.init("Traditional-Simplified"), reverse: false) ?? clean
        return simplified.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func artistNames(_ input: String) -> [String] {
        input.components(separatedBy: CharacterSet(charactersIn: ",，、;；/"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func query(title: String, artist: String) throws -> String {
        func clause(_ field: String, _ value: String) -> String {
            let variants = [value, value.applyingTransform(.init("Traditional-Simplified"), reverse: false),
                            value.applyingTransform(.init("Traditional-Simplified"), reverse: true)].compactMap { $0 }
            let terms = Set(variants).sorted().map { variant in
                let escaped = variant.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                return "\(field):\"\(escaped)\""
            }
            return "(" + terms.joined(separator: " OR ") + ")"
        }
        let name = base(title.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !name.isEmpty, title.utf8.count <= 384, artist.utf8.count <= 384 else { throw RecordingError.query }
        var parts = [clause("recording", name)]
        if let first = artistNames(artist).first { parts.append(clause("artistname", first)) }
        return parts.joined(separator: " AND ")
    }
}

struct RecordingMatch: Identifiable, Sendable {
    let recording: UUID
    let group: UUID
    var id: String { recording.uuidString + group.uuidString }
    let title: String
    let artist: String
    let album: String
    let year: Int?
    let duration: Double?
    let warnings: [String]
    let distance: Double
    let rank: Int

    var comparisonHint: String {
        if !warnings.isEmpty { return warnings.joined(separator: "，") + "。请核对版本。" }
        if distance >= 0.5 && distance.isFinite {
            return "歌名和艺术家一致，时长相差 \(Int(distance.rounded())) 秒。请核对版本。"
        }
        return "歌名、艺术家和时长一致，请核对发行版本。"
    }

    static func parse(_ data: Data, for context: RecordingContext) throws -> [Self] {
        let response = try JSONDecoder().decode(Response.self, from: data)
        var matches: [String: Self] = [:]
        let title = RecordingText.normalized(context.title)
        let artists = RecordingText.artistNames(context.artist ?? "").map(RecordingText.normalized)
        let album = context.album.map(RecordingText.normalized)
        for row in response.recordings where row.video != true {
            try Task.checkCancellation()
            guard let recording = UUID(uuidString: row.id) else { continue }
            let seconds = row.length.flatMap { (1...86_400_000).contains($0) ? Double($0) / 1000 : nil }
            let distance = seconds.flatMap { sec in context.duration.map { abs(sec - $0) } } ?? .infinity
            let credits = row.credits ?? []
            let names = Set(credits.flatMap { [$0.name, $0.artist?.name].compactMap { $0 }.map(RecordingText.normalized) })
            let artist = credits.compactMap { $0.name ?? $0.artist?.name }.joined(separator: "、")
            var issues: [String] = []
            var penalty = 0
            if RecordingText.normalized(row.title) != title { issues.append("歌名不同"); penalty += 8 }
            if artists.isEmpty || names.isEmpty { issues.append("艺术家待核对"); penalty += 4 }
            else if !Set(artists).isSubset(of: names) { issues.append("艺术家不同"); penalty += 4 }
            if !distance.isFinite { issues.append("时长未知"); penalty += 2 }
            else if distance > 3 { issues.append("时长相差 \(Int(distance.rounded())) 秒"); penalty += 2 }
            if row.disambiguation?.lowercased().contains("live") == true && !context.title.lowercased().contains("live") {
                issues.append("可能是现场录音")
                penalty += 2
            }
            let releases = (row.releases ?? []).filter { $0.status == "Official" }
            for (_, editions) in Dictionary(grouping: releases, by: { $0.group?.id }) {
                guard let group = editions.first?.group, let groupID = UUID(uuidString: group.id),
                      !group.title.isEmpty, group.title.utf8.count <= 1024 else { continue }
                let year = editions.compactMap { $0.date.flatMap { Int($0.prefix(4)) } }
                    .filter { (1000...9999).contains($0) }.min()
                var warnings = issues
                var rank = penalty
                if let album, RecordingText.normalized(group.title) != album,
                   !editions.contains(where: { RecordingText.normalized($0.title) == album }) {
                    warnings.append("专辑不同")
                    rank += 1
                }
                if let existing = context.year, let year, existing != year { warnings.append("年份不同"); rank += 1 }
                let item = Self(recording: recording, group: groupID, title: row.title, artist: artist, album: group.title,
                                year: year, duration: seconds, warnings: warnings, distance: distance, rank: rank)
                matches[item.id] = item
            }
        }
        return Array(matches.values.sorted {
            if $0.rank != $1.rank { return $0.rank < $1.rank }
            if $0.distance != $1.distance { return $0.distance < $1.distance }
            if $0.year != $1.year { return ($0.year ?? 9999) < ($1.year ?? 9999) }
            return $0.id < $1.id
        }.prefix(60))
    }

    private struct Response: Decodable { let recordings: [Row] }
    private struct Row: Decodable {
        let id, title: String
        let length: Int?
        let video: Bool?
        let disambiguation: String?
        let credits: [Credit]?
        let releases: [Release]?
        enum CodingKeys: String, CodingKey {
            case id, title, length, video, releases, disambiguation
            case credits = "artist-credit"
        }
    }
    private struct Credit: Decodable {
        struct Artist: Decodable { let name: String? }
        let name: String?
        let artist: Artist?
    }
    private struct Release: Decodable {
        struct Group: Decodable { let id, title: String }
        let title: String
        let date, status: String?
        let group: Group?
        enum CodingKeys: String, CodingKey {
            case title, date, status
            case group = "release-group"
        }
    }
}

struct RecordingSelection {
    var album = false
    var year = false
    var artwork = false
    var count: Int { [album, year, artwork].filter { $0 }.count }

    static func suggested(for match: RecordingMatch, context: RecordingContext, hasCover: Bool) -> Self {
        guard match.warnings.isEmpty else { return Self() }
        return Self(album: context.album == nil, year: context.year == nil && match.year != nil,
                    artwork: context.artwork == nil && hasCover)
    }

    func merging(_ match: RecordingMatch, artwork image: Data?, into prior: SongSupplement?) -> SongSupplement {
        var value = prior ?? SongSupplement()
        if album { value.album = match.album }
        if year, let date = match.year { value.year = date }
        if artwork, let image { value.artwork = image }
        return value
    }
}
