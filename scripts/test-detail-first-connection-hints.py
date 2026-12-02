#!/usr/bin/env python3
"""Run first-detail guide eligibility and persistent preview/connection history."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
detail = (root / "Vinyl/Vinyl/Views/AlbumDetailView.swift").read_text()
app = (root / "Vinyl/Vinyl/VinylApp.swift").read_text()
assert "enum DetailHintHistory" in detail, "Preview usage must not consume the first connected-detail guide"
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)
history = motion.block(detail, "enum DetailHintHistory")
readiness = motion.block(detail, "struct DetailHintReadiness")
run = motion.block(detail, "private func firstOpenHints()")

assert ".onChange(of: hintReadinessKey, initial: true)" in detail, \
    "An already-landed sheet must also start the guide when its tracks are ready"
assert run.index("Task.sleep(for: .seconds(SwipeHint.delay))") < run.index("DetailHintHistory.begin"), \
    "Closing before the first visible animation must not consume an attempt"
assert 'live("start")' in run and "!hintRunning" in run, "A presentation starts at most one live guide"
assert run.index('live("playback")') < run.index('live("lyrics")') < run.index('live("return")'), \
    "Guide must demonstrate playback, lyrics and cover return in order"
assert ".onChange(of: lyricsSideUp, initial: true)" in detail and "hintLyricsUp = value" in detail, \
    "The async guide must observe the live lyric side, not a captured View value"
assert ".onChange(of: flipBusy, initial: true)" in detail, "Wait for the actual flip to finish"
assert "DetailHintHistory.reset()" in app, "The review reset must persist before a detail is opened"
interaction = motion.block(detail, "private func userInteracted(")
assert "DetailHintHistory.finish" not in interaction, \
    "One manual gesture must not mark the whole playback/lyrics guide as learned"

support = r"""
import Foundation
func check(_ ok: @autoclosure () -> Bool, _ message: String) {
    if !ok() { print("FAIL: \(message)"); exit(1) }
}
"""
checks = r"""
let suite = "vinyl.detail-hints.test.\(UUID().uuidString)"
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
check(DetailHintHistory.scope(authorized: false, isDemo: false) == .preview, "unauthorized is preview")
check(DetailHintHistory.scope(authorized: true, isDemo: true) == .preview, "authorized sample albums are preview")
check(DetailHintHistory.scope(authorized: true, isDemo: false) == .connected, "real connected music gets its own guide")
check(DetailHintHistory.canBegin(.connected, defaults: defaults), "a new connection is eligible")
check(DetailHintHistory.begin(.preview, defaults: defaults), "preview guide can begin")
DetailHintHistory.finish(.preview, defaults: defaults)
check(!DetailHintHistory.canBegin(.preview, defaults: defaults), "finished preview guide does not repeat")
check(DetailHintHistory.canBegin(.connected, defaults: defaults), "preview completion cannot suppress connected guide")
defaults.set(3, forKey: "detailHintOpens.v2")
defaults.set(true, forKey: "detailHintLearned.v2")
check(DetailHintHistory.canBegin(.connected, defaults: defaults), "legacy shared history cannot suppress corrected guide")
for _ in 0..<DetailHintHistory.maxAttempts {
    check(DetailHintHistory.begin(.connected, defaults: defaults), "interrupted guides can retry")
}
check(!DetailHintHistory.begin(.connected, defaults: defaults), "unfinished guide has a bounded retry count")
DetailHintHistory.reset(defaults: defaults)
check(DetailHintHistory.canBegin(.preview, defaults: defaults)
      && DetailHintHistory.canBegin(.connected, defaults: defaults), "review reset clears both scopes")
check(DetailHintHistory.begin(.connected, defaults: defaults), "connected guide starts after reset")
DetailHintHistory.finish(.connected, defaults: defaults)
let relaunched = UserDefaults(suiteName: suite)!
check(!DetailHintHistory.canBegin(.connected, defaults: relaunched), "completed guide stays completed across launch")
check(DetailHintHistory.canBegin(.preview, defaults: relaunched), "connected completion is isolated from preview")
print("PASS: preview/connected isolation, legacy shared flags, bounded retries, durable completion and review reset")

var ready = DetailHintReadiness(presented: false, landed: false, closing: false,
                                tracksReady: false, controlsReady: false)
check(!ready.canStart, "hidden detail is not eligible")
ready.presented = true
check(!ready.canStart, "opening flight must finish")
ready.landed = true
check(!ready.canStart, "track loading must finish")
ready.tracksReady = true
check(!ready.canStart, "cover controls must be visible")
ready.controlsReady = true
check(ready.canStart, "visible landed page with playable tracks can start")
check(DetailHintReadiness(presented: true, landed: true, closing: false,
                         tracksReady: true, controlsReady: true).canStart,
      "a newly created already-landed sheet is eligible without a landed edge")
