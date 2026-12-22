#!/usr/bin/env python3
"""Exercise wall geometry, prefetch, entrance timing and wall/Favorites haptics."""
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/HomeCrateStackView.swift").read_text()
layout = "import Foundation\nimport CoreGraphics\n" + source[source.index("enum CoverWallDensity:"):source.index("struct HomeCoverWall: View")]
gates = source[source.index("private struct WallEntrance"):source.index("private extension WallEntrance")]
wall = source.split("struct HomeCoverWall: View", 1)[1].split("\n}", 1)[0]
assert "size: layout.visible, count: items.count, phase: patternPhase" in wall
assert wall.index("coverPress.begin(slot)") < wall.index("coverPress.release { onOpen(item) }")
assert wall.index(".animationsDisabled()") < wall.index(".scaleEffect(coverPress.target == slot ? Motion.albumPressScale : 1)")
assert "coverPress.cancel()" in wall.split(".onChange(of: moving)", 1)[1].split("onMotion(busy)", 1)[0]
assert "HomeCoverWallBand.extending(groups, near: group)" in wall
assert "HomeCoverWallBand.neighbors(of: firstGroup, count: items.count, density: density," in wall
assert "visibleGroups: visible, forward: viewport.forward" in wall
assert wall.index("guard !Task.isCancelled, !moving") < wall.index("HomeCoverWallBand.extending")
assert ".scrollTargetBehavior(WallCoast(viewport: viewport, visibleHeight: layout.visible.height + crop))" in wall
assert ".id(geometry.size" not in wall and "settledSize" not in wall
canvas = wall.split(".frame(width: width, height: layout.canvas.height)", 1)[1].split(".modifier(CoverWallZoom(", 1)[0]
resize, scale = canvas.split(".scaleEffect(layout.scale, anchor: .topLeading)")
assert ".transaction(value: geometry.size)" in resize and "guard expandedHeaderHeight != nil" in resize
assert "transaction.animation = nil" in resize and "transaction.disablesAnimations = true" in resize
assert ".transaction(" not in scale, "Keep the outer scale in the system rotation animation"
assert "layout.screenScrollY(viewport.scrollY + crop)" in wall and "canvasScrollY * scale" in layout
assert "warmHomeAppleArtwork(nearby" in wall and "density.groupHeight(width: width)" in wall
assert "@State private var patternPhase = Int.random(in: 0..<6)" in wall
assert ".layout(band, count: items.count, density: density, phase: patternPhase)" in wall
assert "items.count < max(2, density.columns)" in wall
assert "HomeCrateCoverSession.shared.source(for: item" in wall and ".id(item.cdContentID)" in wall
assert "refine: large && !moving" in wall and "disablesAnimations = true" in wall
assert "revealPending && isActive && !reduceMotion" in wall
assert "if busy {" in wall and "finishEntrance()" in wall and "let reveal = entrance?.animation(for: slot)" in wall and ".animation(reveal, value: entrance != nil)" in wall
assert "visibleGroups: visibleGroups, viewport: size" in wall and "await plan.reveal(in: $entrance)" in wall
assert "AlbumScrollFeedback.row(" in wall and "width: width, columns: density.columns" in wall
assert "feedback.observe(row: row, scrolling: moving && isActive)" in wall
assert "AlbumScrollMotion(moving: $moving)" in wall
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
assert "expandedHome = expanded" in library and "landscapeHome" not in library
assert "var wallLimit: CoverWallDensity { expandedHome ? .seven : .five }" in library
single = source.split("struct SingleAlbumWall: View", 1)[1].split("\n}", 1)[0]
active = library.split("let active = zm.tab == .library", 1)[1].split("let motion:", 1)[0]
assert "!zm.showSettings" in active and "!zm.inlineSearch" in active
mode = library.split("if wallDensity == .one {", 1)[1].split("} else {", 1)[0]
assert "SingleAlbumWall(" in mode and "onFocus: focusPreviewAlbum" in mode
assert "menuSelection: wallMenuSelection.flatMap" in mode and "$0.session == crateCoverSessionID" in mode
assert "playbackFocusID:" in mode and "playingAlbumID: music.currentQueueAlbumID" in mode
assert ".onChange(of: playbackFocusID) { _, id in followPlayback(id) }" in single
assert "guard !Task.isCancelled, items[index(page)].id == current.id" in single
assert "onPlayedAlbum:" in mode and "nowPlayingCollection = album" in mode
assert ".ignoresSafeArea(.all, edges: .vertical)" in mode, "Cover must extend under both bars and keyboard"
assert "isActive: active" in mode and "covered: zm.showSettings || zm.inlineSearch" in mode
assert ".allowsHitTesting(zm.tab == .library && !zm.inlineSearch && !zm.presented && !zm.showSettings" in library
assert "homeIndex(of: focusCrateID, in: items)" in library and "density.centeredOrigin(" in wall
assert library.count("prepareLayoutSwitch()") == 3 and "wallMenuSelection = nil" in library
assert "size: layout.visible, phase: patternPhase" in wall
assert "density.centerIndex(firstGroup: groups.lowerBound" in wall
assert "ScrollView(.vertical)" in single and ".scrollTargetBehavior(.paging)" in single
assert ".frame(width: size.width, height: size.height)" in single
sleeve = source.split("private struct PrintedSleeve: View", 1)[1].split("\n}", 1)[0]
assert ".scrollDisabled(items.count == 1 || swipe.locksPaging || covered)" in single and "PrintedSleeve(" in single
assert "if centered { centeredPage(position) }" in single
assert ".scrollPosition(id: $scrollTarget, anchor: .top)" in single and ".onGeometryChange(for: Bool.self)" in single
assert "transaction.scrollContentOffsetAdjustmentBehavior = .disabled" in single
assert ".onChange(of: covered) { _, _ in withoutAnimation { scrollProxy.scrollTo(page, anchor: .top) }" in " ".join(single.split()), \
    "Opening and closing search or settings must both restore the same page"
assert "LinearGradient(" not in single + sleeve, "The tracklist sits directly on the album artwork"
assert ".ultraThinMaterial" not in wall and ".mask(LinearGradient" not in wall
assert ".scrollEdgeEffectHidden(zm.tab == .library && !zm.inlineSearch," in library, "Keep the Favorites top edge visible"
assert "for: homeLayout == .wall ? [.top, .bottom] : .top" in library
assert "onPlayedAlbum: onPlayedAlbum" in single and "onOpen(" not in single
assert ".onTapGesture" not in single, "A cover-wide tap would also fire when interacting with lyrics"
assert ".simultaneousGesture(lyricsSwipe(width: size.width))" in single
assert "onFocus(current)" in single and "music.play(" not in single and ".skip(" not in single
assert "feedback.observe(row: position" in single and ".task(id: nearby)" in single
assert "(isActive || covered) && abs(position - page) <= 1 ? pixels : nil" in single
assert "guard isActive else { return [] }" in single, "Retain loaded artwork while pausing neighbor prefetch"
assert "for request in nearby where request.cached == nil" in single and "await request.load()" in single
assert "sleeve: request" in sleeve and "refine: settled" not in sleeve
for view in (single, sleeve):
    assert "SleeveCoverRequest(item, source: source, pixels:" in view
assert "HomeCoverWallBand.extending(" not in single
assert "guard isActive, !moving else { return }" in single and "recenterIfNeeded(scrollProxy)" in single
zoom = source.split("private struct CoverWallZoom: ViewModifier", 1)[1].split("\n}", 1)[0]
for view in [wall, single]:
    assert "CoverWallZoom(" in view and "onPinch: onPinch" in view
