#!/usr/bin/env python3
"""Run the production DetailCloseRouting matrix on macOS. No app/simulator."""
from pathlib import Path
import subprocess, tempfile
root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
detail = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
state = source.split("// BEGIN DETAIL CLOSE ROUTING\n", 1)[1].split("// END DETAIL CLOSE ROUTING", 1)[0]
assert "allowsSheetPullDismiss: zm.sheetEntry" in source
assert "isHomeSurface(" in source
assert ".interactiveDismissDisabled(true)" in source
assert "if zm.barOut == 0 || tries >= 45" in source
assert "SheetBarWindow.hide()" in source
assert "demoteSheetForShrink()" in source
assert "canShrinkToOrigin: zm.fromFavorites" not in source
assert "let closeStyle = DetailCloseRouting.style(reason: reason, paged: zm.detailPaged, alreadySheet: zm.sheetEntry)" in source
assert "if alreadySheet || reason == .gesture { return .slide }" in source
assert "zm.sheetEntry = true" in source.split("if zm.fromFavorites", 1)[1]
chrome = source.split("private func attachSlideChrome()", 1)[1].split("private func dismissDrag(", 1)[0]
# 402: do not un-hide the source tile mid-flight from attachSlideChrome
assert "zm.extTileHideArmed = false" not in chrome
slide = source.split("private func promoteToSheetThenClose()", 1)[1].split("private func beginCloseFlight()", 1)[0]
assert "attachSlideChrome()" in slide
assert "zm.sheetEntry = true" in slide
assert "beginCloseFlight()" in slide
assert "if closeStyle == .slide && !zm.sheetEntry" in source
assert "promoteToSheetThenClose()" in source.split("if closeStyle == .slide && !zm.sheetEntry", 1)[1].split("if pull > 0.01", 1)[0]
assert "close(haptic: true, reason: .button)" in source
assert ".simultaneousGesture(coverPull, including: allowsSheetPullDismiss && !closing ? .all : .none)" in detail
assert "&& v.startLocation.x > Self.edgeZone && allowsSheetPullDismiss" in detail
assert "&& landed && !closing && !lyricsSideUp" in detail
assert "coverPullEligibility.accepts(allowed)" in detail
assert ".simultaneousGesture(edgeDismiss" not in detail
assert "lockedTitle: zm.closeBarLockedTitle, lockedArtist: zm.closeBarLockedArtist" in source
assert "Leave extPushP / opacity at rest" in source
assert "shouldHidePrimaryMiniBar" in source
assert "private var shouldHidePrimaryMiniBar: Bool { false }" in source
assert "if zm.sheetEntry && showMini" not in source
assert "let favEarly" not in source
assert "favoritesCloseBarCopy" not in source
header = detail.split("private var header: some View", 1)[1].split("private var discSpinning", 1)[0]
assert "var onLyricsClose: () -> Void = {}" in detail
assert "if lyricsMode || flip >= 90 { onLyricsClose() } else { onClose() }" in header
assert "onLyricsClose: { closeLyricsDirectly(haptic: true) }" in source
# A tap on the parked case straightens it first. Do not wait for spring removal before turning.
park = detail.split("enum LyricsCoverPark {", 1)[1].split("struct JewelCaseHitShape", 1)[0]
assert "static let park = Animation.spring(duration: 0.34, bounce: 0.06)" in park
assert "static let unparkDuration: Double = 0.32" in park
assert "active ? LyricsCoverPark.park : LyricsCoverPark.unpark" in park
assert "withAnimation(LyricsCoverPark.park) { lyricsParked = true }" in source
assert "let expected = reduce ? 0.2 : LyricsCoverPark.unparkDuration" in source
return_path = source.split("private func returnFromLyrics()", 1)[1].split("private func playOpenedCase", 1)[0]
assert "completionCriteria: .logicallyComplete) { lyricsParked = false }" in source
assert return_path.index("await unparkLyricsCover()") < return_path.index("token == openToken") < return_path.index("await turnCase(to: 0")
assert "Task.sleep" not in return_path.split("await turnCase(to: 0", 1)[0]
assert "completionCriteria: .logicallyComplete) { flip = angle }" in source
handoff = source.split("await turnCase(to: 180,", 1)[1].split("withAnimation(LyricsCoverPark.park)", 1)[0]
assert handoff.count("FrameRamp.nextFrame") == 1
assert handoff.index("flipBusy = false") < handoff.index("FrameRamp.nextFrame")
direct_lyrics_close = source.split("private func closeLyricsDirectly", 1)[1].split("private func close(haptic:", 1)[0]
assert "prepareLyricsThenClose" not in direct_lyrics_close
assert "beginCloseFlight()" in direct_lyrics_close
assert "lyricsMode = false" in direct_lyrics_close
assert "lyricsParked = false" in direct_lyrics_close
assert "flip = 0" in direct_lyrics_close
assert "zm.mergeHold = false" in direct_lyrics_close
regular_close = source.split("private func close(haptic:", 1)[1].split("// MARK: - t131u", 1)[0]
assert "prepareLyricsThenClose(haptic: haptic)" in regular_close
flight_bar = source.split("private func beginCloseFlight()", 1)[1]
assert "if showMini {" in flight_bar
assert "SheetBarWindow.hide()" in flight_bar
assert "if showMini && !reduceMotion && zm.barOut != 0" in flight_bar
assert "zm.barCopyHold = false" in flight_bar
flight = source.split("private func beginCloseFlight()", 1)[1]
# The 收藏 stay-at-rest block must pin extPushP to 0, never 1
rest = flight.split("if zm.fromFavorites {", 1)[1].split("Motion.setFlight", 1)[0]
assert "zm.extPushP = 0" in rest
assert "zm.extPushP = 1" not in rest
# 394: first tap pulls; second tap on the pulled case opens the mini-bar sheet
assert "two taps. First pull only" in source
assert "if displayedPulled == c.id" in source
assert "assignPulled(c.id, animated: true)" in source
favorite_tap = source.split("private func tap(_ c: MusicCollection)", 1)[1].split("private func putBack()", 1)[0]
assert favorite_tap.count("OpenHaptic.fire()") == 1
assert favorite_tap.index("onOpen(c)") < favorite_tap.index("OpenHaptic.fire()") < favorite_tap.index("assignPulled(c.id")
assert "every 收藏 tap opens the sheet" not in source
assert "openAsSheet(c, startPlayback: true)" in source
assert "openAsSheet(c, startPlayback: false)" in source
# no favorites-only delayed present
assert "zm.fromFavorites, zm.sheetEntry" not in source.split("private func open()", 1)[1].split("private func commitPresentedOpen", 1)[0]
assert "!zm.fromFavorites && !zm.sheetEntry" in source or "!zm.fromFavorites, !zm.sheetEntry" in source
assert "commitPresentedOpen(token:" in source
assert "favoritesPulledID" in source
# 393: album / CD taps autoplay again (openAt / grid no longer pass startPlayback: false)
open_at = source.split("case .openAt(let c, let rect):", 1)[1].split("case .play(", 1)[0]
assert "openCollection(c, startPlayback: false)" not in open_at
assert "openCollection(c)" in open_at
assert "openCollection(collection, startPlayback: false)" not in source
assert "if landed || !presented || closing { return }" not in source
assert "if landed || closing { return }" in source
content = (root / "Side.A/Side.A/ContentView.swift").read_text()
assert "zm.tab = .library" not in content.split("private struct FavoritesHost", 1)[1].split("struct SimplePage", 1)[0]
assert "kind: .openAt(c, r)" in content.split("private struct FavoritesHost", 1)[1]
harness = r"""
func check(_ b: @autoclosure () -> Bool, _ name: String) { if !b() { fatalError(name) } }
typealias R = DetailCloseReason
func s(_ reason: R, paged: Bool, sheet: Bool = false, origin: Bool = false) -> DetailCloseStyle {
    DetailCloseRouting.style(reason: reason, paged: paged, alreadySheet: sheet, canShrinkToOrigin: origin)
}
check(s(.button, paged:false) == .shrink, "home/搜索 button shrinks when still on the opened CD")
check(s(.button, paged:true) == .shrink, "home/搜索 button still shrinks after paging")
check(s(.button, paged:false, sheet:true) == .slide, "mini sheet button slides")
check(s(.button, paged:false, sheet:true, origin:true) == .slide, "收藏 sheet button slides like the mini-bar; no shrink to the CD")
check(s(.button, paged:true, sheet:true, origin:true) == .slide, "收藏 sheet button slides after paging")
check(s(.gesture, paged:false) == .slide, "a lyrics blank-area pull continues down from a zoom detail")
check(s(.gesture, paged:true) == .slide, "a downward pull continues down after paging")
func home(_ fav: Bool, mini: Bool, sheet: Bool, origin: Bool, crate: Bool) -> Bool {
    DetailCloseRouting.isHomeSurface(fromFavorites: fav, openFromMini: mini, sheetEntry: sheet, hasExternalOrigin: origin, homeCrateEntry: crate)
}
check(home(false, mini:false, sheet:false, origin:true, crate:true), "关注 crate openAt still counts as home")
check(home(false, mini:false, sheet:false, origin:false, crate:false), "关注 residual grid with no origin")
check(!home(false, mini:false, sheet:false, origin:true, crate:false), "搜索 tile zoom is not home")
check(!home(true, mini:false, sheet:false, origin:true, crate:false), "收藏 is not home")
check(!home(false, mini:true, sheet:false, origin:false, crate:false), "mini is not home")
check(!home(false, mini:false, sheet:true, origin:false, crate:false), "sheet is not home")
print("PASS: button-only close, home/search shrink even after paging, 收藏 and mini sheet slide, no 收藏 shrink")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-close-route-", dir=Path.home()) as tmp:
    swift = Path(tmp) / "main.swift"
    swift.write_text(state + harness)
    subprocess.run(["xcrun", "swift", str(swift)], check=True)
