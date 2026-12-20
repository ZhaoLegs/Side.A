#!/usr/bin/env python3
"""Keep the phone in portrait and retain iPad multitasking."""
from pathlib import Path
import plistlib
import sys


info = plistlib.loads((Path(__file__).resolve().parents[1] / "Side.A/Side.A/Info.plist").read_bytes())
project = (Path(__file__).resolve().parents[1] / "Side.A/Side.A.xcodeproj/project.pbxproj").read_text()
portrait = ["UIInterfaceOrientationPortrait"]
ipad = portrait + [
    "UIInterfaceOrientationPortraitUpsideDown",
    "UIInterfaceOrientationLandscapeLeft",
    "UIInterfaceOrientationLandscapeRight",
]

src = Path(__file__).resolve().parents[1] / "Side.A/Side.A"
app = (src / "SideAApp.swift").read_text()
root = (src / "ContentView.swift").read_text()
home = (src / "Views/LibraryView.swift").read_text()
checks = {
    "iphone_portrait": info.get("UISupportedInterfaceOrientations") == portrait,
    "no_home_orientation_override": "HomeOrientationDelegate" not in app + root and "landscapeHome" not in home,
    "ipad_supports_all_orientations": info.get("UISupportedInterfaceOrientations~ipad") == ipad,
    "ipad_allows_multitasking": not info.get("UIRequiresFullScreen~ipad"),
    "phone_windows_can_resize_on_unfold": not info.get("UIRequiresFullScreen") and not info.get("UIRequiresFullScreen~iphone"),
    "build_settings_override_iphone_defaults": project.count(
        'INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone = UIInterfaceOrientationPortrait;'
    ) == 2,
    "build_settings_override_ipad_defaults": project.count(
        f'INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad = "{" ".join(ipad)}";'
    ) == 2,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: Phone stays in portrait and iPad keeps all orientations.")
