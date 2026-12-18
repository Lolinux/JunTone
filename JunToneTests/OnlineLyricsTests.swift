import XCTest
@testable import JunTone

@MainActor
final class OnlineLyricsTests: XCTestCase {
    func testCustomAddressesSupportCompatiblePathsAndLoopback() throws {
        for address in ["https://lyrics.example.com", "https://lyrics.example.com/api/", "https://lyrics.example.com/api/search"] {
            XCTAssertEqual(OnlineLyricsPreferences.searchEndpoint(address)?.absoluteString, "https://lyrics.example.com/api/search")
        }
        XCTAssertEqual(OnlineLyricsPreferences.searchEndpoint("http://127.0.0.1:8765/lrc/")?.absoluteString,
                       "http://127.0.0.1:8765/lrc/api/search")
        XCTAssertEqual(OnlineLyricsPreferences.searchEndpoint("http://[::1]:8765")?.absoluteString,
                       "http://[::1]:8765/api/search")
        for address in ["ftp://localhost", "http://lyrics.example.com", "https://me:pass@example.com",
                        "https://example.com?token=something", "https://example.com#here"] {
            XCTAssertNil(OnlineLyricsPreferences.searchEndpoint(address))
        }
        let endpoint = try XCTUnwrap(OnlineLyricsPreferences.searchEndpoint("https://lrclib.net"))
        let request = try OnlineLyricsService.request(endpoint: endpoint, title: " A+B & 海 ", artist: "序岸")
        let parts = try XCTUnwrap(URLComponents(url: XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.queryItems, [URLQueryItem(name: "track_name", value: "A+B & 海"),
                                         URLQueryItem(name: "artist_name", value: "序岸")])
        XCTAssertTrue(parts.percentEncodedQuery?.contains("%2B") == true)
        XCTAssertTrue(request.value(forHTTPHeaderField: "User-Agent")?.contains("https://github.com/Lolinux/JunTone") == true)
    }

    func testPreferencesDefaultOffAndRestoreCustomSource() throws {
        let key = "JunToneTests.OnlineLyrics." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let settings = OnlineLyricsSettings(defaults: defaults)
        XCTAssertFalse(settings.value.enabled)
        settings.value = OnlineLyricsPreferences(enabled: true, source: .custom, customAddress: "https://example.com/library")
        XCTAssertEqual(OnlineLyricsSettings(defaults: defaults).value.endpoint?.path(), "/library/api/search")
    }

    func testSearchHandlesTimedPlainInstrumentalAndInvalidCandidates() async throws {
        let service = OnlineLyricsService { request in
            let data = Data(#"""
                [{"id":1,"trackName":"Title","duration":219,"plainLyrics":"fallback","syncedLyrics":"[00:03]timed"},
                 {"id":2,"name":"Alternate","duration":227,"plainLyrics":"plain","syncedLyrics":"[00:01]"},
                 {"id":3,"trackName":"Instrumental","instrumental":true,"plainLyrics":"ignore"},
                 {"id":4,"trackName":"Blank","syncedLyrics":""}]
                """#.utf8)
            return (data, try Self.response(request, 200))
        }
        let found = try await service.search(title: "Title", artist: "", preferences: OnlineLyricsPreferences(enabled: true))
        XCTAssertEqual(found.map(\.id), [1, 2])
        XCTAssertEqual(found[0].document.lines.first?.time, 3)
        XCTAssertEqual(found[0].durationDifference(from: 227), -8)
        XCTAssertNil(found[1].durationDifference(from: 226))
        XCTAssertFalse(found[1].document.isTimed)
        XCTAssertEqual(found[1].document.lines.first?.text, "plain")
    }

    func testDisabledAndInvalidEndpointNeverSendRequestsAndRetryAfterIsEnforced() async throws {
        let traffic = Traffic()
        let service = OnlineLyricsService { request in
            await traffic.record()
            return (Data(), try Self.response(request, 429, fields: ["Retry-After": "60"]))
        }
        do {
            _ = try await service.search(title: "Title", artist: "", preferences: OnlineLyricsPreferences())
            XCTFail("Disabled search ran")
        } catch { XCTAssertEqual(error as? OnlineLyricsError, .disabled) }
        do {
            _ = try await service.search(title: "Title", artist: "",
                                         preferences: OnlineLyricsPreferences(enabled: true, source: .custom))
            XCTFail("Invalid endpoint was used")
        } catch { XCTAssertEqual(error as? OnlineLyricsError, .address) }
        for _ in 0..<2 {
            do {
                _ = try await service.search(title: "Title", artist: "", preferences: OnlineLyricsPreferences(enabled: true))
                XCTFail("Rate limited search succeeded")
            } catch OnlineLyricsError.retry(let delay) { XCTAssertGreaterThan(delay, 50) }
        }
        let requests = await traffic.count
        XCTAssertEqual(requests, 1)
    }

    func testOfflineAndInvalidPayloadReportDifferentErrors() async throws {
        let enabled = OnlineLyricsPreferences(enabled: true)
        let offline = OnlineLyricsService { _ in throw URLError(.notConnectedToInternet) }
        do {
            _ = try await offline.search(title: "Title", artist: "", preferences: enabled)
            XCTFail("Offline unexpectedly succeeded")
        } catch { XCTAssertEqual(error as? OnlineLyricsError, .unavailable) }
        let malformed = OnlineLyricsService { request in
            (Data("<html>wrong endpoint</html>".utf8), try Self.response(request, 200))
        }
        do {
            _ = try await malformed.search(title: "Title", artist: "", preferences: enabled)
            XCTFail("HTML was parsed as lyrics")
        } catch { XCTAssertEqual(error as? OnlineLyricsError, .response) }
    }

    nonisolated private static func response(_ request: URLRequest, _ status: Int, fields: [String: String] = [:]) throws -> HTTPURLResponse {
        try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: status, httpVersion: nil, headerFields: fields))
    }

    private actor Traffic {
        private(set) var count = 0
        func record() { count += 1 }
    }
}
