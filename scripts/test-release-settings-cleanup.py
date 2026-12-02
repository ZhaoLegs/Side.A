#!/usr/bin/env python3
"""Keep development-only and retired settings out of Release and TestFlight builds."""
import json
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
library = (root / "Vinyl/Vinyl/Views/LibraryView.swift").read_text()
project = (root / "Vinyl/Vinyl.xcodeproj/project.pbxproj").read_text()
strings = json.loads((root / "Vinyl/Vinyl/Localizable.xcstrings").read_text())["strings"]


def debug_block_containing(marker: str) -> str:
    position = library.index(marker)
    start = library.rfind("#if DEBUG", 0, position)
    end = library.find("#endif", position)
    assert start >= 0 and end >= 0, f"{marker} must be guarded by DEBUG"
    return library[start:end]


demo = debug_block_containing('SettingsRow(icon: "opticaldisc", title: L("演示数据"))')
tips = debug_block_containing('SettingsHeader(L("请开发者吃点好的")).id("tips")')
settings = library.split("struct SettingsSheet: View {", 1)[1].split(
    "private struct SettingsHeader: View {", 1
)[0]
removed_labels = ("音频质量", "空间音频", "由系统管理", "高品质", "无损", "杜比 Atmos")

checks = {
    "release_has_no_debug_compilation_condition": 'SWIFT_ACTIVE_COMPILATION_CONDITIONS = "DEBUG $(inherited)";' in project
    and 'A05CCCBC25E45D985D9317D7 /* Release */' in project
    and 'SWIFT_ACTIVE_COMPILATION_CONDITIONS = "DEBUG $(inherited)";' not in project.split(
        'A05CCCBC25E45D985D9317D7 /* Release */', 1
    )[1].split('0AE11C3EDBD9A60BFA6F6FA6 /* Debug */', 1)[0],
    "demo_data_controls_are_debug_only": 'SettingsRow(icon: "opticaldisc", title: L("演示数据"))' in demo
    and 'SettingsFooter(L("打开后首页和收藏显示内置演示专辑，你的资料库和收藏不会被清除。"))' in demo,
    "tip_section_and_purchase_alert_are_debug_only": 'ForEach(TipOption.allCases)' in tips
    and "@State private var tipError: String?" in debug_block_containing("@State private var tipError: String?")
    and '.alert(L("打赏")' in debug_block_containing('.alert(L("打赏")')
    and "private enum TipOption" in debug_block_containing("private enum TipOption"),
    "retired_audio_rows_and_help_are_absent": not any(
        marker in settings
        for marker in (*removed_labels, "audioSettingsHelp", "AudioSettingsHelp", "currentAudioVariant")
    ),
    "retired_audio_labels_and_help_are_unbundled": not any(
        any(label in key for label in removed_labels) for key in strings
    ),
    "supported_preferences_remain": all(
        marker in settings
        for marker in (
            'L("专辑播完后接着播放下一张")',
            "music.setAutoNextAlbum($0)",
            'L("横滑专辑时播放第一首")',
            "music.setPlayFirstTrackOnAlbumSwipe($0)",
            'Picker(L("语言")',
        )
    ),
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: Release settings omit retired audio options and retain supported preferences.")
