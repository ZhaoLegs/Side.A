import XCTest
@testable import LyricsCore

final class WordTimingTests: XCTestCase {
    private func yrc(count: Int = 8) -> Data {
        let rows = (0..<count).map { i in
            let t = i * 3000
            return "[\(t),2500](\(t),200,0)你(0,0,0) (\(t+1200),1300,0)好"
        }
        return Data(rows.joined(separator: "\n").utf8)
    }

    func testOnlyRealWordSpansCountAsWordTiming() throws {
        for raw in ["[00:10]山高路远", "[00:10]<00:10>some words<00:14>",
                    "[00:10]<00:10>start", "[00:10]<00:10>a<00:10>b"] {
            let line = try XCTUnwrap(LyricsParser.parseLRC(raw).first)
            XCTAssertFalse(line.hasWordTiming)
            XCTAssertNil(line.sungCharacters(at: 11.5))
        }
    }

    func testLineOnlyHighlightMovesWithoutChangingTimingQuality() throws {
        let line = try XCTUnwrap(LyricsParser.parseLRC("[00:10]山，高 路远").first)
        let highlight = LyricHighlight(line: line, end: 12)
        for (t, progress) in [(9.9, 0.0), (10, 0.0), (10.25, 0.5), (10.75, 2.5),
                              (11.25, 4.5), (11.75, 5.5), (12, 6.0), (11.25, 4.5)] {
            XCTAssertEqual(highlight.progress(at: t), progress, accuracy: 0.00001)
        }
        XCTAssertFalse(line.hasWordTiming)
        XCTAssertNil(line.sungCharacters(at: 10.5))
    }

    func testSentenceBoundsAndRealWordPausesTakePriority() throws {
        let line = try XCTUnwrap(LyricsParser.parseLRC("[00:10]<00:10.5>你我<00:14.5>").first)
        let highlight = LyricHighlight(line: line, end: 14.5)
        XCTAssertEqual(highlight.progress(at: 10.4), 0)
        XCTAssertEqual(highlight.progress(at: 12.5), 1)
        XCTAssertEqual(highlight.progress(at: 14.5), 2)
        let timed = try XCTUnwrap(LyricsParser.parseLRC(
            "[00:01]<00:01.1>甲<00:01.2><00:02>乙<00:05>").first)
        let exact = LyricHighlight(line: timed, end: 8)
        for t in [1.0, 1.15, 1.3, 1.95, 3.5, 5.0] {
            XCTAssertEqual(exact.progress(at: t), try XCTUnwrap(timed.sungCharacters(at: t)))
        }
    }

    func testEnglishWordTimesSkipSeparatorsAndHoldVocalRests() throws {
        let line = try XCTUnwrap(LyricsParser.parseLRC(
            "[00:10]\t<00:10>Go, <00:11><00:12> (home!)<00:14>").first)
        XCTAssertEqual(line.text, "Go,  (home!)")
        XCTAssertEqual(line.marks?.map(\.char), [0, 4, 4, 12])
        let highlight = LyricHighlight(line: line, end: 20)
        for (time, position) in [(10.5, 1.0), (11.5, 4), (12, 6), (13, 8), (14, 12), (10.5, 1)] {
            XCTAssertEqual(highlight.progress(at: time), position, accuracy: 0.00001)
        }
    }

    func testYRCParenthesizedVocalsKeepTextAndWordTimes() throws {
        let raw = (0..<8).map { i in
            let t = i * 3000
            return "[\(t),2500](\(t),400,0)Go (oh, yeah)(0,0,0) (" + "(\(t+900),600,0)home(0,0,0))"
        }.joined(separator: "\n")
        let lrc = try XCTUnwrap(LyricsParser.yrcToLRC(raw))
        let line = try XCTUnwrap(LyricsParser.parseLRC(lrc).first)
        XCTAssertEqual(line.text, "Go (oh, yeah) (home)")
        XCTAssertEqual(line.marks?.map(\.time), [0, 0.4, 0.9, 1.5])
        XCTAssertTrue(line.hasWordTiming)
        XCTAssertEqual(line.sungCharacters(at: 0.6), Double("Go (oh, yeah)".count))
        XCTAssertEqual(line.sungCharacters(at: 0.9), Double("Go (oh, yeah) (".count))
    }

    func testEnglishLineOnlyGuideUsesSyllablesAndRemainsUpgradable() throws {
        let line = try XCTUnwrap(LyricsParser.parseLRC("[00:10]I remember you").first)
        let highlight = LyricHighlight(line: line, end: 15)
        for (time, position) in [(10.5, 0.5), (11, 2), (12.5, 6), (14, 11), (14.5, 12.5), (15, 14)] {
            XCTAssertEqual(highlight.progress(at: time), position, accuracy: 0.00001)
        }
        XCTAssertFalse(line.hasWordTiming)
        XCTAssertNil(line.sungCharacters(at: 12.5))

        let bounded = try XCTUnwrap(LyricsParser.parseLRC("[00:10]<00:11>don’t stop<00:13>").first)
        let phrase = LyricHighlight(line: bounded, end: 20)
        XCTAssertEqual(phrase.progress(at: 10.9), 0)
        XCTAssertEqual(phrase.progress(at: 11.5), 2.5)
        XCTAssertEqual(phrase.progress(at: 12), 6)
        XCTAssertEqual(phrase.progress(at: 13), 10)
    }