ready.closing = true
check(!ready.canStart, "closing must cancel the guide")
print("PASS: first mount, already-landed sheet, delayed tracks/controls and closing readiness")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-detail-hints-") as temp:
    folder = Path(temp)
    swift = folder / "main.swift"
    swift.write_text("\n".join([support, history, readiness, checks]))
    subprocess.run(["xcrun", "swift", str(swift)], check=True)

    # Exercise the production async sequence with fast visual transitions and isolated defaults.
    sequence = "\n".join([
        motion.block(detail, "private func simulatedPress("),
        motion.block(detail, "private func waitForHintState("),
        run,
    ]).replace("private func ", "func ")
    for method in ("canBegin", "begin", "finish"):
        sequence = sequence.replace(
            f"DetailHintHistory.{method}(scope)", f"DetailHintHistory.{method}(scope, defaults: defaults)"
        )
    visual_support = r"""
struct Animation {
    static func spring(response: Double, dampingFraction: Double) -> Animation { Animation() }
    static func easeOut(duration: Double) -> Animation { Animation() }
}
func withAnimation(_ animation: Animation, _ action: () -> Void) { action() }
enum UIScreen {
    struct Bounds { let width: CGFloat }
    struct Screen { let bounds: Bounds }
    static let main = Screen(bounds: Bounds(width: 402))
}
enum SwipeHint {
    static let delay = 0.005, spring = 0.0001, hold = 0.0001, midPause = 0.0001, gap = 0.0001
    static let coverPressDown = 0.0001, coverPressGap = 0.0001, playbackHold = 0.0001, lyricsHold = 0.0001
    static let swing: CGFloat = 0.22
}
@MainActor final class Guide {
    let defaults: UserDefaults
    var hintScope = DetailHintHistory.Scope.connected
    var hintReadinessKey: String? = "connected|album"
    var reduceMotion = false
    var hintRunning = false
    var hintToken = 0
    var hintStage = true
    var swipeBusy = false
    var hintTask: Task<Void, Never>?
    var hintLyricsUp = false
    var hintFlipInFlight = false
    var hintDiscOpen = false
    var hintPeek = false
    var coverPress = false
    var pageWidth: CGFloat = 402
    var swipeX: CGFloat = 0
    var crateCase = true
    var actions: [String] = []
    var cancelOnPlayback = false
    init(_ defaults: UserDefaults) { self.defaults = defaults }
    func neighbour(_ direction: Int) -> Int? { direction }
    func hintLog(_ message: String) {}
    func recentreAfterHint(_ message: String) { swipeX = 0 }
    func coverTapped(user: Bool) {
        check(!user, "guide uses the simulated-cover path")
        if !hintDiscOpen && !hintLyricsUp {
            actions.append("playback")
            hintDiscOpen = true
            if cancelOnPlayback { hintStage = false }
        } else if hintLyricsUp {
            actions.append("return")
            hintLyricsUp = false
            hintDiscOpen = false
        } else {
            actions.append("lyrics")
            hintLyricsUp = true
            hintDiscOpen = false
        }
    }
"""
    sequence_checks = r"""
@MainActor func exercise() async {
    let suite = "vinyl.guide-sequence.test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let first = Guide(defaults)
    first.firstOpenHints()
    await first.hintTask?.value
    check(first.actions == ["playback", "lyrics", "return"], "closed CD demonstrates all three taps in order")
    check(!first.hintRunning && first.swipeX == 0 && !first.hintPeek,
          "completed sequence returns its pager and task to rest")
    check(!DetailHintHistory.canBegin(.connected, defaults: defaults), "full guide records completion")
    DetailHintHistory.reset(defaults: defaults)
    let playing = Guide(defaults)
    playing.hintDiscOpen = true
    playing.firstOpenHints()
    await playing.hintTask?.value
    check(playing.actions == ["lyrics", "return"], "already-playing CD does not restart playback")
    DetailHintHistory.reset(defaults: defaults)
    let earlyClose = Guide(defaults)
    earlyClose.firstOpenHints()
    earlyClose.hintStage = false
    await earlyClose.hintTask?.value
    check(earlyClose.actions.isEmpty, "close before the nudge must not invoke any cover action")
    check(defaults.integer(forKey: "detailHintOpens.connected.v3") == 0, "early close consumes no attempt")
    let cancelled = Guide(defaults)
    cancelled.firstOpenHints()
    cancelled.hintTask?.cancel()
    await cancelled.hintTask?.value
    check(cancelled.actions.isEmpty && !cancelled.hintRunning, "task cancellation leaves no delayed cover action")
    let interrupted = Guide(defaults)
    interrupted.cancelOnPlayback = true
    interrupted.firstOpenHints()
    await interrupted.hintTask?.value
    check(interrupted.actions == ["playback"], "closing during playback prevents the later lyric flip")
    check(DetailHintHistory.canBegin(.connected, defaults: defaults), "interrupted guide remains retryable")
    let reduced = Guide(defaults)
    reduced.reduceMotion = true
    reduced.firstOpenHints()
    check(reduced.hintTask == nil, "Reduce Motion does not start automated motion")
    print("PASS: production async guide order, already-playing CD, early close, cancellation and retry")
}
Task { await exercise(); exit(0) }
dispatchMain()
"""
    async_swift = folder / "sequence.swift"
    async_swift.write_text("\n".join([
        support, history, visual_support, sequence, "}", sequence_checks,
    ]))
    subprocess.run(["xcrun", "swift", str(async_swift)], check=True)
