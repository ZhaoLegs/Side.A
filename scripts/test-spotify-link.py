"""Check the Spotify route and the main app's OAuth configuration, without real accounts."""
import json
import plistlib
from pathlib import Path
from runpy import run_path

root = Path(__file__).resolve().parents[1]
app = root / "Side.A/Side.A"
spotify = app.parent / "Spotify"
block = run_path(str(root / "scripts/check-crate-motion.py"))["block"]
guide = (app / "Views/MusicServiceGuide.swift").read_text()
library = (app / "Views/LibraryView.swift").read_text()
entry = (app / "SideAApp.swift").read_text()
service = (spotify / "SpotifyApp.swift").read_text()
session = (spotify / "SpotifySession.swift").read_text()

# Both entry points stay hidden, with Apple Music and previews still available.
assert "static let showsSpotify = false" in block(guide, "enum MusicServiceOptions")
providers = block(guide, "private var providers:")
rows = block(library, "private struct MusicRows:")
for section, prefix in ((providers, "guide"), (rows, "settings")):
    hidden = block(section, "if MusicServiceOptions.showsSpotify")
    assert "SpotifyLink { open in" in hidden and f'"{prefix}.spotify"' in hidden
    assert section.count(f'"{prefix}.spotify"') == 1
    assert section.index(f'"{prefix}.apple') < section.index(hidden)
assert '"guide.skip"' in guide
panel = block(guide, "private var connectionPanel:")
assert "MusicServiceOptions.showsSpotify" in panel and ': L("连接 Apple Music，或者先试听几首。")' in panel

# Don't hand off to an unrelated login page or advance the guide on cancellation.
for source in (guide, library):
    assert "sidea-spotify://welcome" not in source
    assert "accounts.spotify.com/login" not in source
assert '"guide.spotify", open' in providers
link = block(guide, "struct SpotifyLink<")
assert "try await spotify.connect()" in link and "catch is CancellationError" in link
assert "didOpen" not in link and "openURL" not in link
assert "请在独立的 Side.A Spotify 应用中连接。" not in json.loads((app / "Localizable.xcstrings").read_text())["strings"]

# Both services mount the same CD shelf, detail and playback controls.
window = block(entry, "WindowGroup {")
assert "MusicHome(spotify: spotify.isConnected ? spotify : nil)" in window
assert ".id(spotify.isConnected)" in window
assert "SpotifyLibrary" not in entry + service and "NavigationStack" not in service
shared = block(entry, "private struct MusicHome:")
assert "AppleMusicStore(spotify: spotify)" in shared and "ContentView()" in shared
assert "music.refreshSpotifyIfNeeded()" in shared and "music.pausePlayback()" in shared
assert "guard !music.usesSpotify, usesLiveMusic" in shared
assert "SettingsSheet(spotifyMode: music.usesSpotify)" in (app / "ContentView.swift").read_text()
store = (app / "AppleMusicStore.swift").read_text()
assert "SpotifySource.tracks(for: self)" in store and "spotify.catalog.action(for: song" in store
assert "ASWebAuthenticationSession(url: url" in session
assert 'URLComponents(string: "https://accounts.spotify.com/authorize")' in session
assert "WebView" not in link + service
settings = block(library, "struct SettingsSheet:")
assert "settings.switchMusicService" not in settings and "切换音乐平台" not in settings
assert "切换音乐平台" not in json.loads((app / "Localizable.xcstrings").read_text())["strings"]
assert "status(appleConnected && !spotify.isConnected)" in rows and "status(spotify.isConnected)" in rows
assert "if spotify.isConnected { confirmDisconnect = true } else { open() }" in rows
assert "spotify.disconnect()" in rows
assert "MusicRows(appleConnected: !needsMusicConnection, appleAction: authAction)" in settings
restore = block(settings, "private struct SpotifyMusicRows:")
assert "MusicRows(appleConnected: false, appleAction: connectApple)" in restore
assert "guard waitingForSettings, phase == .active" in restore
assert restore.index("guard try await AppleMusicStore.prepareConnection()") < restore.index("spotify.disconnect()")
assert restore.count("spotify.disconnect()") == 1

config = plistlib.loads((app / "Info.plist").read_bytes())
beta = plistlib.loads((spotify / "Info.plist").read_bytes())
assert config["SpotifyClientID"] == beta["SpotifyClientID"] and config["SpotifyClientID"]
assert "SpotifyClientSecret" not in config
schemes = {s for g in config["CFBundleURLTypes"] for s in g["CFBundleURLSchemes"]}
assert {"sidea", "sidea-spotify"} <= schemes
assert 'callback = "sidea-spotify://oauth/callback"' in session
assert 'callbackURLScheme: "sidea-spotify"' in session
project = (app.parent / "Side.A.xcodeproj/project.pbxproj").read_text()
for source in ("SpotifyApp.swift", "SpotifyAPI.swift", "SpotifySession.swift", "SpotifyHome.swift", "SpotifyRecommendations.swift", "SpotifyCatalog.swift"):
    assert project.count(source + " in Sources") == 2
for resource in ("Spotify.xcstrings", "Brand.xcassets"):
    assert project.count(resource + " in Resources") == 2
print("PASS: OAuth entry points, shared CD shelf, service switching and callback configuration")
