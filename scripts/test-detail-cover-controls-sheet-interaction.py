#!/usr/bin/env python3
"""Check the album controls across sheet and zoom entries, including the Duo lyrics rail."""
from pathlib import Path
from runpy import run_path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
block = run_path(str(Path(__file__).with_name("check-crate-motion.py")))["block"]
controls = block(source, "private var albumActions: some View")
icon = block(source, "private func albumActionIcon(")
play = block(controls, "if chromeLive, collection != nil {")
follow = block(controls, "if chromeLive, let fc = followTarget {")
no_artist = block(controls, "else if chromeLive && splitDetail {")
favorite = block(controls, "if chromeLive, let collection = actionCollection {")
more = block(controls, "if chromeLive, let collection {")
panel = block(source, "panelLayout {")
rail = block(source, "if (splitDetail || duoOuterDetail) && chromeLive {")
cover, tracks = panel.split("if collection != nil {", 1)
play_readiness = "!closing && !swipeBusy && !lyricsMode && coverControlsReady"

checks = {
    "stacked_actions_only_anchor_to_cover":
        cover.count("albumActions") == 1 and cover.index("if !splitDetail {") < cover.index("albumActions")
        < cover.index("CaseOrSleeveAnchor("),
    "wide_actions_only_appear_once_outside_tracks":
        "albumActions" not in tracks and rail.count("albumActions") == 1
        and ".modifier(SideToolPlacement(edge: .trailing))" in rail,
    "wide_actions_group_four_glass_controls_on_the_right":
        "if !splitDetail { Spacer(minLength: 0) }" in " ".join(controls.split())
        and controls.index(play) < controls.index(follow) < controls.index(favorite) < controls.index(more)
        and "DetailPlaybackGlassButton(" in play and "iconOnly: splitDetail" in play
        and "albumActionIcon(" in follow and "albumActionIcon(" in favorite
        and "GlassCircleButton(" in block(icon, "if splitDetail {")
        and "GlassCircleMenu(" in block(more, "if splitDetail {"),
    "stacked_icons_keep_plain_buttons_and_menu":
        "Button(action: action)" in block(icon, "else {")
        and "Menu { detailMenu(collection) }" in block(more, "else {"),
    "wide_follow_slot_is_disabled_without_an_artist":
        'GlassCircleButton(systemImage: "plus"' in no_artist and ".disabled(true)" in no_artist,
    "wide_follow_slot_fits_the_side_tool_without_clipping":
        ".frame(width: shown ? (splitDetail ? DS.sideToolSize : DS.barButtonSize) : 0, alignment: .trailing)" in " ".join(follow.split()),
    "wide_case_reserves_no_action_height": "controlsBottom" not in source,
    "sheet_controls_do_not_wait_for_zoom_chrome": "private var coverControlsReady: Bool { sheetShow || chromeIn > 0.5 }" in source,
    "lyrics_keep_the_three_lower_actions_only_in_split_view":
        "let showActions = splitDetail || !lyricsMode" in controls
        and "let actionOpacity = !showActions || closing ? 0 : (sheetShow ? 1 : min(chromeIn, followAlpha))" in controls
        and "let actionsEnabled = showActions && !closing && !swipeBusy && coverControlsReady" in controls,
    "lyrics_hide_play_without_removing_its_slot_or_the_rail":
        "lyricsMode" not in rail
        and "return layout { if chromeLive, collection != nil {" in " ".join(controls.split())
        and ".opacity(lyricsMode || closing ? 0 :" in play
        and ".accessibilityHidden(lyricsMode)" in play,
    "play_control_intercepts_pending_taps_when_visible":
        f".allowsHitTesting((canPlay || autoplayPending) && {play_readiness})" in play
        and "let disabled = autoplayPending || feedback.target != nil" in source,
    "follow_control_respects_visibility_and_shared_readiness":
        ".opacity(shown ? actionOpacity : 0)" in follow
        and ".allowsHitTesting(shown && actionsEnabled)" in follow
        and ".accessibilityHidden(!shown || !showActions)" in follow,
    "disabled_follow_placeholder_keeps_its_position_in_lyrics":
        ".opacity(actionOpacity)" in no_artist and ".accessibilityHidden(!showActions)" in no_artist,
    "favorite_and_more_remain_interactive_and_accessible_in_split_lyrics":
        all(".opacity(actionOpacity)" in item and ".allowsHitTesting(actionsEnabled)" in item
            and ".accessibilityHidden(!showActions)" in item for item in (favorite, more)),
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: sheet and zoom controls retain their tap gates. Split lyrics keep the lower three actions in place and hide play.")
