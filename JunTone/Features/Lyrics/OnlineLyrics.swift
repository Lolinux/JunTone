import Foundation
import Observation

struct OnlineLyricsPreferences: Codable, Equatable, Sendable {
    enum Source: String, Codable, CaseIterable { case lrclib, custom }

    var enabled = false
    var source: Source = .lrclib
    var customAddress = ""

    static let builtInAddress = "https://lrclib.net"
    var sourceName: String {
        switch source {
        case .lrclib: "LRCLIB"
        case .custom: endpoint?.host() ?? "自定义服务"
        }
    }

    var endpoint: URL? {
        Self.searchEndpoint(source == .lrclib ? Self.builtInAddress : customAddress)
    }

    static func searchEndpoint(_ address: String) -> URL? {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count <= 2048,
              var parts = URLComponents(string: value),
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.scheme?.lowercased() == "https" ||
                (parts.scheme?.lowercased() == "http" && ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host))
        else { return nil }
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        if parts.path.hasSuffix("/api") { parts.path += "/search" }
        else if !parts.path.hasSuffix("/api/search") { parts.path += "/api/search" }
        return parts.url
    }
}

@MainActor @Observable
final class OnlineLyricsSettings {
    private let defaults: UserDefaults
    private static let key = "JunTone.OnlineLyricsPreferences.v1"

    var value: OnlineLyricsPreferences {
        didSet {
            guard value != oldValue else { return }
            do { defaults.set(try JSONEncoder().encode(value), forKey: Self.key) }
            catch { AppLog.persistence.error("Online lyrics preferences could not be saved") }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key) {
            do { value = try JSONDecoder().decode(OnlineLyricsPreferences.self, from: data) }
            catch {
                value = OnlineLyricsPreferences()
                AppLog.persistence.warning("Online lyrics preferences could not be read")
            }
        } else { value = OnlineLyricsPreferences() }
    }
}

struct OnlineLyricMatch: Identifiable, Sendable {
    let id: Int
    let title: String
    let artist: String?
    let album: String?
    let duration: TimeInterval?
    let document: LyricsDocument
    let lrc: Data

    func durationDifference(from localDuration: TimeInterval) -> Int? {
        guard let duration, localDuration.isFinite, localDuration > 0, localDuration < 600_000 else { return nil }
        let delta = Int((duration - localDuration).rounded())
        return abs(delta) > 2 ? delta : nil
    }
}

enum OnlineLyricsError: LocalizedError, Equatable {
    case disabled, address, query, busy, response, tooLarge, credentials, server, unavailable, retry(TimeInterval)

    var errorDescription: String? {
        switch self {
        case .disabled: "在线歌词搜索已关闭。"
        case .address: "请输入有效的 HTTPS 地址。本机服务也可使用 HTTP。"
        case .query: "请输入有效的歌曲名。"
        case .busy: "上一条搜索还在结束，请稍后重试。"
        case .response: "服务器返回了无法识别的数据，请核对歌词服务的 API 地址。"
        case .tooLarge: "歌词服务返回了过大的结果，请缩小搜索范围。"
        case .credentials: "歌词服务拒绝了请求，请核对服务设置。"
        case .server: "歌词服务暂时无法完成请求，请稍后重试。"
        case .unavailable: "无法连接歌词服务，请检查网络和 API 地址。"
        case .retry(let seconds): "请求过于频繁或服务繁忙，请在 \(Int(seconds.rounded(.up))) 秒后重试。"
        }
    }
}

