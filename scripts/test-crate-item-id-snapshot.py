#!/usr/bin/env python3
"""Exercise the production view initializer without UI: cache IDs per input snapshot."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Vinyl/Vinyl/Views/HomeCrateStackView.swift").read_text()
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)
view = motion.block(source, "struct HomeCrateStackView")
assert "private let itemIDs: [String]" in view, "IDs must not be re-mapped on every animation frame"
# Default closure arguments contain braces before the initializer body.
start = view.index("init(items:")
opening = view.index("{", view.index("onOpen: @escaping", start))
initializer = view[start:opening] + motion.block(view[opening:], "{")
assert "self.itemIDs = items.map(\\.id)" in initializer
assert "engine.prepare(ids: itemIDs)" in motion.block(view, "private func refreshItems")
assert ".onChange(of: itemIDs)" in view, "same-count reorder must still refresh"
assert ".onChange(of: itemsRevision)" in view, "metadata-only updates must still refresh"

# The production fields and initializer compile against minimal UI-free types.
fields = view.split("{", 1)[1].split("    @Environment(", 1)[0].replace("private ", "")
support = r"""
import Foundation
struct CratePlaybackSelection {}
struct CratePlaybackFollowState {}
@propertyWrapper struct Binding<Value> {
    var wrappedValue: Value
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}
var idReads = 0
struct MusicCollection {
    let stableID: String
    let title: String
    var id: String { idReads += 1; return stableID }
}
func check(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { fatalError(message) }
}
"""
harness = motion.block(source, "struct CrateBrowseRequest") + "\nstruct Snapshot {" + fields + initializer + "\n}\n"
checks = r"""
let session = UUID()
let follow = Binding(wrappedValue: CratePlaybackFollowState())
func snapshot(_ items: [MusicCollection], revision: Int = 0) -> Snapshot {
    Snapshot(items: items, itemsRevision: revision, coverSessionID: session,
             playbackFollow: follow, onOpen: { _, _ in })
}
for count in [0, 1, 63, 240, 5000] {
    let albums = (0..<count).map { MusicCollection(stableID: "\($0)", title: "Album \($0)") }
    idReads = 0
    let initial = snapshot(albums)
    check(idReads == count, "initial input must map each ID once")
    for _ in 0..<600 {
        check(initial.itemIDs.count == count, "all albums must be retained")
        _ = initial.itemIDs.last
    }
    check(idReads == count, "600 animation reads must not remap album identities")
    let reversed = snapshot(Array(albums.reversed()))
    check(reversed.itemIDs == initial.itemIDs.reversed(), "same-count reorder must get fresh ordered IDs")
    let renamed = snapshot(albums.map { MusicCollection(stableID: $0.stableID, title: "Updated") }, revision: 1)
    check(renamed.itemIDs == initial.itemIDs && renamed.itemsRevision == 1,
          "metadata updates must retain IDs and the explicit refresh revision")
    check(renamed.items.allSatisfy { $0.title == "Updated" }, "metadata must not become stale")
    let appended = snapshot(albums + [MusicCollection(stableID: "extra", title: "Extra")])
    check(appended.itemIDs == initial.itemIDs + ["extra"], "append must retain all IDs")
    let removed = snapshot(Array(albums.dropFirst()))
    check(removed.itemIDs == Array(initial.itemIDs.dropFirst()), "removal must produce a fresh snapshot")
}
print("PASS: ID snapshots, 600 frame reads, reorder, metadata revision, append/removal; 0–5,000 albums")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-crate-ids-") as temp:
    folder = Path(temp)
    swift = folder / "main.swift"
    swift.write_text(support + harness + checks)
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", "-O", str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