assert ".highPriorityGesture(MagnifyGesture(" in zoom and "SpatialEventGesture" not in zoom
assert "frame = start.frame(scale: 1)" in zoom.split("private func begin(at point:", 1)[1].split("private func track(", 1)[0]
assert "begin(at: value.startLocation)" in zoom and zoom.count("track(value.magnification)") == 2
assert "start == nil && density == maximum && value.magnification <= 1" in zoom
assert "current.resume(at: point.y, visible: presentation.frame)" in zoom
assert "viewport.scrollY + crop" in wall and ".padding(.top, -crop)" in wall
tokens = (root / "Side.A/Side.A/DesignTokens.swift").read_text()
assert "static let homeBackground = Color.black" in tokens
backdrop = library.split('private var homeBody: some View', 1)[1].split('libraryScroller(in: viewport)', 1)[0]
assert backdrop.index('if homeLayout == .wall ||') < backdrop.index('DS.homeBackground') < backdrop.index('HomeCrateAurora()')
assert backdrop.index('if zm.homeCratePreview && homeLayout.usesShelf') < backdrop.index('HomeCrateAlbumBackdrop(')
assert ".background(DS.homeBackground)" in wall
assert "CrateChromeLight" not in library and ".environment(\\.colorScheme, .light)" not in library
assert ".background(DS.homeBackground.opacity(zm.tab == .library && homeLayout == .wall" in library
tracking = zoom.split("private func track(", 1)[1].split("private func finish(", 1)[0]
assert "let next = start.frame(scale: scale)" in tracking and "frame = next" in tracking
assert "start.opensPage(at: next.width)" in tracking and "settle(start, to: page)" in tracking
assert "alreadyOpen: true" in tracking and "if !expandingPage { apply(pinch) }" in zoom
assert "Motion.wallPageZoom" in zoom and "if settling == nil { apply(start.landing(for: frame)) }" in zoom
assert "start?.viewport == size" in zoom and "guard settling == token" in zoom
assert "start.landing(for: frame)" in zoom and "ZoomLayers" not in source
settle = zoom.split("private func settle(", 1)[1].split("private func apply(", 1)[0]
assert "let targetLanding = pinch?.density == .one ? nil : pinch?.density" in settle
assert settle.index("pinPlane(for: pinch") < settle.index("landing = targetLanding")
assert "landing = pinch?.density" not in tracking
assert ".transaction(value: size)" in zoom
assert "WallPageTitle" not in source and "HomeCrateTitles(" not in zoom + single + sleeve
assert "Text(item.title)" not in sleeve and "Text(item.artist)" not in sleeve
assert "bars.width == nil ? nil : DS.barButtonSize + tabTop" in library
assert "onPinch(pinch)" in zoom and "reduceMotion" in zoom
assert "density != .random" in zoom and "including: enabled ? .all : .subviews" in zoom
assert "nearby.map { item(at: $0, origin: origin) }" in wall and "onFocus(item(at: index, origin: origin))" in wall
resize = library.split("let resize: (CoverWallPinch) -> Void", 1)[1].split("Group {", 1)[0]
assert "savedWallDensity = pinch.density" in resize and "wallRevealPending = false" in resize
assert resize.index("savedWallDensity = pinch.density") < resize.index("completeWallPinch(from: source, to: pinch.density)")
assert "focusPreviewAlbum(crateItems[pinch.focus])" in resize
assert "placement == nil || viewport.hasScrolled" in wall and "viewport.hasScrolled = true" in wall
assert "openFromCrate" not in resize and "play(" not in resize
pager_methods = single[single.index("private var start:"):single.index("var body: some View")].replace("private ", "")
favorites = library.split("struct CascadeView<Menu: View>: View {", 1)[1].split("\n}", 1)[0]
assert "@State private var scrollFeedback = AlbumScrollFeedback()" in favorites
assert "AlbumScrollMotion(moving: $scrolling" in favorites
assert "let offset = firstY - proxy.frame(in: .scrollView).minY" in favorites
assert "let travel = proxy.size.height - (lastY - firstY)" in favorites
assert "AlbumScrollFeedback.favoriteSlots(offset: offset, travel: travel, step: S, count: rowItems.count)" in " ".join(favorites.split())
# Run the actual Favorites action so a missing guard at its call site fails the test.
action = favorites.split("AlbumScrollFeedback.favoriteSlots(", 1)[1].split("} action: { slots in", 1)[1].split("\n                }", 1)[0]
assert "scrollFeedback.observeFavorite(slots, scrolling: browsing)" in action
slot = next(line.strip() for line in wall.splitlines() if "let slot =" in line).replace("items.count", "count")
artwork = source.split("private struct WallArtwork: View", 1)[1].split("\n}", 1)[0]
assert "ArtworkCache.homeCrateCoverPixelSize" in artwork and "source.cachedArtwork(for: item)" in artwork
assert "ShownCover.image(" in artwork and ".animation(" not in artwork
assert "let full = WallImages.pausesRefinement ? nil : sleeve?.cached" in artwork
assert "_bitmap = State(initialValue: full)" in artwork and "_preview = State(initialValue: needsPreview ? nil : warm)" in artwork
preview_state = artwork.split("_bitmap = State(initialValue: full)", 1)[1].split("_preview = State(", 1)[0]
preview_state = "let needsPreview =" + preview_state.split("let needsPreview =", 1)[1]
warm, miss = artwork.split("if let image = bitmap ?? preview ?? ", 1)[1].split("} else {", 1)
assert "sleeve?.cached" in warm, "Reused pages need their warm full-size cover before the task restarts"
assert ".task(" not in warm and "guard bitmap == nil" in warm and "ShownCover.note(" in warm
assert miss.index("Self.cachedPreview(") < miss.index(".task(id: moving)") < miss.index("homeCrateImage(")
assert "guard let loaded, !Task.isCancelled, bitmap == nil" in miss
assert "wallThumbnail(for: url)" in miss and "Color.black" not in miss
assert "?? DS.homeBackground" in miss
assert "if moving, ArtworkCache.shared.wallThumbnail(for: url) != nil" in miss
preview_check = miss[miss.index("var loaded = cached"):miss.index("if loaded == nil, case let .apple")]
assert "shortEdge(loaded) >= SleeveCoverRequest.shortEdge(cached)" in miss
assert "source == .local ? side : side * scale" in wall
body = artwork.split("var body: some View {", 1)[1].split("@ViewBuilder private var cover:", 1)[0]
page_load, grid_load = body.split("\n        } else {", 1)
assert "if sleeve != nil || onCover != nil" in page_load, "Leaving the prefetch window must not remove a single page's mounted image"
assert page_load.index(".task(id: sleeve)") < page_load.index("guard let sleeve else { return }") < page_load.index("await sleeve.load()")
assert page_load.index("await sleeve.load()") < page_load.index("while WallImages.pausesRefinement") < page_load.index("bitmap = image")
assert ".milliseconds(180)" not in page_load and ".contentTransition(.opacity)" in page_load
assert "shortEdge(image) > SleeveCoverRequest.shortEdge(old)" in page_load and "guard !Task.isCancelled" in page_load
assert ".onDisappear { bitmap = nil; preview = nil }" in page_load
request, upgrade = grid_load.split("cover.task(id: request)")
assert "if " not in request, \
    "Crossing the preview resolution must not replace a mounted Apple cover"
