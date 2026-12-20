#!/usr/bin/env python3
"""Cover feedback must precede async playback; failure/stale state must settle safely."""
from pathlib import Path
import subprocess,tempfile
root=Path(__file__).resolve().parents[1]
detail=(root/'Side.A/Side.A/Views/AlbumDetailView.swift').read_text()
bars=(root/'Side.A/Side.A/Components/PlayerBars.swift').read_text()
button=detail[detail.index('private struct DetailPlaybackGlassButton:'):]
assert 'DetailPlaybackGlassButton(feedback: $coverPlaybackFeedback,' in detail
assert 'isPlaying: thisPlaying, ink: theme.ink,' in detail
cover_request=detail[detail.index('private func requestCoverPlayback()'):detail.index('private func requestRowPlayback(')]
request=detail[detail.index('private func requestRowPlayback('):detail.index('private func startRowPlaybackWorker()')]
assert 'requestCoverPlayback()' in detail
assert 'requestRowPlayback(target, in: songs, current: current, expandAfterAcceptance: true)' in cover_request
assert request.index('coverPlaybackFeedback.begin(') < request.index('startRowPlaybackWorker()')
assert 'systemImage: displayed ? "pause.fill" : "play.fill"' in button
assert 'iconOnly: splitDetail' in detail
assert 'caption: iconOnly ? nil : (displayed ? L("暂停") : L("播放"))' in button
assert '.accessibilityLabel(displayed ? L("暂停") : L("播放"))' in button
assert '.onChange(of: music.playbackRequestRevision)' in button
assert 'feedback.finish(accepted: music.playbackRequestAccepted)' in button
lifecycle = '.modifier(PlaybackFeedbackLifecycle(feedback: $feedback, isPlaying: isPlaying))'
assert lifecycle in button and lifecycle in bars
shared = bars[bars.index('struct PlaybackFeedbackLifecycle:'):bars.index('struct NextTrackButton:')]
assert 'feedback.expire(generation: generation)' in shared
assert 'feedback.confirm(actual: observation.actual, generation: observation.generation)' in shared
assert '.milliseconds(650)' in shared and '.seconds(12)' in shared
assert 'music.isPlaying =' not in button
state=bars[bars.index('struct PlaybackButtonFeedback {'):bars.index('\nstruct SystemPlaybackButton:')]
swift='import Foundation\n'+state+r"""
var feedback = PlaybackButtonFeedback()
var actual = false
feedback.begin(isPlaying: actual)
let generation = feedback.generation
precondition(feedback.displayed(actual: actual), "Play immediately acknowledges before preparation")
// Preparation/polling has not completed: the actual player is still stopped.
for _ in 0..<100 { precondition(feedback.displayed(actual: actual)) }
feedback.finish(accepted: false)
precondition(!feedback.displayed(actual: actual), "Failure restores Play")
feedback.begin(isPlaying: actual)
feedback.finish(accepted: true)
precondition(feedback.displayed(actual: actual), "Accepted but buffering retains feedback")
actual = true
feedback.confirm(actual: actual, generation: generation)
precondition(feedback.target != nil, "Older completion cannot settle new request")
feedback.confirm(actual: actual, generation: feedback.generation)
precondition(feedback.target == nil)
feedback.begin(isPlaying: actual)
precondition(!feedback.displayed(actual: actual), "Pause acknowledges immediately too")
feedback.finish(accepted: false)
precondition(feedback.displayed(actual: actual), "Pause failure restores actual state")
print("PASS: cover immediate play/pause, buffering retention, failure rollback, stale completion; actual state untouched")
"""
with tempfile.TemporaryDirectory(prefix='detail-play-feedback-') as tmp:
 p=Path(tmp);(p/'main.swift').write_text(swift)
 subprocess.run(['swiftc',str(p/'main.swift'),'-o',str(p/'check')],check=True)
 subprocess.run([str(p/'check')],check=True)
