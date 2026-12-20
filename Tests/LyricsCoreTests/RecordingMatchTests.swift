import XCTest
@testable import LyricsCore

final class RecordingMatchTests: XCTestCase {
    private func query(_ title: String, album: String? = nil) -> LyricsQuery {
        LyricsQuery(title: title, artist: "Artist", album: album, duration: 218)
    }

    private func record(_ title: String, album: String? = nil, id: Int = 1) -> LyricsRecord {
        LyricsRecord(id: id, trackName: title, artistName: "Artist", albumName: album,
                     duration: 218, instrumental: nil, plainLyrics: nil, syncedLyrics: "[00:10]test")
    }

    func testNamedRemixesAreNotInterchangeableEvenAtIdenticalDuration() {
        let target = query("Song (North Remix)")
        let wrong = record("Song (South Remix)")
        let correct = record("Song - NORTH Remix", id: 2)
        XCTAssertFalse(wrong.matches(target))
        XCTAssertFalse(record("Song (Remix)").matches(target))
        XCTAssertTrue(correct.matches(target))
        XCTAssertEqual(LyricsRepository.selected([wrong, correct], target)?.id, 2)
        XCTAssertEqual(target.variants.first?.title, "Song (North Remix)")
        XCTAssertTrue(target.variants.contains { $0.title == "Song" })
        XCTAssertTrue(record("歌 - North Remix").matches(query("歌 (North Remix)")))
        XCTAssertFalse(record("Song (Club Mix)").matches(query("Song")))
    }

    func testLiveLocationAndYearSurviveSearchCleanup() {
        let concert = query("Song (Live at Taipei 2024)")
        XCTAssertFalse(record("Song (Live in Tokyo 2024)").matches(concert))
        XCTAssertFalse(record("Song (Live in Taipei 2018)").matches(concert))
        XCTAssertTrue(record("Song [Live in Taipei 2024]").matches(concert))
        XCTAssertTrue(record("歌（2024 现场版）").matches(query("歌 (Live 2024)")))
    }

    func testConcertAlbumWithoutBracketsCannotSupplyStudioOrAnotherTour() {
        let show = query("驚嘆號 (Live)", album: "魔天倫世界巡迴演唱會 (Live)")
        let same = record("惊叹号", album: "魔天伦世界巡回演唱会")
        XCTAssertTrue(same.matches(show))
        XCTAssertFalse(same.matches(query("惊叹号", album: "惊叹号")))
        XCTAssertFalse(record("惊叹号 (Live)", album: "地表最强世界巡回演唱会 (Live)").matches(show))
        XCTAssertFalse(record("Song", album: "Live at Wembley").matches(query("Song")))
    }

    func testGenericLabelsAndOrdinarySongTitlesKeepMatching() {
        XCTAssertTrue(record("后来（現場版）").matches(query("后来 (Live)")))
        XCTAssertTrue(record("后来（混音版）").matches(query("后来 (Remix)")))
        XCTAssertFalse(record("后来现场版").matches(query("后来")))
        XCTAssertTrue(LyricsQuery.recordingVersions(title: "Live and Let Die", album: "Live Forever").isEmpty)
    }
}