request_expression = request.split("let request = ", 1)[1].splitlines()[0]
cache = (root / "Side.A/Side.A/AppleMusicViews.swift").read_text()
preview_pixels = int(cache.split("static let homeCrateCoverPixelSize = ", 1)[1].splitlines()[0])
full_pixels = int(cache.split("static let persistedMaximumPixel = ", 1)[1].splitlines()[0])
resolution = source.split("private struct SleeveCoverRequest:", 1)[1].split("static func resolution", 1)[1].split("\n    }", 1)[0]
assert "shortEdge(bitmap ?? preview) < target" in upgrade
assert "SleeveCoverRequest(item, source: source, pixels: target)" in upgrade
assert upgrade.index("guard let target = request") < upgrade.index("Task.sleep") < upgrade.index("await larger.load()")
assert upgrade.index("while WallImages.pausesRefinement") < upgrade.index("shortEdge(image) >") < upgrade.index("bitmap = image")
assert upgrade.index("!Task.isCancelled") < upgrade.index("bitmap = image")
zoom_cells = source.split("private struct ZoomCover: View", 1)[1].split("\n}", 1)[0]
assert "NSMapTable<NSString, UIImage>.strongToWeakObjects()" in source
assert "WallImages.note(image, id: item.cdContentID, in: sessionID)" in warm
assert "WallImages.pin(cached, id: item.cdContentID, in: sessionID)" in zoom_cells
assert "pinned[key] ?? mounted.object(forKey: key as NSString)" in source
assert artwork.index("WallImages.image(item.cdContentID, in: sessionID)") < artwork.index("source.cachedArtwork(for: item)")
assert zoom_cells.index("WallImages.image(item.cdContentID, in: sessionID)") < zoom_cells.index("Image(uiImage: cached)")
assert zoom_cells.index("Image(uiImage: cached)") < zoom_cells.index("WallArtwork.cachedPreview(") < zoom_cells.index("WallArtwork(")

