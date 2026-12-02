# Playback memory

The mini player offers the last verified song after a cold launch. Only an explicit
play action rebuilds its queue and restores the saved time. A live MusicKit session
takes precedence. Direct song selection and lyric seeking keep their existing semantics.
Resume waits up to one second for MusicKit to identify the requested track and confirm
its position. That track may initially be represented by a transient queue item.

- A song must be playing with advancing time before it becomes a bookmark.
- Progress writes coalesce to 10 seconds. Pause, explicit seek and leaving the foreground
  request an immediate checkpoint for an already verified song.
- Files live under `Application Support/PlaybackMemory`, excluded from device backup.
  When the queue context changes, one atomic `bookmark.json` write commits both the
  context and its first checkpoint. Subsequent progress for the same context uses a
  small `progress.json` write. Launch can still read the older `queue.json` and
  `progress.json` pair.
- Snapshots retain at most 200 queue songs and 4 MiB of metadata. Large album/playlist
  queues reload their source on explicit resume; loose-song queues retain the bounded
  window around the current song.
- If the separate progress file is missing, corrupt or belongs to a different context,
  the complete base remains available. The app loads the bookmark after confirming
  Apple Music authorization. Revoking that access or discarding a hidden album's
  playback clears the bookmark and fences pending writes.
- Recording pauses during queue preparation/restoration, so a failed play cannot
  replace a working bookmark with zero progress.
- Clock capture runs with the existing foreground observer. A forced termination may
  restore the last checkpoint, including the last foreground position if the process
  was suspended. No background timer or audio downloading is introduced.

Track-list memory uses access recency for its existing 60-collection limit. The existing
catalog disk cache, shared in-flight loads and next-album metadata prewarming remain in use.
This feature caches metadata and playback state, not Apple Music audio.

## Local timing

Launch with `--log-playback-performance` to emit local console timings:
`tapToRequest` (detail song taps), `metadataReady`, `queueSubmission`,
`queueReused`/`queueRebuild`, `apiAccepted`, `playing`, and `timeAdvancing`.
Requests without a UI timestamp start at `request`. Log identifiers are random UUIDs;
song IDs, titles and account details are not printed. This instrumentation is off by
default and does not upload events. `playing` or advancing time does not prove audibility.

## Behavioral checks

Run `scripts/test-playback-memory.py`, `scripts/test-playback-memory-resume.py`,
`scripts/test-track-prefetch-restoration.py` and the existing playback/cache regressions.
These compile production Swift against deterministic MusicKit stand-ins. The storage
test also covers stale and damaged progress, the previous committed context, and
legacy reads. Real account, network and audio behavior still requires a device check.