actor OnlineLyricsService {
    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let fetch: Fetch
    private var searching = false
    private var retryAfter: [URL: Date] = [:]
    private static let maximumResponseBytes = 4 * 1024 * 1024

    init(fetch: @escaping Fetch = OnlineLyricsService.fetchResponse) { self.fetch = fetch }

    func search(title: String, artist: String, preferences: OnlineLyricsPreferences) async throws -> [OnlineLyricMatch] {
        guard preferences.enabled else { throw OnlineLyricsError.disabled }
        guard let endpoint = preferences.endpoint else { throw OnlineLyricsError.address }
        if let wait = retryAfter[endpoint]?.timeIntervalSinceNow, wait > 0 { throw OnlineLyricsError.retry(wait) }
        retryAfter[endpoint] = nil
        guard !searching else { throw OnlineLyricsError.busy }
        let request = try Self.request(endpoint: endpoint, title: title, artist: artist)
        searching = true
        defer { searching = false }

        let (body, response): (Data, HTTPURLResponse)
        do { (body, response) = try await fetch(request) }
        catch is CancellationError { throw CancellationError() }
        catch let error as OnlineLyricsError { throw error }
        catch {
            try Task.checkCancellation()
            throw OnlineLyricsError.unavailable
        }
        try Task.checkCancellation()
        switch response.statusCode {
        case 200: break
        case 401, 403: throw OnlineLyricsError.credentials
        case 429, 503:
            let wait = Self.retryDelay(response.value(forHTTPHeaderField: "Retry-After"))
            retryAfter[endpoint] = Date().addingTimeInterval(wait)
            throw OnlineLyricsError.retry(wait)
        case 500...599: throw OnlineLyricsError.server
        default: throw OnlineLyricsError.response
        }
        guard body.count <= Self.maximumResponseBytes else { throw OnlineLyricsError.tooLarge }
        guard let records = try? JSONDecoder().decode([Record].self, from: body) else { throw OnlineLyricsError.response }
        var seen = Set<Int>()
        var matches: [OnlineLyricMatch] = []
        for record in records.prefix(30) where seen.insert(record.id).inserted {
            try Task.checkCancellation()
            guard record.instrumental != true, let title = record.trackName ?? record.name else { continue }
            for text in [record.syncedLyrics, record.plainLyrics].compactMap({ $0 }) {
                guard text.utf8.count <= LyricsDocument.maximumBytes else { continue }
                let data = Data(text.utf8)
                guard let document = try? LyricsDocument.parse(data),
                      document.lines.contains(where: { !$0.text.isEmpty }) else { continue }
                let duration = record.duration.flatMap { (0..<600_000).contains($0) && $0 > 0 ? $0 : nil }
                matches.append(OnlineLyricMatch(id: record.id, title: title, artist: record.artistName,
                                                album: record.albumName, duration: duration, document: document, lrc: data))
                break
            }
        }
        try Task.checkCancellation()
        return matches
    }

    static func request(endpoint: URL, title: String, artist: String) throws -> URLRequest {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.utf8.count <= 512, artist.utf8.count <= 512 else { throw OnlineLyricsError.query }
        guard var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { throw OnlineLyricsError.address }
        parts.queryItems = [URLQueryItem(name: "track_name", value: title)]
        if !artist.isEmpty { parts.queryItems?.append(URLQueryItem(name: "artist_name", value: artist)) }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw OnlineLyricsError.address }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.5.0"
        request.setValue("JunTone/\(version) (https://github.com/Lolinux/JunTone)", forHTTPHeaderField: "User-Agent")
        return request
    }

    private struct Record: Decodable {
        let id: Int
        let trackName: String?
        let name: String?
        let artistName: String?
        let albumName: String?
        let duration: Double?
        let instrumental: Bool?
        let syncedLyrics: String?
        let plainLyrics: String?
    }

    static func retryDelay(_ header: String?) -> TimeInterval {
        if let header, let seconds = Double(header), seconds.isFinite, seconds >= 0 {
            return min(31_536_000, max(1, seconds))
        }
        if let header {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            if let date = formatter.date(from: header) { return min(31_536_000, max(1, date.timeIntervalSinceNow)) }
        }
        return 30
    }

    private final class DirectRequests: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func fetchResponse(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: DirectRequests(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw OnlineLyricsError.response }
        guard http.statusCode == 200 else { return (Data(), http) }
        guard response.expectedContentLength <= maximumResponseBytes else { throw OnlineLyricsError.tooLarge }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maximumResponseBytes else { throw OnlineLyricsError.tooLarge }
            data.append(byte)
        }
        return (data, http)
    }
}
