#!/usr/bin/env python3
"""Exercise production identity algorithms and bound repeated normalization work."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)
feed = motion.block((root / "Side.A/Side.A/Model.swift").read_text(), "enum HomeFeed")
cover = motion.block((root / "Side.A/Side.A/OfficialCoverLookup.swift").read_text(), "enum OfficialCoverText")
# Count executions of the actual expensive transform, not calls to the cache API.
cover = cover.replace("let clean = arabicMonths(cleanTitle(value))",
                      "canonicalRuns += 1\n        let clean = arabicMonths(cleanTitle(value))")
checks = r"""
var failures = [String]()
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { failures.append(message) }
}
struct Item { let id: Int; let keys: [String] }
var reads = 0
func keys(_ item: Item) -> [String] { reads += 1; return item.keys }
let original = Item(id: 1, keys: ["library", "shared"])
let catalog = Item(id: 2, keys: ["catalog", "shared", "new-alias"])
let alias = Item(id: 3, keys: ["new-alias"])
let different = Item(id: 4, keys: ["other"])
let result = HomeFeed.merged(groups: [[catalog, alias, different]], identityKeys: keys,
                             preferredItems: [original])
check(result.map(\.id) == [1, 4], "preferred library copy, alias union and order must remain unchanged")
check(reads == 4, "read identities once per source/preferred occurrence, never re-read the resolved item")

struct Single { let id: Int; let family: String?; let alternate: Bool; let rank: Int }
let singles = [
    Single(id: 0, family: "song", alternate: true, rank: 2),
    Single(id: 1, family: "song", alternate: false, rank: 1),
    Single(id: 2, family: nil, alternate: false, rank: 0),
    Single(id: 3, family: "other", alternate: false, rank: 0),
]
var familyReads = [Int: Int]()
let collapsed = HomeFeed.collapseRelatedSingles(singles, familyKey: {
    familyReads[$0.id, default: 0] += 1; return $0.family
}, isAlternate: \.alternate, preference: \.rank)
check(collapsed.map(\.id) == [1, 2, 3], "single winners and unrelated albums must retain their order")
check(familyReads.values.allSatisfy { $0 == 1 }, "family normalization must run at most once per item")

canonicalRuns = 0
for _ in 0..<100 {
    check(OfficialCoverText.canonical("測試 十一月 (Deluxe Edition)") == "测试11月",
          "month, edition, case and Chinese normalization must remain identical")
}
check(canonicalRuns == 1, "identical official queries must reuse their canonical text")
check(OfficialCoverText.canonical("測試 十二月") == "测试12月", "a changed title must use a new cache entry")
if !failures.isEmpty {
    failures.forEach { print("FAIL: \($0)") }; exit(1)
}
print("PASS: preferred aliases/order, one family computation per item, bounded repeated text work")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-identity-work-") as temp:
    folder = Path(temp)
    swift = folder / "main.swift"
    swift.write_text("import Foundation\nvar canonicalRuns = 0\n" + feed + "\n" + cover + checks)
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", "-O", str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
