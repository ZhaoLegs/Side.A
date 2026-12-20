#!/usr/bin/env python3
"""Ensure hiding a detail album cannot leave stale mini-player metadata behind."""
from pathlib import Path

root = Path(__file__).resolve().parents[1]
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()


def block(source: str, marker: str) -> str:
    start = source.index(marker)
    opening = source.index("{", start)
    depth, end = 1, opening + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end]


discard = block(store, "func discardPlaybackForHiddenHome()")
sync = block(store, "private func syncPlayback()")
play = block(store, "func play(_ song:")
hide = block(library, "private func applyPendingHomeHide()")
match = block(library, "private func hidesCurrentPlayback")

assert "playbackDisplayDismissed = true" in discard
assert "existingPlayer?.stop()" in discard
assert "demoAudio.stop()" in discard
assert "clearPlaybackDisplay()" in discard
assert sync.index("if playbackDisplayDismissed") < sync.index("let entry = player.queue.currentEntry"), \
    "Suppression must happen before a stopped queue republishes its old entry"
assert play.count("playbackDisplayDismissed = false") == 2, \
    "A deliberate new demo or MusicKit play must restore player display updates"
assert "nowPlayingCollection?.id == c.id" in match
assert "currentAlbumTitle.caseInsensitiveCompare(c.title)" in match
assert "music.discardPlaybackForHiddenHome()" in hide
assert "nowPlayingCollection = nil" in hide
assert "browseAutoplayID = nil" in hide

print("PASS: hiding the current album clears mini-player metadata without affecting other albums.")
