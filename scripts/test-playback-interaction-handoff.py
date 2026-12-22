#!/usr/bin/env python3
"""Run production completion, button feedback and stream/error policies with adverse ordering."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
detail = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
bars = (root / "Side.A/Side.A/Components/PlayerBars.swift").read_text()
views = (root / "Side.A/Side.A/AppleMusicViews.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)

assert "completionCriteria: .removed" in blocks.block(detail, "struct TrackRowRise"), \
    "Row entrance must acknowledge removal of the real SwiftUI animation"
assert "trackRowsSettledGeneration" in blocks.block(library, "private func loadPagedCollection"), \
    "Autoplay currently waits for the cover but not the tracklist"
assert "struct TrackRowSlideFrame: AnimatableModifier" in detail, \
    "Row and fixed Side column must use the same interpolated slide progress"
assert "UIAlertController" in views and "preferredStyle: .alert" in views, \
    "Errors must use Apple's traditional alert"
recent = blocks.block(store, "private func loadRecentlyPlayed")
assert "recentlyPlayed = []" not in recent, "Transient recent-play errors must retain the last successful feed"
assert "MusicRequestFailure.isCancellation" in recent, "URL cancellation must not produce a recent-play alert"
assert "item.preferredForwardBufferDuration = 2" in store, "Demo startup must not request a 30-second buffer"
assert "self?.failed(item: item)" in store, "A replaced demo item must not fail the new stream"
assert "music.playHomeTrack(in: c" in blocks.block(library, "private var miniSuggestion:") and \
    "if isCurrentPlaybackRequest(request) { finishPlaybackFeedback(accepted: false) }" in blocks.block(store, "func playHomeTrack("), \
    "A cold-launch tracklist failure must restore the Play button"
assert blocks.block(bars, "struct MiniPlayer: View").count("SystemPlaybackButton(") == 1, \
    "Track arrival must retain the tapped home button and its feedback state"

swift = r"""
import Foundation
func L(_ s: String) -> String { s }
""" + "\n@MainActor " + blocks.block(detail, "final class TrackRowMotionHistory") + "\n" \
    + blocks.block(bars, "struct PlaybackButtonFeedback") + "\n" \
    + blocks.block(store, "enum DemoStreamRoute") + "\n" \
    + blocks.block(store, "enum MusicRequestFailure") + r"""
