#!/usr/bin/env python3
"""Render production detail dependency injection in independent macOS SwiftUI roots."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
profile = (root / "Side.A/Side.A/TracklistScrollProbe.swift").read_text()
marker = "struct DetailPlaybackEnvironment"
assert marker in library, "Detail presentation still relies on inherited playback environment objects"
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
builder = blocks.block(library, "private func detailPage(native:")
assert ".modifier(DetailPlaybackEnvironment(music: music))" in builder
assert ".modifier(DetailPlaybackEnvironment(music: music))" in blocks.block(profile, "struct TracklistProfileView:")
assert "detailPage(native: true)" in library and "detailPage(native: false)" in library
modifier = "@MainActor\n" + blocks.block(library, marker)
swift = r"""
import SwiftUI
import AppKit
@MainActor final class PlaybackTimeline: ObservableObject {}
@MainActor final class SleepTimer: ObservableObject {}
@MainActor final class AppleMusicStore: ObservableObject {
    let timeline = PlaybackTimeline()
    let sleep = SleepTimer()
}
""" + modifier + r"""
@MainActor enum Readout {
    static var music: AppleMusicStore?
    static var timeline: PlaybackTimeline?
    static var sleep: SleepTimer?
    static func record(_ music: AppleMusicStore, _ timeline: PlaybackTimeline, _ sleep: SleepTimer) {
        self.music = music; self.timeline = timeline; self.sleep = sleep
    }
    static func clear() { music = nil; timeline = nil; sleep = nil }
}
@MainActor struct DetailProbe: View {
    @EnvironmentObject private var music: AppleMusicStore
    @EnvironmentObject private var timeline: PlaybackTimeline
    @EnvironmentObject private var sleep: SleepTimer
    var body: some View {
        let _ = Readout.record(music, timeline, sleep)
        Text("Detail playback").frame(width: 160, height: 40)
    }
}
@MainActor func render<V: View>(_ view: V, expected: AppleMusicStore) {
    Readout.clear()
    // ImageRenderer creates an independent SwiftUI root, with no app/scene environment to inherit.
    let renderer = ImageRenderer(content: view)
    precondition(renderer.nsImage != nil, "The detail must render in a detached root")
    precondition(Readout.music === expected, "Presentation must use the existing player, not a new store")
    precondition(Readout.timeline === expected.timeline && Readout.sleep === expected.sleep,
                 "Nested controls need the exact player's timeline and timer")
}
@main struct Check {
    @MainActor static func main() {
        let current = AppleMusicStore(), stale = AppleMusicStore()
        render(DetailProbe().modifier(DetailPlaybackEnvironment(music: current)), expected: current)
        render(VStack { DetailProbe() }.modifier(DetailPlaybackEnvironment(music: current)), expected: current)
        render(DetailProbe().modifier(DetailPlaybackEnvironment(music: current))
            .environmentObject(stale).environmentObject(stale.timeline).environmentObject(stale.sleep),
            expected: current)
        render(DetailProbe().modifier(DetailPlaybackEnvironment(music: stale)), expected: stale)
        print("PASS: detached macOS SwiftUI render, nested controls, existing store identity and stale-parent replacement")
    }
}
"""
with tempfile.TemporaryDirectory(prefix="sidea-detail-environment-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "6",
                    str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=30)