# Record animation arguments and selection events without real-time sleeps or device haptics.
support = r"""
// Reconstruct each screen rectangle from the same tile offsets used by SwiftUI.
extension CoverWallPinch {
    func tiles(in frame: CGRect, landing: CoverWallDensity? = nil)
        -> [(id: Tile.ID, index: Int, alternate: Int?, frame: CGRect)] {
        tiles(in: window(in: frame, landing: landing)).map { tile in
            let offset = tile.offset(side: frame.width)
            return (tile.id, tile.index, tile.alternate, frame.offsetBy(dx: offset.width, dy: offset.height))
        }
    }
}
struct Animation {
    let duration: Double
    var start = 0.0
    static func easeOut(duration: Double) -> Animation { Animation(duration: duration) }
    func delay(_ value: Double) -> Animation { Animation(duration: duration, start: value) }
}
typealias CFTimeInterval = Double
var now = 1.0
@MainActor func CACurrentMediaTime() -> Double { now }
@MainActor class UISelectionFeedbackGenerator {
    static var count = 0
    func selectionChanged() { Self.count += 1 }
    func prepare() {}
}
"""
checks = r"""
private typealias Band = HomeCoverWallBand
func withoutAnimation(_ changes: () -> Void) { changes() }
final class ScrollViewProxy {
    enum Anchor { case center }
    var jumps = 0
    func scrollTo(_ page: Int, anchor: Anchor) {
        precondition(page == 0 && anchor == .center)
        jumps += 1
    }
}
final class Pager {
    struct Item { let id: String }
    var items = ["A", "B", "C"].map { Item(id: $0) }
    var page = 0
    var scrollTarget: Int?
    var origin: Int?
    var reachedFirstPage = false
    var menuSelection: Int?
    var focusID: String? = "B"
    var playbackFocusID: String?
    var gridReturn: Item?
    var moving = false, lyricsMounted = false, isActive = true
    struct Swipe { var hasTouch = false }
    var swipe = Swipe()
    func onFocus(_ item: Item) { focusID = item.id }
    var visibleID: String { items[index(page)].id }
    """ + pager_methods + r"""
}
let landing = Pager()
landing.menuSelection = 2
precondition(landing.visibleID == "C", "Use the menu target even if an outgoing view reports a stale focus")
landing.playbackFocusID = "C"
landing.gridReturn = .init(id: "A")
precondition(landing.visibleID == "A", "A pinch still lands on the selected tile")
landing.gridReturn = nil
landing.menuSelection = nil
precondition(landing.visibleID == "C", "Already-playing music owns a fresh single page")
landing.origin = landing.start
landing.centeredPage(-64)
precondition(landing.page == 0 && landing.visibleID == "C", "The initial buffer must not report a false selection")
landing.centeredPage(0)
landing.centeredPage(1)
precondition(landing.visibleID == "A", "Browsing must move freely away from the playing album")
landing.page = -5
landing.isActive = false
landing.centeredPage(-4)
precondition(landing.page == -5, "Keyboard layout must not select the neighboring page")
landing.followPlayback("B")
precondition(landing.visibleID == "B" && landing.focusID == "B" && landing.page == -5,
             "External playback rebases a mounted wall even while another tab covers it")
landing.focusID = "A"
landing.keepSelection()
precondition(landing.visibleID == "A", "Explicitly paging a mini-player sheet still wins on return")
landing.isActive = true
landing.followPlayback("C")
precondition(landing.visibleID == "C", "A new album can arrive with the same page number")
landing.followPlayback(nil)
landing.followPlayback("missing")
landing.moving = true
landing.followPlayback("A")
landing.moving = false
landing.lyricsMounted = true
landing.followPlayback("B")
precondition(landing.visibleID == "C", "Pausing, missing albums, manual swipes and lyrics cannot steal the page")
let pager = Pager()
pager.origin = pager.start
precondition(pager.index(0) == 1)
for p in -500...500 {
    precondition(pager.index(p) == (p + 502) % 3)
}
for count in [2, 3, 7, 48, 175, 5000] {
    let loop = Pager()
    let scrollProxy = ScrollViewProxy()
    loop.items = (0..<count).map { .init(id: String($0)) }
    loop.origin = 0
    var total = 0, resets = 0
    for step in [-1, 1, 1, -1] {
        for _ in 0..<512 {
            total += step
            loop.page += step
            loop.scrollTarget = loop.page
            let expected = ((total % count) + count) % count
            precondition(loop.index(loop.page) == expected)
            let neighbors = Set([(expected + 1) % count, (expected + count - 1) % count])
            precondition(Set(loop.neighborSlots) == neighbors && loop.neighborSlots.count == neighbors.count)
            loop.recenterIfNeeded(scrollProxy)
            precondition(loop.index(loop.page) == expected && loop.scrollTarget == loop.page,
                         "Recentering must not change the visible album")
            if loop.page == 0 { resets += 1 }
        }
    }
    precondition(resets > 4 && scrollProxy.jumps > 4 && loop.index(loop.page) == 0)
}
pager.page = -2
pager.focusID = "C"
pager.items.insert(.init(id: "D"), at: 0)
pager.keepSelection()
precondition(pager.items[pager.index(-2)].id == "C", "Refresh must preserve the visible album")
precondition(pager.items[pager.index(-1)].id == "D", "The last album wraps to the first")
pager.items = [.init(id: "D")]
pager.keepSelection()
precondition(pager.index(-2) == 0 && pager.index(0) == 0 && pager.neighborSlots.isEmpty)
// Map actual cover widths to the closest supported level, in either direction.
func pinch(_ source: CoverWallDensity, _ scale: CGFloat, _ point: CGPoint = CGPoint(x: 84, y: 390),
           count: Int = 51, first: Int = 0, offset: CGFloat = 0,
           size: CGSize = CGSize(width: 402, height: 874), maximum: CoverWallDensity = .five) -> CoverWallPinch? {
    guard let gesture = CoverWallPinch(from: source, at: point, size: size, count: count,
                                      first: first, scrollY: offset, maximum: maximum) else { return nil }
    return gesture.landing(for: gesture.frame(scale: scale))
}
func checkZoom(_ zoom: CoverWallPinch, at point: CGPoint) {
    let opensPage = zoom.source == .three && zoom.density == .one
    let point = opensPage ? point : CGPoint(x: zoom.viewport.width / 2, y: point.y)
    for rect in [zoom.fromFrame, zoom.toFrame] {
        if !opensPage { precondition(abs(rect.midX - point.x) < 0.001) }
        let matches = zoom.tiles(in: rect).filter { $0.frame.contains(point) }
        precondition(matches.count == 1 && matches.first?.index == zoom.focus)
    }
}
func continued(_ zoom: CoverWallPinch, _ scale: CGFloat, _ point: CGPoint,
               count: Int, maximum: CoverWallDensity = .five) -> CoverWallPinch {
    let offset = zoom.topCrop * zoom.viewport.width / CGFloat(zoom.density.columns)
    return pinch(zoom.density, scale, point, count: count, first: zoom.origin, offset: offset,
                 size: zoom.viewport, maximum: maximum)!
}
func near(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.minX - b.minX) < 0.001 && abs(a.minY - b.minY) < 0.001 && abs(a.width - b.width) < 0.001
}
let levels = CoverWallDensity.fixed(upTo: .seven)
let upright = CGSize(width: 669, height: 951)
let sideways = CGSize(width: 951, height: 669)
let portraitWall = CoverWallViewport(size: upright, expanded: true)
let landscapeWall = CoverWallViewport(size: sideways, expanded: true)
enum ArtworkCache {
    static let homeCrateCoverPixelSize = """ + str(preview_pixels) + r"""
    static let persistedMaximumPixel = """ + str(full_pixels) + r"""
}
// Run the mounted tile's cache decisions with the short edge in pixels.
enum Source { case apple, official, local, placeholder }
enum SleeveCoverRequest { static func shortEdge(_ edge: Int?) -> Int { edge ?? 0 } }
func requestsPreview(_ source: Source, _ edge: Int, side: CGFloat, moving: Bool) -> Bool {
    let warm: Int? = edge, cached = warm, scale: CGFloat = 3
    let pixels = ArtworkCache.homeCrateCoverPixelSize
    """ + preview_state + r"""
    guard needsPreview else { return false }
    """ + preview_check.replace("if moving { return }", "if moving { return false }") + r"""
    return loaded == nil
}
for source in [Source.apple, .official] {
    for side in [CGFloat(134), 268] {
        for edge in [64, 96, 192] {
            precondition(!requestsPreview(source, edge, side: side, moving: true))
            precondition(requestsPreview(source, edge, side: side, moving: false))
        }
        precondition(!requestsPreview(source, 448, side: side, moving: false))
    }
}
precondition(!requestsPreview(.local, 64, side: 134, moving: false))
func resolution""" + resolution + r"""
}
precondition(resolution(CGSize(width: 402, height: 874), scale: 3) == 1536)
precondition(resolution(CGSize(width: 720, height: 375), scale: 2) == 1440)
precondition(resolution(CGSize(width: 375, height: 720), scale: 2) == 1440)
func refinement(_ grid: CoverWallViewport, refine: Bool) -> Int? {
    let target = Int((grid.canvas.width / 5 * grid.scale * 3).rounded(.up))
    return """ + request_expression + r"""
}
for wall in [portraitWall, landscapeWall, portraitWall] {
    precondition(refinement(wall, refine: false) == nil)
}
precondition(refinement(portraitWall, refine: true) == nil)
precondition(refinement(landscapeWall, refine: true) == 571)
precondition(portraitWall.canvas == landscapeWall.canvas && portraitWall.scale == 1)
precondition(CoverWallViewport(size: sideways, expanded: false).scale == 1)
precondition(CoverWallViewport(size: .zero, expanded: true).scale == 1)
for (size, grid) in [(upright, portraitWall), (sideways, landscapeWall)] {
    precondition(abs(grid.visible.height * grid.scale - size.height) < 0.001)
    precondition(abs(grid.canvas.width * grid.scale - size.width) < 0.001)
    for level in levels.dropFirst() {
        let pitch = grid.canvas.width / CGFloat(level.columns)
        // Start between rows, well away from the scroll origin. The same
        // cover must remain under a pinch at the same fraction of a tile.
        let offset = (96 * 3 + 1.375) * pitch * grid.scale
        let point = CGPoint(x: size.width / 2, y: 0.4 * pitch * grid.scale)
        let zoom = CoverWallPinch(from: level, at: point, size: size, count: 175,
                                  first: -96 * level.slotsPerGroup, scrollY: offset, maximum: .seven)!
        precondition(zoom.focus == level.columns + level.columns / 2)
    }
}
precondition(levels.map(\.columns) == [1, 3, 5, 7])
precondition(CoverWallDensity.fixed(upTo: .five).map(\.columns) == [1, 3, 5])
for saved in CoverWallDensity.allCases {
    precondition(CoverWallDensity(rawValue: saved.rawValue) == saved)
    precondition(saved.limited(to: .five) == (saved.columns > 5 ? .five : saved))
    precondition(saved.limited(to: .seven) == saved)
}
precondition(CoverWallDensity(rawValue:"two") == .three && CoverWallDensity(rawValue:"four") == .five)
let legacyNine = CoverWallDensity(rawValue: "nine")!
precondition(legacyNine == .seven && legacyNine.rawValue == "seven")
precondition(legacyNine.limited(to: .five) == .five && legacyNine.limited(to: .seven) == .seven)
precondition(CoverWallDensity(rawValue:"six") == .seven && CoverWallDensity(rawValue:"unknown") == nil)
for viewport in [CGSize(width: 669, height: 951), CGSize(width: 951, height: 669), CGSize(width: 402, height: 874)] {
    // Density menus must land on the same album, including across the seam,
    // on a partial row, and after scrolling the scaled, unfolded canvas.
    let center = CGPoint(x: viewport.width / 2, y: viewport.height / 2)
    let layout = CoverWallViewport(size: viewport, expanded: true)
    // A mixed wall must put the requested artwork in a middle column,
    // never in a side cell of a double-height band.
    for phase in 0..<6 {
        for count in [1, 2, 3, 4, 7, 89, 240] {
            for selected in [0, count / 2, count - 1] {
                let level = CoverWallDensity.random
                let placement = level.centeredOrigin(selected, count: count, size: layout.visible, phase: phase)!
                let side = layout.visible.width / 3
                var top = -placement.crop * side
                var found = false
                for band in 0..<12 {
                    let tiles = HomeCoverWallBand.layout(band, count: count, phase: phase)
                    if case let .row(indices) = tiles {
                        if abs(top + side / 2 - layout.visible.height / 2) < 0.001 {
                            let slot = indices[indices.count / 2]
                            precondition((placement.index + slot) % count == selected)
                            found = true
                        }
                        top += side
                    } else { top += 2 * side }
                    if count < 3 { break }
                }
                precondition(found)
                if count >= 3 {
                    let offset = (CGFloat(96 * 4) + placement.crop) * side
                    let center = level.centerIndex(firstGroup: -96, scrollY: offset, size: layout.visible,
                                                   count: count, phase: phase)
                    precondition((placement.index + center) % count == selected)
                }
            }
        }
    }
    for level in levels.dropFirst() {
        for count in [1, 2, 3, 4, 6, 7, 89, 240] {
            for selected in [0, count / 2, count - 1] {
                let start = level.centeredOrigin(selected, count: count, size: viewport)!
                let side = viewport.width / CGFloat(level.columns)
                let tile = CoverWallPinch(from: level, at: center, size: viewport, count: count,
                                          first: start.index, scrollY: start.crop * side, maximum: .seven)!
                precondition(tile.focus == selected)
                precondition(abs(tile.fromFrame.midX - center.x) < 0.001 && abs(tile.fromFrame.midY - center.y) < 0.001)
                guard count >= level.columns else { continue }
                for rows in [-5, 0, 7] {
                    let offset = (CGFloat(96 * 3 + rows) + start.crop) * side / layout.scale
                    let slot = level.centerIndex(firstGroup: -96, scrollY: offset, size: layout.visible, count: count)
                    let expected = ((selected + rows * level.columns) % count + count) % count
                    precondition((start.index + slot) % count == expected)
                }
            }
        }
    }
    let grid = CoverWallPinch(from: .three, at: CGPoint(x: 44, y: 150), size: viewport,
                              count: 89, first: 4, maximum: .seven)!
    precondition(!grid.opensPage(at: grid.frame(scale: 1.30).width))
    precondition(grid.opensPage(at: grid.frame(scale: 1.36).width))
    precondition(grid.opensPage(at: grid.frame(scale: 1.24).width, alreadyOpen: true))
    precondition(!grid.opensPage(at: grid.frame(scale: 1.10).width, alreadyOpen: true))
    precondition(pinch(.three, 1.30, size: viewport) == nil)
    precondition(pinch(.three, 1.4, size: viewport)?.density == .one)
    precondition(pinch(.one, 0.8, size: viewport) == nil)
    precondition(pinch(.one, 0.7, size: viewport)?.density == .three)
    precondition(pinch(.five, 1.67, size: viewport)?.density == .three)
    // Compare the actual tile under the original fingers with the final page.
    // No sideways substitution, size distortion, change of pivot or empty strip.
    for column in 0..<3 {
        let side = viewport.width / 3
        for offset in [0, side * 0.36, -side * 9.76, 37 * side] {
            for y in [side * 0.27, side * 1.4, viewport.height - 16] {
                let pt = CGPoint(x: (CGFloat(column) + 0.5) * side, y: y)
                let drag = CoverWallPinch(from: .three, at: pt, size: viewport, count: 37,
                                          first: -11, scrollY: offset, maximum: .seven)!
                let expected = ((-11 + 3 * Int(floor((offset + y) / side)) + column) % 37 + 37) % 37
                let plan = drag.landing(for: drag.frame(scale: 1.36))!
                precondition(plan.focus == expected && plan.origin == expected)
                precondition(drag.pageIndex == expected)
                let reverse = CoverWallPinch(from: .one, at: CGPoint(x: viewport.width / 2, y: viewport.height / 2),
                                            size: viewport, count: 37, first: expected, maximum: .seven,
                                            returnTile: plan.openedTile)!
                let back = reverse.landing(for: reverse.frame(scale: 0.55))!
                precondition(reverse.pageIndex == expected)
                precondition(back.density == .three && back.focus == expected)
                let firstRow = Int(floor(offset / side + 0.00000001))
                let original = ((-11 + firstRow * 3) % 37 + 37) % 37
                precondition(back.origin == original && abs(back.topCrop - (offset / side - CGFloat(firstRow))) < 0.000001)
                for tile in reverse.tiles(in: back.toFrame, landing: .three) where tile.frame.intersects(CGRect(origin: .zero, size: viewport)) {
                    precondition(tile.alternate == nil, "The final frame must not crossfade to another album")
                    let row = Int(((tile.frame.minY + back.topCrop * side) / side).rounded())
                    let col = Int((tile.frame.minX / side).rounded())
                    precondition(tile.index == (back.origin + 3 * row + col) % 37)
                }
                let start = drag.fromFrame.offsetBy(dx: CGFloat(column - 1) * side, dy: 0)
                let end = plan.toFrame.offsetBy(dx: CGFloat(column - 1) * plan.toFrame.width, dy: 0)
                precondition(abs(end.midX - viewport.width / 2) < 0.001 && abs(end.midY - viewport.height / 2) < 0.001)
                precondition(plan.halftoneProgress(in: plan.toFrame) == 1)
                precondition(back.halftoneProgress(in: back.toFrame) == 0)
                var lastTone: CGFloat = 0
                for step in 0...20 {
                    let t = CGFloat(step) / 20
                    let s = side + (end.width - side) * t
                    let f = drag.frame(scale: s / side)
                    let tiles = drag.tiles(in: f)
                    let tile = tiles.first { $0.id.column == column - 1 && $0.id.row == 0 }!
                    precondition(tile.index == expected && tile.frame.width == tile.frame.height)
                    let backFrame = reverse.frame(scale: s / end.width)
                    precondition(near(backFrame, tile.frame), "Shrinking should retrace the same tile")
                    // Only the touched cover gets the dots, including either outside column.
                    precondition(near(drag.pageTile(in: f), tile.frame))
                    precondition(near(reverse.pageTile(in: backFrame), tile.frame))
                    let tone = drag.halftoneProgress(in: f)
                    precondition(abs(tone - reverse.halftoneProgress(in: backFrame)) < 0.00001)
                    precondition(tone >= lastTone && tone - lastTone < 0.2, "Halftone jumped during a pinch")
                    if step == 10 { precondition(tone > 0 && tone < 1) }
                    lastTone = tone
                    for backTile in reverse.tiles(in: backFrame) {
                        if let forward = tiles.first(where: { near($0.frame, backTile.frame) }) {
                            precondition(forward.index == backTile.index, "No swaps during the return pinch")
                        }
                    }
                    precondition(abs(tile.frame.minX - (start.minX * (1 - t) + end.minX * t)) < 0.001)
                    precondition(abs(tile.frame.minY - (start.minY * (1 - t) + end.minY * t)) < 0.001)
                    precondition(tiles.filter { $0.frame.contains(pt) }.map(\.index) == [expected])
                }
            }
        }
    }
    for p in [CGPoint(x: 7, y: 23), CGPoint(x: 321, y: 390), CGPoint(x: viewport.width - 1, y: viewport.height - 1)] {
        for count in [9, 17, 51, 240] {
            let a = pinch(.three, 0.6, p, count: count, first: -40, offset: 81, size: viewport, maximum: .seven)!
            let b = continued(a, 5.0/7, p, count: count, maximum: .seven)
            // Pinching past the densest grid stays on the same cover, then reverses directly to five.
            let limit = CoverWallPinch(from: b.density, at: p, size: viewport, count: count,
                                       first: b.origin, scrollY: b.topCrop * b.toFrame.width, maximum: .seven)!
            let held = limit.frame(scale: 7.0/9)
            precondition(near(held, b.toFrame) && limit.landing(for: held) == nil && limit.focus == a.focus)
            let c = continued(b, 7.0/5, p, count: count, maximum: .seven)
            let d = continued(c, 5.0/3, p, count: count, maximum: .seven)
            precondition([a,b,c,d].map(\.density) == [.five,.seven,.five,.three])
            for plan in [a,b,c,d] {
                checkZoom(plan, at: p)
                precondition(plan.focus == a.focus)
                let half = plan.density.columns / 2
                precondition(abs(plan.toFrame.minX - CGFloat(half) * plan.toFrame.width) < 0.001)
                precondition(abs(viewport.width - plan.toFrame.maxX - plan.toFrame.minX) < 0.001)
            }
        }
    }
    for level in levels {
        let touch = CGPoint(x: viewport.width * 0.62, y: viewport.height * 0.41)
        let drag = CoverWallPinch(from: level, at: touch, size: viewport, count: 89,
                                  first: -329, scrollY: 77, maximum: .seven)!
        var held = [CoverWallPinch.Tile.ID: Int]()
        for step in 0...50 {
            let scale = 0.22 + CGFloat(step) * 0.075
            let center = CGPoint(x: viewport.width / 2, y: touch.y)
            let f = drag.frame(scale: scale)
            let tone = drag.halftoneProgress(in: f)
            precondition((0...1).contains(tone))
            if level == .five || level == .seven || f.width <= viewport.width / 3 {
                precondition(tone == 0, "Grid-to-grid zoom must preserve unfiltered covers")
            } else if f.width >= max(viewport.width, viewport.height) {
                precondition(tone == 1, "Overzoom must keep the single-cover colour")
            }
            precondition(abs(f.midX - center.x) < 0.001, "Lateral translation while zooming")
            let ratio = f.width / drag.fromFrame.width
            if (viewport.width/7...max(viewport.width,viewport.height)).contains(drag.fromFrame.width * scale) {
                precondition(abs(ratio - scale) < 0.0001)
            }
            precondition(abs(f.minX + (center.x - drag.fromFrame.minX) * ratio - center.x) < 0.001)
            if level == .three && scale > 1 {
                let side = max(viewport.width, viewport.height)
                let progress = (f.width - drag.fromFrame.width) / (side - drag.fromFrame.width)
                let y = drag.fromFrame.minY * (1 - progress) + (viewport.height - side) / 2 * progress
                precondition(abs(f.minY - y) < 0.001, "The snap must continue the initial zoom path")
            } else {
                precondition(abs(f.minY + (touch.y - drag.fromFrame.minY) * ratio - center.y) < 0.001)
            }
            let tiles = drag.tiles(in: f)
            precondition(tiles.filter { $0.frame.contains(center) }.map(\.index) == [drag.focus])
            for t in tiles {
                // No shear: every row shares the focus tile's vertical grid lines.
                precondition(abs(t.frame.minX - f.minX - CGFloat(t.id.column) * f.width) < 0.001)
                precondition(abs(t.frame.minY - f.minY - CGFloat(t.id.row) * f.width) < 0.001)
                precondition(t.alternate == nil, "Do not dissolve artwork during a live pinch")
                if let saved = held[t.id] { precondition(t.index == saved, "A cover changed under the fingers") }
                held[t.id] = t.index
            }
            let screen = CGRect(origin: .zero, size: viewport)
            let area = tiles.reduce(CGFloat.zero) { sum, t in
                let visible = screen.intersection(t.frame)
                return sum + visible.width * visible.height
            }
            precondition(abs(area - screen.width * screen.height) < 0.01)
            if let landed = drag.landing(for: f) {
                precondition(landed.focus == drag.focus)
                for t in drag.tiles(in: landed.toFrame, landing: landed.density) {
                    let i = landed.focus + t.id.row * landed.density.columns + t.id.column
                    precondition((t.alternate ?? t.index) == (i % 89 + 89) % 89)
                    if t.id.row == 0 && t.id.column == 0 { precondition(t.alternate == nil) }
                }
                if landed.density != .one {
                    let v = (center.y - f.minY) / f.width
                    precondition(abs(landed.toFrame.minY + v * landed.toFrame.width - center.y) < 0.001)
                    precondition((0..<1).contains(landed.topCrop))
                    let next = CoverWallPinch(from: landed.density, at: center, size: viewport, count: 89,
                                              first: landed.origin, scrollY: landed.topCrop * landed.toFrame.width,
                                              maximum: .seven)!
                    precondition(next.focus == drag.focus && near(next.fromFrame, landed.toFrame))
                }
                precondition(landed.tiles(in: landed.toFrame).filter { $0.frame.contains(center) }.map(\.index) == [drag.focus])
            }
        }
        precondition(drag.landing(for: drag.frame(scale: 1)) == nil)
        var interrupted = drag
        let visible = drag.frame(scale: level == .one ? 0.85 : 1.12)
        interrupted.resume(at: touch.y, visible: visible)
        precondition(near(interrupted.frame(scale: 1), visible))
        let resumed = interrupted.halftoneProgress(in: interrupted.frame(scale: 1))
        precondition(abs(resumed - drag.halftoneProgress(in: visible)) < 0.00001)
        let cancelled = interrupted.frame(scale: drag.fromFrame.width / visible.width)
        precondition(abs(interrupted.halftoneProgress(in: cancelled) - (level == .one ? 1 : 0)) < 0.00001)
    }
}
print("PASS: continuous halftone, touched tile, reverse pinch, cancellation and grid-only zoom")
precondition(pinch(.five, 1.7)?.density == .three && pinch(.three, 0.5)?.density == .five)
// The last grid cannot shrink even for a single frame while fingers are down.
for (maximum, size) in [(CoverWallDensity.five, CGSize(width: 402, height: 874)),
                        (.seven, upright), (.seven, sideways)] {
    let point = CGPoint(x: 117, y: 391)
    let stop = CoverWallPinch(from: maximum, at: point, size: size, count: 175,
                              first: 7, scrollY: 31, maximum: maximum)!
    for scale: CGFloat in [0.99, 0.7, 0.2] {
        let held = stop.frame(scale: scale)
        precondition(near(held, stop.fromFrame) && stop.landing(for: held) == nil)
    }
    let inward = CoverWallPinch(from: .three, at: point, size: size, count: 175,
                                first: 7, maximum: maximum)!
    let tiny = inward.frame(scale: 0.1)
    precondition(abs(tiny.width - size.width / CGFloat(maximum.columns)) < 0.001)
    precondition(inward.landing(for: tiny)?.density == maximum)
}
precondition(pinch(.three, 0.31, maximum: .seven)?.density == .seven)
precondition(pinch(.seven, 7.0/3, maximum: .seven)?.density == .three)
precondition(pinch(.seven, 0.8, maximum: .seven) == nil && pinch(.seven, 1.2) == nil)
precondition(pinch(.random, 0.8, maximum: .seven) == nil)
precondition(pinch(.five, 0.72, count: 3, maximum: .seven)?.origin == 0)
precondition(pinch(.one, 1.2) == nil && pinch(.five, 0.6) == nil)
precondition(pinch(.three, 1.09) == nil && pinch(.three, 0.93) == nil)
precondition(pinch(.random, 1.5) == nil && pinch(.random, 0.5) == nil)
precondition(pinch(.one, 0.8, count: 0) == nil)
precondition(pinch(.three, .nan) == nil && pinch(.three, 1.2, size: .zero) == nil)
let landscape = pinch(.one, 0.5, size: CGSize(width: 874, height: 402))!
precondition(landscape.fromFrame == CGRect(x: 0, y: -236, width: 874, height: 874))
precondition(pinch(.three, 3, count: 1)?.focus == 0)
precondition(pinch(.five, 1.5, CGPoint(x: 105, y: 66), count: 3)?.focus == 2)
precondition(pinch(.three, 3, CGPoint(x: 340, y: 73), count: 2)?.focus == 1)
let partial = pinch(.three, 0.6, CGPoint(x: 340, y: 73), count: 3, first: 2)!
precondition(partial.focus == 0 && partial.toFrame.minX == 0)
let fullRow = CoverWallPinch(from: .five, at: .zero, size: CGSize(width: 402, height: 874),
                             count: 5, first: 0)!
precondition(fullRow.tiles(in: fullRow.frame(scale: 0.99)).contains { $0.id.row > 0 })
for count in 1...4 {
    let short = pinch(.five, 1.5, CGPoint(x: 402, y: 874), count: count)!
    let col = min(2, count - 1)
    precondition(short.focus == col && (0..<count).contains(short.origin))
    precondition(near(short.fromFrame, CGRect(x: CGFloat(col) * 80.4, y: 0, width: 80.4, height: 80.4)))
}
for n in [3, 7, 48, 139] {
    for x in [25, 195, 367] {
        for y in [100, 305, 572, 730] {
            let pt = CGPoint(x: x, y: y)
            for offset in [-805.5, 0, 56.25, 7491] {
                let first = 5 - 18 * 9
                let row = Int(floor((Double(y) + offset) / 134))
                let column = x / 134
                let expected = ((first + 3 * row + column) % n + n) % n
                let a = pinch(.three, 3.2, pt, count: n, first: first, offset: offset)!
                let b = continued(a, 0.2, pt, count: n)
                precondition(a.density == .one && b.density == .three)
                precondition(a.focus == expected && b.focus == expected)
                precondition(a.fromFrame == CGRect(x: 134, y: CGFloat(row * 134) - offset, width: 134, height: 134))
                let selected = a.toFrame.offsetBy(dx: CGFloat(column - 1) * a.toFrame.width, dy: 0)
                precondition(near(selected, b.fromFrame))
                precondition(selected == CGRect(x: -236, y: 0, width: 874, height: 874))
                precondition(abs(b.toFrame.minY + CGFloat(y) / 874 * b.toFrame.height - CGFloat(y)) < 0.001)
                for zoom in [a, b] {
                    precondition((0..<n).contains(zoom.origin))
                    checkZoom(zoom, at: pt)
                }
                let visibleRow = Int(floor(CGFloat(y) / 134 + b.topCrop))
                precondition((b.origin + visibleRow * 3 + 1) % n == expected)
                if n >= 5 {
                    let e = continued(b, 0.7, pt, count: n)
                    let f = continued(e, 1.6, pt, count: n)
                    precondition(e.density == .five && f.density == .three)
                    precondition(e.focus == expected && f.focus == expected && f.origin == b.origin)
                    precondition(near(e.fromFrame, f.toFrame) && near(e.toFrame, f.fromFrame))
                    checkZoom(e, at: pt)
                    checkZoom(f, at: pt)
                }
            }
        }
    }
}
let modes: [(CoverWallDensity, Int)] = [(.one, 1), (.three, 3), (.five, 5), (.seven, 7), (.random, 3)]
for (density, columns) in modes {
    let groupSize = columns * 3
    precondition(density.columns == columns && density.slotsPerGroup == groupSize)
    for count in 0...334 {
        for group in -50...50 {
            let warm = Band.neighbors(of: group, count: count, density: density)
            // Two groups above and two below the two visible groups, even across zero.
            var expected = Set<Int>()
            if count > 0 {
                for delta in (-(2 * groupSize))..<(4 * groupSize) where delta < 0 || delta >= 2 * groupSize {
                    let index = (group * groupSize + delta) % count
                    expected.insert((index + count) % count)
                }
            }
            precondition(warm.count == expected.count && Set(warm) == expected,
                         "prefetch \(density) count \(count) group \(group)")
        }

        if count < max(2, columns) {
            precondition(Band.layout(0, count: count, density: density) == .row(Array(0..<count)))
            continue
        }
        // Fixed modes must ignore phase. The mixed layout may start on any of
        // six bands but must always preserve logical album and animation order.
        let phases = density == .random ? Array(0..<6) : [0, 5]
        for phase in phases {
            for band in -400...400 {
                let first = Band.firstIndex(in: band, count: count, density: density)
                let indices = (0..<columns).map { ((band * columns + $0) % count + count) % count }
                precondition(first == indices[0])
                let expected: Band
                switch density == .random ? (band + phase + 402) % 6 : -1 {
                case 2: expected = .largeLeft(large: indices[0], top: indices[1], bottom: indices[2])
                case 5: expected = .largeRight(top: indices[0], large: indices[1], bottom: indices[2])
                default: expected = .row(indices)
                }
                precondition(Band.layout(band, count: count, density: density, phase: phase) == expected,
                             "seam \(density) count \(count) band \(band) phase \(phase)")
                for (position, index) in indices.enumerated() {
                    """ + slot + r"""
                    precondition(slot == band * columns + position)
                }
            }
        }
    }

    for width: CGFloat in [320, 375, 402, 430, 768] {
        let pitch = width / CGFloat(columns)
        precondition(abs(density.groupHeight(width: width) - pitch * (density == .random ? 4 : 3)) < 0.001)
        for row in -6...6 {
            for fraction: CGFloat in [-0.49, 0, 0.49] {
                let offset = pitch * (CGFloat(row) + fraction)
                precondition(AlbumScrollFeedback.row(at: offset, width: width, columns: columns) == row)
            }
        }
    }
    let feedback = AlbumScrollFeedback()
    let before = UISelectionFeedbackGenerator.count
    feedback.observe(row: 0, scrolling: false)
    feedback.observe(row: 1, scrolling: true)
    now += 0.03
    feedback.observe(row: 2, scrolling: true)
    feedback.observe(row: 3, scrolling: true)
    precondition(UISelectionFeedbackGenerator.count == before + 1)
    now += 0.1
    feedback.observe(row: 2, scrolling: true)
    now += 0.1
    feedback.observe(row: 146, scrolling: true)
    feedback.observe(row: 147, scrolling: false)
    feedback.observe(row: 147, scrolling: true)
    precondition(UISelectionFeedbackGenerator.count == before + 2)
}
precondition(AlbumScrollFeedback.row(at: .nan, width: 402) == 0)
precondition(AlbumScrollFeedback.row(at: 100, width: 0) == 0)

struct FavoritesState {
    enum Tab { case library, favorites }
    var tab = Tab.favorites
    var presented = false, inlineSearch = false, showSettings = false
}
@MainActor func checkFavorites() {
    let scrollFeedback = AlbumScrollFeedback()
    var zm = FavoritesState()
    var draggingID: String?, displayedPulled: String?
    func sample(_ offset: CGFloat, ticks: Int, elapsed: Double = 0.12, scrolling: Bool = true,
                travel: CGFloat = 1750, count: Int = 20) {
        now += elapsed
        let before = UISelectionFeedbackGenerator.count
        let slots = AlbumScrollFeedback.favoriteSlots(offset: offset, travel: travel, step: 100, count: count)
        """ + action + r"""
        precondition(UISelectionFeedbackGenerator.count == before + ticks, "Favorites at \(offset)")
    }
    sample(0, ticks: 0) // first geometry callback, even if a drag is already underway
    sample(-85, ticks: 0) // top bounce
    sample(49, ticks: 0)
    sample(50, ticks: 1)
    sample(49, ticks: 0)
    sample(51, ticks: 0) // finger jitter at the midpoint
    sample(100, ticks: 0)
    sample(150, ticks: 1)
    sample(100, ticks: 0) // downward motion
    sample(150, ticks: 1) // a new upward crossing
    for slot in 2...17 { sample(CGFloat(slot * 100 + 50), ticks: 1, elapsed: 0.03) }
    sample(1900, ticks: 0) // no extra tick during bottom bounce
    sample(1750, ticks: 0)
    sample(0, ticks: 0, scrolling: false)
    sample(0, ticks: 0) // resuming from the same position
    sample(620, ticks: 1) // coalesce a skipped frame
    sample(620, ticks: 0, elapsed: 2) // no delayed catch-up
    sample(0, ticks: 0, scrolling: false)
    sample(50, ticks: 1, travel: 130, count: 7) // all tops already visible, still scrollable
    sample(175, ticks: 0, travel: 130, count: 7)
    sample(0, ticks: 0, scrolling: false)
    zm.tab = .library
    sample(100, ticks: 0)
    zm = FavoritesState(presented: true)
    sample(200, ticks: 0)
    zm = FavoritesState(inlineSearch: true)
    sample(300, ticks: 0)
    zm = FavoritesState(showSettings: true)
    sample(400, ticks: 0)
    zm = FavoritesState()
    draggingID = "album"
    sample(500, ticks: 0)
    draggingID = nil
    displayedPulled = "album"
    sample(600, ticks: 0)
    displayedPulled = nil
    sample(700, ticks: 1)
}
checkFavorites()
for pitch: CGFloat in [55, 70, 92, 108] {
    for index in 0..<19 {
        let edge = pitch * (CGFloat(index) + 0.5)
        precondition(AlbumScrollFeedback.favoriteSlots(offset: edge - 0.01, travel: 3000, step: pitch, count: 20).lowerBound == index)
        precondition(AlbumScrollFeedback.favoriteSlots(offset: edge, travel: 3000, step: pitch, count: 20).lowerBound == index + 1)
    }
}
for count in [0, 1] {
    precondition(AlbumScrollFeedback.favoriteSlots(offset: 800, travel: 500, step: 80, count: count) == 0...0)
}
precondition(AlbumScrollFeedback.favoriteSlots(offset: .nan, travel: 500, step: 80, count: 4) == 0...0)
precondition(AlbumScrollFeedback.favoriteSlots(offset: 800, travel: 500, step: 0, count: 4) == 0...0)
precondition(AlbumScrollFeedback.favoriteSlots(offset: 800, travel: -10, step: 80, count: 4) == 0...0)

for h in [402.0, 874.0, 951.0] {
    var previous = 0.0
    for d in stride(from: 0.0, through: h * 20, by: 10.0) {
        let travel = Band.coast(d, height: h)
        precondition(travel >= previous && travel <= h * 1.4)
        precondition(Band.coast(-d, height: h) == -travel)
        if d <= h * 0.8 { precondition(travel == d) }
        previous = travel
    }
}
for density in levels.dropFirst() {
    for groups in 1...7 {
        for forward in [true, false] {
            let result = Band.neighbors(of: -5, count: 400, density: density, visibleGroups: groups, forward: forward)
            let first = (-5 + (forward ? groups : 0)) * density.slotsPerGroup - (forward ? 0 : 1)
            precondition(result.first == (first + 400) % 400)
            precondition(Set(result).count == result.count)
        }
    }
}
var visible = -96..<96
for group in Array(0...1000) + Array((-1000...1000).reversed()) {
    precondition(visible.contains(group))
    let next = Band.extending(visible, near: group)
    precondition(next.lowerBound <= visible.lowerBound && next.upperBound >= visible.upperBound)
    precondition(next.contains(group - 10) && next.contains(group + 10))
    visible = next
}

// At 3:7 the middle slot is exactly centered on the three-column wall.
// A small library wraps repeatedly but each visible position keeps its delay.
let viewport = CGSize(width: 300, height: 700)
for density in [CoverWallDensity.random, .three, .five, .seven] {
    for phase in 0..<6 {
        let start = -2 * density.slotsPerGroup
        let plan = WallEntrance(start: start, visibleGroups: 3, viewport: viewport,
                                density: density, phase: phase, itemCount: max(4, density.columns))
        let count = 3 * density.slotsPerGroup
        let steps = (0..<count).compactMap { plan.animation(for: start + $0) }
        precondition(steps.count == count && steps.map(\.start).min() == 0)
        precondition(steps.allSatisfy { $0.start >= 0 && $0.start + $0.duration <= 0.65 })
        precondition(plan.animation(for: start - 1) == nil && plan.animation(for: start + count) == nil)
        if density == .three {
            precondition(plan.offset(for: start + 10) == .zero)
            let left = plan.offset(for: start + 9).width
            precondition(left > 0 && left < 100 && plan.offset(for: start + 11).width == -left)
            precondition(steps[10].start == 0 && steps[9].start == steps[11].start)
            precondition(steps[7].start == steps[9].start && steps[7].start > 0)
            precondition(steps[7].start < steps[4].start && steps[4].start < steps[1].start)
        }
        if density == .random && (phase == 0 || phase == 3) {
            // The two small squares of the double band sit above each other.
            let top = phase == 0 ? 7 : 6
            precondition(steps[8].start == steps[top].start && steps[8].start > 0)
            precondition(steps[phase == 0 ? 6 : 7].start == 0)
            let initial = plan.offset(for: start + (phase == 0 ? 6 : 7))
            precondition(abs(initial.width) == 50 && initial.height == 50)
        }
    }
}
for n in [0, 1, 2, 3, 6, 9, 18, 27, 54, 120] {
    let plan = WallEntrance(start: -9, count: n)
    let steps = (0..<n).compactMap { plan.animation(for: $0 - 9) }
    precondition(steps.count == n && Set(steps.map(\.start)).count == n)
    precondition(plan.animation(for: -10) == nil && plan.animation(for: n - 9) == nil)
    let stride = min(0.095, 0.46 / Double(max(1, n - 1)))
    for (rank, delay) in steps.map(\.start).sorted().enumerated() {
        precondition(abs(delay - Double(rank) * stride) < 0.000001)
    }
    for (i, step) in steps.enumerated() {
        precondition(step.start == plan.animation(for: i - 9)?.start)
        precondition(step.duration > 0 && step.start + step.duration < 0.7)
    }
}
print("PASS: 1/3/5 + expanded Duo 7 and legacy 9→7, auto expansion, reversal, centered pinch, saved settings and limits, 6 mixed phases, wrap, prefetch, bounded entrances, wall and upward-only Favorites haptics")
"""
with TemporaryDirectory(prefix="side-a-wall-") as tmp:
    swift = Path(tmp) / "main.swift"
    swift.write_text(layout + support + gates + checks)
    binary = Path(tmp) / "wall-checks"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-O", str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
