#!/usr/bin/env python3
"""Check the launch handoff from the static logo to the ready first screen."""
import json
from pathlib import Path
import plistlib
import re
import sys
import xml.etree.ElementTree as ET

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
content = (root / "Side.A/Side.A/ContentView.swift").read_text()
guide = (root / "Side.A/Side.A/Views/MusicServiceGuide.swift").read_text()
presentation = content.split("enum AppLaunchPresentation {", 1)[1].split("\n}", 1)[0]
screen = content.split("private struct AppLaunchScreen: View {", 1)[1].split("\n}", 1)[0]

def readiness_callback(property_name):
    match = re.search(
        rf"\.onChange\(of: {re.escape(property_name)}\) \{{[^\n]*\n(.*?)\n        \}}",
        content, re.S,
    )
    return match.group(1) if match else ""

launch_ready = readiness_callback("launchContentReady")
shelf_ready = readiness_callback("zoomModel.homeStartupReady")
crate = source.split("private var crateOrGrid: some View", 1)[1].split("// 320:", 1)[0]
host = source.split("private var homeHost: some View", 1)[1].split("private var gridScroll", 1)[0]

launch = plistlib.loads((root / "Side.A/Side.A/Info.plist").read_bytes())
spotify = plistlib.loads((root / "Side.A/Spotify/Info.plist").read_bytes())
app = (root / "Side.A/Side.A/SideAApp.swift").read_text()
spotify_app = (root / "Side.A/Spotify/SpotifyApp.swift").read_text()
tokens = (root / "Side.A/Side.A/DesignTokens.swift").read_text()
storyboard = ET.parse(root / "Side.A/Side.A/Resources/LaunchScreen.storyboard").getroot()
logo = storyboard.find(".//imageView[@id='launch-logo']")
constraints = {c.attrib["id"]: c.attrib for c in storyboard.findall(".//constraint")}
colors = json.loads((root / "Side.A/Side.A/Assets.xcassets/LaunchBackground.colorset/Contents.json").read_text())
logos = root / "Side.A/Side.A/Assets.xcassets/SideAWordmark.imageset"
catalog = json.loads((logos / "Contents.json").read_text())
wordmark = ET.parse(logos / "Side.A.svg").getroot()

def appearance(item):
    return next((a["value"] for a in item.get("appearances", []) if a["appearance"] == "luminosity"), "any")

checks = {
    "animated_disc_loader_stays_removed": "HomeLaunchLoadingDiscs" not in source
    and "HomeLaunchDisc" not in source,
    "static_launch_uses_current_logo": 'Image("SideAWordmark")' in screen
    and "TimelineView" not in content.split("private struct AppLaunchScreen", 1)[1].split("/// t573u", 1)[0],
    "holds_logo_until_home_is_ready": "launchScreenVisible = false" in launch_ready
    and "AppLaunchPresentation.completed = true" in launch_ready
    and "secondaryReady && (zoomModel.homeStartupReady" in content
    and "if !launchScreenCleared && homeLayout == .vertical { shelfRevealPending = false }" in source
    and "launchScreenCleared: launchScreenCleared" in source,
    "waits_for_ready_home_snapshot_for_widget": ".onChange(of: homeStartupReady, initial: true)" in source
    and "return homeCrateSnapshotReady && homeCrateContentReady" in source
    and "ArtistPileWidgetBridge.consumePendingOpen" in shelf_ready
    and "launchScreenVisible" not in shelf_ready,
    "only_refresh_can_show_progress": crate.count("ProgressView(") == 1
    and "homeCrateShowsLoading, launchScreenCleared" in crate
    and "HomeLibraryConnectingLabel" not in source
    and "music.albums.count" not in crate
    and "homeCrateInitialLoading ||" in source
    and "!homeCrateShowsLoading" in host
    and "ProgressView(" not in host,
    "does_not_replay_for_language_change": "launchScreenVisible = !AppLaunchPresentation.completed" in content
    and "AppLaunchPresentation.completed = true" in content,
    "system_launch_matches_live_overlay": launch.get("UILaunchStoryboardName") == "LaunchScreen"
    and "UILaunchScreen" not in launch
    and logo.attrib["image"] == "SideAWordmark"
    and logo.attrib["contentMode"] == "scaleAspectFit" and ".scaledToFit()" in screen
    and "DS.launchWordmarkWidth(in: viewport.size.width)" in screen
    and "min(120.96, max(96.768, width * 0.2016))" in tokens
    and constraints["logo-min-width"]["constant"] == "96.768"
    and constraints["logo-min-width"]["relation"] == "greaterThanOrEqual"
    and constraints["logo-max-width"]["constant"] == "120.96"
    and constraints["logo-max-width"]["relation"] == "lessThanOrEqual"
    and constraints["logo-width"]["multiplier"] == "0.2016"
    and constraints["logo-width"]["secondItem"] == "launch-view"
    and int(constraints["logo-width"]["priority"]) < 1000
    and constraints["logo-center-x"]["secondItem"] == constraints["logo-center-y"]["secondItem"] == "launch-view",
    "launch_fades_once_as_a_unit": re.search(
        r"AppLaunchScreen\(\)\s*\.transaction \{ \$0.animation = nil \}\s*"
        r"\.compositingGroup\(\)\s*\.transition\(\.opacity\)", presentation
    ) is not None
    and "AppLaunchPresentation.screen" in content and "AppLaunchPresentation.screen" in guide
    and 'Color("LaunchBackground")' in screen
    and not any(token in screen for token in (".transaction", ".opacity(", ".transition(", ".animation(")),
    "launch_wordmark_only": storyboard.find(".//label") is None
    and "Start with an album" not in screen and "Self.caption" not in screen
    and '.accessibilityLabel(Text(verbatim: "Side.A"))' in screen,
    "shared_home_and_settings_use_dark_appearance":
        launch.get("UIUserInterfaceStyle") == spotify.get("UIUserInterfaceStyle") == "Dark"
        and all(".preferredColorScheme(.dark)" in view for view in (app, content))
        and "MusicHome(spotify: spotify.isConnected ? spotify : nil)" in app
        and "NavigationStack" not in spotify_app
        and ".preferredColorScheme(nil)" not in content
        and "ready ? .dark : nil" not in guide,
    "controls_use_dark_palette": "userInterfaceStyle" not in tokens + source
    and "fieldClearGlyph.tintColor = .label" in source,
    "system_and_app_share_appearance_assets": storyboard.find(".//color[@key='backgroundColor']").get("name") == "LaunchBackground"
    and 'Color("LaunchBackground")' in screen,
    "always_black_on_launch": {
        appearance(item): tuple(float(item["color"]["components"][c]) for c in ("red", "green", "blue", "alpha"))
        for item in colors["colors"]
    } == {"any": (0, 0, 0, 1)},
    "white_vector_wordmark_on_black": [(appearance(v), v["filename"]) for v in catalog["images"]] == [("any", "Side.A.svg")]
    and catalog["properties"]["preserves-vector-representation"] is True
    and wordmark.get("fill") == "#fff" and wordmark.get("viewBox") == "60 107 2018 542",
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)

print("PASS: static launch logo, one-time handoff to ready home, and separate Widget readiness.")
