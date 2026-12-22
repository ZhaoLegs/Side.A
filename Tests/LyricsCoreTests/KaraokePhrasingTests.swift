import XCTest
@testable import LyricsCore

final class KaraokePhrasingTests: XCTestCase {
    private func karaoke(_ text: String, next: Double = 4) throws -> (highlight: LyricHighlight, words: [String]) {
        let line = try XCTUnwrap(LyricsParser.parseLRC("[00:00]" + text).first)
        return LyricHighlight.karaoke(line: line, end: line.endTime(next: next))
    }

    func testEnglishWordsFollowTheirOnsetsAndHoldThroughSilence() throws {
        let (guide, words) = try karaoke("<00:00>Wait <00:02.05><00:02.4>for <00:02.65>me <00:02.9>now<00:04>")
        XCTAssertEqual(words, ["Wait ", "for ", "me ", "now"])
        for (time, n) in [(-0.1, 0.0), (0.14, 1), (2.39, 1), (2.54, 2), (2.8, 3), (3.1, 4), (1.2, 1)] {
            XCTAssertEqual(guide.progress(at: time), n, accuracy: 0.001)
        }
    }

    func testLiftStartsAtSungUnitsAndHoldsDuringRests() throws {
        let english = try karaoke("<00:00>Wait <00:02.05><00:02.40>for <00:02.65>me")
        XCTAssertEqual(english.highlight.liftOnsets, [0, 2.4, 2.65])
        let chinese = try karaoke("<00:00>等<00:00.3>我<00:00.7><00:02.7>一<00:03>下")
        XCTAssertEqual(chinese.highlight.liftOnsets, [0, 0.3, 2.7, 3])
        let estimated = LyricHighlight.estimated(start: 2, end: 3, letters: [0, 2], count: 4)
        XCTAssertEqual(estimated.liftOnsets, [2, 2.5, 2.5, 3])
    }

    func testFastWordsContractionsAndPunctuationRetainText() throws {
        let (guide, words) = try karaoke("<00:00>(Don’t <00:00.08>stop), <00:00.16>I'm <00:00.23>fine!<00:01>")
        XCTAssertEqual(words.joined(), "(Don’t stop), I'm fine!")
        XCTAssertEqual(words.count, 4)
        XCTAssertEqual(guide.progress(at: 0.08), 1)
        XCTAssertEqual(guide.progress(at: 0.16), 2)
        XCTAssertEqual(guide.progress(at: 0.23), 3)
        XCTAssertEqual(guide.progress(at: 0.36), 4)
    }

    func testChineseRestHasPriorityOverEstimatedWipe() throws {
        let (guide, words) = try karaoke("<00:00>等<00:00.3>我<00:00.7><00:02.7>一<00:03>下<00:04>")
        XCTAssertTrue(words.isEmpty)
        for t in [0.8, 1.5, 2.69, 2.7] { XCTAssertEqual(guide.progress(at: t), 2) }
        XCTAssertEqual(guide.progress(at: 2.85), 3)
        XCTAssertEqual(guide.progress(at: 3.2), 4)
    }

    func testPhraseMarkersAnchorFirstSungUnitAndKeepInnerEstimatesLocal() throws {
        let chinese = try karaoke("<00:00>等我<00:00.7><00:02.7> 一下<00:04>").highlight
        XCTAssertLessThanOrEqual(chinese.progress(at: 2.69), 3)
        XCTAssertEqual(chinese.progress(at: 2.85), 4)
        XCTAssertEqual(chinese.progress(at: 3.32), 4)
        XCTAssertEqual(chinese.progress(at: 3.5), 5)

        // The first syllable takes one of the four beats within this phrase.
        let english = try karaoke("<00:00>I remember <00:02><00:03>you<00:04>").highlight
        XCTAssertEqual(english.progress(at: 0.48), 1)
        XCTAssertEqual(english.progress(at: 0.64), 2)
        XCTAssertEqual(english.progress(at: 2.99), 2)
        XCTAssertEqual(english.progress(at: 3.15), 3)
    }

