import Foundation
import XCTest
@testable import LyricsCore

private actor HTTPStub {
    var requests: [URLRequest] = []
    var waits: [Double] = []
    var failing = false
    var responder: (URLRequest) throws -> (Int, String)
    init(_ responder: @escaping (URLRequest) throws -> (Int, String)) { self.responder = responder }
    func fail(_ value: Bool) { failing = value }
    func sleep(_ seconds: Double) { waits.append(seconds) }
    func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        if failing { throw URLError(.networkConnectionLost) }
        let (status, body) = try responder(request)
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status,
                                               httpVersion: nil, headerFields: nil)!)
    }
    func client() -> LyricsHTTPClient {
        LyricsHTTPClient(spacing: 0, transport: { try await self.send($0) },
                         sleep: { await self.sleep($0) })
    }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_700_000_000)
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return date }
    func advance(_ interval: Double) { lock.lock(); defer { lock.unlock() }; date.addTimeInterval(interval) }
}

/// Hold one real transport completion across cache clearing / a foreground replacement.
private actor HeldLyricsResponse {
    private var first = true
    private var waiting: CheckedContinuation<Void, Never>?
    private var ready: CheckedContinuation<Void, Never>?
    func waitUntilBlocked() async {
        if waiting != nil { return }
        await withCheckedContinuation { ready = $0 }
    }
    func release() { waiting?.resume(); waiting = nil }
    func send(_ request: URLRequest) async -> (Data, HTTPURLResponse) {
        let body: String
        if request.url!.host == "music.163.com" {
            body = #"{"code":200,"result":{"songs":[]}}"#
        } else if first {
            first = false
            await withCheckedContinuation { continuation in
                waiting = continuation
                ready?.resume()
                ready = nil
            }
            body = #"{"id":7,"trackName":"Attention","artistName":"Charlie Puth","duration":209,"syncedLyrics":"[00:01]old\n[00:05]old next"}"#
        } else {
            body = #"{"id":8,"trackName":"Attention","artistName":"Charlie Puth","duration":209,"syncedLyrics":"[00:01]fresh\n[00:05]fresh next"}"#
        }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200,
                                               httpVersion: nil, headerFields: nil)!)
    }
    func client() -> LyricsHTTPClient {
        LyricsHTTPClient(transport: { await self.send($0) }, sleep: { _ in })
    }
}

private actor DelayedWordLyrics {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let body: String
        switch request.url!.host {
        case "music.163.com":
            try await Task.sleep(for: .milliseconds(1200))
            body = #"{"code":200,"result":{"songs":[{"id":9,"name":"Attention","duration":209000,"artists":[{"name":"Charlie Puth"}]}]}}"#
        case "interface3.music.163.com":
            let words = (0..<8).map {
                "[\($0 * 4000),3000](\($0 * 4000),500,0)first(\($0 * 4000 + 1000),500,0)next"
            }.joined(separator: "\n")
            let data = try JSONSerialization.data(withJSONObject: ["code": 200, "yrc": ["lyric": words]])
            body = String(decoding: data, as: UTF8.self)
        default:
            body = #"{"id":7,"trackName":"Attention","artistName":"Charlie Puth","duration":209,"syncedLyrics":"[00:01]hello\n[00:05]next"}"#
        }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200,
                                               httpVersion: nil, headerFields: nil)!)
    }
    func client() -> LyricsHTTPClient {
        LyricsHTTPClient(spacing: 0, transport: { try await self.send($0) })
    }
}

