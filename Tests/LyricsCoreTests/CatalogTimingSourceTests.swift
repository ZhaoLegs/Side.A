import XCTest
@testable import LyricsCore

final class CatalogTimingSourceTests: XCTestCase {
    private func fetch(_ text: String, exact: Bool = false) -> LyricsFetch {
        LyricsFetch(result: .synced(LyricsParser.parseLRC(text)),
                    source: exact ? AMLLTiming.source : LyricsRepository.yrcSource,
                    recordID: exact ? "123" : "45", matchedDuration: 60)
    }

    private let verse = "[00:01]<00:01>Go, <00:02>home <00:03>with <00:04>me!<00:05>"
    private let split = """
        [00:01]<00:01>Go <00:02>home<00:03>
        [00:03]<00:03>with <00:04>me<00:05>
        """

    func testExactCatalogWinsAcrossLineBreaksInEitherOrder() {
        let exact = fetch(verse, exact: true)
        for other in [fetch(verse), fetch(split)] {
            XCTAssertTrue(exact.improvesTiming(over: other))
            XCTAssertFalse(other.improvesTiming(over: exact))
        }
        XCTAssertFalse(exact.improvesTiming(over: exact))
        XCTAssertFalse(fetch(verse).improvesTiming(over: fetch(verse)))
    }

    func testMatchingIDCannotPromoteFragmentsOrSentenceTiming() {
        let current = fetch(verse)
        for partial in ["[00:01]<00:01>Go <00:02>home<00:03>",
                        "[00:01]<00:01>Go home with me<00:05>",
                        "[00:01]<00:01>Go home <00:03>with me<00:05>"] {
            let exact = fetch(partial, exact: true)
            XCTAssertFalse(exact.improvesTiming(over: current))
            XCTAssertTrue(current.improvesTiming(over: exact))
        }
        let fragment = fetch("[00:01]<00:01>Go <00:02>home<00:03>", exact: true)
        XCTAssertFalse(fragment.improvesTiming(over: fetch("[00:01]Go home with me")))
    }

    func testInvalidCatalogIDDoesNotWinTie() {
        let current = fetch(verse)
        let invalid = LyricsFetch(result: current.result, source: AMLLTiming.source,
                                  recordID: "i.invalid", matchedDuration: 60)
        XCTAssertFalse(invalid.improvesTiming(over: current))
    }

    func testShortTextAndSparseWordMarksCannotDisplaceFullTiming() {
        let short = "[00:01]<00:01>a <00:02>b <00:03>c <00:04>d<00:05>"
        let sparse = verse + "\n[00:06]<00:06>two <00:07>more<00:08>\n[00:09]the rest has no word timing"
        for exact in [true, false] {
            let full = fetch(verse, exact: !exact)
            XCTAssertFalse(fetch(short, exact: exact).improvesTiming(over: full))
            XCTAssertFalse(fetch(sparse, exact: exact).improvesTiming(over: full))
        }
    }

    func testChineseCatalogKeepsSungPausesAcrossLineBreaks() {
        let exact = fetch("[00:01]<00:01>你<00:02>好，<00:02.3><00:04>再<00:05>见<00:06>", exact: true)
        let split = fetch("[00:01]<00:01>你<00:02>好<00:03>\n[00:04]<00:04>再<00:05>见<00:06>")
        XCTAssertTrue(exact.improvesTiming(over: split))
        XCTAssertFalse(split.improvesTiming(over: exact))
        guard case .synced(let lines) = exact.result else { return XCTFail() }
        XCTAssertEqual(lines[0].sungCharacters(at: 3), lines[0].sungCharacters(at: 3.9))
        for partial in ["[00:01]<00:01>你<00:02>好<00:03>",
                        "[00:01]<00:01>你好<00:04>再见<00:06>"] {
            let candidate = fetch(partial, exact: true)
            XCTAssertFalse(candidate.improvesTiming(over: split))
            XCTAssertTrue(split.improvesTiming(over: candidate))
        }
    }

    func testOrdinarySourcesRetainTheirLineCountRule() {
        let row = "[00:01]<00:01>你<00:02>好<00:03>"
        XCTAssertTrue(fetch(row + "\n[00:04]<00:04>再<00:05>见<00:06>").improvesTiming(over: fetch(row)))
    }
}
