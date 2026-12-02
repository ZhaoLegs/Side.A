# Side A analytics

TelemetryDeck SwiftSDK 2.14.2 is pinned in the Xcode project. The app ID is in
`Info.plist`; initialization happens once in `VinylApp.init`.

| Event | Meaning |
| --- | --- |
| `app.launched` | Cold launch, once per process |
| `music.authorization.completed` | System authorization request returned |
| `playback.requested` | Accepted local play request, before queue preparation |
| `playback.request.finished` | Final request result, including a single queue retry |
| `playback.paused` | Pause action |
| `playback.resume.finished` | Resume request returned |
| `playback.skip.requested` | Accepted next/previous request, before coalescing |
| `lyrics.seek.requested` | A valid lyric seek request |
| `search.completed` | Submitted search completed; drafts/cancelled searches are excluded |
| `artist.follow.changed` | Local follow state was saved |
| `collection.favorite.changed` | Local favorite state was saved |
| `preference.changed` | One of the instrumented boolean preferences changed |

An `accepted` playback result means the player API returned successfully. It
does not measure audible output. Favorite events describe local state, not the
subsequent Apple Music rating sync.

Only fixed values for source, result, authorization, direction, boolean setting
state and result-count buckets are permitted. Search terms, music metadata, item
IDs, URLs and raw errors are excluded. SDK session signals provide active-user
and session statistics; no custom user identity is supplied.

Debug/simulator builds use Testing mode. XCTest and diagnostic launch arguments
disable initialization. `test-telemetry-integration.py` uses an in-memory SDK;
playback regression checks use the same production wrapper with that transport.