@MainActor func run() {
    let history = TrackRowMotionHistory()
    history.begin(pageID: "A")
    let epoch = history.generation
    precondition(history.claim(index: 1, pageID: "A", generation: epoch))
    precondition(history.claim(index: 2, pageID: "A", generation: epoch))
    history.record(index: 1, pageID: "A", generation: epoch)
    history.record(index: 2, pageID: "A", generation: epoch)
    precondition(!history.allClaimedSettled(pageID: "A", generation: epoch),
                 "Visible target values are not completed animations")
    history.settle(index: 1, pageID: "A", generation: epoch)
    precondition(!history.allClaimedSettled(pageID: "A", generation: epoch),
                 "First-row completion must wait for staggered rows")
    history.settle(index: 2, pageID: "A", generation: epoch)
    precondition(history.allClaimedSettled(pageID: "A", generation: epoch))
    history.begin(pageID: "B")
    history.settle(index: 1, pageID: "A", generation: epoch)
    precondition(!history.allClaimedSettled(pageID: "B", generation: history.generation),
                 "An old page completion must not start new-page playback")
    let nextEpoch = history.generation
    precondition(history.claim(index: 1, pageID: "B", generation: nextEpoch))
    history.record(index: 1, pageID: "B", generation: nextEpoch)
    history.settle(index: 1, pageID: "B", generation: nextEpoch)
    precondition(history.allClaimedSettled(pageID: "B", generation: nextEpoch),
                 "A remounted or disappeared single row must release the handoff")
    var feedback = PlaybackButtonFeedback()
    feedback.begin(isPlaying: false)
    let playGeneration = feedback.generation
    precondition(feedback.displayed(actual: false), "Play must immediately show Pause")
    precondition(feedback.displayed(actual: false), "Polling stale player state must retain feedback")
    feedback.finish(accepted: false)
    precondition(!feedback.displayed(actual: false), "Rejected playback must restore Play")
    feedback.begin(isPlaying: false)
    feedback.confirm(actual: true, generation: feedback.generation)
    precondition(feedback.target != nil, "A playing sample before request acceptance must not release feedback")
    feedback.finish(accepted: true)
    for actual in [true, false, true, false, true] {
        feedback.finish(accepted: true)
        precondition(feedback.displayed(actual: actual),
                     "Startup pulses and nested accepted completions must not repeatedly replace the glyph")
    }
    feedback.confirm(actual: false, generation: feedback.generation)
    precondition(feedback.target != nil, "A mismatched observation must not release feedback")
    feedback.confirm(actual: true, generation: playGeneration)
    precondition(feedback.target != nil, "An older stability task must not release a later tap")
    feedback.confirm(actual: true, generation: feedback.generation)
    precondition(feedback.target == nil && feedback.displayed(actual: true),
                 "Stable accepted playback must return to the real player state")
    feedback.begin(isPlaying: true)
    let pauseGeneration = feedback.generation
    precondition(!feedback.displayed(actual: true), "Pause must also acknowledge immediately")
    feedback.finish(accepted: true)
    for actual in [true, false, true, false] {
        precondition(!feedback.displayed(actual: actual), "Stale pause observations must retain Play")
    }
    feedback.confirm(actual: false, generation: pauseGeneration)
    precondition(feedback.target == nil, "Stable pause must release the button")
    feedback.begin(isPlaying: false)
    feedback.expire(generation: pauseGeneration)
    precondition(feedback.target != nil, "An older timeout must not clear a later tap")
    feedback.expire(generation: feedback.generation)
    precondition(feedback.target == nil, "A request without a completion must not disable the button forever")
    let raw = URL(string: "https://archive.org/download/musopen-chopin/Prelude%20Op.%2028%20no.%201.mp3")!
    let urls = DemoStreamRoute.urls(for: raw)
    precondition(urls.count == 3 && Set(urls).count == 3)
    precondition(urls[0].host == "ia600404.us.archive.org" && urls[1].host == "ia800404.us.archive.org")
    precondition(urls.last == raw && urls.allSatisfy { $0.scheme == "https" })
    precondition(urls.allSatisfy { $0.path.hasSuffix("/Prelude Op. 28 no. 1.mp3") },
                 "Failover must play the exact same licensed recording")
    let bach = URL(string: "https://archive.org/download/MusopenCollectionAsFlac/Bach_GoldbergVariations/Aria.mp3")!
    precondition(DemoStreamRoute.urls(for: bach)[0].path.contains("/0/items/MusopenCollectionAsFlac/"))
    precondition(DemoStreamRoute.urls(for: URL(string: "https://example.com/song.mp3")!).count == 1)
    precondition(MusicRequestFailure.isCancellation(CancellationError()))
    precondition(MusicRequestFailure.isCancellation(URLError(.cancelled)))
    precondition(MusicRequestFailure.isCancellation(NSError(domain: "MusicKit.MusicDataRequest.Error", code: 1,
                 userInfo: [NSUnderlyingErrorKey: URLError(.cancelled)])),
                 "MusicKit-wrapped URL cancellation must not become an unknown-error alert")
    precondition(!MusicRequestFailure.isCancellation(URLError(.timedOut)))
    let message = MusicRequestFailure.message(NSError(domain: "MusicKit.MusicDataRequest.Error", code: 1))
    precondition(!message.contains("error 1") && !message.contains("MusicKit"))
    print("PASS: real completion gates, stale-page rejection, immediate button feedback, demo routing and cancellation")
}
Task { @MainActor in run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="side-a-playback-handoff-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=10)
