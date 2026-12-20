#!/usr/bin/env python3
"""Exercise actual mounted-track readiness and global row release after paging."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
assert "@State private var rowReleasePending = false" in source, \
    "track release must have a single pending owner"
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
ready = (blocks.block(source, "private var trackRowsReady").replace("private ", "")
         if "private var trackRowsReady" in source else
         "var trackRowsReady: Bool { isPresented && landed && !closing && !swipeBusy && songs != nil && !trackRows.rows.isEmpty }")
marker = ".onChange(of: trackRowsReady, initial: true)"
observer = blocks.block(source, marker) if marker in source else ""
if observer:
    body = observer[observer.index("{") + 1:]
    changed = "func readinessChanged(_ ready: Bool) {" + body[body.index(" in") + 3:]
else:
    changed = "func readinessChanged(_ ready: Bool) {}"
methods = "\n".join(blocks.block(source, marker).replace("private ", "")
                   for marker in ["private func ensureRowsVisible", "private func goLiveIfReady"])
methods = methods.replace("let releaseRows = {", "let releaseRows = { [self] in")
swift = r"""
import Foundation
struct Animation { static func easeOut(duration: Double) -> Self { Self() } }
func withAnimation(_ a: Animation, _ body: () -> Void) { body() }
enum DetailReveal { static let fadeIn = 0.28 }
enum TrackRowRise { static let releaseDelay = 0.12 }
enum ZoomLog { static func log(_ s: String) {} }
struct Collection { var title = "Album"; var id = "album" }
final class Rows { var rows = [Int]() }
struct Time {
    static func now() -> Self { Self() }
    static func + (lhs: Self, rhs: Double) -> Self { lhs }
}
@MainActor final class Queue {
    static let main = Queue()
    var callbacks = [() -> Void]()
    func async(execute: @escaping () -> Void) { callbacks.append(execute) }
    func asyncAfter(deadline: Time, execute: @escaping () -> Void) { callbacks.append(execute) }
    func flush() { let pending = callbacks; callbacks = []; pending.forEach { $0() } }
}
typealias DispatchQueue = Queue
@MainActor final class Page {
    var collection: Collection? = Collection()
    var songs: [Int]? = [1, 2]
    let trackRows = Rows()
    var isPresented = true
    var landed = true
    var closing = false
    var swipeBusy = true
    var rowsShown = true
    var rowsLive = false
    var rowsHold = true
    var rowsSlide = true
    var rowReleaseToken = 0
    var rowReleasePending = false
    var listIn = 0.0
    var titleIn = 0.0
    var reveal = 1.0
    var lyricsMode = false
    var swipeX = 0.0
    var jumpFade = 1.0
""" + ready + "\n" + changed + "\n" + methods + r"""
}
@MainActor func run() {
    var failures = [String]()
    func check(_ ok: Bool, _ message: String) { if !ok { failures.append(message) } }
    let cached = Page()
    cached.trackRows.rows = [1, 2]
    check(!cached.trackRowsReady, "busy paging must keep the incoming rows on hold")
    cached.swipeBusy = false
    check(cached.trackRowsReady, "cached tracks must become ready at settle even without a nil-to-loaded edge")
    cached.readinessChanged(cached.trackRowsReady)
    Queue.main.flush()
    check(cached.rowsLive && !cached.rowsHold && cached.listIn == 1,
          "mounted cached tracks must not remain globally transparent after the pager settles")
    let late = Page()
    late.swipeBusy = false
    late.songs = nil
    late.readinessChanged(late.trackRowsReady)
    check(!late.rowsLive, "Loading must keep the row gate closed")
    late.songs = [1, 2]
    check(!late.trackRowsReady, "song data alone must wait for the rendered row models")
    late.trackRows.rows = [1, 2]
    late.readinessChanged(late.trackRowsReady)
    Queue.main.flush()
    check(late.rowsLive, "late mounted track models must release a completed page without another swipe")
    let rebuilt = Page()
    rebuilt.swipeBusy = false
    rebuilt.rowsShown = false
    rebuilt.trackRows.rows = [1, 2]
    rebuilt.readinessChanged(rebuilt.trackRowsReady)
    Queue.main.flush()
    check(rebuilt.rowsShown && rebuilt.rowsLive && rebuilt.titleIn == 1 && rebuilt.listIn == 1,
          "a rebuilt loaded detail must recover its header and row visibility on initial observation")
    let hidden = Page()
    hidden.swipeBusy = false
    hidden.isPresented = false
    hidden.trackRows.rows = [1, 2]
    hidden.readinessChanged(hidden.trackRowsReady)
    Queue.main.flush()
    check(!hidden.rowsLive, "hidden pages must not reopen their row presentation")
    let stale = Page()
    stale.swipeBusy = false
    stale.trackRows.rows = [1, 2]
    stale.readinessChanged(stale.trackRowsReady)
    stale.rowReleaseToken += 1
    stale.rowsHold = true
    Queue.main.flush()
    check(!stale.rowsLive, "an older release must not expose rows during the next paging hold")
    let duplicate = Page()
    duplicate.swipeBusy = false
    duplicate.rowsHold = false
    duplicate.trackRows.rows = [1, 2]
    duplicate.goLiveIfReady()
    duplicate.goLiveIfReady()
    check(Queue.main.callbacks.count == 1,
          "duplicate readiness notifications must preserve one pending release instead of cancelling each other")
    Queue.main.flush()
    check(duplicate.rowsLive, "the surviving release must expose the paged tracklist")
    if !failures.isEmpty { failures.forEach { print("FAIL: \($0)") }; exit(1) }
    print("PASS: cached settle, late mounted models, rebuilt loaded view, hidden detail and stale release")
}
Task { @MainActor in run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="side-a-row-visibility-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=10)
