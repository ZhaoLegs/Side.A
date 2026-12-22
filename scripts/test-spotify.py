#!/usr/bin/env python3
"""Run Spotify auth, API, home and MusicKit display mapping against an offline transport."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
spotify = root / "Side.A/Spotify"
sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
with tempfile.TemporaryDirectory(prefix="sidea-spotify-") as work:
    binary = Path(work) / "check"
    subprocess.run([
        "xcrun", "swiftc", "-sdk", sdk, "-swift-version", "6", "-warnings-as-errors",
        spotify / "SpotifySession.swift", spotify / "SpotifyAPI.swift", spotify / "SpotifyHome.swift",
        spotify / "SpotifyCatalog.swift", root / "scripts/spotify_session_check.swift", "-o", binary,
    ], check=True, timeout=120)
    subprocess.run([binary], check=True, timeout=30)
