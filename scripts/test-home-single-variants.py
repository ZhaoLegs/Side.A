#!/usr/bin/env python3
"""Exercise single-version grouping against the production Swift implementation."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
model = (root / "Side.A/Side.A/Model.swift").read_text()
swift = model[:model.index("\n\n/// 分页位置")] + r"""

typealias Single = HomeFeed.SingleVersion
func check(_ records: [Single], _ expected: [[Int]], _ reason: String) {
    let groups = HomeFeed.singleVersionGroups(records)
    precondition(groups == expected, "\(reason): expected \(expected), got \(groups)")
}

let artist = "Swedish House Mafia & The Weeknd"
let releases = [
    Single(title: "Moth To A Flame (Adriatique Remix) [feat. The Weeknd] - Single",
           artist: "Swedish House Mafia & Adriatique", trackCount: 1),
    Single(title: "Moth To A Flame (Chris Lake Remix) - Single",
           artist: "Swedish House Mafia, The Weeknd & Chris Lake", trackCount: 1),
    Single(title: "Moth To A Flame (Extended Mix) - Single", artist: artist, trackCount: 1),
    Single(title: "Moth To A Flame - Single", artist: artist, trackCount: 1),
    Single(title: "Moth To A Flame (Tourist Remix) [feat. Tourist] - Single", artist: artist, trackCount: 1),
    Single(title: "Moth To A Flame (Moojo Remix) - Single",
           artist: "Swedish House Mafia, The Weeknd & Moojo", trackCount: 1)
]
check(releases, [[3, 0, 1, 2, 4, 5]], "Original first, all remixes accessible despite changed credits")
check(Array(releases.prefix(3)), [[0, 1, 2]], "Keep source order if no original is present")
precondition(HomeFeed.singleVersionLabel(releases[0].title) == "Adriatique Remix")
precondition(HomeFeed.singleVersionLabel("Moth To A Flame [feat. The Weeknd] (Chris Lake Remix)") == "Chris Lake Remix")
precondition(HomeFeed.singleVersionLabel(releases[3].title) == nil)
precondition(HomeFeed.singleVersionLabel("Song (Part II)") == nil)

func song(_ title: String, _ artist: String = "Artist", count: Int = 1, single: Bool? = nil, id: String? = nil) -> Single {
    Single(title: title, artist: artist, trackCount: count, isSingle: single, artistID: id)
}
let original = song("Song - Single")
let remix = song("Song (DJ Remix) - Single")
check([original, remix, song("Other (DJ Remix) - Single"), song("Song (Remix) - Single", "Another Artist"),
       song("Song (Part II) (Remix) - Single"), song("Song (Live Remix) - Single"),
       song("Song (Radio Edit) - Single", count: 2), song("Song (Instrumental) - Single", count: 0),
       song("Song (Rework) - EP"), song("Song (Acoustic)"), song("Song (Extended Mix) - Single", single: false)],
      [[0, 1]], "Different tracks, artists, subtitles, live recordings and unconfirmed singles stay separate")
check([original, song("Song (feat. Guest) - Single"), remix], [], "Don't pick between ambiguous originals")
check([song("Song - Single", id: "1"), remix, song("Song (Remix) - Single", id: "2")],
      [], "Conflicting artist IDs remain separate")
check([song("Song (Live) - Single"), song("Song (Live) (Remix) - Single")], [], "Never merge live performances")
check([song("歌名现场版 - 单曲"), song("歌名现场版 (Remix) - 单曲")], [], "Localized live releases stay separate")
check([song("Alive - Single"), song("Alive (Oliver Remix) - Single")], [[0, 1]], "Embedded live text is not a concert")
check([song("Song (Part I) - Single"), song("Song (Part II) - Single")], [], "Do not collapse part numbers")
check([song("Song", single: true), song("Another（混音版） - 单曲"), song("SONG - Radio Edit", single: true),
       song("Another - 單曲"), song("Song [feat. Guest] (Acoustic) – Single", "Artist feat. Guest")],
      [[0, 2, 4], [3, 1]], "Metadata, case, localized labels and group order")
print("PASS: single versions, original selection, label extraction and unrelated release boundaries")
"""
with tempfile.TemporaryDirectory(prefix="sidea-single-versions-") as temp:
    source = Path(temp) / "main.swift"
    source.write_text(swift)
    subprocess.run(["xcrun", "swift", str(source)], check=True)
