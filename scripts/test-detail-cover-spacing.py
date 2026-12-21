#!/usr/bin/env python3
"""Keep detail CD chrome aligned to the approved spacing values."""
from pathlib import Path
from runpy import run_path
import sys


root = Path(__file__).resolve().parents[1] / "Side.A/Side.A"
source = (root / "Views/AlbumDetailView.swift").read_text()
library = (root / "Views/LibraryView.swift").read_text()
home = (root / "Views/HomeCrateStackView.swift").read_text()
tokens = (root / "DesignTokens.swift").read_text()
block = run_path(str(Path(__file__).with_name("check-crate-motion.py")))["block"]
panel = block(source, "panelLayout {")
artwork, tracks = panel.split(".modifier(DetailArtworkColumn(", 1)
rail = block(source, "if (splitDetail || duoOuterDetail) && chromeLive {")
actions = block(source, "private var albumActions:")
home_tools = block(library, "private func sideTools(on")
placement = block(tokens, "struct SideToolPlacement:")
header = source.split("if chromeLive { header }", 1)[1].split('DetailPullGeometryProbe(label: "header")', 1)[0]
heading = block(source, "private var header: some View")
home_heading = block(home, "struct HomeCrateTitles:")
case_scale = block(source, "private var detailCaseScale:")

checks = {
    "header_keeps_32pt_on_phone_and_can_grow_above_home_tab_height_on_duo":
        ".frame(height: bars.width == nil ? 32 : nil)" in header
        and ".frame(minHeight: bars.width == nil ? nil : DS.barButtonSize)" in header
        and ".fixedSize(horizontal: false, vertical: true)" in header,
    "duo_heading_matches_home_title_artist_and_spacing":
        ".sideATextStyle(.title3, weight: .semibold)" in home_heading
        and ".sideATextStyle(.footnote)" in home_heading
        and "VStack(spacing: DS.albumHeadingGap)" in home_heading
        and "innerTitle = SideATextFont(.title3, weight: .semibold)" in source
        and "innerArtist = SideATextFont(.footnote)" in source
        and "VStack(spacing: bars.width == nil ? 2 : DS.albumHeadingGap)" in heading
        and "font: bars.width == nil ? .system(size: 16, weight: .semibold) : innerTitle.font" in heading
        and "font: bars.width == nil ? .system(size: 12) : innerArtist.font" in heading,
    "sleeve_buttons_inset_32pt": "static let inset: CGFloat = 32" in source,
    "jewel_case_buttons_gap_32pt": "lowestY(pageWidth: artworkPageWidth)" in source
    and "center + (bottom - center) * caseRenderScale.height + 32" in source,
    "duo_case_scale_follows_main_and_adjacent_artwork":
        "guard splitDetail, crateCase else { return crateCase ? bars.detailCaseScale : 1 }" in case_scale
        and "DS.duoLandscapeDetailCaseScale" in case_scale
        and "let scale = detailCaseScale" in block(source, "private var caseRenderScale:")
        and ".scaleEffect(caseRenderScale)" in artwork
        and ".scaleEffect(caseRenderScale)" in block(source, "private var pagerPeeks:"),
    "case_controls_match_drawing": "let width = splitDetail ? pageWidth / 2 : coverColumnWidth" in source
    and "crateCase ? bars.casePageWidth(width) : width" in source
    and "CaseOrSleeveAnchor(caseMode: crateCase, pageWidth: coverColumnWidth, caseControlsY: caseControlsY" in source
    and "y: caseControlsY)" in source,
    "standard_track_header_insets": "guard crateCase, bars.width != nil else { return crateCase ? 64 : 40 }" in source,
    "portrait_track_header_clears_controls": "caseControlsY + DS.barButtonSize" in source
    and "max(64, ceil(buttonBottom + 24 - DS.sleeve))" in source,
    "landscape_tracks_have_their_own_column": "splitDetail ? AnyLayout(HStackLayout(spacing: 0))" in source
    and "if splitDetail { return DS.contentInset }" in source
    and "DetailArtworkColumn(width: splitDetail ? coverColumnWidth : nil" in source,
    "landscape_actions_move_out_of_the_song_list_into_the_overlay":
        "if !splitDetail { albumActions .modifier(CaseOrSleeveAnchor" in " ".join(artwork.split())
        and "realTrackTable" in tracks and "albumActions" not in tracks
        and "sideCollapseButton" in rail and "albumActions" in rail,
    "landscape_actions_share_the_home_settings_placement":
        ".modifier(SideToolPlacement(edge: .trailing))" in rail
        and ".modifier(SideToolPlacement(edge: edge))" in home_tools
        and 'GlassCircleButton(systemImage: "gearshape"' in home_tools,
    "landscape_actions_stack_with_home_spacing_and_keep_portrait_row":
        "VStack(spacing: DS.sideToolGap)" in home_tools
        and "splitDetail ? AnyLayout(VStackLayout(spacing: DS.sideToolGap)) : AnyLayout(HStackLayout(spacing: 0))" in " ".join(actions.split()),
    "side_tools_match_design_tokens":
        "static let sideToolSize: CGFloat = 54" in tokens
        and "static let sideToolGap: CGFloat = 8" in tokens
        and "static let contentInset: CGFloat = 22" in tokens
        and r".environment(\.glassCircleSize, DS.sideToolSize)" in placement
        and ".padding(.bottom, DS.contentInset)" in placement
        and ".padding(edge == .trailing ? .trailing : .leading, DS.contentInset)" in placement
        and "alignment: edge == .trailing ? .bottomTrailing : .bottomLeading" in placement,
    "swiping_and_lyrics_stay_on_their_side": source.count("let w = coverColumnWidth > 0 ? coverColumnWidth") == 2
    and "let out = -CGFloat(dir) * (coverColumnWidth + 40)" in source
    and "LyricsCoverPark.Effect(active: lyricsParked && !splitDetail" in source,
    "landscape_and_outer_collapse_use_the_status_rail": "if (splitDetail || duoOuterDetail) && chromeLive" in source
    and 'GlassCircleButton(systemImage: "chevron.down"' in source
    and "ink: chromeIconInk, action: collapseDetail" in source
    and "Button(action: collapseDetail)" in source,
    "track_tables_share_conditional_top_inset": source.count(".padding(.top, trackTableTopInset)") == 2,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: detail CD, controls, and track-header spacing match the approved layout.")
