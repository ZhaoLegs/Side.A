#!/usr/bin/env python3
"""Ensure transient MusicKit queue preparation failures receive one safe retry."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/AppleMusicStore.swift").read_text()


def block(marker):
    if marker not in source:
        return ""
    start = source.index(marker)
    opening = source.index("{", start)
    depth = 1
    end = opening + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end]


play = block("func play(_ song: Song, in songs:")
queue = block("private func startPlaybackQueue")
retry = block("private func retryQueuePreparation")

submit = block("private func playSubmittedSong")
checks = {
    "classifies_only_queue_preparation_error": "private func isQueuePreparationFailure(_ error: Error," in source
    and 'nsError.domain == "MPMusicPlayerControllerErrorDomain"' in source
    and "nsError.code == 6" in source,
    "centralizes_queue_setup": "private func startPlaybackQueue" in source
    and "let initial = timedOut ? [song] : songs" in queue
    and "let submitted = ApplicationMusicPlayer.Queue(for: initial, startingAt: initial.first?.id == song.id ? nil : song)" in queue
    and "player.queue = submitted" in queue
    and "try await player.play()" in submit
    and submit.index("try await player.prepareToPlay()") < submit.index("try await player.play()")
    and queue.index("player.queue = submitted") < queue.index("try await playSubmittedSong(")
    and "player.queue.entries" not in queue.split("try await playSubmittedSong(")[0],
    "retries_once_after_rebuilding_queue": "private func retryQueuePreparation" in source
    and "player.stop()" in retry
    and "guard isCurrentPlaybackRequest(request)" in retry
    and "try await startPlaybackQueue(songs, startingAt: song, prepareFirst: true, timedOut: timedOut)" in retry,
    "play_only_retries_error_six": "guard submitted, isQueuePreparationFailure(error)" in play
    and "let timedOut = isQueuePreparationFailure(error, requiringTimeout: true)" in play
    and "try await retryQueuePreparation(songs, startingAt: song, timedOut: timedOut)" in play,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)

print("PASS: error 6 rebuilds and retries the MusicKit queue once; other failures report directly.")
