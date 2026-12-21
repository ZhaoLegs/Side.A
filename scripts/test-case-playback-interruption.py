#!/usr/bin/env python3
"""Run the real case/pause logic with a controllable last frame and a recording haptics stand-in."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
methods = "\n".join(blocks.block(source, marker) for marker in (
    "func discFollowsPlayback(", "func openLid(", "func animatePull(", "func turnCase("))
assert "await turnCase(to: 0," in source and "await turnCase(to: 180," in source
assert "zm.caseHaptics.stop()" in blocks.block(source, "private func beginCloseFlight()")
assert "guard ph == .active else { zm.caseHaptics.stop(); return }" in source

swift = r"""
import Foundation
struct Animation {}
enum Completion { case removed, logicallyComplete }
func withAnimation(_ a: Animation, completionCriteria: Completion, _ body: () -> Void, completion: () -> Void) {
    body()
    completion()
}
struct Transaction { var disablesAnimations = false }
func withTransaction(_ transaction: Transaction, _ body: () -> Void) { body() }
func CACurrentMediaTime() -> Double { 0 }
enum JewelCase {
""" + next(line for line in source.splitlines() if "static let openDuration:" in line) + "\n" + blocks.block(source, "static func travelTime(") + r"""
}
enum Lyrics { static let flip = 0.4 }
enum ZoomLog { static func log(_ s: String) {} }
enum ScenePhase { case active, inactive }
struct Album { let id: String }
final class Haptics {
    enum Event { case opening, closing, turning, stop }
    var events = [Event]()
    var durations = [Double]()
    func play(_ event: Event, duration: Double) {
        durations.append(duration)
        switch event {
        case .opening: precondition(duration > 0 && duration <= JewelCase.openDuration)
        case .closing: precondition(duration > 0 && duration <= JewelCase.closeDuration)
        case .turning: precondition(duration == Lyrics.flip)
        case .stop: preconditionFailure("Stop is not a movement")
        }
        events.append(event)
    }
    func stop() { events.append(.stop) }
}
final class Zoom {
    var playbackStarting = 0, token = 1
    var discPlaybackGeneration = 0
    var mergeHold = false, crateDetail = true, lidSettled = false
    var pull: CGFloat = 0
    var angle = 0.0
    var selected: Album? = Album(id: "A")
    var owner: Album? = Album(id: "A")
    let caseHaptics = Haptics()
}
final class Music {
    var isPlaying = true, isPreparing = false, hasCurrentTrack = true
}
@MainActor final class Ramp {
    enum Channel { case lid }
    var target: Double?
    var joined = [(Bool) -> Void]()
    var frames = [() -> Void]()
    var step: ((Double) -> Void)?
    var done: ((Bool, Int, Int) -> Void)?
    func join(_ ch: Channel, target goal: Double, _ completion: @escaping (Bool) -> Void) -> Bool {
        guard target == goal else { return false }
        joined.append(completion)
        return true
    }
    func run(_ ch: Channel, target: Double, duration: Double,
             step: @escaping (Double) -> Void, done: @escaping (Bool, Int, Int) -> Void) {
        precondition(self.target == nil)
        self.target = target
        self.step = step
        self.done = done
    }
    func cancel(_ ch: Channel) { if target != nil { finish(false) } }
    func nextFrame(_ body: @escaping () -> Void) { frames.append(body) }
    func finish(_ success: Bool) {
        if success { step?(1) }
        let callbacks = joined, end = done
        target = nil; step = nil; done = nil; joined = []
        end?(success, 25, 12)
        for callback in callbacks { callback(success) }
    }
    func commit() {
        let work = frames
        frames = []
        for callback in work { callback() }
    }
}
@MainActor struct Page {
    // One independent display link per fixture, so all real 350 ms delays can overlap.
    let FrameRamp = Ramp()
    let zm = Zoom(), music = Music()
    var presented = true, landed = true, closing = false, closeQueued = false, flipBusy = false
    var reduceMotion = false, crateHold = false
    var scenePhase = ScenePhase.active
    var flip: Double { get { zm.angle } nonmutating set { zm.angle = newValue } }
    var selectedCollection: Album? { zm.selected }
    var nowPlayingCollection: Album? { zm.owner }
    var openToken: Int { zm.token }
    var pull: CGFloat { get { zm.pull } nonmutating set { zm.pull = newValue } }
    func pullAnim(_ out: Bool) -> Animation { Animation() }
    var events: [Haptics.Event] { zm.caseHaptics.events }
""" + methods + r"""
}
@MainActor func run() async {
    let resumed = Page(), cancelled = Page(), paused = Page(), stale = Page(), changed = Page()
    let other = Page(), preparing = Page(), pending = Page(), resumedAfterLast = Page()
    let settled = Page()
    settled.pull = 1
    settled.music.isPlaying = false
    settled.discFollowsPlayback(false)
    let coasting = Page(), nextSong = Page()
    for page in [coasting, nextSong] {
        page.pull = 1
        page.music.isPlaying = false
        page.discFollowsPlayback(false, coast: 0.8)
    }
    let cases = [resumed, cancelled, paused, stale, changed, other, preparing, pending, resumedAfterLast]
    for page in cases {
        page.discFollowsPlayback(true)
        page.FrameRamp.step?(0.42)
        precondition(page.pull == 0.42 && page.events == [.opening])
        page.music.isPlaying = false
        page.discFollowsPlayback(false)
    }
    while !cases.allSatisfy({ !$0.FrameRamp.joined.isEmpty }) || settled.FrameRamp.target == nil {
        try? await Task.sleep(for: .milliseconds(5))
    }
    precondition(settled.FrameRamp.target == 0 && settled.events == [.closing])
    precondition(coasting.events.isEmpty && nextSong.events.isEmpty, "Do not cover the spinning CD")
    nextSong.music.isPlaying = true
    nextSong.discFollowsPlayback(true)
    nextSong.music.isPlaying = false
    nextSong.discFollowsPlayback(false, coast: 2)
    settled.animatePull(to: 0, Animation())
    precondition(settled.events == [.closing], "Joining a close must not restart feedback")
    settled.FrameRamp.finish(true)
    settled.FrameRamp.commit()
    precondition(settled.events == [.closing, .stop])
    settled.animatePull(to: 0, Animation())
    precondition(settled.events == [.closing, .stop], "An already closed case stays silent")
    for page in cases {
        precondition(page.FrameRamp.target == 1 && page.events == [.opening],
                     "A stopped sample must not interrupt opening")
    }
    resumed.music.isPlaying = true
    resumed.discFollowsPlayback(true)
    precondition(resumed.events == [.opening], "Resuming a moving lid must not start another haptic")
    stale.zm.token += 1
    changed.zm.selected = Album(id: "B")
    changed.zm.owner = changed.zm.selected
    other.zm.owner = Album(id: "C")
    preparing.music.isPreparing = true
    pending.zm.playbackStarting = 1
    cancelled.FrameRamp.cancel(.lid)
    cancelled.FrameRamp.commit()
    precondition(cancelled.FrameRamp.target == nil && cancelled.pull == 0.42 && cancelled.events == [.opening, .stop],
                 "A cancelled opening cannot trigger a queued close")
    for page in cases where page.zm !== cancelled.zm {
        page.FrameRamp.finish(true)
        precondition(page.pull == 1 && page.FrameRamp.target == nil, "Wait for the last opening frame to commit")
        if page.zm === resumedAfterLast.zm { page.music.isPlaying = true }
        page.FrameRamp.commit()
        if page.zm === paused.zm {
            precondition(page.events == [.opening, .stop, .closing])
            precondition(page.FrameRamp.target == 0, "A persistent pause should retract on the next frame")
            page.FrameRamp.finish(true)
            page.FrameRamp.commit()
            precondition(page.pull == 0 && page.events == [.opening, .stop, .closing, .stop])
        } else {
            precondition(page.events == [.opening, .stop])
            precondition(page.FrameRamp.target == nil && page.pull == 1, "A stale or transient stop cannot retract")
        }
    }
    let reversed = Page()
    reversed.pull = 1
    reversed.animatePull(to: 0, Animation())
    reversed.FrameRamp.step?(0.5)
    reversed.openLid(Animation())
    precondition(reversed.events == [.closing, .stop, .opening], "Stop the closing feedback before reversing")
    precondition(reversed.zm.caseHaptics.durations == [1.105, 0.65])
    precondition(reversed.pull == 0.5)
    reversed.FrameRamp.finish(true)
    reversed.FrameRamp.commit()
    precondition(reversed.pull == 1 && reversed.events == [.closing, .stop, .opening, .stop])
    let halfClose = Page()
    halfClose.openLid(Animation())
    halfClose.FrameRamp.step?(0.25)
    halfClose.animatePull(to: 0, Animation())
    precondition(halfClose.zm.caseHaptics.durations == [1.3, 1.105 / 4])
    halfClose.FrameRamp.finish(true)
    halfClose.FrameRamp.commit()
    precondition(halfClose.pull == 0 && halfClose.events == [.opening, .stop, .closing, .stop])
    let flip = Page()
    await flip.turnCase(to: 180, animation: Animation())
    precondition(flip.flip == 180)
    await flip.turnCase(to: 0, animation: Animation())
    precondition(flip.flip == 0 && flip.events == [.turning, .stop, .turning, .stop])
    for index in 0..<3 {
        var page = Page()
        if index == 0 { page.reduceMotion = true }
        if index == 1 { page.scenePhase = .inactive }
        if index == 2 { page.zm.crateDetail = false }
        page.openLid(Animation())
        page.FrameRamp.finish(true)
        page.FrameRamp.commit()
        page.animatePull(to: 0, Animation())
        page.FrameRamp.finish(true)
        page.FrameRamp.commit()
        await page.turnCase(to: 180, animation: Animation())
        precondition(page.events.isEmpty, "Reduced motion, inactive scenes and non-case pages stay silent")
    }
    try? await Task.sleep(for: .milliseconds(550))
    precondition(coasting.FrameRamp.target == 0 && coasting.events == [.closing], "Coast before closing")
    precondition(nextSong.events.isEmpty && nextSong.pull == 1, "Auto-advance must cancel the pending close")
    print("PASS: stopped during open, resume, cancellation, pause, natural coast, auto-advance and case haptic routing")
}
Task { await run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="sidea-case-playback-") as tmp:
    file = Path(tmp) / "main.swift"
    file.write_text(swift)
    binary = file.with_name("check")
    subprocess.run(["xcrun", "swiftc", str(file), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True, timeout=10)
