#!/usr/bin/env python3
"""Upgrading an opted-in installation must not resume usage analytics."""
from pathlib import Path
import plistlib

root = Path(__file__).resolve().parents[1] / "Side.A"
project = root / "Side.A.xcodeproj"
app = root / "Side.A"
files = [project / "project.pbxproj", app / "Info.plist", app / "Localizable.xcstrings",
         *app.rglob("*.swift")]
resolved = project / "project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
if resolved.exists():
    files.append(resolved)

for path in files:
    text = path.read_text()
    for token in ("TelemetryDeck", "SideATelemetry", "vinyl.shareUsageAnalytics", "共享使用分析"):
        assert token not in text, f"Retired analytics reference {token} in {path.name}"

privacy = plistlib.loads((app / "PrivacyInfo.xcprivacy").read_bytes())
assert not any(
    "NSPrivacyCollectedDataTypePurposeAnalytics" in entry["NSPrivacyCollectedDataTypePurposes"]
    for entry in privacy["NSPrivacyCollectedDataTypes"]
), "Remove obsolete usage analytics from the privacy manifest"
assert 'L("隐私政策")' in (app / "Views/LibraryView.swift").read_text()
assert "PlaybackFailureLog.record(" in (app / "AppleMusicStore.swift").read_text()
print("PASS: no usage sharing toggle, legacy opt-in, analytics SDK or event calls. Privacy link and local playback diagnostics remain.")
