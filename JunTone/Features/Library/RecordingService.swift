import Foundation

enum RecordingError: LocalizedError, Equatable {
    case disabled, address, query, invalid, busy, offline, noArtwork, oversized
    var errorDescription: String? {
        switch self {
        case .disabled: "请先开启在线查找。"
        case .address: "服务地址无效，请检查在线服务设置。"
        case .query: "请填写歌名，过长的搜索词请先缩短。"
        case .invalid: "无法读取服务返回的资料，请检查服务地址。"
        case .busy: "服务繁忙，请稍后重试。"
        case .offline: "无法连接服务，请检查网络或服务地址。"
        case .noArtwork: "暂无封面"
        case .oversized: "服务返回的内容过大，请缩小搜索范围。"
        }
    }
}

struct RecordingPreferences: Codable, Equatable, Sendable {
    static let musicBrainz = "https://musicbrainz.org"
    static let coverArchive = "https://coverartarchive.org"
    var enabled = false
    var music = musicBrainz
    var covers = coverArchive

    static func endpoint(_ value: String) -> URL? {
        guard value.utf8.count <= 2048, let parts = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.scheme?.lowercased() == "https" ||
              (parts.scheme?.lowercased() == "http" && ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host))
        else { return nil }
        return parts.url
    }
}

actor RecordingService {
    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let fetch: Fetch
    private let cache = NSCache<NSURL, NSData>()
    private var nextSearch = ContinuousClock.now
    private var blocked: [String: Date] = [:]

    init(fetch: @escaping Fetch = RecordingService.download) {
        self.fetch = fetch
        cache.totalCostLimit = 12 * 1024 * 1024
        cache.countLimit = 64
    }

    func search(_ title: String, artist: String, context: RecordingContext,
                preferences: RecordingPreferences, refresh: Bool = false) async throws -> [RecordingMatch] {
        guard preferences.enabled else { throw RecordingError.disabled }
        guard let base = RecordingPreferences.endpoint(preferences.music) else { throw RecordingError.address }
        let query = try RecordingText.query(title: title, artist: artist)
        let url = base.appending(path: "ws/2/recording/").appending(queryItems: [
            URLQueryItem(name: "query", value: query), URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "40")
        ])
        // Some compatible servers treat a literal plus as a form-encoded space.
        guard let encoded = URL(string: url.absoluteString.replacingOccurrences(of: "+", with: "%2B")) else {
            throw RecordingError.address
        }
        let body = try await load(encoded, image: false, refresh: refresh)
        do {
            let result = try RecordingMatch.parse(body, for: context)
            cache.setObject(body as NSData, forKey: encoded as NSURL, cost: body.count)
            return result
        } catch is CancellationError { throw CancellationError() }
        catch { throw RecordingError.invalid }
    }

    func artwork(_ group: UUID, preferences: RecordingPreferences, refresh: Bool = false) async throws -> Data {
        guard preferences.enabled else { throw RecordingError.disabled }
        guard let base = RecordingPreferences.endpoint(preferences.covers) else { throw RecordingError.address }
        let url = base.appending(path: "release-group/\(group.uuidString.lowercased())/front-250")
        let body = try await load(url, image: true, refresh: refresh)
        guard let image = ArtworkThumbnail.make(from: body) else { throw RecordingError.invalid }
        cache.setObject(body as NSData, forKey: url as NSURL, cost: body.count)
        return image
    }

    private func load(_ url: URL, image: Bool, refresh: Bool) async throws -> Data {
        try Task.checkCancellation()
        if !refresh, let hit = cache.object(forKey: url as NSURL) { return hit as Data }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("JunTone/0.5.0 ( https://github.com/Lolinux/JunTone )", forHTTPHeaderField: "User-Agent")
        request.setValue(image ? "image/*" : "application/json", forHTTPHeaderField: "Accept")
        let host = url.host() ?? ""
        for attempt in 0...2 {
            // Recheck both limits after an actor suspension. Cancelled queries never reserve a slot.
            while true {
                try Task.checkCancellation()
                if let end = blocked[host], end > Date() {
                    guard end.timeIntervalSinceNow <= 5 else { throw RecordingError.busy }
                    try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
                } else if !image && nextSearch > .now {
                    try await Task.sleep(until: nextSearch, clock: .continuous)
                } else { break }
            }
            if !image { nextSearch = .now.advanced(by: .milliseconds(1100)) }
            let body: Data
            let response: HTTPURLResponse
            do { (body, response) = try await fetch(request) }
            catch let error as RecordingError { throw error }
            catch {
                try Task.checkCancellation()
                if attempt == 0 { try await Task.sleep(for: .seconds(1)); continue }
                throw RecordingError.offline
            }
            try Task.checkCancellation()
            switch response.statusCode {
            case 200:
                guard body.count <= Self.maximumBytes else { throw RecordingError.oversized }
                return body
            case 404 where image: throw RecordingError.noArtwork
            case 429, 503:
                let header = response.value(forHTTPHeaderField: "Retry-After")
                let wait = header.map(OnlineLyricsService.retryDelay) ?? (response.statusCode == 429 ? 30 : (attempt == 0 ? 2 : 4))
                blocked[host] = Date().addingTimeInterval(wait)
                guard attempt < 2, wait <= 4 else { throw RecordingError.busy }
                try await Task.sleep(for: .seconds(wait))
            default: throw RecordingError.invalid
            }
        }
        throw RecordingError.busy
    }

    private static let maximumBytes = 4 * 1024 * 1024

    private final class Redirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            // Only the public cover service delegates image delivery to the Internet Archive.
            let host = request.url?.host()?.lowercased() ?? ""
            let allowed = task.originalRequest?.url?.host()?.lowercased() == "coverartarchive.org" &&
                task.originalRequest?.value(forHTTPHeaderField: "Accept") == "image/*" &&
                request.url?.scheme == "https" && (host == "archive.org" || host.hasSuffix(".archive.org"))
            completionHandler(allowed ? request : nil)
        }
    }

    static func download(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 18
        let session = URLSession(configuration: config, delegate: Redirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw RecordingError.invalid }
        guard http.statusCode == 200 else { return (Data(), http) }
        guard http.expectedContentLength <= maximumBytes else { throw RecordingError.oversized }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maximumBytes else { throw RecordingError.oversized }
            data.append(byte)
        }
        return (data, http)
    }
}
