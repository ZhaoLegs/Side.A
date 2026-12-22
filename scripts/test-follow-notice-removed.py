#!/usr/bin/env python3
"""Keep the legacy follow bubble removed and exercise the shared transient capsule."""
from pathlib import Path
import sys
import subprocess
import tempfile
from runpy import run_path

root = Path(__file__).resolve().parents[1]
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
views = (root / "Side.A/Side.A/AppleMusicViews.swift").read_text()
app = (root / "Side.A/Side.A/SideAApp.swift").read_text()
follow = store[store.index("func toggleFollow(artistName:"):store.index("func toggleFollow(_ collection:")]
append = follow.index("followedArtists.append(")
save = follow.index("saveFollowed()", append)
refresh = follow.index("await refreshNewReleases()", save)

checks = {
    "store_has_no_confirmation_state": "FollowConfirmation" not in store and "followConfirmation" not in store,
    "views_have_no_confirmation_bubble": "FollowConfirmationNotice" not in views,
    "app_has_no_confirmation_overlay": "FollowConfirmationNotice" not in app,
    "follow_still_refreshes_home": append < save < refresh,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
block = run_path(str(root / "scripts/check-crate-motion.py"))["block"]
ui = root / "Side.A/Side.A/Views"
guide = (ui / "AlbumGestureHint.swift").read_text()
assert (ui / "LibraryView.swift").read_text().count(".collectionFeedback(music.actionFeedback") == 2
assert ".collectionFeedback(music.actionFeedback" in (ui / "AlbumDetailView.swift").read_text()
feedback = block(guide, "final class CollectionActionFeedback:")
capsule = block(guide, "private struct CollectionFeedbackModifier:")
assert ".sideATextStyle(.subheadline)" in capsule and ".nativeGlassCapsule(" in capsule
assert ".allowsHitTesting(false)" in capsule and "DetailHintHistory.complete(" not in capsule
assert ".id(presentationID)" in capsule and "value: presentationID" in capsule
assert "reduceMotion ? .opacity" in capsule and "Motion.pull" in capsule
assert "insertion: .scale(scale:" in capsule and "removal: .opacity" in capsule
favorite = block(store, "func toggleLove(_ c:")
assert favorite.count("actionFeedback.favoriteChanged(on)") == 3
spotify_favorite = block(favorite, "if usesSpotify {")
assert "actionFeedback.favoriteChanged(on)" in spotify_favorite
assert "HomeCache" not in spotify_favorite and "MusicDataRequest" not in spotify_favorite
assert favorite.index("HomeCache.saveLoved(") < favorite.rindex("actionFeedback.favoriteChanged(on)") < favorite.index("MusicDataRequest(")
swift = r"""
import Foundation
import Combine
func L(_ key: String) -> String { key }
enum UIAccessibility {
    static let isVoiceOverRunning = true
    enum Notification { case announcement }
    static var spoken: [String] = []
    static func post(notification: Notification, argument: String) { spoken.append(argument) }
}
@MainActor
""" + feedback + r"""
Task { @MainActor in
    let f = CollectionActionFeedback()
    precondition(f.message == nil)
    f.favoriteChanged(true)
    precondition(f.message == "收藏成功")
    let first = f.presentationID
    try? await Task.sleep(for: .milliseconds(700))
    f.favoriteChanged(true)
    precondition(f.presentationID != first, "Identical messages must replay the entrance")
    try? await Task.sleep(for: .milliseconds(950))
    precondition(f.message == "收藏成功", "The first timeout must not dismiss a repeated message")
    f.favoriteChanged(false)
    try? await Task.sleep(for: .milliseconds(950))
    precondition(f.message == "已取消收藏")
    try? await Task.sleep(for: .milliseconds(800))
    precondition(f.message == nil && UIAccessibility.spoken == ["收藏成功", "收藏成功", "已取消收藏"])
    exit(0)
}
dispatchMain()
"""
with tempfile.TemporaryDirectory() as temp:
    file = Path(temp) / "main.swift"
    file.write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(file), "-o", str(file.parent / "check")], check=True)
    subprocess.run([str(file.parent / "check")], check=True, timeout=10)
print("PASS: user feedback replaces stale notices, expires and preserves the existing follow flow.")