    func testLineOnlyPreviewKeepsProgressAndShortLastLineDoesNotStretch() throws {
        let full = LyricsFetch(result: .synced(LyricsParser.parseLRC("[00:10]abcd\n[00:12]好")),
                               source: "test", recordID: nil, matchedDuration: 30)
        guard case let .synced(lines) = full.preview(start: 11, duration: 0.6).result,
              let line = lines.first else { return XCTFail() }
        let highlight = LyricHighlight(line: line, end: line.endTime(next: nil))
        XCTAssertEqual(highlight.progress(at: 0), 2)
        XCTAssertEqual(highlight.progress(at: 0.5), 3)
        let short = LyricHighlight(line: LyricLine(id: 1, time: 12, text: "好"), end: 20)
        XCTAssertEqual(short.progress(at: 14), 1)
        let punctuation = LyricHighlight(line: LyricLine(id: 2, time: 20, text: "…"), end: 20)
        XCTAssertEqual(punctuation.progress(at: 19), 0)
        XCTAssertEqual(punctuation.progress(at: 20), 1)
    }

    func testMarksFollowFastSyllablesRestAndSustainedNote() throws {
        let line = try XCTUnwrap(LyricsParser.parseLRC(
            "[00:01]<00:01.100>甲<00:01.200><00:02.000>乙<00:05.000>").first)
        for (t, progress) in [(1.05, 0.0), (1.15, 0.5), (1.2, 1.0), (1.95, 1.0),
                              (3.5, 1.5), (5, 2.0), (15, 2.0), (1.1, 0.0)] {
            XCTAssertEqual(try XCTUnwrap(line.sungCharacters(at: t)), progress, accuracy: 0.00001)
        }
    }

    func testUnboundedLastWordLightsAtOnsetWithoutEstimatedTail() throws {
        let line = try XCTUnwrap(LyricsParser.parseLRC("[00:10]<00:10>甲<00:11>乙\n[00:19]丙").first)
        XCTAssertEqual(line.sungCharacters(at: 11), 2)
    }

    func testTimedHighlightAtSimultaneousOnsetsAndAfterBackwardSeek() {
        let line = LyricLine(id: 0, time: 0, text: "春🌸日光", marks: [
            .init(char: 0, time: 1), .init(char: 1, time: 2), .init(char: 2, time: 2),
            .init(char: 2, time: 3), .init(char: 3, time: 4)
        ])
        let highlight = LyricHighlight(line: line, end: 8)
        for (time, expected) in [(0.5, 0.0), (1.5, 0.5), (2, 2), (2.7, 2), (3.5, 2.5),
                                 (4, 4), (7, 4), (1.25, 0.25)] {
            XCTAssertEqual(highlight.progress(at: time), expected)
        }
    }

    func testTouchingFractionalBoundariesKeepMarks() {
        let lines = LyricsParser.parseLRC("""
        [00:36.238]<00:36.238>甲<00:37.094>乙<00:39.721>
        [00:39.721]丙
        [00:56.587]<00:56.587>丁<00:57.252>戊<00:58.784>
        [00:58.784]己
        """)
        XCTAssertEqual(lines.filter(\.hasWordTiming).count, 2)
        XCTAssertEqual(lines[0].marks?.last?.time, lines[1].time)
        XCTAssertEqual(lines[2].marks?.first?.time, lines[2].time)
    }

    func testExactCatalogOnlyAndMissingTimingNeverReplaceExistingLyrics() {
        for bad in ["", "000", "i.XYZ", "demo-2", "123/abc", "../123", "１２３", " 123"] {
            XCTAssertFalse(AMLLTiming.isCatalogID(bad))
            XCTAssertNil(AMLLTiming.parse(yrc(), catalogID: bad, duration: 29))
        }
        for badData in [yrc(count: 4), Data("not lyrics".utf8), Data(repeating: 32, count: 524289)] {
            XCTAssertNil(AMLLTiming.parse(badData, catalogID: "123", duration: 29))
        }
        XCTAssertNil(AMLLTiming.parse(yrc(), catalogID: "123", duration: 12))
    }

    func testAMLLSeparatorAndUpgradeQuality() throws {
        let timed = try XCTUnwrap(AMLLTiming.parse(yrc(), catalogID: "123", duration: 24))
        guard case let .synced(lines) = timed.result else { return XCTFail() }
        XCTAssertEqual(lines.first?.text, "你 好")
        XCTAssertEqual(lines.first?.marks?.map(\.time), [0, 0.2, 1.2, 2.5])
        XCTAssertTrue(lines.allSatisfy(\.hasWordTiming))
        let original = LyricsFetch(result: .synced(LyricsParser.parseLRC("[00:00]你 好")), source: "LRCLIB/get",
                                   recordID: "456", matchedDuration: 24)
        XCTAssertTrue(timed.improvesTiming(over: original))
        XCTAssertFalse(timed.improvesTiming(over: timed))
        XCTAssertFalse(original.improvesTiming(over: timed))
        guard case let .synced(clip) = timed.preview(start: 1.85, duration: 4).result else { return XCTFail() }
        XCTAssertEqual(try XCTUnwrap(clip.first?.sungCharacters(at: 0)), 2.5, accuracy: 0.00001)
    }
}
