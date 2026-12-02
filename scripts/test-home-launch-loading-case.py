#!/usr/bin/env python3
"""Check the launch handoff from the static logo to loading in the home shelf."""
import json
from pathlib import Path
import plistlib
import re
import sys
import xml.etree.ElementTree as ET

root = Path(__file__).resolve().parents[1]
source = (root / "Vinyl/Vinyl/Views/LibraryView.swift").read_text()
content = (root / "Vinyl/Vinyl/ContentView.swift").read_text()

def readiness_callback(property_name):
    match = re.search(
        rf"\.onChange\(of: {re.escape(property_name)}\) \{{[^\n]*\n(.*?)\n        \}}",
        content, re.S,
    )
    return match.group(1) if match else ""

shell_ready = readiness_callback("secondaryReady")
shelf_ready = readiness_callback("zoomModel.homeStartupReady")
crate = source.split("private var crateOrGrid: some View", 1)[1].split("// 320:", 1)[0]
host = source.split("private var homeHost: some View", 1)[1].split("private var gridScroll", 1)[0]

launch = plistlib.loads((root / "Vinyl/Vinyl/Info.plist").read_bytes())
storyboard = ET.parse(root / "Vinyl/Vinyl/Resources/LaunchScreen.storyboard").getroot()
logo = storyboard.find(".//imageView[@id='launch-logo']")
constraints = {c.attrib["id"]: c.attrib for c in storyboard.findall(".//constraint")}
colors = json.loads((root / "Vinyl/Vinyl/Assets.xcassets/LaunchBackground.colorset/Contents.json").read_text())

checks = {
    "animated_disc_loader_stays_removed": "HomeLaunchLoadingDiscs" not in source
    and "HomeLaunchDisc" not in source,
    "static_launch_uses_current_logo": 'Image("LaunchLogo")' in content
    and "TimelineView" not in content.split("private struct AppLaunchScreen", 1)[1].split("/// t573u", 1)[0],
    "shows_home_after_shell_layout": "launchScreenVisible = false" in shell_ready
    and "AppLaunchPresentation.completed = true" in shell_ready
    and "homeStartupReady" not in shell_ready,
    "waits_for_ready_home_snapshot_for_widget_only": ".onChange(of: homeStartupReady, initial: true)" in source
    and "return homeCrateSnapshotReady && homeCrateContentReady" in source
    and "ArtistPileWidgetBridge.consumePendingOpen" in shelf_ready
    and "launchScreenVisible" not in shelf_ready,
    "one_shelf_loading_indicator": crate.count("ProgressView(") == 1
    and "homeCrateShowsLoading" in crate
    and "homeCrateInitialLoading ||" in source
    and "!homeCrateShowsLoading" in host
    and "ProgressView(" not in host,
    "does_not_replay_for_language_change": "launchScreenVisible = !AppLaunchPresentation.completed" in content
    and "AppLaunchPresentation.completed = true" in content,
    "system_launch_matches_live_overlay": launch.get("UILaunchStoryboardName") == "LaunchScreen"
    and "UILaunchScreen" not in launch
    and logo.attrib["image"] == "LaunchLogo"
    and ".frame(width: 134.4, height: 134.4)" in content
    and constraints["logo-width"]["constant"] == constraints["logo-height"]["constant"] == "134.4"
    and constraints["logo-center-x"]["secondItem"] == constraints["logo-center-y"]["secondItem"] == "launch-view",
    "logo_has_no_implicit_size_animation": ".transaction { $0.animation = nil }" in content,
    "caption_matches_across_launch_handoff": storyboard.find(".//label").attrib["text"]
    == "Side.A - Start with an album"
    and constraints["caption-bottom"]["constant"] == "48"
    and ".padding(.bottom, 48)" in content,
    "white_in_both_system_appearances": all(
        all(float(item["color"]["components"][c]) == 1 for c in ("red", "green", "blue"))
        for item in colors["colors"]
    ),
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)

print("PASS: static launch logo, one-time handoff to home loading, and separate Widget readiness.")
