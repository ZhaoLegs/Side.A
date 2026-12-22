#!/usr/bin/env python3
"""Exercise the first frame and late insert on the two CD preview paths."""
from pathlib import Path
import runpy
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1] / "Side.A/Side.A"
block = runpy.run_path(str(Path(__file__).with_name("check-crate-motion.py")))["block"]
source = (root / "Views/HomeCrateStackView.swift").read_text()
preview = block(source, "private struct CratePreviewPrint")
body = block(preview, "var body: some View")
first_frame = body.split("let songs = ", 1)[1].splitlines()[0]
task = block(body, ".task(id: album.id)").split("{", 1)[1][:-1]
assert "CaseTrackPage(songs," in body and "await loadSongs()" in task and "ThemeColor" not in task
assert source.count("CratePreviewPrint(album:") == 2
assert ".transition(.opacity)" in block(source, "private struct CrateFreePlayRearFace")
assert ".transition(.opacity)" in block((root / "Components/SleeveArtwork.swift").read_text(), "private var caseBack:")

methods = "\n".join(block(preview, marker) for marker in
                    ("private func cachedSongs(", "private func loadSongs(", "private func show("))
swift = """
typealias Song = Int
enum MusicCollection {
    var isStation: Bool { false }
    case album(String, catalog: Bool)
    var id: String { switch self { case let .album(id, _): return id } }
}
enum DemoLibrary { static func isDemo(_ album: MusicCollection) -> Bool { false } }
struct IncompleteTracklist: Error { let songs: [Song] }
struct Group {
    var hit: [Song]?
    func cached() -> [Song]? { hit }
    func load() async throws -> [Song] { [1, 2] }
}
@MainActor final class TrackPrefetch {
    static let shared = TrackPrefetch()
    var hit: [Song]?
    var reads = 0
    func cached(_ album: MusicCollection) -> [Song]? { hit }
    func firstSongs(_ album: MusicCollection) async throws -> [Song] {
        reads += 1
        if album.id == "partial" { throw IncompleteTracklist(songs: [3]) }
        return [4]
    }
    func completedCatalog(_ album: MusicCollection, shown: [Song]) async -> [Song]? { [3, 5] }
}
enum Motion { case inlayReveal }
@MainActor final class Preview {
    var album = MusicCollection.album("release", catalog: true)
    var music: Preview { self }
    var homeSingleGroups = [String: Group]()
    var loaded: [Song]?
    var reduceMotion = false
    var reveals = [[Song]]()
    func withAnimation(_ motion: Motion, _ change: () -> Void) {
        change()
        reveals.append(loaded!)
    }
    var visible: [Song] { """ + first_frame + """ }
    func appear() async {
        let songs = visible
""" + task + """
    }
""" + methods + """
}
@main struct Test {
    @MainActor static func main() async {
        let cache = TrackPrefetch.shared
        cache.hit = [1]
        let warm = Preview()
        precondition(warm.visible == [1])
        await warm.appear()
        precondition(warm.reveals.isEmpty && cache.reads == 0)

        let group = Preview()
        group.homeSingleGroups["release"] = Group(hit: nil)
        precondition(group.visible.isEmpty, "Never print just the first cached single")
        await group.appear()
        precondition(group.visible == [1, 2] && group.reveals == [[1, 2]] && cache.reads == 0)

        cache.hit = nil
        let cold = Preview()
        cold.album = .album("partial", catalog: false)
        await cold.appear()
        precondition(cold.visible == [3, 5] && cold.reveals == [[3]], "Catalog completion must not replay the fade")

        let still = Preview()
        still.reduceMotion = true
        await still.appear()
        precondition(still.visible == [4] && still.reveals.isEmpty)

        let dismissed = Preview()
        let task = Task { @MainActor in await dismissed.appear() }
        task.cancel()
        await task.value
        precondition(dismissed.visible.isEmpty && dismissed.reveals.isEmpty)
    }
}
"""
with tempfile.TemporaryDirectory(prefix="sidea-preview-print-") as temp:
    file = Path(temp) / "Preview.swift"
    file.write_text(swift)
    binary = file.with_suffix("")
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", file, "-o", binary], check=True)
    subprocess.run([binary], check=True)
print("CD preview print passed: warm cache, grouped singles, catalog completion, reduced motion, cancellation")
