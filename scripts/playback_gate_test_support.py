"""Compile the real preparation gate and its state observers into playback fixtures."""
from pathlib import Path


def playback_gate_swift(block, *, stub_skips=True):
    source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/AppleMusicStore.swift").read_text()
    members = [
        block(source, "var isPreparing = false {"),
        block(source, "var playbackErrorRequest = 0 {"),
        block(source, "var playbackPauseRequested = false {"),
        block(source, "func isCurrentPlaybackRequest("),
        next(line for line in source.splitlines() if "private var playbackWaiters:" in line),
        block(source, "func wakePlaybackWaiters("),
        block(source, "func cancelPlaybackWait("),
        block(source, "func waitForPlaybackRequest("),
        "func startPendingSkips() {}" if stub_skips else "",
    ]
    return "\n".join(members).replace("private ", "")