final class LyricsCoreTests: XCTestCase {
    private let query = LyricsQuery(title: "Attention", artist: "Charlie Puth", album: nil, duration: 209)
    private var directory: URL!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("vinyl-lyrics-test-\(UUID())")
    }
    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }
    private static let hit = #"{"id":7,"trackName":"Attention","artistName":"Charlie Puth","duration":209,"syncedLyrics":"[00:01]hello\n[00:05]next"}"#
    private func missing() -> HTTPStub {
        HTTPStub {
            if $0.url!.host == "music.163.com" { return (200, #"{"code":200,"result":{"songs":[]}}"#) }
            return $0.url!.path == "/api/get" ? (404, "{}") : (200, "[]")
        }
    }

    func testFastLyricsReturnBeforeSlowWordSourceAndUpgradeLater() async throws {
        let stub = DelayedWordLyrics()
        let client = await stub.client()
        let repository = LyricsRepository(directory: directory, client: client)
        let upgraded = expectation(forNotification: LyricsRepository.upgraded, object: nil)
        let start = ContinuousClock.now
        let first = try await repository.load(query)
        let elapsed = start.duration(to: .now)
        print("[lyrics-race-test] first usable lyrics: \(elapsed); slow word source: 1.2 seconds")
        XCTAssertLessThan(elapsed, .milliseconds(800),
                          "A 1.2s word source must not hold the usable fast lyrics at task-group exit")
        XCTAssertEqual(first.recordID, "7")
        await fulfillment(of: [upgraded], timeout: 2)
        let better = try await repository.load(query)
        XCTAssertTrue(LyricsRepository.hasWordTiming(better))
        let disk = try await LyricsRepository(directory: directory, client: client).load(query)
        XCTAssertEqual(disk, better, "The eventual upgrade must reach both caches")
    }

    func testClearingFastLyricsRejectsTheirOutstandingWordUpgrade() async throws {
        let stub = DelayedWordLyrics()
        let repository = LyricsRepository(directory: directory, client: await stub.client())
        let first = try await repository.load(query)
        XCTAssertEqual(first.recordID, "7")
        await repository.clearCache()
        let upgrade = expectation(forNotification: LyricsRepository.upgraded, object: nil)
        upgrade.isInverted = true
        await fulfillment(of: [upgrade], timeout: 1.4)
        let bytes = await repository.cacheBytes()
        XCTAssertEqual(bytes, 0, "A slow source must not recreate lyrics cleared after the fast response")
    }

    // Regression: -1005 must throw, retry (t287u: foreground = once, after 0.3s), and never enter either cache.
    func testConnectionFailureRetriesThreeTimesAndTapRetryCanRecover() async throws {
        let stub = HTTPStub { _ in (200, Self.hit) }
        await stub.fail(true)
        let repository = LyricsRepository(directory: directory, client: await stub.client())
        do { _ = try await repository.load(query); XCTFail("network failure became a result") }
        catch { XCTAssertTrue(error is URLError) }
        // t295u: LRCLIB and NetEase legs both run (for every query); each tries once + one foreground retry
        let requests = await stub.requests.filter { $0.url!.host == "lrclib.net" }
        let waits = await stub.waits
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(waits, [0.3, 0.3])
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        await stub.fail(false)
        let recovered = try await repository.load(query)
        XCTAssertTrue(recovered.isFound)
        let count = await stub.requests.filter { $0.url!.host == "lrclib.net" }.count
        XCTAssertEqual(count, 3)
    }

    // Regression: server failures cannot masquerade as a cacheable absence.
    func testHTTP503RetriesAndDoesNotCache() async throws {
        let stub = HTTPStub { _ in (503, "{}") }
        let repository = LyricsRepository(directory: directory, client: await stub.client())
        for _ in 0..<2 {
            do { _ = try await repository.load(query); XCTFail("503 became .none") }
            catch LyricsHTTPClient.Failure.status(503) {}
        }
        let count = await stub.requests.filter { $0.url!.host == "lrclib.net" }.count
        XCTAssertEqual(count, 4)   // t287u: 2 loads × (1 try + 1 foreground retry)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testMalformedResponseIsFailureRatherThanAbsence() async throws {
        let stub = HTTPStub { _ in (200, "{invalid") }
        let repository = LyricsRepository(directory: directory, client: await stub.client())
        do { _ = try await repository.load(query); XCTFail("invalid JSON became .none") }
        catch { XCTAssertTrue(error is DecodingError) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testTitleCleanupAndPrimaryArtistAndScriptVariants() {
        for title in ["Attention - Single", "Attention (Live)", "Attention (feat. Guest)",
                      "Attention [Remastered]", "Attention (Deluxe)", "Attention（现场版）"] {
            XCTAssertEqual(LyricsQuery.clean(title), "Attention")
        }
        for artist in ["Charlie Puth & Guest", "Charlie Puth, Guest", "Charlie Puth、Guest",
                       "Charlie Puth feat. Guest"] {
            XCTAssertEqual(LyricsQuery.primaryArtist(artist), "Charlie Puth")
        }
        let cn = LyricsQuery(title: "遇見 - Single", artist: "孫燕姿、嘉賓", album: nil, duration: 210)
        XCTAssertTrue(cn.variants.contains { $0.title == "遇见" && $0.artist == "孙燕姿" })
        XCTAssertTrue(cn.variants.contains { $0.title == "遇見" && $0.artist == "孫燕姿" })
        XCTAssertNotEqual(query.cacheKey, LyricsQuery(title: "Attention (Live)", artist: "Charlie Puth",
                                                     album: nil, duration: 209).cacheKey)
    }

    func testSearchStripsMultipleLabelsButKeepsRecordingAndCacheIdentity() {
        let track = LyricsQuery(title: "  海闊天空（Live） [2011 Remastered]  ", artist: "Beyond & Guest",
                                album: "Concert", duration: 221.2)
        XCTAssertEqual(LyricsQuery.clean(track.title), "海闊天空")
        XCTAssertEqual(LyricsQuery.clean("Live"), "Live")
        XCTAssertEqual(LyricsQuery.recordingVersions(title: track.title, album: nil), ["live", "remaster", "remaster:2011"])
        XCTAssertEqual(track.cacheKeys, ["221", "220", "222"].map {
            ["海阔天空（live） [2011 remastered]", "beyond", "album:concert", $0].joined(separator: "\u{1F}")
        })
    }

    // Current production boundary: reject a cover, unknown candidate duration, or >2 seconds.
    func testSelectionUsesSingerSimilarityAndTwoSecondBoundary() throws {
        let records = try JSONDecoder().decode([LyricsRecord].self, from: Data("""
        [{"id":1,"trackName":"Attention","artistName":"Cover Singer","duration":209,"syncedLyrics":"[00:01]wrong"},
         {"id":2,"trackName":"Attention","artistName":"Charlie Puth","duration":211,"plainLyrics":"correct"},
         {"id":3,"trackName":"Attention","artistName":"Charlie Puth","duration":211.01,"syncedLyrics":"[00:01]wrong"},
         {"id":4,"trackName":"Attention","artistName":"Charlie Puth","syncedLyrics":"[00:01]unknown"},
         {"id":5,"trackName":"Attention","artistName":"Charlies Puth","duration":209,"syncedLyrics":"[00:01]similar"},
         {"id":6,"trackName":"Different","artistName":"Charlie Puth","duration":209,"syncedLyrics":"[00:01]wrong"}]
        """.utf8))
        XCTAssertEqual(records.filter { $0.matches(query) }.compactMap(\.id), [2, 5])
        XCTAssertEqual(LyricsRepository.selected(records, query, tolerance: LyricsRepository.searchTolerance)?.id, 2, "production search tolerance; exact singer ranks above fuzzy singer")
    }

    func testGetMissSearchSelectsCorrectSingerAndPlainLyrics() async throws {
        let stub = HTTPStub { request in
            if request.url!.path == "/api/get" { return (404, "{}") }
            return (200, """
            [{"trackName":"Attention","artistName":"Cover Singer","duration":209,"syncedLyrics":"[00:01]cover"},
             {"id":8,"trackName":"Attention","artistName":"Charlie Puth","duration":209,"plainLyrics":"  static text\\nsecond line  "}]
            """)
        }
        let repository = LyricsRepository(directory: directory, client: await stub.client())
        let value = try await repository.load(query)
        XCTAssertEqual(value.source, "LRCLIB/search")
        XCTAssertEqual(value.result, .plain("static text\nsecond line"))
        let count = await stub.requests.filter { $0.url!.host == "lrclib.net" }.count
        XCTAssertEqual(count, 3)   // t287u: 1 get, then both searches in parallel
    }

    func testChineseFallbackRejectsCoverAndUsesSameLRCParserWithoutCookies() async throws {
        let stub = HTTPStub { request in
            switch request.url!.path {
            case "/api/get": return (404, "{}")
            case "/api/search": return (200, "[]")
            case "/api/search/get":
                return (200, """
                {"code":200,"result":{"songs":[
                {"id":88,"name":"遇见","duration":210000,"artists":[{"name":"cover"}]},
                {"id":89,"name":"遇见","duration":210000,"artists":[{"name":"孙燕姿"}]}]}}
                """)
            default: return (200, #"{"code":200,"lrc":{"lyric":"[00:01]<00:01>你<00:02>好\n[00:05]next"}}"#)
            }
        }
        let cn = LyricsQuery(title: "遇见", artist: "孙燕姿", album: nil, duration: 210)
        let value = try await LyricsRepository(directory: directory, client: await stub.client()).load(cn)
        XCTAssertEqual(value.source, "NetEase")
        XCTAssertEqual(value.recordID, "89")
        XCTAssertEqual(value.result, .synced(LyricsParser.parseLRC("[00:01]<00:01>你<00:02>好\n[00:05]next")))
        let requests = await stub.requests.filter { $0.url!.host == "music.163.com" }
        XCTAssertTrue(requests.allSatisfy { !$0.httpShouldHandleCookies && $0.value(forHTTPHeaderField: "Referer") != nil })
    }

    func testUntimedBackupLyricsRemainPlain() async throws {
        let stub = HTTPStub { request in
            request.url!.path == "/api/search/get"
                ? (200, #"{"code":200,"result":{"songs":[{"id":89,"name":"遇见","duration":210000,"artists":[{"name":"孙燕姿"}]}]}}"#)
                : (200, #"{"code":200,"lrc":{"lyric":"第一句\n第二句"}}"#)
        }
        let value = try await LyricsRepository.fetchChineseBackup(
            LyricsQuery(title: "遇见", artist: "孙燕姿", album: nil, duration: 210), client: await stub.client())
        XCTAssertEqual(value?.result, .plain("第一句\n第二句"))
    }

    func testInstrumentalPlaceholderStopsAtFourthNonblankLine() {
        let lines = [" ", " ♪ ", "", "  纯音乐，请欣赏", "\n", "Instrumental"]
        XCTAssertTrue(InstrumentalLyrics.isPlaceholder(lines))
        XCTAssertFalse(InstrumentalLyrics.isPlaceholder(["", "\t"]))
        XCTAssertFalse(InstrumentalLyrics.isPlaceholder(["♪", "words"]))
        var reads = 0
        let long = (lines + ["♪", "extra"]).lazy.map { reads += 1; return $0 }
        XCTAssertFalse(InstrumentalLyrics.isPlaceholder(long))
        XCTAssertEqual(reads, lines.count + 1)
    }

    func testBackupAbsenceAndMetadataOnlyAreNotPlainLyricHits() async throws {
        for response in [#"{"code":200,"nolyric":true,"lrc":{"lyric":"纯音乐，请欣赏"}}"#,
                         #"{"code":200,"lrc":{"lyric":"[ar:孙燕姿]\n[ti:遇见]\n[00:01]"}}"#] {
            let stub = HTTPStub { request in
                request.url!.path == "/api/search/get"
                    ? (200, #"{"code":200,"result":{"songs":[{"id":89,"name":"遇见","duration":210000,"artists":[{"name":"孙燕姿"}]}]}}"#)
                    : (200, response)
            }
            let value = try await LyricsRepository.fetchChineseBackup(
                LyricsQuery(title: "遇见", artist: "孙燕姿", album: nil, duration: 210), client: await stub.client())
            XCTAssertNil(value)
        }
    }

    // Regression: both the running app and a reopened app must expire a miss at three days.
    func testMissExpiresInMemoryAndOnDiskAfterThreeDays() async throws {
        let clock = Clock(), stub = missing()
        let client = await stub.client()
        let repository = LyricsRepository(directory: directory, client: client, now: { clock.now() })
        let first = try await repository.loadEntry(query)
        XCTAssertEqual(first.value.result, .none)
        let count = await stub.requests.count
        clock.advance(LyricsRepository.notFoundTTL - 1)
        XCTAssertTrue(first.valid(at: clock.now()))
        _ = try await repository.load(query)
        _ = try await LyricsRepository(directory: directory, client: client, now: { clock.now() }).load(query)
        let cached = await stub.requests.count
        XCTAssertEqual(count, cached)
        clock.advance(1)
        XCTAssertFalse(first.valid(at: clock.now()), "peek uses this same expiry predicate")
        _ = try await repository.load(query)
        let afterMemory = await stub.requests.count
        XCTAssertGreaterThan(afterMemory, count)
        clock.advance(LyricsRepository.notFoundTTL)
        _ = try await LyricsRepository(directory: directory, client: client, now: { clock.now() }).load(query)
        let afterDisk = await stub.requests.count
        XCTAssertGreaterThan(afterDisk, afterMemory)
    }

    func testSuccessfulCacheIsPermanentAndConcurrentLoadsShareOneFlight() async throws {
        let clock = Clock(), stub = HTTPStub { _ in (200, Self.hit) }
        let client = await stub.client()
        let repository = LyricsRepository(directory: directory, client: client, now: { clock.now() })
        async let a = repository.load(query)
        async let b = repository.load(query)
        let (first, second) = try await (a, b)
        XCTAssertEqual(first, second)
        clock.advance(10 * 365 * 86400)
        let memory = try await repository.load(query)
        let disk = try await LyricsRepository(directory: directory, client: client, now: { clock.now() }).load(query)
        XCTAssertEqual(memory, first)
        XCTAssertEqual(disk, first)
        let count = await stub.requests.filter { $0.url!.host == "lrclib.net" }.count
        XCTAssertEqual(count, 1)
    }

    func testPartialServiceFailureCannotBecomeNegativeCache() async throws {
        let stub = HTTPStub { request in
            if request.url!.path == "/api/get" { return (404, "{}") }
            if request.url!.path == "/api/search" { return (503, "{}") }
            return (200, #"{"code":200,"result":{"songs":[]}}"#)
        }
        let repository = LyricsRepository(directory: directory, client: await stub.client())
        do {
            _ = try await repository.load(LyricsQuery(title: "遇见", artist: "孙燕姿", album: nil, duration: 210))
            XCTFail("partial outage became .none")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testParserPreservesTextAndRebasesRepeatedEnhancedLineTiming() {
        let lines = LyricsParser.parseLRC("[ar:artist]\n[00:10][00:30]<00:10>你<00:12>好\n[00:40] next ")
        XCTAssertEqual(lines.map(\.time), [10, 30, 40])
        XCTAssertEqual(lines.map(\.text), ["你好", "你好", "next"])
        XCTAssertEqual(lines[0].marks, [.init(char: 0, time: 10), .init(char: 1, time: 12)])
        XCTAssertEqual(lines[1].marks, [.init(char: 0, time: 30), .init(char: 1, time: 32)])
        XCTAssertTrue(LyricsParser.parseLRC("static text\n[ar:artist]\n[00:01]").isEmpty)
    }

    // t295u: catalog English artist vs Chinese source artist → exact title + duration within 3s
    func testScriptAliasWordOrderAndBilingualTitle() throws {
        let q = LyricsQuery(title: "比較幸福", artist: "Yanzi Sun", album: nil, duration: 276)
        let rec = { (t: String, a: String, d: Double) in
            LyricsRecord(id: 1, trackName: t, artistName: a, albumName: nil, duration: d,
                         instrumental: nil, plainLyrics: "x", syncedLyrics: nil) }
        XCTAssertTrue(rec("比较幸福", "孙燕姿", 278).matches(q))
        XCTAssertFalse(rec("比较幸福", "孙燕姿", 280).matches(q))
        XCTAssertTrue(rec("比较幸福", "Sun Yanzi", 276).matches(q))
        let gem = LyricsQuery(title: "In My Heart", artist: "G.E.M.", album: nil, duration: 296)
        XCTAssertTrue(rec("美好的舊時光 In My Heart", "G.E.M.", 297).matches(gem))
        XCTAssertFalse(rec("美好的舊時光 In My Heart", "Someone Else", 297).matches(gem))
    }

    func testOffsetTagShiftsTimes() {
        let lines = LyricsParser.parseLRC("[offset:500]\n[00:10.00]a\n[00:20.00]b")
        XCTAssertEqual(lines.map(\.time), [9.5, 19.5])
    }

    func testArtistNamesOneLanguagePerAlbum() {
        // 未来 / 方大同 → catalog "Wonderland / Khalil Fong"
        XCTAssertEqual(ArtistNames.localized(catalog: "Khalil Fong", catalogAlbumArtist: "Khalil Fong", header: "方大同", library: nil), "方大同")
        XCTAssertEqual(ArtistNames.localized(catalog: "Khalil Fong", catalogAlbumArtist: "Khalil Fong", header: "方大同", library: "方大同"), "方大同")
        XCTAssertEqual(ArtistNames.localized(catalog: "Khalil Fong & Faye Wong", catalogAlbumArtist: "Khalil Fong", header: "方大同", library: nil), "方大同 & Faye Wong")
        XCTAssertEqual(ArtistNames.localized(catalog: "Someone Else", catalogAlbumArtist: "Khalil Fong", header: "方大同", library: nil), "Someone Else")
        XCTAssertEqual(ArtistNames.localized(catalog: "方大同", catalogAlbumArtist: "方大同", header: "方大同", library: nil), "方大同")
        ArtistNames.overrides["1"] = "方大同"
        XCTAssertEqual(ArtistNames.display(id: "1", raw: "Khalil Fong"), "方大同")
        XCTAssertEqual(ArtistNames.display(id: "2", raw: "Khalil Fong"), "Khalil Fong")
        ArtistNames.overrides = [:]
    }

    func testYRCBecomesWordMarksWithGaps() {
        let yrc = (0..<8).map { k in "[\(k * 4000),3000](\(k * 4000),500,0)你(\(k * 4000 + 1000),500,0)好" }
            .joined(separator: "\n")
        let lrc = LyricsParser.yrcToLRC(#"{"t":0,"c":[{"tx":"作词: "}]}"# + "\n" + yrc)
        XCTAssertNotNil(lrc)
        let lines = LyricsParser.parseLRC(lrc!)
        XCTAssertEqual(lines.count, 8)
        XCTAssertEqual(lines[1].text, "你好")
        XCTAssertEqual(lines[1].time, 4, accuracy: 0.001)
        // start/end of each word: 你 4.0–4.5, gap held at char 1 until 好 starts at 5.0
        XCTAssertEqual(lines[1].marks?.map(\.char), [0, 1, 1, 2])
        XCTAssertEqual(lines[1].marks?.map(\.time) ?? [], [4, 4.5, 5, 5.5])
        XCTAssertNil(LyricsParser.yrcToLRC("[0,100](0,100,0)a"))   // fragment
    }

    func testMedleySegmentAndLiveSuffix() {
        let q = LyricsQuery(title: "Hey Hey You + Angel vs Devil (Live)", artist: "Tanya Chua", album: nil, duration: 335)
        let ne = LyricsRecord(id: 1, trackName: "Hey Hey You + 天使与魔鬼的对话 (Live)", artistName: "蔡健雅", albumName: nil,
                              duration: 335.2, instrumental: nil, plainLyrics: nil, syncedLyrics: nil)
        XCTAssertTrue(ne.matches(q))
        let studio = LyricsRecord(id: 2, trackName: "Hey Hey You", artistName: "蔡健雅", albumName: nil,
                                  duration: 162, instrumental: nil, plainLyrics: nil, syncedLyrics: nil)
        XCTAssertFalse(studio.matches(q))
        XCTAssertTrue(q.variants.contains { $0.title == "Hey Hey You" })
        XCTAssertEqual(LyricsQuery.clean("后来 现场版"), "后来")
        XCTAssertEqual(LyricsQuery.clean("Yesterday Remastered 2009"), "Yesterday")
        XCTAssertEqual(LyricsQuery.clean("Live"), "Live")
    }

    func testRateLimitBacksOffAndRetries() async throws {
        let stub = HTTPStub { request in
            if request.url!.host == "music.163.com" { return (200, #"{"code":200,"result":{"songs":[]}}"#) }
            return (429, "{}")
        }
        let client = await stub.client()
        do { _ = try await client.request(URLRequest(url: URL(string: "https://lrclib.net/api/get")!), foreground: true) }
        catch {}
        let n = await stub.requests.count
        XCTAssertEqual(n, 1 + LyricsHTTPClient.foregroundRetries + LyricsHTTPClient.rateLimitExtraRetries)
    }

    // t319u: browsing album Z while album X plays → Z's lyrics (first playable), never X's track
    func testLyricsTargetFollowsAlbumOnScreen() {
        let playingID = "x3"
        let z = ["z1", "z2", "z3"]
        XCTAssertEqual(LyricsTarget.index(count: z.count, isCurrent: { z[$0] == playingID }, playable: { _ in true }), 0)
        XCTAssertEqual(LyricsTarget.index(count: 3, isCurrent: { _ in false }, playable: { $0 >= 1 }), 1)
        // once Z's second track becomes the current entry, the panel follows it
        XCTAssertEqual(LyricsTarget.index(count: z.count, isCurrent: { z[$0] == "z2" }, playable: { _ in true }), 1)
        XCTAssertNil(LyricsTarget.index(count: 0, isCurrent: { _ in true }, playable: { _ in true }))
    }

    /// t339u: credit lines at the top are dropped; a real lyric with ':' later on survives
    func testCreditLinesAreFilteredOnlyNearTheStart() {
        let lrc = """
        [00:00.00]夜曲 - 周杰伦
        [00:00.50]作词：方文山
        [00:01.00]作曲 : 周杰伦
        [00:01.50]编曲：林迈可
        [00:02.00]Producer: Someone
        [00:02.50]Mixed by Someone Else
        [00:20.00]一群嗜血的蚂蚁 被腐肉所吸引
        [00:24.00]我面无表情 看孤独的风景
        [00:28.00]第三行
        [00:32.00]第四行
        [00:36.00]第五行
        [00:40.00]第六行
        [00:44.00]第七行
        [00:48.00]第八行
        [00:52.00]他说：作曲：其实是歌词
        """
        let lines = LyricsParser.parseLRC(lrc)
        XCTAssertEqual(lines.first?.text, "一群嗜血的蚂蚁 被腐肉所吸引")
        XCTAssertEqual(lines.count, 9)
        XCTAssertEqual(lines.last?.text, "他说：作曲：其实是歌词")
        XCTAssertEqual(lines.map(\.id), Array(0..<9))
    }

}


extension LyricsCoreTests {
    func testClearCacheRejectsOutstandingResponseAndDoesNotRepopulateDisk() async throws {
        let held = HeldLyricsResponse()
        let client = await held.client()
        let repository = LyricsRepository(directory: directory, client: client)
        let stale = Task { try await repository.load(query, foreground: false) }
        await held.waitUntilBlocked()
        await repository.clearCache()
        await held.release()
        do { _ = try await stale.value; XCTFail("A response from before clearing remained usable") }
        catch is CancellationError {}
        let bytes = await repository.cacheBytes()
        XCTAssertEqual(bytes, 0, "An outstanding response must not recreate cleared files")
        let fresh = try await repository.load(query)
        XCTAssertEqual(fresh.recordID, "8", "The next lookup must really fetch again")
    }

    func testSupersededBackgroundResponseCannotOverwriteForegroundCache() async throws {
        let held = HeldLyricsResponse()
        let client = await held.client()
        let repository = LyricsRepository(directory: directory, client: client)
        let background = Task { try await repository.load(query, foreground: false) }
        await held.waitUntilBlocked()
        let catalogCopy = LyricsQuery(title: query.title, artist: query.artist, album: query.album, duration: 210)
        let foreground = try await repository.load(catalogCopy)
        XCTAssertEqual(foreground.recordID, "8")
        await held.release()
        do { _ = try await background.value; XCTFail("Superseded background result remained usable") }
        catch is CancellationError {}
        let cached = try await repository.load(query)
        let disk = try await LyricsRepository(directory: directory, client: client).load(query)
        XCTAssertEqual(cached.recordID, "8")
        XCTAssertEqual(disk.recordID, "8")
    }

    func testYRCPreferenceRequiresActualWordTiming() {
        let plainLines = LyricsParser.parseLRC((0..<8).map { "[00:\($0 + 10)]words" }.joined(separator: "\n"))
        let lineOnly = LyricsFetch(result: .synced(plainLines), source: LyricsRepository.yrcSource,
                                   recordID: "1", matchedDuration: 100)
        XCTAssertFalse(LyricsRepository.hasWordTiming(lineOnly), "Corrupt word data cannot win the word-timed upgrade race")
        let valid = (0..<8).map { "[\($0 * 4000),1000](\($0 * 4000),500,0)words" }.joined(separator: "\n")
        let wordLines = LyricsParser.parseLRC(LyricsParser.yrcToLRC(valid) ?? "")
        XCTAssertTrue(LyricsRepository.hasWordTiming(LyricsFetch(result: .synced(wordLines), source: LyricsRepository.yrcSource,
                                                       recordID: "1", matchedDuration: 100)))
    }

    func testWordMarksOutsideTheirLineFallBackWithoutLosingText() {
        let lines = LyricsParser.parseLRC("[00:10]<00:09>a<00:11>b\n[00:20]<00:20>c<00:31>d\n[00:30]next")
        XCTAssertEqual(lines.map(\.text), ["ab", "cd", "next"])
        XCTAssertNil(lines[0].marks, "Words before the real line start must not be rebased into invented times")
        XCTAssertNil(lines[1].marks, "Words beyond the next line must not drive karaoke highlighting")
        let yrc = (0..<8).map { k in
            "[\(k * 4000),3000](\(k * 4000 + 1000),500,0)你(\(k * 4000 + 500),500,0)好"
        }.joined(separator: "\n")
        let converted = LyricsParser.parseLRC(LyricsParser.yrcToLRC(yrc) ?? "")
        XCTAssertEqual(converted.count, 8)
        XCTAssertTrue(converted.allSatisfy { $0.text == "你好" && $0.marks == nil },
                      "Backward word starts keep actual line timing and full text, without clamping words")
        let beyondLine = (0..<8).map { k in
            "[\(k * 4000),1000](\(k * 4000),1500,0)words"
        }.joined(separator: "\n")
        XCTAssertTrue(LyricsParser.parseLRC(LyricsParser.yrcToLRC(beyondLine) ?? "")
            .allSatisfy { $0.text == "words" && $0.marks == nil })
    }

    func testTimelinePastRecordingEndBecomesPlainAndInvalidLastWordUsesLineTiming() {
        func record(_ text: String) -> LyricsRecord {
            LyricsRecord(id: 1, trackName: "Song", artistName: "Artist", albumName: nil,
                         duration: 30, instrumental: nil, plainLyrics: nil, syncedLyrics: text)
        }
        XCTAssertEqual(record("[00:10]a\n[00:40]b").result, .plain("a\nb"))
        guard case .synced(let lines)? = record("[00:10]a\n[00:20]<00:20>b<00:40>c").result else {
            return XCTFail("A valid line timestamp should stay synchronized")
        }
        XCTAssertEqual(lines[1].text, "bc")
        XCTAssertNil(lines[1].marks)
    }

    func testRecordingAnnotationsAreAcceptanceConstraintsNotOnlySearchHints() {
        func record(_ title: String, album: String? = nil) -> LyricsRecord {
            LyricsRecord(id: 1, trackName: title, artistName: "Charlie Puth", albumName: album,
                         duration: 209, instrumental: nil, plainLyrics: "words", syncedLyrics: nil)
        }
        let studio = LyricsQuery(title: "Attention", artist: "Charlie Puth", album: nil, duration: 209)
        XCTAssertTrue(record("Attention").matches(studio))
        for suffix in ["Live", "Acoustic", "Remix", "Radio Edit", "Instrumental", "Clean", "Explicit", "Remastered 2011"] {
            XCTAssertFalse(record("Attention (\(suffix))").matches(studio), suffix)
            let tagged = LyricsQuery(title: "Attention (\(suffix))", artist: "Charlie Puth", album: nil, duration: 209)
            XCTAssertTrue(record("Attention (\(suffix))").matches(tagged), suffix)
        }
        let liveAlbum = LyricsQuery(title: "Attention", artist: "Charlie Puth", album: "Album (Live)", duration: 209)
        XCTAssertFalse(record("Attention", album: "Album").matches(liveAlbum))
        XCTAssertTrue(record("Attention", album: "Album (Live)").matches(liveAlbum))
        let remaster = LyricsQuery(title: "Attention (Remastered 2011)", artist: "Charlie Puth", album: nil, duration: 209)
        XCTAssertFalse(record("Attention (Remastered 2009)").matches(remaster))
        XCTAssertTrue(LyricsQuery.recordingVersions(title: "Live and Let Die", album: nil).isEmpty)
    }

    func testAlbumRecordingIdentityDoesNotShareCacheAndOldAcceptanceExpires() {
        let plain = LyricsQuery(title: "Song", artist: "Artist", album: "Album", duration: 209)
        let live = LyricsQuery(title: "Song", artist: "Artist", album: "Album (Live)", duration: 209)
        let remix = LyricsQuery(title: "Song", artist: "Artist", album: "Album (Remix)", duration: 209)
        XCTAssertTrue(Set(plain.cacheKeys).isDisjoint(with: live.cacheKeys))
        XCTAssertTrue(Set(live.cacheKeys).isDisjoint(with: remix.cacheKeys))
        for version in [5, 6] {
            let old = LyricsCacheEntry(version: version, savedAt: Date(), value: LyricsFetch(result: .plain("fixture"), source: "test", recordID: nil, matchedDuration: 209))
            XCTAssertFalse(old.valid(at: Date()))
        }
    }

    func testLooseContainedTitleRequiresMeasuredDuration() {
        let unknown = LyricsQuery(title: "Attention", artist: "Charlie Puth", album: nil, duration: nil)
        let candidate = LyricsRecord(id: 1, trackName: "Attention Part Two", artistName: "Charlie Puth", albumName: nil,
                                    duration: 209, instrumental: nil, plainLyrics: "words", syncedLyrics: nil)
        XCTAssertFalse(candidate.matches(unknown))
    }

    func testRepeatedEnhancedLinesAndOffsetsHaveTheirOwnWordTimeOrigin() {
        let positive = LyricsParser.parseLRC("[offset:+500]\n[00:10.50][00:20.50]<00:10.50>a<00:11.50>b")
        XCTAssertEqual(positive.map(\.time), [10,20])
        XCTAssertEqual(positive[0].marks?.map(\.time), [10,11])
        XCTAssertEqual(positive[1].marks?.map(\.time), [20,21])
        let negative = LyricsParser.parseLRC("[offset:-250]\n[00:01.1]a\n[00:02.12]b\n[00:03.123]c")
        XCTAssertEqual(negative[0].time, 1.35, accuracy: 0.0001)
        XCTAssertEqual(negative[1].time, 2.37, accuracy: 0.0001)
        XCTAssertEqual(negative[2].time, 3.373, accuracy: 0.0001)
    }

    func testMalformedTimeDoesNotCreateWrongKaraokeMarks() {
        let lines = LyricsParser.parseLRC("[00:60]invalid\n[00:02]<00:04>a<00:03>b\n[00:05]<00:99>c\n[00:06]valid")
        XCTAssertEqual(lines.map(\.time), [2,5,6])
        XCTAssertEqual(lines[0].text, "ab")
        XCTAssertNil(lines[0].marks)
        XCTAssertNil(lines[1].marks)
        XCTAssertEqual(LyricsParser.parseLRC("[00:00.1]a")[0].time, 0.1, accuracy: 0.0001)
    }

    func testNonFiniteYRCDoesNotTrapOrBecomeTimestamps() {
        let valid = (1...LyricsRepository.minSyncedLines).map { "[\($0 * 1000),500](\($0 * 1000),500,0)word" }.joined(separator: "\n")
        let raw = "[nan,10](0,10,0)bad\n[1e300,10](0,10,0)bad\n[3000,500](nan,20,0)bad\n[-1,500](0,10,0)bad\n" + valid
        let lrc = LyricsParser.yrcToLRC(raw)
        XCTAssertNotNil(lrc)
        let lines = LyricsParser.parseLRC(lrc ?? "")
        XCTAssertEqual(lines.filter { $0.text == "word" }.map(\.time), (1...LyricsRepository.minSyncedLines).map(Double.init))
        XCTAssertEqual(lines.first { $0.text == "bad" }?.time, 3, "A valid line start survives corrupt word timing")
        XCTAssertNil(lines.first { $0.text == "bad" }?.marks)
        XCTAssertTrue(lines.flatMap { $0.marks ?? [] }.allSatisfy { $0.time.isFinite })
    }
}
