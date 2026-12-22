#!/usr/bin/env python3
"""Exercise the production preview favorite actions with an isolated preferences suite."""
from pathlib import Path
from runpy import run_path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
block = run_path(str(root / "scripts/check-crate-motion.py"))["block"]


def production(marker):
    return block(source, marker).replace("UserDefaults.standard", "defaults") + "\n"


favorites = production("static var favoriteCollections:")
toggle = production("func toggleLove(_ c:").split("var set = lovedCollections", 1)[0]
reorder = production("func reorderLoved(").split("guard authorized,", 1)[0]
storage = source[source.index("private static let favoriteKey ="):source.index("static var favoriteCollections:")]
items = production("@Published private(set) var lovedItems:").replace("@Published ", "")
swift = r"""
import Foundation
let suite = "sidea.preview-favorites.\(UUID().uuidString)"
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
struct MusicCollection: Equatable { let id: String; var isSpotify: Bool { false } }
let first = MusicCollection(id: "album-demo-1")
let second = MusicCollection(id: "album-demo-2")
let real = MusicCollection(id: "album-real")
enum DemoLibrary {
    static var shouldShow = true
    static let collections = [first, second]
""" + storage + favorites + production("static var homeCollections:") + production("static func isDemoID(") + production("static func isDemo(_ c:") + r"""
}
enum GridScrollProfile {
    static let enabled = false
    static func collections() -> [MusicCollection]? { nil }
}
enum HomeCache {
    static func loadLoved() -> [MusicCollection] { [real] }
}
enum MusicAuthorization { enum Status { case authorized, denied }; static var currentStatus = Status.denied }
enum Animation { case spring(duration: Double, bounce: Double) }
func withAnimation(_ animation: Animation, body: () -> Void) { body() }
final class Feedback {
    var changes = [Bool]()
    func favoriteChanged(_ on: Bool) { changes.append(on) }
}
final class Store {
    var usesSpotify = false
    let actionFeedback = Feedback()
    var authorized = false
    var listRevision = 0
    var demoLovedIDs: Set<String>?
    let lovedCollections: Set<String> = [real.id]
""" + items + production("var displayedLovedItems:") + production("func isLoved(_ c:") + reorder + r"""
    fatalError("Preview reorder reached live favorites")
}
""" + toggle + r"""
    fatalError("Preview tap reached live favorites")
}
}
let store = Store()
precondition(store.displayedLovedItems == [first, second] && store.isLoved(first))
await store.toggleLove(first)
precondition(!store.isLoved(first) && store.displayedLovedItems == [second])
precondition(Store().displayedLovedItems == [second] && DemoLibrary.homeCollections == [first, second])
await store.toggleLove(second)
precondition(!store.isLoved(second) && Store().displayedLovedItems.isEmpty)
await store.toggleLove(first)
await store.toggleLove(second)
precondition(store.isLoved(second) && Store().displayedLovedItems == [second, first])
store.reorderLoved([first, second])
precondition(Store().displayedLovedItems == [first, second])
precondition(store.actionFeedback.changes == [false, false, true, true])
store.authorized = true
MusicAuthorization.currentStatus = .authorized
await store.toggleLove(real)
await store.toggleLove(first)
precondition(store.displayedLovedItems == [second] && store.isLoved(real))
DemoLibrary.shouldShow = false
let live = Store()
live.authorized = true
await live.toggleLove(first)
precondition(live.displayedLovedItems == [real] && !live.isLoved(first))
precondition(live.actionFeedback.changes.isEmpty && store.actionFeedback.changes == [false, false, true, true, false])
precondition(DemoLibrary.favoriteCollections == [second] && DemoLibrary.homeCollections == [first, second])
print("PASS: preview unstar, empty, re-star, reorder, reload, home and Apple Music isolation")
"""
with tempfile.TemporaryDirectory() as folder:
    path = Path(folder) / "main.swift"
    path.write_text(swift)
    subprocess.run(["swift", str(path)], check=True)
