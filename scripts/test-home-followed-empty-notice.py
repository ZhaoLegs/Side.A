#!/usr/bin/env python3
"""Show a search-following prompt when every followed artist album is absent from home."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Vinyl/Vinyl/Views/LibraryView.swift").read_text()
start = source.index("private var homeNotice")
end = source.index("\n    /// 屏幕锚点", start)
notice = source[start:end]

checks = {
    "waits_for_followed_home_load": "guard music.homeLoadedOnce, !music.isLoading else { return nil }" in notice,
    "keeps_load_failure_message": 'return L("加载失败\\n点击左上角按钮重试。")' in notice,
    "guides_followed_empty_home_to_search": 'return L("暂无专辑\\n前往搜索页，发现并关注更多歌手。")' in notice,
    "keeps_no_follow_message_separate": 'return L("还没有关注歌手\\n前往专辑页，点击「更多」关注歌手。")' in notice,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: an empty followed-artists home guides the user to search for more artists.")
