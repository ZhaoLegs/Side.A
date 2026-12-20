import XCTest
@testable import LyricsCore

final class PreviewLyricsTests: XCTestCase {
    private func fetch(_ result: LyricsResult) -> LyricsFetch {
        LyricsFetch(result: result, source: "fixture", recordID: "42", matchedDuration: 200)
    }

    func testBundledTracksHavePlayableWindows() throws {
        struct Track: Decodable {
            let title: String
            let seconds, previewStart, fullSeconds: Double
        }
        struct Album: Decodable { let tracks: [Track] }
        struct Catalog: Decodable { let albums: [Album] }
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Side.A/Side.A/Resources/DemoAlbums/catalog.json")
        let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url))
        let tracks = catalog.albums.flatMap(\.tracks)
        XCTAssertFalse(tracks.isEmpty)
        for track in tracks {
            XCTAssertGreaterThan(track.seconds, 0, track.title)
            XCTAssertGreaterThanOrEqual(track.previewStart, 0, track.title)
            XCTAssertLessThanOrEqual(track.previewStart + track.seconds, track.fullSeconds, track.title)
        }
        XCTAssertEqual(tracks.first { $0.title == "Blinding Lights" }?.previewStart, 60)
        XCTAssertEqual(tracks.first { $0.title == "Save Your Tears" }?.previewStart, 39)
        XCTAssertEqual(tracks.first { $0.title == "Apocalypse" }?.previewStart, 0)
    }

    func testClipStartsMidLineAndEndsBeforeNextLine() {
        let original = LyricsParser.parseLRC("""
            [00:01]intro
            [00:58]<00:58>first <01:01>second
            [01:04]middle
            [01:29]last
            [01:32]outside
            """)
        let full = fetch(.synced(original))
        let clip = full.preview(start: 60, duration: 30)
        guard case .synced(let lines) = clip.result else { return XCTFail("missing excerpt") }
        XCTAssertEqual(lines.map(\.id), [0, 1, 2])
        XCTAssertEqual(lines.map(\.text), ["first second", "middle", "last"])
        XCTAssertEqual(lines.map(\.time), [-2, 4, 29])
        XCTAssertEqual(lines[0].marks?.map(\.time), [-2, 1])
        XCTAssertEqual(lines[0].marks?.map(\.char), [0, 6])
        XCTAssertEqual(lines[2].endTime(next: nil), 32)
        XCTAssertEqual(clip.source, full.source)
        XCTAssertEqual(clip.recordID, full.recordID)
        XCTAssertEqual(clip.matchedDuration, full.matchedDuration)
        XCTAssertEqual(full.result, .synced(original))
        XCTAssertEqual(full.preview(start: 60, duration: 30), clip)
    }

    func testClipBoundariesAndInstrumentalGaps() {
        let full = fetch(.synced(LyricsParser.parseLRC("""
            [00:00]intro
            [00:59]before
            [01:00]inside
            [01:30]after
            """)))
        guard case .synced(let lines) = full.preview(start: 60, duration: 30).result,
              case .synced(let opening) = full.preview(start: 0, duration: 30).result
        else { return XCTFail("missing timed lines") }
        XCTAssertEqual(lines.map(\.text), ["inside"])
        XCTAssertEqual(lines.first?.time, 0)
        XCTAssertEqual(opening.map(\.text), ["intro"])
        XCTAssertEqual(full.preview(start: 10, duration: 30).result, .none)
        XCTAssertEqual(full.preview(start: 120, duration: 30).result, .none)
    }

    func testNoFabricatedAlignmentWithoutTiming() {
        let full = fetch(.synced([LyricLine(id: 0, time: 1, text: "intro")]))
        for start: Double? in [nil, -1, .nan, .infinity] {
            XCTAssertEqual(full.preview(start: start, duration: 30).result, .none)
        }
        for length: Double in [0, -1, .nan, .infinity] {
            XCTAssertEqual(full.preview(start: 0, duration: length).result, .none)
        }
        XCTAssertEqual(fetch(.plain("full lyrics")).preview(start: 60, duration: 30).result, .none)
        XCTAssertEqual(fetch(.none).preview(start: 60, duration: 30).result, .none)
    }

    func testWordUpgradeUsesOnlyTheAudiblePreviewWindow() throws {
        let coarse = fetch(.synced(LyricsParser.parseLRC("[01:02]second line")))
        let enhanced = LyricsFetch(result: .synced(LyricsParser.parseLRC("""
            [00:00]<00:00>intro<00:02>
            [01:02]<01:02>second <01:03>line<01:04>
            [01:40]after
            """)), source: LyricsRepository.yrcSource, recordID: "19", matchedDuration: 200)
        let old = coarse.preview(start: 60, duration: 30)
        let upgrade = enhanced.preview(start: 60, duration: 30)
        XCTAssertTrue(upgrade.improvesTiming(over: old))
        XCTAssertFalse(upgrade.improvesTiming(over: upgrade))
        XCTAssertFalse(enhanced.preview(start: 100, duration: 30).improvesTiming(over: old))
        XCTAssertFalse(enhanced.preview(start: 110, duration: 30).improvesTiming(over: old))
        XCTAssertEqual(enhanced.preview(start: 3, duration: 30).result, .none,
                       "The final word has ended before the instrumental preview starts")
        guard case .synced(let lines) = upgrade.result else { return XCTFail("Missing timed preview") }
        XCTAssertEqual(lines.map(\.time), [2])
        XCTAssertEqual(lines[0].marks?.map(\.time), [2, 3, 4])
        XCTAssertTrue(enhanced.improvesTiming(over: coarse))
        XCTAssertFalse(old.improvesTiming(over: upgrade))
    }

    func testMarkedSyllablesAcrossPreviewStartAndRapidBoundaries() {
        let original = LyricsParser.parseLRC("""
            [00:50]<00:50>long <00:59>note<01:02>
            [01:03.00]fast
            [01:03.15]next
            """)
        let clip = fetch(.synced(original)).preview(start: 60, duration: 30)
        guard case .synced(let lines) = clip.result else { return XCTFail("Missing sustained note") }
        XCTAssertEqual(lines.map(\.text), ["long note", "fast", "next"])
        XCTAssertEqual(lines.first?.marks?.last?.time, 2)
        XCTAssertEqual(lines[0].endTime(next: nil), 2)
        XCTAssertEqual(lines[1].endTime(next: nil), 3.15, accuracy: 0.000_001)
    }
}
