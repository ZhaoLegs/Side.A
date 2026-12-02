#!/usr/bin/env python3
"""Keep Vinyl locked to portrait on every supported device family."""
from pathlib import Path
import plistlib
import sys


info = plistlib.loads((Path(__file__).resolve().parents[1] / "Vinyl/Vinyl/Info.plist").read_bytes())
project = (Path(__file__).resolve().parents[1] / "Vinyl/Vinyl.xcodeproj/project.pbxproj").read_text()
portrait = ["UIInterfaceOrientationPortrait"]

checks = {
    "iphone_is_portrait_only": info.get("UISupportedInterfaceOrientations") == portrait,
    "ipad_is_portrait_only": info.get("UISupportedInterfaceOrientations~ipad") == portrait,
    "requires_full_screen_for_ipad_portrait_lock": info.get("UIRequiresFullScreen") is True,
    "build_settings_override_iphone_defaults": project.count(
        "INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone = UIInterfaceOrientationPortrait;"
    ) == 2,
    "build_settings_override_ipad_defaults": project.count(
        "INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad = UIInterfaceOrientationPortrait;"
    ) == 2,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: Vinyl is portrait-only on iPhone and iPad.")