    func testPartialTimingDoesNotRestartASplitWordOrSkipUntimedIntro() throws {
        let (guide, words) = try karaoke("I <00:00.5>re<00:01>member you<00:03>")
        XCTAssertEqual(words, ["I ", "remember ", "you"])
        XCTAssertEqual(guide.progress(at: 0.3), 1)
        XCTAssertEqual(guide.progress(at: 0.65), 2)
        XCTAssertEqual(guide.progress(at: 1.5), 2)
        XCTAssertEqual(guide.progress(at: 2.7), 3)
    }

    func testEmptyTimedTokenIsARealRest() throws {
        let raw = (0..<8).map { i in
            let t = i * 4000
            return "[\(t),3000](\(t),400,0)等(\(t + 400),1600,0)(\(t + 2000),800,0)我"
        }.joined(separator: "\n")
        let lyrics = try XCTUnwrap(LyricsParser.yrcToLRC(raw))
        let line = try XCTUnwrap(LyricsParser.parseLRC(lyrics).first)
        XCTAssertEqual(line.text, "等我")
        XCTAssertTrue(line.hasWordTiming)
        let guide = LyricHighlight.karaoke(line: line, end: 3).highlight
        XCTAssertEqual(guide.progress(at: 1.99), 1)
        XCTAssertEqual(guide.progress(at: 2.2), 2)
    }

    func testSmallReleaseOverlapDoesNotEraseLaterRestOrShiftOnsets() throws {
        let raw = (0..<8).map { i in
            let t = i * 4000
            return "[\(t),3000](\(t),415,0)等(\(t + 400),300,0)我(\(t + 2200),820,0)啊"
        }.joined(separator: "\n")
        let lyrics = try XCTUnwrap(LyricsParser.yrcToLRC(raw))
        let line = try XCTUnwrap(LyricsParser.parseLRC(lyrics).first)
        XCTAssertEqual(line.marks?.map(\.time), [0, 0.4, 0.4, 0.7, 2.2, 3])
        let guide = LyricHighlight.karaoke(line: line, end: 3).highlight
        XCTAssertEqual(guide.progress(at: 2.19), 2)
        XCTAssertEqual(guide.progress(at: 2.4), 3)
    }

    func testEstimatedBreathsNeverReplaceRealMarks() throws {
        let plain = try karaoke("Wait for me now")
        let pause = try karaoke("Wait… for me now")
        XCTAssertEqual(plain.highlight.progress(at: 1.15), 1)
        XCTAssertGreaterThan(plain.highlight.progress(at: 1.6), pause.highlight.progress(at: 1.6))
        let exact = try karaoke("<00:00>Wait… <00:00.20>for <00:00.5>me <00:01>now<00:04>")
        XCTAssertEqual(exact.highlight.progress(at: 0.4), 2)
        let chinese = try karaoke("你好……明天见", next: 3)
        XCTAssertLessThanOrEqual(chinese.highlight.progress(at: 1.45), 4)
        let simple = try karaoke("春夏秋冬", next: 2)
        XCTAssertEqual(simple.highlight.progress(at: 0.25), 0.5)
    }

    func testPreviewStartingDuringRestKeepsNextWordInTheFuture() throws {
        let full = LyricsFetch(result: .synced(LyricsParser.parseLRC(
            "[00:01]<00:01>Hold <00:02><00:04>on<00:05>")), source: "fixture", recordID: nil, matchedDuration: 20)
        guard case let .synced(lines) = full.preview(start: 3, duration: 3).result,
              let line = lines.first else { return XCTFail("Missing preview") }
        let guide = LyricHighlight.karaoke(line: line, end: line.endTime(next: nil)).highlight
        XCTAssertEqual(guide.progress(at: 0), 1)
        XCTAssertEqual(guide.progress(at: 0.95), 1)
        XCTAssertEqual(guide.progress(at: 1.2), 2)
    }
}
