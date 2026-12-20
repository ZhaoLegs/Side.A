#!/usr/bin/env python3
"""Verify every customer-facing empty state uses the approved copy and catalog entry."""
import json
from pathlib import Path
import sys


root = Path(__file__).resolve().parents[1]
sources = {
    root / "Side.A/Side.A/Views/LibraryView.swift": [
        'music.errorMessage = L("暂无可播放的歌曲")',
        'L("尚未连接 Apple Music\\n点击下方授权按钮，连接你的音乐资料库。")',
        'L("Apple Music 访问受限\\n当前设备限制了 Apple Music 的访问权限。")',
        'L("还没有关注歌手\\n前往专辑页，点击「更多」关注歌手。")',
        'L("暂无专辑\\n前往搜索页，发现并关注更多歌手。")',
        'L("加载失败\\n点击左上角按钮重试。")',
        'L("搜索音乐") + "\\n" + L("搜索专辑、歌单或歌曲。")',
        'String(format: L("没有找到「%@」相关结果"), submitted) + "\\n" + L("请检查关键词是否正确，或尝试其他关键词。")',
        'L("连接 Apple Music") + "\\n" + L("连接后，你在 Side.A 上收藏的专辑将显示在这里。")',
        'L("还没有收藏专辑\\n点击专辑详情页上的 ☆，即可添加收藏。")',
    ],
    root / "Side.A/Side.A/Views/AlbumDetailView.swift": [
        'Text(L("暂无可播放的歌曲"))',
        'L("暂无歌词")',
        'L("歌词加载失败\\n点击重试")',
        'Text(Self.retryLabel)',
        'let actionStart = label.characters.index(after: newline)',
        'label[actionStart...].swiftUI.underlineStyle = .single',
    ],
}

missing = [
    f"{path.relative_to(root)}: {needle}"
    for path, needles in sources.items()
    for needle in needles
    if needle not in path.read_text()
]

catalog = json.loads((root / "Side.A/Side.A/Localizable.xcstrings").read_text())
required_keys = [
    "尚未连接 Apple Music\n点击下方授权按钮，连接你的音乐资料库。",
    "Apple Music 访问受限\n当前设备限制了 Apple Music 的访问权限。",
    "还没有关注歌手\n前往专辑页，点击「更多」关注歌手。",
    "暂无专辑\n前往搜索页，发现并关注更多歌手。",
    "加载失败\n点击左上角按钮重试。",
    "搜索音乐",
    "搜索专辑、歌单或歌曲。",
    "没有找到「%@」相关结果",
    "请检查关键词是否正确，或尝试其他关键词。",
    "连接 Apple Music",
    "连接后，你在 Side.A 上收藏的专辑将显示在这里。",
    "还没有收藏专辑\n点击专辑详情页上的 ☆，即可添加收藏。",
    "暂无可播放的歌曲",
    "暂无歌词",
    "歌词加载失败\n点击重试",
    "暂无可显示的歌曲\n此列表可能为空，或仅包含音乐视频。",
]
catalog_missing = [
    key for key in required_keys
    if key not in catalog["strings"] or len(catalog["strings"][key]["localizations"]) != 8
]
retry = catalog["strings"].get("歌词加载失败\n点击重试", {})
for language, entry in retry.get("localizations", {}).items():
    lines = entry["stringUnit"]["value"].split("\n")
    if len(lines) != 2 or not all(line.strip() for line in lines) or lines[1].rstrip().endswith((".", "。")):
        catalog_missing.append(f"Invalid lyrics retry label ({language})")

if missing or catalog_missing:
    if missing:
        print("Missing source copy:")
        print("\n".join(missing))
    if catalog_missing:
        print("Missing or incomplete localizations:")
        print("\n".join(catalog_missing))
    sys.exit(1)

print("PASS: approved empty-state copy and all eight localizations are present.")
