#!/usr/bin/env python3
"""Ensure the demo-library connection card retains its explanatory subtitle."""
from pathlib import Path
import sys
import re

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/LibraryView.swift").read_text()
start = source.index("struct DemoModeBanner: View")
end = source.index("\n/// 343", start)
banner = source[start:end]
placement = source.split("private var demoBannerAboveMiniPlayer: some View", 1)[1].split(
    "@ViewBuilder private var crateOrGrid", 1
)[0]

checks = {
    "two_line_copy": "VStack(alignment: .leading, spacing: 2)" in banner,
    "library_title": 'L("连接苹果音乐")' in banner,
    "library_subtitle": 'Text(L("开启你的音乐之旅"))' in banner,
    "subtitle_uses_remaining_width": ".frame(maxWidth: .infinity, alignment: .leading)" in banner,
    "subtitle_can_wrap_without_ellipsis": ".lineLimit(nil)" in banner
    and ".fixedSize(horizontal: false, vertical: true)" in banner,
    "connect_label": 'Button(L("去联接"))' in banner,
    "blue_glass_button": ".buttonStyle(.glassProminent)" in banner and ".tint(.blue)" in banner,
    "white_button_label": ".foregroundStyle(.white)" in banner,
    "accessibility_label": 'L("去联接")' in banner,
    "connect_action": "Task { await music.connect() }" in banner,
    "banner_bottom_is_eight_points_above_playback": ".padding(.bottom, 8)" in placement,
    "banner_precedes_playback_on_both_os_paths": len(re.findall(
        r"demoBannerAboveMiniPlayer\s+(?:HStack\([^\n]+\{\s*if showMini \{\s*)?homeMiniPlayer\b", source
    )) == 2,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: demo connection banner has new copy and a blue glass 去联接 button.")
