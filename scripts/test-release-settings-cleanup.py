#!/usr/bin/env python3
"""Keep retired settings out of all builds and development flags out of Release."""
import json
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
project = (root / "Side.A/Side.A.xcodeproj/project.pbxproj").read_text()
strings = json.loads((root / "Side.A/Side.A/Localizable.xcstrings").read_text())["strings"]

settings = library.split("struct SettingsSheet: View {", 1)[1].split(
    "private struct SettingsHeader: View {", 1
)[0]
row = library.split("private struct SettingsRow<Trailing: View>", 1)[1].split("private struct SettingsRowPress", 1)[0]
brand, symbol = row.split("if isAppIcon {", 1)[1].split("} else {", 1)
removed_labels = ("音频质量", "空间音频", "由系统管理", "高品质", "无损", "杜比 Atmos")
track_styles = ("黑体", "黑体 · 色条", "点阵体", "点阵体 · 熔融")
tip_labels = (
    "请开发者吃点好的", "一杯奶茶", "一碗牛肉面", "一张专辑", "打赏",
    "感谢打赏。", "暂时无法完成打赏。", "购买确认中，请稍后再看。", "购买未能完成。",
)

checks = {
    "wordmark_above_version_without_footer_disc": (
        0 <= settings.find('Image(decorative: "SideAWordmark")') < settings.find("Text(verbatim: Self.version)")
        and "SpinnableRecord" not in library and "recordPeek" not in settings
    ),
    "only_settings_symbols_are_dimmed": (
        '.renderingMode(.original)' in brand and '.opacity(' not in brand
        and '.opacity(0.8)' in symbol.split("Text(LocalizedStringKey(title))", 1)[0]
        and all(f'icon: "{name}AppIcon", isAppIcon: true' in settings for name in ("Music", "Spotify"))
    ),
    "apple_music_shows_connection_state_without_album_count": (
        'Text(connected ? L("已连接") : L("请连接"))' in settings
        and "appleConnected: !needsMusicConnection" in settings
        and "status(appleConnected && !spotify.isConnected)" in settings
        and "status(spotify.isConnected)" in settings
        and all(key not in strings for key in ("有 1 张专辑", "有 %lld 张专辑"))
    ),
    "release_has_no_debug_compilation_condition": 'SWIFT_ACTIVE_COMPILATION_CONDITIONS = "DEBUG $(inherited)";' in project
    and 'A05CCCBC25E45D985D9317D7 /* Release */' in project
    and 'SWIFT_ACTIVE_COMPILATION_CONDITIONS = "DEBUG $(inherited)";' not in project.split(
        'A05CCCBC25E45D985D9317D7 /* Release */', 1
    )[1].split('0AE11C3EDBD9A60BFA6F6FA6 /* Debug */', 1)[0],
    "demo_data_controls_removed_in_all_builds": "setDemoLibraryEnabled" not in settings
    and "演示数据" not in settings and "演示数据" not in strings
    and "打开后首页和收藏显示内置演示专辑，你的资料库和收藏不会被清除。" not in strings,
    "tip_section_and_products_removed_in_all_builds": not any(
        marker in library for marker in (
            "TipOption", "tipError", "com.zhaolegs.Vinyl.tip.", "--debug-settings-scroll",
            'SettingsHeader(L("请开发者吃点好的"))', '.alert(L("打赏")',
        )
    ),
    "retired_tip_labels_are_unbundled": not set(tip_labels).intersection(strings),
    "support_actions_remain": all(
        marker in settings for marker in ('L("写评价")', "requestReview()", 'L("问题反馈")', 'L("联系我们")')
    ),
    "retired_audio_rows_and_help_are_absent": not any(
        marker in settings
        for marker in (*removed_labels, "audioSettingsHelp", "AudioSettingsHelp", "currentAudioVariant")
    ),
    "retired_audio_labels_and_help_are_unbundled": not any(
        any(label in key for label in removed_labels) for key in strings
    ),
    "single_cover_style_has_its_own_section": (
        'SettingsHeader(L("单张专辑外观"))' in settings
        and 'SettingsRow(icon: "text.alignleft", title: L("曲目样式"), divider: false)'
        in settings.split('SettingsHeader(L("单张专辑外观"))', 1)[1].split('SettingsHeader(', 1)[0]
        and 'Picker(L("曲目样式"), selection: $sleeveTrackStyle)' in settings
        and '文字底色' not in settings and '$sleeveTrackStyle.' not in settings
        and 'Picker(L("专辑背景样式"), selection: $sleeveBackgroundStyle)' in settings
        and strings["单张专辑外观"]["localizations"].keys() == strings["偏好"]["localizations"].keys()
    ),
    "single_cover_style_preserves_the_original_default": (
        '@AppStorage(SleeveTrackStyle.key) private var sleeveTrackStyle = SleeveTrackStyle.black' in settings
        and 'Text(L("黑体")).tag(SleeveTrackStyle.black)' in settings
    ),
    "single_cover_style_has_distinct_localized_options": (
        all(strings[key]["localizations"].keys() == strings["偏好"]["localizations"].keys()
            for key in ("曲目样式", *track_styles, "专辑背景样式", "网点"))
        and all(
            len({strings[key]["localizations"][lang]["stringUnit"]["value"].strip()
                 for key in track_styles} - {""}) == len(track_styles)
            for lang in strings["偏好"]["localizations"]
        )
        and not {"字体样式", "文字底色", "黑色底点阵体", "彩色底黑体", "背景样式"}.intersection(strings)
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
print("PASS: Settings omit tips, the demo switch and retired audio options, keeping preferences and support.")
