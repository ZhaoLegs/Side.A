import XCTest
@testable import LyricsCore

final class LyricsSelectionTests: XCTestCase {
    private let query = LyricsQuery(title: "Morning Light", artist: "Paper Planes", album: "Skyline", duration: 233)

    private func record(_ id: Int, album: String = "Skyline", duration: Double = 233,
                        artist: String = "Paper Planes", plain: String? = nil,
                        synced: String? = nil, instrumental: Bool = false) -> LyricsRecord {
        LyricsRecord(id: id, trackName: query.title, artistName: artist, albumName: album,
                     duration: duration, instrumental: instrumental, plainLyrics: plain, syncedLyrics: synced)
    }

    func testTiesKeepFirstMatchWithoutRepeatedParsing() {
        let marker = "Lyrics by \(UUID())"
        let records = (0..<8).map { record($0, synced: "[00:00]\(marker)\n[00:01]words") }
        XCTAssertEqual(LyricsRepository.selected(records, query)?.id, 0)
        XCTAssertEqual(LyricsCredits.log.drain().filter { $0 == marker }.count, 1)
    }

    func testExactAlbumOnlyTakesPriorityWhenItHasUsableLyrics() {
        let fallback = record(1, album: "Compilation", synced: "[00:00]fallback")
        let missing = record(2, synced: "[ar:credit]")
        let exact = record(3, album: "SKYLINE", duration: 234, plain: "studio")
        XCTAssertEqual(LyricsRepository.selected([fallback, missing], query)?.id, 1)
        XCTAssertEqual(LyricsRepository.selected([fallback, missing, exact], query)?.id, 3)
        XCTAssertEqual(LyricsRepository.selected([exact, fallback], query)?.id, 3)
    }

    func testScoringUsesParsedResultAndOffsetFromRequestedDuration() {
        let candidates = [
            record(1, instrumental: true),
            record(2, synced: "[04:20]beyond recording"),
            record(3, duration: 234, synced: "[00:03]words"),
            record(4, duration: 233.5, synced: "[00:03]words"),
            record(5, duration: 232.5, synced: "[00:02]tied")
        ]
        XCTAssertEqual(LyricsRepository.selected(candidates, query)?.id, 4)
        XCTAssertEqual(LyricsRepository.selected(Array(candidates.prefix(2)), query)?.id, 2)
    }

    func testShortToleranceStillAcceptsDifferentScriptAliases() {
        let alias = record(1, duration: 235, artist: "纸飞机", plain: "alias")
        XCTAssertTrue(alias.matches(query, tolerance: 1))
        XCTAssertEqual(LyricsQuery.artistSimilarity("...", "..."), 0)
        XCTAssertEqual(LyricsQuery.artistSimilarity("相同名称", "相同名称"), 1)
    }

    func testTimestampsClampedTogetherUseNextStrictlyLaterBoundary() {
        let lines = LyricsParser.parseLRC("""
            [offset:+2000]
            [00:04]end
            [00:01]<00:01>first <00:03>line
            [00:02]<00:02>second <00:05>line
            [00:02]<00:02>third <00:04>line
            """)
        XCTAssertEqual(lines.map(\.time), [0, 0, 0, 2])
        XCTAssertEqual(lines.map(\.text), ["first line", "second line", "third line", "end"])
        XCTAssertEqual(lines[0].marks?.map(\.time), [0, 1])
        XCTAssertNil(lines[1].marks)
        XCTAssertEqual(lines[2].marks?.map(\.time), [0, 2])
    }
}
