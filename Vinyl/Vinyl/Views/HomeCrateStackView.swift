import SwiftUI
import QuartzCore
import simd
import UIKit
import MusicKit

enum CoverWallDensity: String, CaseIterable {
    case random, one, three, five, seven

    // Legacy even counts round up. The retired nine-column preference
    // opens at seven, with the folded display still capped separately.
    init?(rawValue: String) {
        switch rawValue {
        case "two": self = .three
        case "four": self = .five
        case "six", "nine": self = .seven
        default:
            guard let level = Self.allCases.first(where: { $0.rawValue == rawValue }) else { return nil }
            self = level
        }
    }

    static func fixed(upTo maximum: Self) -> [Self] {
        allCases.filter { $0 != .random && $0.columns <= maximum.columns }
    }

    func limited(to maximum: Self) -> Self { columns > maximum.columns ? maximum : self }

    var columns: Int {
        switch self {
        case .one: 1
        case .three, .random: 3
        case .five: 5
        case .seven: 7
        }
    }

    // Three bands per group. A mixed group has one double-height band.
    var slotsPerGroup: Int { columns * 3 }
    func groupHeight(width: CGFloat) -> CGFloat {
        width / CGFloat(columns) * (self == .random ? 4 : 3)
    }
}

/// The layout follows the continuous position, not the album count. This keeps
/// the two normal rows and alternating sides intact across the end of a library.
enum HomeCoverWallBand: Equatable {
    case row([Int])
    case largeLeft(large: Int, top: Int, bottom: Int)
    case largeRight(top: Int, large: Int, bottom: Int)

    static func firstIndex(in band: Int, count: Int, density: CoverWallDensity = .random) -> Int {
        guard count > 0 else { return 0 }
        let index = (band * density.columns) % count
        return index < 0 ? index + count : index
    }

    static func layout(_ band: Int, count: Int, density: CoverWallDensity = .random, phase: Int = 0) -> Self {
        guard count >= density.columns else { return .row(Array(0..<count)) }
        let first = firstIndex(in: band, count: count, density: density)
        guard density == .random else {
            return .row((0..<density.columns).map { (first + $0) % count })
        }
        let second = (first + 1) % count, third = (first + 2) % count
        switch (((band + phase) % 6) + 6) % 6 {
        case 2: return .largeLeft(large: first, top: second, bottom: third)
        case 5: return .largeRight(top: first, large: second, bottom: third)
        default: return .row([first, second, third])
        }
    }

    static func extending(_ range: Range<Int>, near band: Int) -> Range<Int> {
        if band - range.lowerBound < 32 { return (band - 96)..<range.upperBound }
        if range.upperBound - band < 32 { return range.lowerBound..<(band + 96) }
        return range
    }

    // Leave ordinary scrolling alone. Ease only long flings toward a bounded
    // stopping distance, relative to the lift point, not the start of the drag.
    static func coast(_ distance: CGFloat, height: CGFloat) -> CGFloat {
        guard height > 0, distance.isFinite else { return distance }
        let excess = abs(distance) - height * 0.8
        guard excess > 0 else { return distance }
        let travel = height * 0.8 + excess / (1 + excess / (height * 0.6))
        return distance < 0 ? -travel : travel
    }

    /// Prepare both directions, including the seam, without duplicate work.
    static func neighbors(of group: Int, count: Int, density: CoverWallDensity = .random,
                          visibleGroups: Int = 2, forward: Bool = true) -> [Int] {
        guard count > 0 else { return [] }
        let slots = density.slotsPerGroup
        let ahead = max(1, visibleGroups)
        let disjoint = count >= (ahead + 4) * slots
        var seen = Set<Int>()
        var indices = [Int]()
        indices.reserveCapacity(min(count, 4 * slots))
        for offset in (forward ? [ahead, -1, ahead + 1, -2] : [-1, ahead, -2, ahead + 1]) {
            let start = firstIndex(in: (group + offset) * 3, count: count, density: density)
            for i in 0..<min(count, slots) {
                let index = (start + (offset < 0 ? slots - 1 - i : i)) % count
                if disjoint || seen.insert(index).inserted { indices.append(index) }
            }
        }
        return indices
    }
}

/// Keep one grid reference throughout a pinch. A spread from three columns
/// opens the cover under the initial midpoint, even when it's a side tile.
struct CoverWallPinch: Equatable {
    private let gridIndex: Int
    private let pageColumn: Int
    private let returnTile: CGRect?
    var pageIndex: Int { (gridIndex + pageColumn + count) % count }
    var focus: Int { density == .one ? pageIndex : gridIndex }
    var openedTile: CGRect? {
        guard source == .three, density == .one else { return nil }
        return fromFrame.offsetBy(dx: CGFloat(pageColumn) * fromFrame.width, dy: 0)
    }
    let fromFrame: CGRect
    let viewport: CGSize
    private var anchor: CGPoint
    private var resumedFrame: CGRect?
    let maximum: CoverWallDensity
    let source: CoverWallDensity
    private(set) var density: CoverWallDensity
    private(set) var origin: Int
    // Fraction of the first visible row cropped by the top of the screen.
    private(set) var topCrop: CGFloat = 0
    private(set) var toFrame: CGRect
    private let count: Int

    init?(from source: CoverWallDensity, at point: CGPoint, size: CGSize,
          count: Int, first: Int, scrollY: CGFloat = 0, maximum: CoverWallDensity = .five,
          returnTile: CGRect? = nil) {
        guard count > 0, size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite,
              source != .random, source.columns <= maximum.columns, scrollY.isFinite,
              point.x.isFinite, point.y.isFinite else { return nil }
        self.count = count
        self.maximum = maximum
        viewport = size
        anchor = CGPoint(x: size.width / 2, y: point.y)
        self.source = source
        self.returnTile = source == .one ? returnTile : nil
        density = source
        let start = Self.slot(source, anchor, size, count, scrollY)
        gridIndex = ((first + start.index) % count + count) % count
        pageColumn = source == .three
            ? Self.slot(source, point, size, count, scrollY).index - start.index : 0
        origin = first
        fromFrame = start.frame
        toFrame = start.frame
    }

    private static func slot(_ level: CoverWallDensity, _ point: CGPoint, _ size: CGSize,
                             _ count: Int, _ offset: CGFloat) -> (index: Int, frame: CGRect) {
        if level == .one {
            let side = max(size.width, size.height)
            return (0, CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side))
        }
        let side = size.width / CGFloat(level.columns)
        let col = min(min(count, level.columns) - 1, max(0, Int(point.x / side)))
        let row = count < level.columns ? 0 : Int(floor((offset + point.y) / side))
        return (row * level.columns + col, CGRect(x: CGFloat(col) * side, y: CGFloat(row) * side - offset,
                                                 width: side, height: side))
    }

    mutating func resume(at height: CGFloat, visible: CGRect) {
        anchor.y = height
        resumedFrame = visible
    }

    // The same tile must stay in the same grid slot until the pager takes over.
    // Move the reference by whole cells so that the touched square fills the page.
    private var pageFrame: CGRect {
        let page = Self.slot(.one, anchor, viewport, count, 0).frame
        return page.offsetBy(dx: -CGFloat(pageColumn) * page.width, dy: 0)
    }

    func canResume(at point: CGPoint, in frame: CGRect) -> Bool {
        if source == .three && frame.width > fromFrame.width {
            return frame.offsetBy(dx: CGFloat(pageColumn) * frame.width, dy: 0).contains(point)
        }
        return frame.contains(CGPoint(x: viewport.width / 2, y: point.y))
    }

    func frame(scale: CGFloat) -> CGRect {
        let base = resumedFrame ?? fromFrame
        guard scale > 0, scale.isFinite else { return base }
        let minSide = viewport.width / CGFloat(maximum.columns), maxSide = max(viewport.width, viewport.height)
        // Stop at the densest grid, including when reversing a spread. Only
        // the full-screen end retains its elastic overzoom.
        let requested = max(minSide, base.width * scale)
        let extra = max(0, requested - maxSide)
        let side = min(maxSide, requested) + extra / (1 + extra / (maxSide * 0.08))
        let destination = source == .three && side > fromFrame.width ? pageFrame : returnTile
        if let end = destination, end.width != fromFrame.width {
            // Use one fixed zoom pivot before and after the automatic snap.
            // Scaling about the fingers first made top rows reverse direction.
            let progress = (side - fromFrame.width) / (end.width - fromFrame.width)
            return CGRect(x: fromFrame.minX + (end.minX - fromFrame.minX) * progress,
                          y: fromFrame.minY + (end.minY - fromFrame.minY) * progress,
                          width: side, height: side)
        }
        let factor = side / base.width
        return CGRect(x: anchor.x - (anchor.x - base.minX) * factor,
                      y: anchor.y - (anchor.y - base.minY) * factor, width: side, height: side)
    }

    // The full-bleed square can be over six times wider than a grid tile.
    // Use finger travel for this step and keep a dead band for hand tremor.
    private var pageThreshold: CGFloat { viewport.width / 3 * 1.35 }

    func opensPage(at width: CGFloat, alreadyOpen: Bool = false) -> Bool {
        guard source == .three else { return false }
        return width >= (alreadyOpen ? viewport.width / 3 * 1.15 : pageThreshold)
    }

    func landing(for frame: CGRect) -> Self? {
        guard frame.width > 0, frame.width.isFinite else { return nil }
        var target = CoverWallDensity.three
        if source == .one {
            guard frame.width <= max(viewport.width, viewport.height) / 1.35 else { return nil }
        } else if opensPage(at: frame.width) {
            target = .one
        }
        if target != .one {
            var larger = viewport.width / 3
            for level in CoverWallDensity.fixed(upTo: maximum).dropFirst(2) {
                let smaller = viewport.width / CGFloat(level.columns)
                if frame.width >= sqrt(larger * smaller) { break }
                target = level
                larger = smaller
            }
        }
        guard target != source else { return nil }
        var result = self
        result.density = target
        if target == .one {
            result.origin = result.focus
            result.toFrame = pageFrame
            return result
        }
        let columns = target.columns
        if target == .three, let tile = returnTile {
            // Restore the original row, including a partially scrolled top edge.
            let top = tile.minY / tile.width
            let row = ceil(top)
            let slot = Int(row) * columns + Int((tile.minX / tile.width).rounded())
            result.topCrop = row - top
            result.origin = ((focus - slot) % count + count) % count
            result.toFrame = tile
            return result
        }
        // Keep the starting height within the central cover through the snap.
        if columns > 1, count >= columns, count >= source.columns {
            let fraction = (anchor.y - frame.minY) / frame.height
            let row = anchor.y * CGFloat(columns) / viewport.width - fraction
            result.topCrop = ceil(row) - row
        }
        let offset = result.topCrop * viewport.width / CGFloat(columns)
        let end = Self.slot(target, anchor, viewport, count, offset)
        result.origin = count < columns ? 0 : ((focus - end.index) % count + count) % count
        result.toFrame = count < columns
            ? CGRect(x: CGFloat(focus) * end.frame.width, y: 0, width: end.frame.width, height: end.frame.height)
            : end.frame
        return result
    }

    struct Tile: Identifiable {
        struct ID: Hashable { let row: Int, column: Int }
        let id: ID
        let index: Int
        let alternate: Int?

        func offset(side: CGFloat) -> CGSize {
            CGSize(width: CGFloat(id.column) * side, height: CGFloat(id.row) * side)
        }
    }

    struct Window: Equatable {
        let rows, columns: Range<Int>
        let landing: CoverWallDensity?
    }

    private var gridColumns: Int { source == .one ? 3 : source.columns }

    func window(in frame: CGRect, landing: CoverWallDensity?) -> Window {
        let side = frame.width, width = viewport.width
        guard side > 0, side.isFinite else { return Window(rows: 0..<0, columns: 0..<0, landing: nil) }
        if count < (landing?.columns ?? gridColumns) {
            return Window(rows: 0..<1, columns: -gridIndex..<(count - gridIndex), landing: landing)
        }
        let rows = Int(floor(-frame.minY / side))..<Int(ceil((viewport.height - frame.minY) / side))
        let cols = Int(floor(-frame.minX / side))..<Int(ceil((width - frame.minX) / side))
        return Window(rows: rows, columns: cols, landing: landing)
    }

    func tiles(in window: Window) -> [Tile] {
        let columns = gridColumns
        let gridTile = returnTile ?? fromFrame
        let startColumn = source == .one && returnTile == nil ? min(1, count - 1)
            : Int((gridTile.minX / gridTile.width).rounded())
        // On pinch-in, expose adjacent blocks of the library instead of
        // repeating the first album of the next row at the right edge.
        let extent = Int(ceil(viewport.height / (viewport.width / CGFloat(maximum.columns)))) + 1
        let blockStride = 2 * extent * columns
        var result = [Tile]()
        result.reserveCapacity(window.rows.count * window.columns.count)
        for row in window.rows {
            for column in window.columns {
                let block = Int(floor(CGFloat(startColumn + column) / CGFloat(columns)))
                let i = gridIndex + column + row * columns + block * blockStride
                let index = (i % count + count) % count
                let alternate = window.landing.flatMap { level -> Int? in
                    let next = ((gridIndex + column + row * level.columns) % count + count) % count
                    return next == index ? nil : next
                }
                result.append(Tile(id: .init(row: row, column: column), index: index, alternate: alternate))
            }
        }
        return result
    }
}

/// Keep the same three-row groups and fractional scroll position on the
/// unfolded display. The window clips the tall canvas as it rotates. Only
/// the visible portion drives the entrance, scrolling distance and gestures.
struct CoverWallViewport {
    let canvas: CGSize
    /// Canvas → screen multiplier for the expanded Duo landscape wall.
    let scale: CGFloat
    let visible: CGSize
    /// Screen-space size the pinch gesture and zoom plane share.
    let screen: CGSize

    init(size: CGSize, expanded: Bool) {
        screen = size
        guard expanded, size.width > size.height, size.height > 0 else {
            canvas = size
            scale = 1
            visible = size
            return
        }
        canvas = CGSize(width: size.height, height: size.width)
        scale = size.width / canvas.width
        visible = CGSize(width: canvas.width, height: size.height / scale)
    }

    /// Convert a canvas-space scroll offset into the screen space CoverWallPinch uses.
    func screenScrollY(_ canvasScrollY: CGFloat) -> CGFloat {
        canvasScrollY * scale
    }
}

struct HomeCoverWall: View {
    let items: [MusicCollection]
    let coverSessionID: UUID
    let density: CoverWallDensity
    let maximum: CoverWallDensity
    let pinchOrigin: (index: Int, crop: CGFloat)?
    private var origin: Int { pinchOrigin?.index ?? 0 }
    let onPinch: (CoverWallPinch) -> Void
    @Binding var revealPending: Bool
    let isActive: Bool
    let onMotion: (Bool) -> Void
    let onFocus: (MusicCollection) -> Void
    let onOpen: (MusicCollection) -> Void
    @State private var firstGroup: Int? = 0
    @Environment(\.expandedHomeHeaderHeight) private var expandedHeaderHeight
    @State private var moving = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entrance: WallEntrance?
    @State private var feedback = AlbumScrollFeedback()
    // Read the scroll offset once at pinch start, without invalidating the wall on scroll.
    private final class Viewport {
        var scrollY: CGFloat = 0
        var forward = true
        var hasScrolled = false
    }
    private struct WallCoast: ScrollTargetBehavior {
        let viewport: Viewport
        let visibleHeight: CGFloat
        func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
            let h = min(visibleHeight, context.containerSize.height)
            guard h > 0, abs(context.velocity.dy) > h else { return }
            let start = viewport.scrollY
            let distance = target.rect.minY - start
            guard distance * context.velocity.dy > 0 else { return }
            target.rect.origin.y = start + HomeCoverWallBand.coast(distance, height: h)
        }
    }
    @State private var viewport = Viewport()
    // Choose a starting band once. Recycled cells, focus and artwork updates
    // must never reshuffle the wall underneath the user's finger.
    @State private var patternPhase = Int.random(in: 0..<6)
    private var shortLibrary: Bool { items.count < max(2, density.columns) }
    private var waiting: Bool { revealPending && entrance == nil && !reduceMotion }
    // Keep stable logical IDs when extending either end, without copying albums
    // or snapping the viewport to another row during a gesture.
    @State private var groups = -96..<96

    var body: some View {
        GeometryReader { geometry in
            let layout = CoverWallViewport(size: geometry.size, expanded: expandedHeaderHeight != nil)
            let width = layout.canvas.width
            let crop = shortLibrary ? 0 : (pinchOrigin?.crop ?? 0) * width / CGFloat(density.columns)
            let hasViewport = width > 0 && geometry.size.height > 0
            let plan = waiting && hasViewport ? entrancePlan(in: layout.visible) : nil
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    if shortLibrary {
                        // A partial row keeps the chosen tile size without repeating albums.
                        let filled = density == .random ? width : width * CGFloat(items.count) / CGFloat(density.columns)
                        row(0, width: filled, scale: layout.scale, plan: plan)
                            .frame(width: width, alignment: .leading)
                    } else {
                        // Uniform height keeps scroll estimates exact, including
                        // the first frame and prepending older groups at the top.
                        ForEach(groups, id: \.self) { group in
                            VStack(spacing: 0) {
                                row(group * 3, width: width, scale: layout.scale, plan: plan)
                                row(group * 3 + 1, width: width, scale: layout.scale, plan: plan)
                                row(group * 3 + 2, width: width, scale: layout.scale, plan: plan)
                            }
                            .frame(height: density.groupHeight(width: width))
                        }
                    }
                }
                .scrollTargetLayout()
                .onGeometryChange(for: CGFloat.self) { proxy in
                    -proxy.frame(in: .scrollView).minY
                } action: { offset in
                    if offset != viewport.scrollY { viewport.forward = offset > viewport.scrollY }
                    viewport.scrollY = offset
                    let row = AlbumScrollFeedback.row(at: offset + crop, width: width, columns: density.columns)
                    feedback.observe(row: row, scrolling: moving && isActive)
                }
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(WallCoast(viewport: viewport, visibleHeight: layout.visible.height + crop))
            .scrollPosition(id: $firstGroup, anchor: .top)
            .modifier(AlbumScrollMotion(moving: $moving))
            .onChange(of: moving) { _, busy in
                if busy {
                    viewport.hasScrolled = true
                    finishEntrance()
                }
                onMotion(busy)
            }
            .onChange(of: isActive) { _, active in
                if !active && entrance != nil { finishEntrance() }
            }
            .onChange(of: geometry.size) { _, _ in
                if entrance != nil { finishEntrance() }
            }
            // A cold launch can briefly propose a zero-sized viewport. Wait for
            // layout before ranking the first screen, never individual cells.
            .task(id: revealPending && isActive && !reduceMotion && hasViewport) {
                guard hasViewport else { return }
                await revealWall(using: plan)
            }
            .onDisappear {
                if moving { moving = false; onMotion(false) }
            }
            .task(id: firstGroup) {
                guard let firstGroup, hasViewport, !shortLibrary else { return }
                let visible = Int(ceil((layout.visible.height + crop) / density.groupHeight(width: width)))
                let nearby = HomeCoverWallBand.neighbors(of: firstGroup, count: items.count, density: density,
                                                         visibleGroups: visible, forward: viewport.forward)
                _ = await ArtworkCache.shared.warmHomeAppleArtwork(nearby.map { item(at: $0) })
            }
            .task(id: moving ? nil : firstGroup) {
                // Prepending rows changes the scroll origin. Never do that
                // while dragging, coasting, or between consecutive flicks.
                guard !moving, let group = firstGroup else { return }
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, !moving else { return }
                if !shortLibrary {
                    let next = HomeCoverWallBand.extending(groups, near: group)
                    if next != groups { groups = next }
                }
                // A pinch already focused the album under the fingers. Do not reset
                // the mini-player to the first tile when the new density appears.
                guard pinchOrigin == nil || viewport.hasScrolled else { return }
                let index = HomeCoverWallBand.firstIndex(in: group * 3, count: items.count, density: density)
                guard items.indices.contains(index) else { return }
                onFocus(item(at: index))
            }
            // Expand the scroll viewport by the clipped fraction so the last
            // visible row is realized, including when the viewport ends on a seam.
            .padding(.top, -crop)
            .frame(width: width, height: layout.canvas.height)
            // The expanded wall rotates as a single scaled canvas. Keep its
            // rows and artwork out of the window's resize animation.
            .transaction(value: geometry.size) { transaction in
                guard expandedHeaderHeight != nil else { return }
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
            .scaleEffect(layout.scale, anchor: .topLeading)
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .modifier(CoverWallZoom(items: items, sessionID: coverSessionID, density: density,
                                    maximum: maximum, size: geometry.size, isActive: isActive && !waiting,
                                    position: {
                                        let first = shortLibrary ? 0 : origin + groups.lowerBound * density.slotsPerGroup
                                        // One conversion through CoverWallViewport — never multiply layout.scale again.
                                        return (first, layout.screenScrollY(viewport.scrollY + crop))
                                    }, onPinch: onPinch))
            .background(DS.homeBackground)
            .accessibilityIdentifier("home.coverWall")
        }
    }

    private func item(at index: Int) -> MusicCollection {
        items[shortLibrary ? index : (origin + index) % items.count]
    }

    private func entrancePlan(in size: CGSize) -> WallEntrance {
        if shortLibrary { return WallEntrance(start: 0, count: items.count) }
        let groupHeight = max(CGFloat(1), density.groupHeight(width: size.width))
        let visibleGroups = max(1, Int((size.height / groupHeight).rounded(.up)))
        let start = (firstGroup ?? 0) * density.slotsPerGroup
        return WallEntrance(start: start, visibleGroups: visibleGroups, viewport: size,
                            density: density, phase: patternPhase, itemCount: items.count)
    }

    private func revealWall(using plan: WallEntrance?) async {
        guard revealPending else { return }
        if reduceMotion || moving { finishEntrance(); return }
        guard isActive, let plan else { return }
        await plan.reveal(in: $entrance)
        guard !Task.isCancelled else { return }
        finishEntrance()
    }

    private func finishEntrance() {
        if revealPending { revealPending = false }
        if entrance != nil { entrance = nil }
    }

    private func row(_ band: Int, width: CGFloat, scale: CGFloat, plan: WallEntrance?) -> some View {
        // Tiles in one band share an origin, even when the library wraps.
        let first = HomeCoverWallBand.firstIndex(in: band, count: items.count, density: density)
        return CoverWallRow(band: .layout(band, count: items.count, density: density, phase: patternPhase), width: width) { index, size in
            let slot = band * density.columns + (index - first + items.count) % items.count
            let reveal = entrance?.animation(for: slot)
            tile(item(at: index), side: size, scale: scale, large: size >= width / 2)
                .scaleEffect(waiting ? (shortLibrary ? 0.32 : 0.60) : 1, anchor: .center)
                .opacity(waiting ? 0 : 1)
                .animation(reveal, value: entrance != nil)
                // The square and the distance between slots share one scale.
                // Stagger only the artwork inside each square, never its neighbours.
                .scaleEffect(waiting && !shortLibrary ? WallEntrance.initialPitch : 1)
                .offset(plan?.offset(for: slot) ?? .zero)
                .animation(reveal == nil || shortLibrary ? nil : Motion.wallSpread, value: entrance != nil)
        }
    }

    private func tile(_ item: MusicCollection, side: CGFloat, scale: CGFloat, large: Bool) -> some View {
        Button { onOpen(item) } label: {
            let source = HomeCrateCoverSession.shared.source(for: item, sessionID: coverSessionID)
            // MusicKit uses the requested size for layout. Keep it in canvas
            // coordinates while requesting remote bitmaps at display size.
            WallArtwork(item: item, sessionID: coverSessionID, source: source,
                        side: source == .local ? side : side * scale, refine: large && !moving, moving: moving)
                .id(item.id)
                .modifier(WallTileClip(side: side))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animationsDisabled()
        .accessibilityLabel("\(item.title)，\(item.artist)")
        .accessibilityIdentifier("home.cover.\(item.id)")
    }
}

private struct WallEntrance {
    static let initialPitch: CGFloat = 0.18
    let start: Int
    private let offsets: [CGSize]
    private let delays: [Double]
    private let duration: Double

    init(start: Int, count: Int) {
        self.start = start
        offsets = []
        duration = 0.21
        let step = min(0.095, 0.46 / Double(max(1, count - 1)))
        delays = (0..<count).shuffled().map { Double($0) * step }
    }

    // Measure each visible slot once, in cell units. The mixed wall alternates
    // double squares, so an album index alone cannot tell us its screen position.
    init(start: Int, visibleGroups: Int, viewport: CGSize, density: CoverWallDensity,
         phase: Int, itemCount: Int) {
        self.start = start
        duration = 0.32
        let side = viewport.width / CGFloat(density.columns)
        let center = CGPoint(x: viewport.width / (2 * side), y: viewport.height / (2 * side))
        var positions = [CGPoint]()
        var y = 0.0
        func add(_ x: Double, _ dy: Double) {
            positions.append(CGPoint(x: x, y: y + dy))
        }
        for offset in 0..<(visibleGroups * 3) {
            let band = start / density.columns + offset
            switch HomeCoverWallBand.layout(band, count: itemCount, density: density, phase: phase) {
            case .row(let indices):
                for column in indices.indices { add(Double(column) + 0.5, 0.5) }
                y += 1
            case .largeLeft:
                add(1, 1); add(2.5, 0.5); add(2.5, 1.5)
                y += 2
            case .largeRight:
                add(0.5, 0.5); add(2, 1); add(0.5, 1.5)
                y += 2
            }
        }
        func distance(_ point: CGPoint, from origin: CGPoint) -> Double {
            hypot(point.x - origin.x, point.y - origin.y)
        }
        let focus = positions.min { distance($0, from: center) < distance($1, from: center) } ?? center
        // Pack a miniature of the actual layout around the central artwork.
        // Include the partial bottom row but don't time the wave against offscreen bands.
        let radius = hypot(center.x + abs(center.x - focus.x), center.y + abs(center.y - focus.y))
        let step = min(0.095, 0.28 / max(1, radius))
        offsets = positions.map { point in
            CGSize(width: (center.x - point.x + Self.initialPitch * (point.x - focus.x)) * side,
                   height: (center.y - point.y + Self.initialPitch * (point.y - focus.y)) * side)
        }
        delays = positions.map { min(0.28, distance($0, from: focus) * step) }
    }

    func offset(for slot: Int) -> CGSize {
        let index = slot - start
        return offsets.indices.contains(index) ? offsets[index] : .zero
    }

    func animation(for slot: Int) -> Animation? {
        let offset = slot - start
        guard delays.indices.contains(offset) else { return nil }
        return .easeOut(duration: duration).delay(delays[offset])
    }
}

@MainActor final class AlbumScrollFeedback {
    private lazy var selection = UISelectionFeedbackGenerator()
    private var lastTick: CFTimeInterval = 0
    private var previousRow: Int?

    nonisolated static func row(at offset: CGFloat, width: CGFloat, columns: Int = 3) -> Int {
        guard width > 0, offset.isFinite else { return 0 }
        return Int((offset / (width / CGFloat(columns))).rounded())
    }

    // Track the snap positions even after the last case has entered the viewport.
    // A small dead band keeps a finger hovering at the midpoint from ticking twice.
    nonisolated static func favoriteSlots(offset: CGFloat, travel: CGFloat, step: CGFloat, count: Int) -> ClosedRange<Int> {
        guard step > 0, count > 1, offset.isFinite, travel.isFinite else { return 0...0 }
        let position = min(CGFloat(count - 1), max(0, min(offset, travel)) / step)
        return Int(position + 0.5)...Int(position + 0.6)
    }

    func observeFavorite(_ slots: ClosedRange<Int>, scrolling: Bool) {
        let prior = previousRow ?? slots.lowerBound
        let current = min(slots.upperBound, max(slots.lowerBound, prior))
        previousRow = current
        // One immediate tick per observed step. Never queue missed frames after a fling.
        guard scrolling, current > prior else { return }
        selection.selectionChanged()
        selection.prepare()
    }

    func observe(row: Int, scrolling: Bool) {
        defer { previousRow = row }
        // Extending the infinite wall can rebase the content by 36 groups.
        let now = CACurrentMediaTime()
        guard scrolling, let previousRow, row != previousRow,
              abs(row - previousRow) < 12, now - lastTick >= 0.09 else { return }
        lastTick = now
        selection.selectionChanged()
        selection.prepare()
    }
}

private extension WallEntrance {
    @MainActor func reveal(in state: Binding<WallEntrance?>) async {
        // SwiftUI can start a task before it commits the first hidden frame.
        await withCheckedContinuation { continuation in
            FrameRamp.nextFrame { continuation.resume() }
        }
        guard !Task.isCancelled else { return }
        state.wrappedValue = self
        try? await Task.sleep(for: .milliseconds(700))
    }
}

struct AlbumScrollMotion: ViewModifier {
    @Binding var moving: Bool
    var onInteraction: (() -> Void)? = nil
    @GestureState private var dragging = false
    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollPhaseChange { _, phase in
                moving = phase == .interacting || phase == .decelerating
                if phase == .interacting { onInteraction?() }
            }
        } else {
            content
                .simultaneousGesture(DragGesture(minimumDistance: 8).updating($dragging) { drag, active, _ in
                    active = abs(drag.translation.height) > abs(drag.translation.width)
                })
                .onChange(of: dragging) { _, busy in moving = busy }
        }
    }
}

/// A mounted cell can still display an image evicted from both artwork caches.
/// Let the zoom plane borrow that exact image, without retaining another cache.
@MainActor private enum WallImages {
    private static let mounted = NSMapTable<NSString, UIImage>.strongToWeakObjects()
    /// Temporary strong refs while the pinch plane is live, so opacity-0 source
    /// tiles and a remounted destination grid keep the same decoded pixels.
    private static var pinned: [String: UIImage] = [:]
    private static var owner: UUID?

    static func image(_ id: String, in session: UUID) -> UIImage? {
        let key = "\(session):\(id)"
        return pinned[key] ?? mounted.object(forKey: key as NSString)
    }

    static func note(_ image: UIImage, id: String, in session: UUID) {
        let key = "\(session):\(id)"
        mounted.setObject(image, forKey: key as NSString)
        if pinned[key] != nil { pinned[key] = image }
    }

    static func pin(_ image: UIImage, id: String, in session: UUID) {
        guard owner != nil else { return }
        let key = "\(session):\(id)"
        pinned[key] = image
        mounted.setObject(image, forKey: key as NSString)
    }

    static func pinExisting(_ id: String, in session: UUID) -> Bool {
        guard owner != nil else { return false }
        let key = "\(session):\(id)"
        if pinned[key] != nil { return true }
        guard let image = mounted.object(forKey: key as NSString) else { return false }
        pinned[key] = image
        return true
    }

    static func beginPinning() -> UUID {
        let token = UUID()
        owner = token
        return token
    }

    static func releasePins(_ token: UUID) {
        guard owner == token else { return }
        pinned.removeAll(keepingCapacity: true)
        owner = nil
    }

    static var pausesRefinement: Bool { owner != nil }
}

/// Independently rounded image layers can leave a physical pixel between
/// squares. Extend only the cropped image, keeping layout and hit bounds exact.
private struct WallTileClip: ViewModifier {
    let side: CGFloat
    var zoomScale: CGFloat? = nil
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        // The pinch plane scales and translates even whole-pixel base tiles.
        // Size the overlap in display pixels so it survives a full-page pinch-in.
        let pixels = max(1, side * displayScale * (zoomScale ?? 1))
        let bleed = zoomScale != nil || pixels != pixels.rounded() ? 1 / pixels : 0
        content.frame(width: side, height: side)
            .clipped()
            .scaleEffect(1 + bleed)
    }
}

// Fill a square first, then the page. The page and pinch plane must use
// the same part of a rectangular original, even on a landscape display.
private extension Image {
    var wallFill: some View {
        resizable().interpolation(.high).scaledToFill()
            .aspectRatio(1, contentMode: .fill)
    }
}

private struct WallLocalCover: View {
    let artwork: Artwork
    let side: CGFloat

    var body: some View {
        // A square MusicKit request can fit a rectangular original inside
        // the box. Size its short edge instead, then clip the long edge.
        let w = CGFloat(artwork.maximumWidth), h = CGFloat(artwork.maximumHeight)
        let ratio = w > 0 && h > 0 ? w / h : 1
        ArtworkImage(artwork, width: max(side, side * ratio), height: max(side, side / ratio))
    }
}

/// Hold one source for the visit. A reused cell starts with the same decoded
/// pixels as the CD shelf, even while a larger version is being requested.
private struct WallArtwork: View {
    let item: MusicCollection
    let sessionID: UUID
    let source: HomeCrateCoverSource
    let side: CGFloat
    let refine: Bool
    @Environment(\.displayScale) private var scale
    @State private var preview: UIImage?
    @State private var bitmap: UIImage?
    private let onCover: ((UIImage) -> Void)?

    private let moving: Bool

    init(item: MusicCollection, sessionID: UUID, source: HomeCrateCoverSource, side: CGFloat, refine: Bool,
         moving: Bool = false, onCover: ((UIImage) -> Void)? = nil) {
        self.onCover = onCover
        self.item = item
        self.sessionID = sessionID
        self.source = source
        self.side = side
        self.refine = refine
        self.moving = moving
        // Pin a warm cover on the first render. Copying the same image into
        // state from a task would invalidate every newly visible tile twice.
        let warm = Self.cachedPreview(for: item, source: source, sessionID: sessionID)
        if let warm { WallImages.note(warm, id: item.id, in: sessionID) }
        _preview = State(initialValue: warm)
    }

    fileprivate static func cachedPreview(for item: MusicCollection, source: HomeCrateCoverSource, sessionID: UUID) -> UIImage? {
        let pixels = ArtworkCache.homeCrateCoverPixelSize
        if let hit = WallImages.image(item.id, in: sessionID)
            ?? source.cachedArtwork(for: item)
            ?? ShownCover.image(artwork: item.artwork, official: item.officialQuery, pixels: [pixels])
            ?? ArtworkCache.shared.preview(for: item.artwork) {
            return hit
        }
        if case let .apple(url) = source { return ArtworkCache.shared.wallThumbnail(for: url) }
        return nil
    }

    var body: some View {
        let target = Int((side * scale).rounded(.up))
        if case .apple = source {
            // Five columns can cross the preview resolution on rotation.
            // Keep the displayed image mounted while only the request changes.
            let request = refine && target > ArtworkCache.homeCrateCoverPixelSize ? target : nil
            cover.task(id: request) {
                guard let target = request, (bitmap?.cgImage?.width ?? 0) < target,
                      let url = item.artwork?.url(width: target, height: target) else { return }
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                // Pinch plane and source grid must keep one stable bitmap.
                guard !WallImages.pausesRefinement else { return }
                guard let image = await ArtworkCache.shared.image(for: url, pixelSize: target),
                      !Task.isCancelled, !WallImages.pausesRefinement else { return }
                bitmap = image
                preview = nil
            }
        } else {
            cover
        }
    }

    @ViewBuilder private var cover: some View {
        let pixels = ArtworkCache.homeCrateCoverPixelSize
        if let image = bitmap ?? preview {
            Image(uiImage: image).wallFill
                .onChange(of: ObjectIdentifier(image), initial: true) { _, _ in
                    WallImages.note(image, id: item.id, in: sessionID)
                    onCover?(image)
                    guard bitmap == nil else { return }
                    ShownCover.note(image, artwork: item.artwork, official: item.officialQuery, pixels: pixels)
                }
        } else {
            // The same tile may outlive a failed request. A later prefetch can
            // supply a preview without interrupting an in-flight full request.
            let cached = Self.cachedPreview(for: item, source: source, sessionID: sessionID)
            Group {
                if let cached {
                    Image(uiImage: cached).wallFill
                } else if case let .apple(url) = source, let small = ArtworkCache.shared.wallThumbnail(for: url) {
                    Image(uiImage: small).wallFill
                } else if source == .local, let artwork = item.artwork {
                    WallLocalCover(artwork: artwork, side: side)
                } else {
                    item.artwork?.backgroundColor.map { Color(cgColor: $0) } ?? DS.homeBackground
                }
            }
            .task(id: moving) {
                var loaded = cached
                if loaded == nil, case let .apple(url) = source {
                    if moving, ArtworkCache.shared.wallThumbnail(for: url) != nil { return }
                    loaded = await ArtworkCache.shared.homeCrateImage(for: url)
                }
                if loaded == nil, !Task.isCancelled, source != .local {
                    loaded = await OfficialCoverStore.shared.image(for: item.officialQuery, pixelSize: pixels)
                }
                guard let loaded, !Task.isCancelled, bitmap == nil else { return }
                preview = loaded
            }
        }
    }
}

/// Capture the on-screen frame when a second pinch interrupts the snap.
final class ZoomPresentation {
    var frame: CGRect = .zero
}

private struct CoverWallZoom: ViewModifier {
    let items: [MusicCollection]
    let sessionID: UUID
    let density: CoverWallDensity
    let maximum: CoverWallDensity
    let size: CGSize
    let isActive: Bool
    @Environment(\.expandedHomeHeaderHeight) private var expandedHeaderHeight
    var returnTile: CGRect? = nil
    let position: () -> (first: Int, scrollY: CGFloat)
    let onPinch: (CoverWallPinch) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var tracking = false
    @State private var presentation = ZoomPresentation()
    @State private var pinToken: UUID?
    @State private var start: CoverWallPinch?
    @State private var frame = CGRect.zero
    @State private var expandingPage = false
    @State private var settling: UUID?
    @State private var landing: CoverWallDensity?
    /// Hide the source grid only after the zoom plane has painted its first frame.
    @State private var hideSource = false
    /// Stable tile side captured at pinch begin — avoids per-frame ceil jitter.
    @State private var planeBase: CGFloat = 0
    private var enabled: Bool { isActive && density != .random && !items.isEmpty }

    func body(content: Content) -> some View {
        let planeActive = start?.viewport == size && !reduceMotion && enabled
        let hideGrid = planeActive && hideSource
        let surface = content
            .transaction(value: size) { transaction in
                // The grid scale follows the system rotation. A page or pinch
                // still has to cancel its in-flight geometry change immediately.
                guard density == .one || start != nil || expandedHeaderHeight == nil else { return }
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
            // Freeze the underlying ScrollView while pinching so a cancelled or
            // settling pinch never reveals a drifted scroll offset.
            .scrollDisabled(start != nil || tracking)
            // Keep the source grid opaque until ZoomCovers paints, then hide
            // without an implicit fade so the handoff never shows a blank frame.
            .opacity(hideGrid ? 0 : 1)
            .transaction(value: hideGrid) { transaction in
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
            .overlay {
                if planeActive, let start {
                    ZoomCovers(items: items, sessionID: sessionID, pinch: start, frame: frame, presentation: presentation,
                               landing: landing, mix: landing == nil ? 0 : 1, baseSide: planeBase)
                        .clipped()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.identity)
                        .onAppear {
                            guard let token = pinToken else { return }
                            FrameRamp.nextFrame {
                                guard self.start != nil, self.pinToken == token else { return }
                                withoutAnimation { hideSource = true }
                            }
                        }
                }
            }
            .contentShape(Rectangle())
            .onChange(of: isActive) { _, active in if !active { reset() } }
            .onChange(of: sessionID) { _, _ in reset() }
            .onChange(of: items.count) { _, _ in reset() }
            .onChange(of: size) { _, _ in reset() }
            .onChange(of: maximum) { _, _ in reset() }
            .onDisappear { reset() }
        surface
            // At the last grid a closing pinch can start with a tiny spread
            // while the second finger lands. Ignore that initial wobble.
            .highPriorityGesture(MagnifyGesture(minimumScaleDelta: density == maximum ? 0.03 : 0.004)
                .updating($tracking) { _, active, _ in active = true }
                .onChanged { value in
                    // Don't swap in the zoom plane for a pinch that cannot move.
                    if start == nil && density == maximum && value.magnification <= 1 { return }
                    let fresh = start == nil || pinToken == nil
                    if fresh || (settling != nil && !expandingPage) {
                        begin(at: value.startLocation)
                    }
                    if fresh, let start, start.opensPage(at: start.frame(scale: value.magnification).width) {
                        // Mount ZoomCovers at fromFrame first so a fast spread animates instead of teleporting.
                        let scale = value.magnification
                        let token = pinToken
                        FrameRamp.nextFrame {
                            guard self.pinToken == token, self.start != nil, !expandingPage else { return }
                            track(scale)
                        }
                    } else {
                        track(value.magnification)
                    }
                }
                .onEnded { value in
                    guard start != nil, settling == nil || expandingPage else { return }
                    track(value.magnification)
                    finish(true)
                }, including: enabled ? .all : .subviews)
            .onChange(of: tracking) { _, active in if !active { finish(false) } }
    }

    private func begin(at point: CGPoint) {
        guard enabled, point.y.isFinite else { return }
        if settling != nil, var current = start,
           current.canResume(at: point, in: presentation.frame) {
            // Resume from the on-screen plane without tearing it down first.
            current.resume(at: point.y, visible: presentation.frame)
            start = current
            frame = presentation.frame
            planeBase = max(planeBase, presentation.frame.width > 0 ? presentation.frame.width : current.fromFrame.width, size.width / 3)
        } else {
            let anchor = position()
            start = CoverWallPinch(from: density, at: point, size: size, count: items.count,
                                   first: anchor.first, scrollY: anchor.scrollY, maximum: maximum,
                                   returnTile: returnTile)
            // Fresh pinch: keep source visible for one frame while the plane mounts.
            hideSource = false
            if let start {
                frame = start.frame(scale: 1)
                planeBase = max(start.fromFrame.width, size.width / 3)
            }
        }
        // A fast spread can cross the full-page threshold on its first event.
        // Animate from the visible tile even if no tracking frame was drawn.
        settling = nil
        landing = nil
        guard let start else { return }
        pinToken = WallImages.beginPinning()
        pinPlane(for: start, at: frame)
    }

    private func track(_ scale: CGFloat) {
        guard let start, start.viewport == size, scale > 0, scale.isFinite else { return }
        let next = start.frame(scale: scale)
        if expandingPage {
            guard !start.opensPage(at: next.width, alreadyOpen: true) else { return }
            // A deliberate reversal cancels the automatic flight, even mid-animation.
            expandingPage = false
            settling = nil
            withAnimation(reduceMotion ? nil : Motion.poolOpen) { frame = next }
        } else if start.opensPage(at: next.width), let page = start.landing(for: next) {
            expandingPage = true
            settle(start, to: page)
        } else {
            frame = next
        }
    }

    private func finish(_ commit: Bool) {
        guard let start, start.viewport == size else { return }
        if expandingPage {
            expandingPage = false
            if commit && enabled {
                // If the fingers lift first, the in-flight animation commits.
                // If the flight finished first, commit the page here.
                if settling == nil { apply(start.landing(for: frame)) }
                return
            }
        } else if settling != nil { return }
        let pinch = commit && enabled ? start.landing(for: frame) : nil
        settle(start, to: pinch)
    }

    private func settle(_ start: CoverWallPinch, to pinch: CoverWallPinch?) {
        let token = UUID()
        settling = token
        let targetLanding = pinch?.density == .one ? nil : pinch?.density
        // Pin all outgoing and destination (alternate) tiles BEFORE landing flips so mix 0->1 never flashes.
        if let pinch { pinPlane(for: pinch, at: pinch.toFrame, targetLanding: targetLanding) }
        let page = pinch?.density == .one || (start.source == .one && pinch != nil)
        let curve = page ? Motion.wallPageZoom : Motion.poolClose
        withAnimation(reduceMotion ? nil : curve, completionCriteria: .removed) {
            // Zoom into the original tile without swapping the outgoing neighbours.
            landing = targetLanding
            frame = pinch?.toFrame ?? start.fromFrame
        } completion: {
            guard settling == token else { return }
            settling = nil
            if !expandingPage { apply(pinch) }
        }
    }

    private func apply(_ pinch: CoverWallPinch?) {
        let targetLanding = pinch?.density == .one ? nil : (pinch?.density ?? landing)
        if let start {
            pinPlane(for: pinch ?? start, at: pinch?.toFrame ?? frame, targetLanding: targetLanding)
        }
        // Changing density unmounts this modifier. Transfer the pins to the
        // handoff before onPinch, and let a newer pinch supersede its release.
        if let token = pinToken {
            pinToken = nil
            FrameRamp.afterFrames(4) { WallImages.releasePins(token) }
        }
        withoutAnimation {
            if let pinch {
                onPinch(pinch)
            } else {
                // Reveal the source grid first, then drop ZoomCovers on the next frame so cancel never flashes.
                hideSource = false
            }
        }
        if pinch == nil {
            FrameRamp.nextFrame {
                guard self.pinToken == nil, self.settling == nil, !self.hideSource else { return }
                withoutAnimation { self.resetPlane() }
            }
        }
    }

    private func pinPlane(for pinch: CoverWallPinch, at frame: CGRect, targetLanding: CoverWallDensity? = nil) {
        let effectiveLanding = targetLanding ?? landing
        let window = pinch.window(in: frame, landing: effectiveLanding)
        var seen = Set<Int>()
        seen.reserveCapacity(window.rows.count * window.columns.count * 2 + 40)
        func pinIndex(_ idx: Int) {
            guard items.indices.contains(idx), seen.insert(idx).inserted else { return }
            let item = items[idx]
            if WallImages.pinExisting(item.id, in: sessionID) { return }
            let source = HomeCrateCoverSession.shared.source(for: item, sessionID: sessionID)
            if let cached = WallArtwork.cachedPreview(for: item, source: source, sessionID: sessionID) {
                WallImages.pin(cached, id: item.id, in: sessionID)
            }
        }
        for tile in pinch.tiles(in: window) {
            pinIndex(tile.index)
            if let alt = tile.alternate { pinIndex(alt) }
        }
        // Keep a full 5-column viewport neighbourhood warm around focus so newly exposed pinch-in tiles never flash.
        let focus = pinch.focus
        pinIndex(focus)
        let cols = max(pinch.source.columns, effectiveLanding?.columns ?? maximum.columns, 5)
        let span = cols * 6
        for delta in -span...span where delta != 0 {
            pinIndex(((focus + delta) % items.count + items.count) % items.count)
        }
    }

    private func reset() {
        expandingPage = false
        hideSource = false
        resetPlane()
        if let token = pinToken {
            pinToken = nil
            WallImages.releasePins(token)
        }
    }

    private func resetPlane() {
        expandingPage = false
        start = nil
        settling = nil
        landing = nil
        planeBase = 0
    }
}

/// One tile plane for both directions, including transitions into full-screen.
/// Apply a single transform to all cells, including the clipped edge cells.
struct ZoomCovers: View, Animatable {
    let items: [MusicCollection]
    let sessionID: UUID
    let pinch: CoverWallPinch
    var frame: CGRect
    let presentation: ZoomPresentation
    let landing: CoverWallDensity?
    var mix: CGFloat
    /// Captured once at pinch begin so scale/offset stay continuous across frames.
    var baseSide: CGFloat

    var animatableData: AnimatablePair<CGPoint.AnimatableData, AnimatablePair<CGFloat, CGFloat>> {
        get { .init(frame.origin.animatableData, .init(frame.width, mix)) }
        set {
            frame.origin.animatableData = newValue.first
            frame.size = CGSize(width: newValue.second.first, height: newValue.second.first)
            mix = newValue.second.second
        }
    }

    var body: some View {
        let _ = presentation.frame = frame
        let base = baseSide > 0 ? baseSide : pinch.fromFrame.width
        let scale = base > 0 ? frame.width / base : 1
        // Round down to a power of two. The overlap stays within 1–2 physical
        // pixels without rebuilding the tile plane on every gesture update.
        let zoomScale = CGFloat(sign: .plus, exponent: scale.exponent, significand: 1)
        ZoomTilePlane(items: items, sessionID: sessionID, pinch: pinch,
                      window: pinch.window(in: frame, landing: landing), base: base, mix: mix, zoomScale: zoomScale)
            .equatable()
            .frame(width: base, height: base, alignment: .topLeading)
            .scaleEffect(scale, anchor: .topLeading)
            .offset(x: frame.minX, y: frame.minY)
            .frame(width: pinch.viewport.width, height: pinch.viewport.height, alignment: .topLeading)
            .animationsDisabled()
    }
}

// Between row/column changes the grid stays still. Only the parent transform moves.
private struct ZoomTilePlane: View, Equatable {
    let items: [MusicCollection]
    let sessionID: UUID
    let pinch: CoverWallPinch
    let window: CoverWallPinch.Window
    let base, mix, zoomScale: CGFloat

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sessionID == rhs.sessionID && lhs.window == rhs.window
            && lhs.base == rhs.base && lhs.mix == rhs.mix && lhs.zoomScale == rhs.zoomScale
            && lhs.items.count == rhs.items.count && lhs.pinch == rhs.pinch
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(pinch.tiles(in: window)) { tile in
                artwork(tile.index, side: base)
                    .overlay {
                        if let next = tile.alternate {
                            artwork(next, side: base).opacity(mix)
                        }
                    }
                    .offset(tile.offset(side: base))
            }
        }
    }

    private func artwork(_ index: Int, side: CGFloat) -> some View {
        ZoomCover(item: items[index], sessionID: sessionID, side: side)
            .equatable()
            .id(items[index].id)
            .modifier(WallTileClip(side: side, zoomScale: zoomScale))
            .transition(.identity)
    }
}

private struct ZoomCover: View, Equatable {
    let item: MusicCollection
    let sessionID: UUID
    let side: CGFloat

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item.id == rhs.item.id && lhs.sessionID == rhs.sessionID && lhs.side == rhs.side
    }

    var body: some View {
        if let cached = WallImages.image(item.id, in: sessionID) {
            Image(uiImage: cached).wallFill
        } else {
            let source = HomeCrateCoverSession.shared.source(for: item, sessionID: sessionID)
            if let cached = WallArtwork.cachedPreview(for: item, source: source, sessionID: sessionID) {
                Image(uiImage: cached).wallFill
                    .onAppear { WallImages.pin(cached, id: item.id, in: sessionID) }
            } else {
                // refine:false keeps HD replacement off the pinch plane.
                WallArtwork(item: item, sessionID: sessionID, source: source, side: side, refine: false)
            }
        }
    }
}

/// The album pager and the lyric reader share a drag. Lock its direction
/// once, even if the finger turns or reverses before lifting.
private struct SleeveLyricsSwipe {
    private(set) var isOpen = false
    private(set) var progress: CGFloat = 0
    private(set) var locksPaging = false
    private var horizontal: Bool?
    var hasTouch: Bool { horizontal != nil }
    var isDragging: Bool { horizontal == true }

    mutating func update(translation: CGSize, width: CGFloat) {
        let first = !hasTouch
        if first {
            horizontal = Lyrics.isHorizontalDrag(translation)
                && (isOpen ? translation.width < 0 : translation.width > 0)
        }
        guard isDragging, width > 0 else { return }
        progress = min(1, max(0, (isOpen ? 1 : 0) + translation.width / width))
        // Cancel the pager's pan as soon as a right swipe wins. After that it
        // can only begin on a new touch, which may arrive before the snap finishes.
        locksPaging = (first && !isOpen) || progress > 0.5
    }

    func target(predictedX: CGFloat, width: CGFloat) -> Bool {
        guard isDragging, width > 0 else { return isOpen }
        return (isOpen ? width : 0) + predictedX > width / 2
    }

    mutating func settle(open: Bool) {
        horizontal = nil
        isOpen = open
        locksPaging = open
        progress = open ? 1 : 0
    }
}

/// Only an open reader on the playing album follows the queue across a boundary.
private struct SleeveLyricsFollow {
    private(set) var destination: String?

    mutating func advance(from: String?, to: String?, shown: String, open: Bool, available: (String) -> Bool) {
        guard open, from == (destination ?? shown) else { return }
        destination = to.flatMap { $0 != shown && available($0) ? $0 : nil }
    }
}

/// Each scroll target is one viewport. A page number is independent of the
/// album ID so both directions can wrap without duplicating collection data.
struct SingleAlbumWall: View {
    let maximum: CoverWallDensity
    let items: [MusicCollection]
    let coverSessionID: UUID
    let revision: Int
    let focusID: String?
    let playingAlbumID: String?
    let gridReturn: (id: String, size: CGSize, tile: CGRect)?
    let onPinch: (CoverWallPinch) -> Void
    let tracklistInsets: EdgeInsets
    @Binding var revealPending: Bool
    let isActive: Bool
    let onMotion: (Bool) -> Void
    let onFocus: (MusicCollection) -> Void
    let onPlayedAlbum: (MusicCollection) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Prepending to a paging ScrollView can move its content by the entire
    // inserted height. Keep the targets fixed and rebase only when at rest.
    private static let pages = -64..<65
    @State private var page = 0
    @State private var scrollTarget: Int? = 0
    @State private var origin: Int?
    @State private var paging = false
    @State private var feedback = AlbumScrollFeedback()
    @State private var swipe = SleeveLyricsSwipe()
    @State private var lyricsFollow = SleeveLyricsFollow()
    @GestureState private var dragLive = false
    /// Includes both the opening drag and the final frames of a return to the tracklist.
    @State private var lyricsMounted = false
    private var moving: Bool { paging && !swipe.isOpen && !swipe.isDragging && items.count > 1 }

    private var start: Int {
        origin ?? items.firstIndex(where: { $0.id == focusID }) ?? 0
    }

    private func index(_ position: Int) -> Int {
        HomeCoverWallBand.firstIndex(in: start + position, count: items.count, density: .one)
    }

    private func keepSelection() {
        if let i = items.firstIndex(where: { $0.id == focusID }) {
            origin = i - page
        }
    }

    /// t2005u: after the rebase the scroll view must actually return to position 0. Assigning
    /// scrollTarget = 0 does nothing when the binding already holds 0 (it is not written back while
    /// the user swipes), so the wall stayed near the end of pages and stopped after a few swipes.
    /// ScrollViewReader.scrollTo moves it regardless of the binding's current value.
    private func recenterIfNeeded(_ proxy: ScrollViewProxy) {
        guard abs(page) >= 7 else { return }
        withoutAnimation {
            origin = index(page)
            page = 0
            scrollTarget = 0
            proxy.scrollTo(0, anchor: .center)
        }
    }

    var body: some View {
        GeometryReader { geometry in
            if !items.isEmpty {
                let size = geometry.size
                let current = items[index(page)]
                ScrollViewReader { scrollProxy in
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(items.count == 1 ? 0..<1 : Self.pages, id: \.self) { position in
                            cover(at: index(position), size: size, focused: page == position)
                                .onGeometryChange(for: Bool.self) { proxy in
                                    let y = proxy.frame(in: .scrollView).midY
                                    return y >= 0 && y < size.height
                                } action: { centered in
                                    if centered { page = position }
                                }
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollDisabled(items.count == 1 || swipe.locksPaging)
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.paging)
                .defaultScrollAnchor(.center)
                .scrollPosition(id: $scrollTarget, anchor: .center)
                .modifier(AlbumScrollMotion(moving: $paging))
                // A drag attached to a child of the ScrollView can steal its vertical pan.
                .simultaneousGesture(lyricsSwipe(width: size.width))
                .onChange(of: dragLive) { _, live in
                    if !live, swipe.hasTouch { settleLyrics(swipe.isOpen) }
                }
                .onChange(of: isActive) { _, active in
                    if !active, swipe.hasTouch { settleLyrics(swipe.isOpen) }
                }
                .onChange(of: playingAlbumID) { previous, next in
                    lyricsFollow.advance(from: previous, to: next, shown: current.id, open: swipe.isOpen) { id in
                        items.contains { $0.id == id }
                    }
                }
                .onChange(of: current.id) { _, id in
                    let following = id == lyricsFollow.destination
                    lyricsFollow = SleeveLyricsFollow()
                    if following { return }
                    swipe = SleeveLyricsSwipe()
                    lyricsMounted = false
                }
                .onAppear { if origin == nil { origin = start; scrollProxy.scrollTo(0, anchor: .center) } }
                .onChange(of: revision) { _, _ in keepSelection() }
                .onChange(of: items.count) { _, _ in keepSelection() }
                .onChange(of: moving) { _, busy in
                    if busy { revealPending = false }
                    onMotion(busy)
                }
                .onDisappear {
                    if moving { onMotion(false) }
                    paging = false
                    swipe = SleeveLyricsSwipe()
                    lyricsFollow = SleeveLyricsFollow()
                    lyricsMounted = false
                }
                .onChange(of: page, initial: true) { _, position in
                    feedback.observe(row: position, scrolling: moving && isActive)
                }
                .task(id: isActive && !moving ? current.id : nil) {
                    guard isActive, !moving else { return }
                    recenterIfNeeded(scrollProxy)
                    onFocus(current)
                    guard items.count > 1 else { return }
                    var nearby = [items[index(page + 1)]]
                    if items.count > 2 { nearby.append(items[index(page - 1)]) }
                    _ = await ArtworkCache.shared.warmHomeAppleArtwork(nearby)
                }
                .modifier(CoverWallZoom(items: items, sessionID: coverSessionID, density: .one,
                                        maximum: maximum, size: size, isActive: isActive && !revealPending,
                                        returnTile: gridReturn.flatMap { $0.id == current.id && $0.size == size ? $0.tile : nil },
                                        position: { (index(page), 0) }, onPinch: onPinch))
                .opacity(revealPending && !reduceMotion ? 0 : 1)
                .task(id: isActive && revealPending) {
                    guard isActive, revealPending else { return }
                    if reduceMotion { revealPending = false; return }
                    await withCheckedContinuation { continuation in
                        FrameRamp.nextFrame { continuation.resume() }
                    }
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeOut(duration: 0.28)) { revealPending = false }
                }
                .accessibilityIdentifier("home.coverWall.single")
                }
            }
        }
    }

    private func lyricsSwipe(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: Lyrics.dragDistance, coordinateSpace: .global)
            .updating($dragLive) { _, live, _ in live = true }
            .onChanged { value in
                guard isActive, !moving, !revealPending else { return }
                swipe.update(translation: value.translation, width: width)
                if swipe.isDragging && !lyricsMounted { lyricsMounted = true }
            }
            .onEnded { value in
                settleLyrics(swipe.target(predictedX: value.predictedEndTranslation.width, width: width))
            }
    }

    private func settleLyrics(_ open: Bool) {
        if !open { lyricsFollow = SleeveLyricsFollow() }
        guard swipe.isDragging || swipe.isOpen != open else {
            if swipe.hasTouch { swipe.settle(open: open) }
            return
        }
        if open { lyricsMounted = true }
        withAnimation(reduceMotion ? nil : Motion.retract, completionCriteria: .removed) {
            swipe.settle(open: open)
        } completion: {
            // A new gesture may already have taken over this animation.
            if !swipe.isOpen && !swipe.isDragging { lyricsMounted = false }
        }
    }

    private func cover(at slot: Int, size: CGSize, focused: Bool) -> some View {
        let item = items[slot]
        return PrintedSleeve(item: item, sessionID: coverSessionID, size: size, insets: tracklistInsets,
                             scrolling: moving || !focused, settled: focused && isActive && !moving && !revealPending,
                             revision: revision, progress: focused ? swipe.progress : 0,
                             lyricsMounted: focused && lyricsMounted, onPlayedAlbum: onPlayedAlbum,
                             destination: lyricsFollow.destination, onFollowAlbum: followLyrics)
            .id(item.id)
            .frame(width: size.width, height: size.height)
            .clipped()
            .scaleEffect(revealPending && !reduceMotion ? 0.86 : 1)
            .contentShape(Rectangle())
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(item.title)，\(item.artist)")
            .accessibilityIdentifier("home.cover.\(item.id)")
            .accessibilityActions {
                if focused && isActive && !moving {
                    Button(swipe.isOpen ? L("返回封面") : L("歌词")) { settleLyrics(!swipe.isOpen) }
                }
            }
    }

    private func followLyrics(_ id: String) {
        guard swipe.isOpen, lyricsFollow.destination == id, playingAlbumID == id,
              let target = items.firstIndex(where: { $0.id == id }) else { return }
        // Rebase the current slot after the old words have disappeared. Keep the reader open.
        origin = target - page
    }
}

/// Keep the first songs in place until playback reaches a row below the visible list.
private enum SleeveTrackLine: Hashable {
    case side(String)
    case track(Int)

    static func visible(count: Int, current: Int?, height: CGFloat, lineHeight: CGFloat) -> [Self] {
        guard count > 0, lineHeight > 0, height >= lineHeight else { return [] }
        let index = current.flatMap { (0..<count).contains($0) ? $0 : nil } ?? 0
        let split = CaseTrackPage.sideBStart(count: count)
        let oneSide = Int((height - DS.albumHeadingGap) / lineHeight) - 1
        let bothSides = Int((height - DS.coverGap - 2 * DS.albumHeadingGap) / lineHeight) - 2

        // Show B alongside A only if at least its first song also fits. For a
        // longer record, follow playback within the current side like the CD insert.
        let range: Range<Int>
        let capacity: Int
        if split < bothSides {
            range = 0..<count
            capacity = bothSides
        } else {
            range = index < split ? 0..<split : split..<count
            capacity = max(1, oneSide)
        }
        let first = max(range.lowerBound, index + 1 - capacity)
        let end = min(range.upperBound, first + capacity)
        var lines: [Self] = []
        for i in first..<end {
            if oneSide > 0 && (i == first || i == split) {
                lines.append(.side(i < split ? "A" : "B"))
            }
            lines.append(.track(i))
        }
        return lines
    }
}

private struct PrintedSleeve: View {
    /// Single-album lyrics dissolve only at the screen's bottom edge, not above the playback bars.
    static let bottomEdgeFade: CGFloat = 44
    let item: MusicCollection
    let sessionID: UUID
    let size: CGSize
    let insets: EdgeInsets
    let scrolling: Bool
    let settled: Bool
    let revision: Int
    let progress: CGFloat
    let lyricsMounted: Bool
    let onPlayedAlbum: (MusicCollection) -> Void
    let destination: String?
    let onFollowAlbum: (String) -> Void
    @EnvironmentObject private var music: AppleMusicStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var lineHeight: CGFloat = 36   // t2002u: restored pre-clean row height for 34pt titles
    /// t2020u: non-nil only on the unfolded (inner) Duo display
    @Environment(\.expandedHomeHeaderHeight) private var expandedHomeHeaderHeight
    @Environment(\.homeToolsEdge) private var toolsEdge
    @State private var rows: [(song: Song, title: String, duration: String?)] = []
    @State private var songs: [Song] = []
    @State private var revealed = false
    @State private var cover: CGImage?
    @State private var sampledInk: Color?

    var body: some View {
        let source = HomeCrateCoverSession.shared.source(for: item, sessionID: sessionID)
        let side = source == .local ? max(size.width, size.height) : size.width
        WallArtwork(item: item, sessionID: sessionID, source: source, side: side, refine: settled,
                    onCover: { cover = $0.cgImage })
            .frame(width: size.width, height: size.height)
            .blur(radius: DS.sleeveLyricsBlur * progress, opaque: true)
            .colorMultiply(Color(white: 1 - Double(progress) * AlbumColorBackdrop.dimming(for: item.id)))
            .accessibilityHidden(true)
            .overlay { pages }
            .task(id: cover.map(ObjectIdentifier.init)) {
                guard let cover else { return }
                let sample = await Task.detached(priority: .utility) { ThemeColor.fromCoverPixels(cover) }.value
                guard !Task.isCancelled, let sample else { return }
                sampledInk = ThemeColor.color(ThemeColor.deepen(sample, page: 0, target: 6))
            }
            .task(id: settled ? revision : nil) {
                guard settled else { return }
                await load()
            }
            .onChange(of: scrolling) { _, busy in
                if busy { revealed = false }
            }
            .task(id: settled && !rows.isEmpty) {
                guard settled, !rows.isEmpty, !revealed else { return }
                do { try await Task.sleep(for: Motion.sleeveHold) } catch { return }
                if !Task.isCancelled { revealed = true }
            }
    }

    // Pausing clears the ink without losing the position in a long tracklist.
    private var currentIndex: Int? {
        // Resolve identical titles on different releases by the player IDs first, as in detail.
        for case let id? in [music.currentSongID, music.currentCatalogID, music.currentSongCatalogID] {
            if let index = rows.firstIndex(where: { $0.song.id == id }) { return index }
        }
        guard music.hasCurrentTrack, !DemoLibrary.isDemo(item) else { return nil }
        return rows.firstIndex { music.isCurrent($0.song) }
    }

    /// t2040u: only the outer screen (side tools, not the unfolded inner display).
    private var outerTracklistShift: CGFloat {
        guard toolsEdge != nil, expandedHomeHeaderHeight == nil else { return 0 }
        let rail = DS.sideToolSize + DS.contentInset + DS.miniPlayerGap
        return toolsEdge == .trailing ? -rail / 2 : rail / 2
    }

    private var tracklist: some View {
        let current = currentIndex
        let playing = music.isPlaying ? current : nil
        let available = size.height - insets.top - insets.bottom - 2 * DS.coverGap
        let lines = SleeveTrackLine.visible(count: rows.count, current: current, height: available, lineHeight: lineHeight)
        let ink = sampledInk ?? PlayheadColor.tint(for: item) ?? DS.accent
        return VStack(spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.element) { position, line in
                switch line {
                case .side(let letter):
                    sleeveLine(letter, position: position, count: lines.count)
                        .foregroundStyle(Color.white)
                        .padding(.top, position == 0 ? 0 : DS.coverGap)
                        .padding(.bottom, DS.albumHeadingGap)
                case .track(let i):
                    sleeveLine(rows[i].title, number: i + 1, duration: rows[i].duration,
                               position: position, count: lines.count)
                        .foregroundStyle(i == playing ? ink : Color.white)
                }
            }
        }
        .frame(width: max(1, size.width - 2 * DS.contentInset))
        .fixedSize(horizontal: false, vertical: true)
        // t2040u: Duo outer screen — the bottom mini player is pushed left by the right side rail
        // (search / layout / settings). Device screenshot 15:44: track text centre ≈ 232 pt (screen centre),
        // mini-player capsule ≈ 20…355 pt, centre ≈ 187.5 pt. Shift the track text onto the player's centre.
        .offset(x: outerTracklistShift)
        .padding(.top, insets.top)
        .padding(.bottom, insets.bottom)
        .animation(reduceMotion || !revealed ? nil : Motion.poolClose, value: lines)
    }

    private func sleeveLine(_ title: String, number: Int? = nil, duration: String? = nil,
                            position: Int, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 2 * DS.albumHeadingGap) {
            if let number {
                Text(verbatim: String(format: "%02d", number)).fixedSize()
            }
            Text(verbatim: title)
                .lineLimit(1)
                .truncationMode(.tail)
            if let duration {
                Text(verbatim: duration).fixedSize()
            }
        }
        .sideATextStyle(.sleeveTrack, weight: .semibold)   // t2004u: 34pt system font, semibold 600, normal width
        .fixedSize(horizontal: false, vertical: true)
        .frame(height: lineHeight)
        .offset(y: revealed || reduceMotion ? 0 : 5)
        .opacity(revealed ? 1 : 0)
        .animation(reduceMotion ? nil : (revealed ? Motion.sleeveReveal(index: position, count: count) : Motion.poolClose),
                   value: revealed)
    }

    private func load() async {
        let songs: [Song]
        let group = music.homeSingleGroups[item.id]
        do {
            if let group { songs = try await group.load() }
            else { songs = try await TrackPrefetch.shared.firstSongs(item) }
        } catch let partial as IncompleteTracklist {
            songs = partial.songs
        } catch {
            // A failed request must leave the original artwork visible.
            return
        }
        guard !Task.isCancelled else { return }
        display(songs)
        if case .album(_, catalog: false) = item, !DemoLibrary.isDemo(item),
           group == nil, let full = await TrackPrefetch.shared.completedCatalog(item, shown: songs),
           !Task.isCancelled, full.map(\.id) != songs.map(\.id) {
            display(full)
        }
    }

    private func display(_ songs: [Song]) {
        guard !songs.isEmpty else { return }
        self.songs = songs
        rows = songs.enumerated().map { index, song in
            let line = CaseTrackPage.Line(id: index, rawTitle: song.title, artist: song.artistName,
                                          duration: DemoLibrary.lyricsDuration(for: song) ?? song.duration)
            return (song, line.title.uppercased(), line.durationText)
        }
    }
}

// MARK: - One-cover tracklist and lyrics

private extension PrintedSleeve {
    var sleeveLyricsSong: Song? {
        if music.currentQueueAlbumID == item.id, let current = music.currentSong { return current }
        let current = currentIndex
        return LyricsTarget.index(count: songs.count, isCurrent: { $0 == current },
                                  playable: { songs[$0].playParameters != nil }).map { songs[$0] }
    }

    var pages: some View {
        ZStack {
            tracklist
                .frame(width: size.width, height: size.height)
                .clipped()
                .contentShape(Rectangle())
                .onTapGesture { location in
                    let hitTitle = abs(location.y - size.height / 2) <= (max(lineHeight, 44) + 24) / 2
                    playTappedAlbum(single: hitTitle && songs.count == 1 ? songs.first : nil)
                }
                .allowsHitTesting(settled && !lyricsMounted)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { playTappedAlbum() }
                .accessibilityHidden(lyricsMounted)
                .offset(x: progress * size.width)

            if lyricsMounted {
                ZStack(alignment: .top) {
                    if let song = sleeveLyricsSong {
                        let next = destination.flatMap { $0 == item.id ? nil : $0 }
                        SleeveLyricsReader(target: next.map(SleeveLyricsChange.Target.album)
                                            ?? .track(song, preview: !music.isCurrent(song)),
                                           songs: songs, item: item, onPlayedAlbum: onPlayedAlbum,
                                           onFollowAlbum: onFollowAlbum)
                    } else {
                        LyricsPanel.emptyText
                    }
                }
                // Only the album pager is locked. Unsynced lyrics have their own ScrollView.
                .environment(\.isScrollEnabled, true)
                .environment(\.detailLive, settled)
                .environment(\.detailTheme, .onColor)
                .environment(\.lyricsFontSizeOverride, expandedHomeHeaderHeight != nil ? 34 : nil)
                .padding(.top, insets.top)
                // t2055u: single-album lyrics run to the screen's bottom edge (no bottom inset reserved for the
                // mini player / safe area) and dissolve near that edge instead of ending above the playback bar.
                .padding(.trailing, toolsEdge == .trailing ? DS.sideToolSize + 2 * DS.contentInset : 0)
                .padding(.leading, toolsEdge == .leading ? DS.sideToolSize + 2 * DS.contentInset : 0)
                .frame(width: size.width, height: size.height)
                .mask {
                    GeometryReader { g in
                        // Reuse the lyrics viewport fade (mirrored to the bottom) instead of a separate gradient.
                        Color.black.modifier(LyricsViewportMask(
                            height: min(g.size.height, Self.bottomEdgeFade), edge: .bottom))
                    }
                }
                .offset(x: (progress - 1) * size.width)
                .allowsHitTesting(settled && progress == 1)
                .transition(.identity)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    /// A single's title targets the exact song. The rest of the cover uses the home's album order.
    func playTappedAlbum(single song: Song? = nil) {
        let current = song.map { music.isCurrent($0) } ?? (music.hasCurrentTrack
            && music.currentAlbumTitle.caseInsensitiveCompare(item.title) == .orderedSame)
        OpenHaptic.fire()
        let request = music.reservePlaybackRequest()
        Task { @MainActor in
            if current {
                await music.togglePlayback(request: request)
                return
            }
            if let song {
                await music.play(song, in: [song], fromCatalog: item.isCatalog, collection: item, request: request)
            } else {
                await music.playCollection(item, shuffle: false, request: request, homeOrder: true)
            }
            // A delayed or rejected request must not retarget the mini player's detail sheet.
            guard music.isCurrentPlaybackRequest(request), music.playbackRequestAccepted else { return }
            onPlayedAlbum(item)
        }
    }
}

/// Keep one panel mounted. Its replacement is chosen at the end of the fade,
/// so two quick skips cannot expose the intervening song, even on a cache hit.
private struct SleeveLyricsChange {
    enum Target: Equatable {
        case track(Song, preview: Bool)
        case album(String)
    }

    private(set) var displayed: Target?
    private(set) var generation = 0
    private(set) var isVisible = false
    private var pending: Target?
    var isFadingOut: Bool { pending != nil }

    mutating func select(_ target: Target) {
        if isFadingOut {
            pending = target
        } else if case .track(let old, _) = displayed, case .track(let new, false) = target, old.id == new.id {
            // Tapping a preview line starts this very song. Keep its seek and scroll position.
            displayed = target
        } else if isVisible {
            pending = target
            isVisible = false
        } else {
            generation &+= 1
            displayed = target
        }
    }

    mutating func finishFade(_ token: Int) {
        guard generation == token, let pending else { return }
        self.pending = nil
        generation &+= 1
        displayed = pending
    }

    mutating func reveal(_ token: Int) {
        guard generation == token, !isFadingOut, case .track = displayed else { return }
        isVisible = true
    }
}

private struct SleeveLyricsReader: View {
    let target: SleeveLyricsChange.Target
    let songs: [Song]
    let item: MusicCollection
    let onPlayedAlbum: (MusicCollection) -> Void
    let onFollowAlbum: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var change = SleeveLyricsChange()
    @State private var showSpinner = false

    var body: some View {
        let generation = change.generation
        ZStack(alignment: .top) {
            if case .track(let song, let preview) = change.displayed {
                LyricsPanel(song: song, songs: songs, collection: item,
                            albumTitle: song.albumTitle ?? item.title, fromCatalog: item.isCatalog,
                            presentation: preview ? .sleevePreview : .sleeve,
                            onPlayedAlbum: onPlayedAlbum,
                            onReady: {
                                withAnimation(reduceMotion ? nil : .easeIn(duration: Lyrics.songChangeFade)) {
                                    change.reveal(generation)
                                }
                            },
                            topExtend: max(0, Lyrics.topViewportFade - Lyrics.topInset))
                    .id(generation)
                    .transition(.identity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .opacity(change.isVisible ? 1 : 0)
        .allowsHitTesting(change.isVisible)
        .accessibilityHidden(!change.isVisible)
        .overlay {
            if !change.isVisible && !change.isFadingOut && showSpinner { ProgressView() }
        }
        .task(id: generation) {
            showSpinner = false
            do { try await Task.sleep(for: .seconds(2 * Lyrics.songChangeFade)) } catch { return }
            if !change.isVisible && !change.isFadingOut { showSpinner = true }
        }
        .onChange(of: target, initial: true) { _, next in
            var updated = change
            updated.select(next)
            guard !change.isFadingOut, updated.isFadingOut else { change = updated; return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: Lyrics.songChangeFade),
                          completionCriteria: .removed) {
                change = updated
            } completion: {
                change.finishFade(generation)
            }
        }
        .onChange(of: change.displayed) { _, displayed in
            if case .album(let id) = displayed, displayed == target { onFollowAlbum(id) }
        }
    }
}

/// The wall uses square slots with no gaps.
struct CoverWallRow<Content: View>: View {
    let band: HomeCoverWallBand
    let width: CGFloat
    @ViewBuilder let content: (Int, CGFloat) -> Content

    var body: some View {
        let side = width / 3
        HStack(spacing: 0) {
            switch band {
            case let .row(indices):
                ForEach(indices, id: \.self) { index in
                    tile(index, width / CGFloat(indices.count))
                }
            case let .largeLeft(large, top, bottom):
                tile(large, width - side)
                pair(top, bottom, side)
            case let .largeRight(top, large, bottom):
                pair(top, bottom, side)
                tile(large, width - side)
            }
        }
    }

    private func pair(_ top: Int, _ bottom: Int, _ side: CGFloat) -> some View {
        VStack(spacing: 0) {
            tile(top, side)
            tile(bottom, side)
        }
    }

    private func tile(_ index: Int, _ size: CGFloat) -> some View {
        // Artwork clips inside its button. Allow the entire square to travel
        // across slot boundaries during launch without moving the scroll view.
        content(index, size)
            .frame(width: size, height: size)
    }
}

/// 461: home crate-dig preview. Camera, fil, pull and springs are a straight
/// port of Vinyle Stack (`config.js`, `scene.js` `creerRig` / `appliquer`,
/// `bac.js`). Only the sleeves are replaced with our existing jewel cases.
/// 481: a tap opens the detail as a native cover-vertical sheet (same class as the mini bar).

/// Playback changes are separate from the CD the user is browsing.
struct CratePlaybackSelection: Equatable, Codable {
    let trackID: String
    let collectionID: String?
    let albumTitle: String
    let artist: String

    func index(in items: [MusicCollection]) -> Int? {
        if let collectionID, let index = items.firstIndex(where: { $0.id == collectionID }) {
            return index
        }
        func normalized(_ text: String) -> String {
            text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        let title = normalized(albumTitle)
        guard !title.isEmpty else { return nil }
        let matches = items.indices.filter { normalized(items[$0].title) == title }
        if matches.count == 1 { return matches.first }
        let name = normalized(artist)
        guard !name.isEmpty else { return nil }
        let exact = matches.filter { normalized(items[$0].artist) == name }
        return exact.count == 1 ? exact.first : nil
    }
}

/// A shelf position request never changes or impersonates the playback selection.
struct CrateBrowseRequest: Equatable {
    let collectionID: String
    let token = UUID()
}

struct CratePlaybackFollowState {
    private var applied: CratePlaybackSelection?
    private var appliedIndex: Int?

    mutating func target(for selection: CratePlaybackSelection?, in items: [MusicCollection],
                         dragging: Bool) -> Int? {
        guard let selection else {
            applied = nil
            appliedIndex = nil
            return nil
        }
        guard !dragging else { return nil }
        guard let index = selection.index(in: items) else {
            applied = nil
            appliedIndex = nil
            return nil
        }
        guard selection != applied || index != appliedIndex else { return nil }
        applied = selection
        appliedIndex = index
        return index
    }
}

/// Tunables copied from https://vinyle-stack.vercel.app/js/config.js
private enum VS {
    static let pochetteH: CGFloat = 200
    // Keep the gap between shells constant when the shell thickness changes.
    static let gapMM: CGFloat = 18.975
    static let pitch = (JewelCase.caseDepth + gapMM) * pochetteH / JewelCase.caseHeight
    static let avant: CGFloat = 1150
    static let arriere: CGFloat = 1450
    static var total: CGFloat { avant + arriere }
    static let yawBase: Double = -90
    static let el: Double = 30
    static let az: Double = -45
    static let fov: Double = 0.6
    static let decalageX: CGFloat = 40
    static let decalageY: CGFloat = 60
    static let pullCote: CGFloat = 190
    static let pullLift: CGFloat = 13
    static let straighten: Double = 0.12
    static let entrainement: [CGFloat] = [1, 0.10, 0.05]
    static let aleaYaw = 1.7, aleaLean = 1.4
    static let aleaCote: CGFloat = 3.5, aleaPas: CGFloat = 2.4
    static let friction: CGFloat = 0.90
    static let drag: CGFloat = 2.2
    static let sortieK: CGFloat = 0.14, sortieD: CGFloat = 0.64
    static let retourK: CGFloat = 0.04, retourD: CGFloat = 0.66
    static let seuil: CGFloat = 0.95
    static let frameDt: CFTimeInterval = 1.0 / 60.0
    /// 462: zoom the same isometric view a bit so our jewel cases read larger.
    /// Does not change el / az / fov — those stay the site's 30° / -45° / 0.6°.
    static let taille: CGFloat = 1.28
    static let duoInnerZoom: CGFloat = 1.10
    /// 471: lift the whole file in screen space (y down, so negative is up).
    /// Applied after projection so el / az / fov, case size and +Z pull stay put.
    /// 473: ease the row down 16pt from that 56pt lift — a small nudge, not
    /// back to the pre-471 height.
    /// Leave room for the artist on shorter side-toolbar layouts. Projection,
    /// hit tests and the initial artwork window all use the same translation.
    static func rowLiftY(sideTools: Bool) -> CGFloat { sideTools ? 24 : -8 }

    static func echelleEcran(_ w: CGFloat, _ h: CGFloat) -> CGFloat {
        max(0.62, min(1.25, min(w, h * 1.45) / 1180))
    }

    /// Deterministic `bruit(graine)` from bac.js: `sin(seed*12.9898)*43758.5453` folded to [-1, 1].
    static func bruit(_ seed: Double) -> Double {
        let x = sin(seed * 12.9898) * 43758.5453
        return (x - floor(x)) * 2 - 1
    }

    static func smooth(_ a: CGFloat, _ b: CGFloat, _ x: CGFloat) -> CGFloat {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Conservative interval, expanded for the deterministic pitch jitter.
    /// The original exact visibility tests still run on every candidate.
    static func visibleIndices(count: Int, scroll: CGFloat) -> Range<Int> {
        let lower = max(0, min(count, Int(floor((-scroll - aleaPas) / pitch))))
        let upper = max(lower, min(count, Int(ceil((total - scroll + aleaPas) / pitch)) + 1))
        return lower..<upper
    }

    static func verticalIndices(count: Int, position: CGFloat) -> Range<Int> {
        let slot = min(count, max(0, Int(position.rounded(.down))))
        return max(0, slot - 5)..<min(count, slot + 7)
    }
}

/// Only a pulled CD changes its rotation. Unpulled cases reuse this orientation.
private struct CrateVariation {
    let restingRotation: simd_quatf
    let stepOffset: CGFloat
    let sideOffset: CGFloat
    let yaw: Double
    let lean: Float

    init(index: Int) {
        stepOffset = CGFloat(VS.bruit(Double(index + 307))) * VS.aleaPas
        sideOffset = CGFloat(VS.bruit(Double(index + 211))) * VS.aleaCote
        yaw = VS.bruit(Double(index + 1)) * VS.aleaYaw
        lean = Float(VS.bruit(Double(index + 101)) * VS.aleaLean * .pi / 180)
        restingRotation = VinyleCamera.rotationYZX(yaw: Float((VS.yawBase + yaw) * .pi / 180), lean: lean)
    }

    func rotation(pull: CGFloat) -> simd_quatf {
        guard pull != 0 else { return restingRotation }
        let angle = VS.yawBase + 45 * Double(pull) * VS.straighten + yaw
        return VinyleCamera.rotationYZX(yaw: Float(angle * .pi / 180), lean: lean)
    }
}

/// Perspective camera matching `creerRig().appliquer()`: Euler YXZ, elevation
/// taken negative, azimuth taken as stored (az = -45 → yaw -45°), fov 0.6°,
/// view offset `setViewOffset(W, H, -dx, -dy, W, H)` with decalage [40, 60].
private struct VinyleCamera {
    let W: CGFloat
    let H: CGFloat
    let base: CGFloat
    let caseSize: CGSize
    let cam: SIMD3<Float>
    let qInv: simd_quatf
    let m00, m08, m11, m19: Float
    /// Unit screen direction of world +X (the fil), y down. Used as the drag axis.
    private(set) var filAxis = CGVector.zero

    init(width W: CGFloat, height H: CGFloat, innerDisplay: Bool = false) {
        let W = max(W, 1), H = max(H, 1)
        self.W = W
        self.H = H
        let scale = VS.echelleEcran(W, H) * VS.taille
        let caseH = VS.pochetteH * scale
        let caseW = caseH * JewelCase.caseWidth / JewelCase.caseHeight
        // Round the face before projection so the shell, artwork and hit tests agree.
        if innerDisplay {
            caseSize = CGSize(width: (caseW * VS.duoInnerZoom).rounded(),
                              height: (caseH * VS.duoInnerZoom).rounded())
        } else {
            caseSize = CGSize(width: caseW, height: caseH)
        }
        let base = innerDisplay ? caseSize.height / VS.pochetteH : scale
        self.base = base
        let hauteurVisible = H / base
        let D = hauteurVisible / (2 * tan(VS.fov * Double.pi / 180 / 2))

        // Three.js Quaternion.setFromEuler(Euler(-el, az, 0, "YXZ"))
        let q = Self.quatYXZ(x: Float(-VS.el * .pi / 180),
                             y: Float(VS.az * .pi / 180))
        self.qInv = q.inverse
        let forward = q.act(SIMD3<Float>(0, 0, 1))
        self.cam = forward * Float(D)

        let near = max(D * 0.3, D - 6000)
        let top0 = near * tan(VS.fov * Double.pi / 180 / 2)
        let height = 2 * top0
        let width = Double(W / H) * height
        var left = -0.5 * width
        var top = top0
        left += Double(-VS.decalageX) * width / Double(W)
        top  -= Double(-VS.decalageY) * height / Double(H)
        let right = left + width
        let bottom = top - height
        let m00 = Float(2 * near / (right - left))
        let m08 = Float((right + left) / (right - left))
        let m11 = Float(2 * near / (top - bottom))
        let m19 = Float((top + bottom) / (top - bottom))
        self.m00 = m00
        self.m08 = m08
        self.m11 = m11
        self.m19 = m19

        let a = project(.zero), b = project(SIMD3<Float>(100, 0, 0))
        let ax = b.x - a.x, ay = b.y - a.y
        let len = max(hypot(ax, ay), 0.0001)
        self.filAxis = CGVector(dx: ax / len, dy: ay / len)
    }

    /// Three.js YXZ with the camera's fixed zero roll.
    static func quatYXZ(x: Float, y: Float) -> simd_quatf {
        let c1 = cos(x / 2), s1 = sin(x / 2)
        let c2 = cos(y / 2), s2 = sin(y / 2)
        return simd_quatf(ix: s1 * c2, iy: c1 * s2, iz: -s1 * s2, r: c1 * c2)
    }

    func worldToCam(_ p: SIMD3<Float>) -> SIMD3<Float> {
        qInv.act(p - cam)
    }

    /// Conservative world-X limit for unpulled cases. Even at the farthest
    /// depth, allow a full case beyond either edge plus both placement jitters.
    func restingReach(caseWidth: CGFloat) -> CGFloat {
        let distance = CGFloat(simd_length(cam))
        let minScale = base * distance / (distance + VS.total)
        let halfSpan = (W / 2 + abs(VS.decalageX) + caseWidth) / minScale
        let horizontal = abs(CGFloat(cos(VS.az * .pi / 180)))
        return (halfSpan + VS.aleaCote) / horizontal + VS.aleaPas
    }

    /// CSS pixels, y down, matching `rig.projeter`.
    func project(_ p: SIMD3<Float>) -> CGPoint {
        let c = worldToCam(p)
        let w = -c.z
        guard abs(w) > 1e-8 else { return .zero }
        let ndcX = (m00 * c.x + m08 * c.z) / w
        let ndcY = (m11 * c.y + m19 * c.z) / w
        return CGPoint(x: CGFloat(ndcX + 1) / 2 * W,
                       y: CGFloat(1 - ndcY) / 2 * H)
    }

    /// Fil `s` that places the focused rest a little left of centre, so a
    /// +Z pull (bac.js, same heading and cote) lands nearer the horizontal
    /// mid-point instead of the right edge. The whole file shifts with it.
    func sampleFocal() -> CGFloat {
        let rest = project(SIMD3<Float>(0, Float(VS.pochetteH * 0.45), 0))
        let pulled = project(SIMD3<Float>(0, Float(VS.pochetteH * 0.45 + VS.pullLift), Float(VS.pullCote)))
        // ~65% of the pull's screen-x: noticeably more central, not enough to
        // drag the left of the row off-screen or change the pull direction.
        let cx = W / 2 - (pulled.x - rest.x) * 0.65
        let cy = H / 2
        var best = CGFloat.greatestFiniteMagnitude
        var sFocal: CGFloat = VS.total / 2
        var s: CGFloat = 0
        while s <= VS.total {
            let p = project(SIMD3<Float>(Float(s - VS.avant), Float(VS.pochetteH * 0.45), 0))
            let d = (p.x - cx) * (p.x - cx) + (p.y - cy) * (p.y - cy)
            if d < best { best = d; sFocal = s }
            s += 8
        }
        return sFocal
    }

    /// Object-local → world, Euler YZX as in bac.js `rotation.set(0, yaw, lean, "YZX")`.
    static func rotationYZX(yaw: Float, lean: Float) -> simd_quatf {
        let qy = simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0))
        let qz = simd_quatf(angle: lean, axis: SIMD3<Float>(0, 0, 1))
        return qz * qy
    }

    /// Pure 2D affine: map a view rectangle onto a screen parallelogram.
    /// Translation lives in m41/m42 (Core Animation's tx/ty). m14, m24 and m34
    /// stay 0 so there is no perspective divide — 462 put tx into m14/m24 and
    /// stretched cases into white strips; 463's 3D RotY/RotX still produced a
    /// vanishing point (near-large, far-small). This stays isometric.
    static func affineMap(size: CGSize, tl: CGPoint, tr: CGPoint, bl: CGPoint) -> CATransform3D {
        JewelCaseOrbit.affineMap(size: size, tl: tl, tr: tr, bl: bl)
    }
}

private struct CratePose {
    let index: Int
    let caseW, caseH, thickness: CGFloat
    // Seven projected corners define all six planes. Keep the compact geometry
    // through filtering and gesture capture, then expand only the planes needed.
    let faceTL, faceTR, faceBL, faceBR, backTL, backTR, backBL: CGPoint
    let bounds: CGRect
    var stackOffset: CGFloat?
    var vertical: Bool { stackOffset != nil }
    // A face-on rail has a singular projection. SwiftUI can draw that texture
    // untransformed at the stack's origin, just below the navigation bar.
    var showsRail: Bool { !vertical || abs(backTL.y - faceTL.y) > 0.01 }
    var stackOrder: Double { stackOffset.map { -Double(abs($0)) } ?? -Double(index + 1) }
    var opacity: Double = 1

    private var panel: CGSize { CGSize(width: caseW, height: caseH) }
    private var side: CGSize { CGSize(width: thickness, height: caseH) }
    private var edge: CGSize { CGSize(width: caseW, height: thickness) }
    var face: CATransform3D { plate(tl: faceTL, tr: faceTR, bl: faceBL) }
    var right: CATransform3D { VinyleCamera.affineMap(size: side, tl: faceTR, tr: backTR, bl: faceBR) }
    var left: CATransform3D { VinyleCamera.affineMap(size: side, tl: faceTL, tr: backTL, bl: faceBL) }
    var bottom: CATransform3D { VinyleCamera.affineMap(size: edge, tl: faceBL, tr: faceBR, bl: backBL) }
    var top: CATransform3D { VinyleCamera.affineMap(size: edge, tl: faceTL, tr: faceTR, bl: backTL) }
    var rail: CATransform3D { (stackOffset ?? 0) > 0 ? bottom : top }
    var back: CATransform3D { plate(tl: backTL, tr: backTR, bl: backBL) }

    // The two horizontal edges of a tilted case have different projected widths.
    // Apply the same perspective divide to the booklet, tray and clear shell.
    private func plate(tl: CGPoint, tr: CGPoint, bl: CGPoint) -> CATransform3D {
        var m = VinyleCamera.affineMap(size: panel, tl: tl, tr: tr, bl: bl)
        guard vertical else { return m }
        let bottomWidth = (tl.x + tr.x) - 2 * bl.x
        m.m24 = ((tr.x - tl.x) / max(0.001, bottomWidth) - 1) / caseH
        m.m21 += bl.x * m.m24
        m.m22 += bl.y * m.m24
        return m
    }

    /// Hit-test the rendered planes, not the overlapping axis-aligned boxes.
    func contains(_ point: CGPoint) -> Bool {
        guard bounds.contains(point) else { return false }
        if vertical {
            let t = min(1, max(0, (point.y - faceTL.y) / (faceBL.y - faceTL.y)))
            let left = faceTL.x + t * (faceBL.x - faceTL.x)
            return opacity > 0.1 && abs(point.x - bounds.midX) <= bounds.midX - left
        }
        func hits(_ plane: CATransform3D, _ width: CGFloat, _ height: CGFloat) -> Bool {
            let t = CATransform3DGetAffineTransform(plane)
            guard abs(t.a * t.d - t.b * t.c) > 0.00001 else { return false }
            return CGRect(x: 0, y: 0, width: width, height: height)
                .contains(point.applying(t.inverted()))
        }
        return hits(face, caseW, caseH) || hits(top, caseW, thickness)
            || hits(right, thickness, caseH) || hits(left, thickness, caseH)
            || hits(bottom, caseW, thickness)
    }

    /// Both plates use the same case-local coordinates. Interpolate their
    /// projected axes as well as their origins for the inset disc plane.
    func plane(atDepth mm: CGFloat, face: CATransform3D, back: CATransform3D) -> CATransform3D {
        JewelCaseOrbit.plane(atDepth: mm, face: face, back: back)
    }
}

/// 60 Hz stepper for scroll (friction 0.90, catch-up 0.17) and the two pull springs.
private final class VinyleCrateEngine: ObservableObject {
    @Published private(set) var generation: UInt64 = 0
    @Published private(set) var chosen: Int? = nil

    var scrollCible: CGFloat = 200
    var scrollValeur: CGFloat = 200
    var vitesse: CGFloat = 0
    private var pulls: [CGFloat] = []
    private var vits: [CGFloat] = []
    private var engages: [Bool] = []
    /// Empty pages share one buffer. Swift copies only the pages first touched.
    private struct Variations {
        private static let width = 64
        private var pages: [[CrateVariation?]]

        init(count: Int = 0) {
            let width = Self.width
            pages = Array(repeating: Array(repeating: nil, count: width),
                          count: (count + width - 1) / width)
        }

        subscript(index: Int) -> CrateVariation? {
            get { pages[index / Self.width][index % Self.width] }
            set { pages[index / Self.width][index % Self.width] = newValue }
        }
    }
    private var variations = Variations()
    // Unseen CDs retain their original tilt seed across library reorders.
    private var tiltSeeds: [Int?]?
    private var activeSprings: Set<Int> = []
    private var albumIDs: [String] = []
    var sFocal: CGFloat = VS.total / 2
    private var count: Int = 0
    private var acc: CFTimeInterval = 0
    private var link: CADisplayLink?
    private var proxy: Tick?
    var reduceMotion = false
    var vertical = false {
        didSet { if !vertical { edge = nil } }
    }
    private var gliding = false
    // In slot units, independent of selection and the clamped shelf scroll.
    // Stay short of the half-turn, where the incoming CD would take over.
    private struct EdgePull {
        static let limit: CGFloat = 0.42
        let index: Int
        var offset: CGFloat
        var velocity: CGFloat = 0
        var returning = false
    }
    private var edge: EdgePull?
    var edgeLanding: Int? { edge?.index }
    var verticalPosition: CGFloat { (sFocal - scrollValeur) / VS.pitch + (edge?.offset ?? 0) }
    var dragStartSlot: CGFloat {
        // Invert the resistance when a second touch catches the spring.
        guard let edge, edge.offset * (edge.index == 0 ? -1 : 1) > 0 || count == 1 else {
            return verticalPosition
        }
        return CGFloat(edge.index) + edge.offset / max(1e-6, 1 - abs(edge.offset) / EdgePull.limit)
    }
    /// A short touch that only stops a coasting bac is not a tap (entrees.js).
    var wasCoasting = false

    private final class Tick: NSObject {
        weak var owner: VinyleCrateEngine?
        @objc func step(_ l: CADisplayLink) { owner?.onFrame(l) }
    }

    func prepare(count n: Int, replacing: Bool = false) {
        guard replacing || n != count else { return }
        edge = nil
        count = n
        pulls = Array(repeating: 0, count: n)
        vits = Array(repeating: 0, count: n)
        engages = Array(repeating: false, count: n)
        variations = Variations(count: n)
        tiltSeeds = nil
        activeSprings = []
    }

    /// Library refreshes replace metadata and may append/reorder albums.
    /// Keep each surviving CD's pull and velocity instead of replaying its entrance.
    @discardableResult
    func prepare(ids: [String]) -> Bool {
        guard ids != albumIDs else { return true }
        let oldIDs = albumIDs
        let oldPulls = pulls, oldVits = vits, oldEngages = engages
        let oldVariations = variations, oldSeeds = tiltSeeds
        let oldActive = activeSprings
        let oldChosen = chosen
        // The first shelf has no previous state to remap.
        let indices = oldIDs.isEmpty ? [:] : Dictionary(
            ids.enumerated().lazy.map { ($0.element, $0.offset) },
            uniquingKeysWith: { first, _ in first })
        let selectedID = oldChosen.flatMap { oldIDs.indices.contains($0) ? oldIDs[$0] : nil }
        prepare(count: ids.count, replacing: true)
        for (old, id) in oldIDs.enumerated() {
            guard let new = indices[id], oldPulls.indices.contains(old) else { continue }
            pulls[new] = oldPulls[old]
            vits[new] = oldVits[old]
            engages[new] = oldEngages[old]
            if let tilt = oldVariations[old] {
                variations[new] = tilt
            } else {
                let seed = oldSeeds?[old]
                if old != new || seed != nil {
                    if tiltSeeds == nil { tiltSeeds = Array(repeating: nil, count: ids.count) }
                    tiltSeeds?[new] = seed ?? old
                    if variations[new] != nil { variations[new] = nil }
                }
            }
            if oldActive.contains(old) { activeSprings.insert(new) }
        }
        albumIDs = ids
        if let oldChosen, let selectedID, let new = indices[selectedID] {
            let shift = CGFloat(oldChosen - new) * VS.pitch
            scrollValeur += shift
            scrollCible += shift
            chosen = new
        } else {
            // The cached list was replaced. A numerical index has no identity
            // in the fresh list, so never clamp it to the first or last CD.
            chosen = nil
        }
        clampScroll()
        generation &+= 1
        wake()
        return oldChosen == nil || chosen != nil
    }

    func variation(_ i: Int) -> CrateVariation {
        // SwiftUI can ask for a pose before onAppear has prepared the engine.
        guard pulls.indices.contains(i) else { return CrateVariation(index: i) }
        if let cached = variations[i] { return cached }
        let value = CrateVariation(index: tiltSeeds?[i] ?? i)
        variations[i] = value
        return value
    }

    func start() {
        guard link == nil else { wake(); return }
        let p = Tick()
        p.owner = self
        proxy = p
        let l = CADisplayLink(target: p, selector: #selector(Tick.step(_:)))
        // 474: springs already step at 60 Hz; don't wake the crate twice per
        // frame on ProMotion. Motion curves themselves are unchanged.
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l
    }

    func stop() {
        edge = nil
        link?.invalidate()
        link = nil
        proxy = nil
        acc = 0
    }

    /// A settled rack has no display callbacks. Inputs resume the same physics
    /// from its retained pose; elapsed hidden time never advances the springs.
    func wake() {
        guard let link, link.isPaused else { return }
        acc = 0
        link.isPaused = false
    }

    func onFrame(_ l: CADisplayLink) {
        #if targetEnvironment(simulator)
        MainActor.assumeIsolated {
            CrateScrollProfile.tick(l, engine: self, count: count)
        }
        #endif
        // `duration` describes the screen's native refresh interval; on a
        // 120Hz screen it can remain 1/120 while our callbacks run at 60Hz.
        // Use the scheduled callback interval so physics does not halve its
        // speed or publish on only every second callback on ProMotion.
        acc += l.targetTimestamp - l.timestamp
        var dirty = false
        var didStep = false
        // Fixed 60 Hz, matching bac.js / entrees.js (springs are per-frame, not dt-scaled).
        // 471: do not republish when the file is at rest — that was rebuilding every
        // jewel case (and their offscreen edge rasters) sixty times a second.
        while acc + 1e-8 >= VS.frameDt {
            acc = max(0, acc - VS.frameDt)
            didStep = true
            if step() { dirty = true }
        }
        if dirty {
            generation &+= 1
        } else if didStep {
            link?.isPaused = true
            acc = 0
        }
    }

    /// True while the file is still coasting, catching up, or a sleeve is mid-spring.
    var isBusy: Bool {
        abs(vitesse) > 0.02 || abs(scrollCible - scrollValeur) > 0.05
            || edge?.returning == true
            || activeSprings.contains { abs(vits[$0]) > 1e-4 }
    }

    @discardableResult
    private func step() -> Bool {
        let n = count
        let prevValeur = scrollValeur
        scrollCible += vitesse
        vitesse *= VS.friction
        if abs(vitesse) < 0.05 { vitesse = 0 }
        clampScroll()
        let step = (scrollCible - scrollValeur) * 0.17
        if gliding && vertical {
            // A fast flick still shows every intervening cover, even at 30 Hz.
            let limit = VS.pitch * 0.24
            scrollValeur += limit * tanh(step / limit)
        } else {
            scrollValeur += step
        }

        let returning = edge?.returning == true
        if var spring = edge, returning {
            spring.velocity = (spring.velocity - spring.offset * VS.sortieK) * VS.sortieD
            spring.offset += spring.velocity
            edge = reduceMotion || (abs(spring.offset) < 0.0005 && abs(spring.velocity) < 0.0005)
                ? nil : spring
        }
        var pick: Int? = nil
        if vertical && n > 0 {
            // Stop on the exact slot before the display link pauses for subpixel motion.
            if abs(scrollValeur - prevValeur) <= 0.05 {
                scrollValeur = scrollCible
                gliding = false
            }
            pick = min(n - 1, max(0, Int(((sFocal - scrollValeur) / VS.pitch).rounded())))
        } else if n > 0 {
            // Jitter is below half a pitch, so only the two nominal slots
            // bracketing the focal point can be nearest.
            let lower = min(n - 1, max(0, Int(floor((sFocal - scrollValeur) / VS.pitch))))
            let upper = min(n - 1, lower + 1)
            var best = CGFloat.greatestFiniteMagnitude
            for i in lower...upper {
                let s = CGFloat(i) * VS.pitch + scrollValeur + variation(i).stepOffset
                let d = abs(s - sFocal)
                if d < best { best = d; pick = i }
            }
        }
        let chosenChanged = chosen != pick
        if chosenChanged { chosen = pick }

        var springs = false
        guard n > 0, pulls.count == n else {
            return chosenChanged || abs(scrollValeur - prevValeur) > 0.05 || abs(vitesse) > 0.02
        }
        if let pick { activeSprings.insert(pick) }
        // Keep every previously engaged sleeve until its return spring has
        // completely settled, including sleeves that have left the viewport.
        for i in activeSprings {
            if i == pick { engages[i] = true }
            else if engages[i] && pulls[i] >= VS.seuil { engages[i] = false }
            let sort = (i == pick) || engages[i]
            let k = sort ? VS.sortieK : VS.retourK
            let d = sort ? VS.sortieD : VS.retourD
            let p0 = pulls[i], v0 = vits[i]
            if reduceMotion {
                pulls[i] = sort ? 1 : 0
                vits[i] = 0
            } else {
                vits[i] = (vits[i] + ((sort ? 1 : 0) - pulls[i]) * k) * d
                pulls[i] += vits[i]
                if abs(vits[i]) < 1e-4 && abs(pulls[i] - (sort ? 1 : 0)) < 1e-4 {
                    pulls[i] = sort ? 1 : 0
                    vits[i] = 0
                }
            }
            if pulls[i] != p0 || vits[i] != v0 { springs = true }
            if i != pick && !engages[i] && pulls[i] == 0 && vits[i] == 0 {
                activeSprings.remove(i)
            }
        }
        return returning || chosenChanged || springs || abs(scrollValeur - prevValeur) > 0.05 || abs(vitesse) > 0.02
    }

    func clampScroll() {
        let n = count
        guard n > 0 else { return }
        let minS = sFocal - CGFloat(n - 1) * VS.pitch
        let maxS = sFocal
        if scrollCible < minS {
            scrollCible = minS
            if vitesse < 0 { vitesse = 0 }
        } else if scrollCible > maxS {
            scrollCible = maxS
            if vitesse > 0 { vitesse = 0 }
        }
    }

    func recenterOnMiddle() {
        let n = count
        guard n > 0 else { return }
        edge = nil
        let mid = n / 2
        let v = sFocal - CGFloat(mid) * VS.pitch
        scrollCible = v
        scrollValeur = v
        vitesse = 0
        clampScroll()
        scrollCible = scrollValeur
    }

    /// Resolve the entrance album before the first frame; only its pull animates.
    func positionInitially(on index: Int) {
        guard (0..<count).contains(index) else { return }
        edge = nil
        vitesse = 0
        scrollCible = sFocal - CGFloat(index) * VS.pitch
        clampScroll()
        scrollValeur = scrollCible
        chosen = index
        if reduceMotion { step() }
        generation &+= 1
        wake()
    }

    /// Use the same catch-up and pull springs as a finger scroll.
    func focus(on index: Int, glide: Bool = false) {
        guard (0..<count).contains(index) else { return }
        if edgeLanding == index { edge?.returning = true } else { edge = nil }
        gliding = glide && vertical && !reduceMotion
        vitesse = 0
        scrollCible = sFocal - CGFloat(index) * VS.pitch
        clampScroll()
        if reduceMotion {
            scrollValeur = scrollCible
            step()
            generation &+= 1
        }
        wake()
    }

    func pull(_ i: Int) -> CGFloat {
        guard pulls.indices.contains(i) else { return 0 }
        return pulls[i]
    }

    func neighborPull(_ i: Int) -> CGFloat {
        let n = count
        guard n > 0 else { return 0 }
        func tire(_ j: Int) -> CGFloat {
            if pulls.indices.contains(j) { return pulls[j] }
            return pulls[((j % n) + n) % n]
        }
        let E = VS.entrainement
        return E[0] * tire(i) + E[1] * (tire(i - 1) + tire(i + 1)) + E[2] * (tire(i - 2) + tire(i + 2))
    }

    func noteCoastAtDown() {
        wasCoasting = edge?.returning == true || abs(vitesse) > 1 || abs(scrollCible - scrollValeur) > 12
        vitesse = 0
        wake()
    }

    /// A new touch immediately interrupts the previous flick at its visible position.
    func dragToSlot(_ slot: CGFloat) {
        guard count > 0 else { return }
        gliding = false
        if vertical && (slot < 0 || slot > CGFloat(count - 1)) {
            let index = slot < 0 ? 0 : count - 1
            let excess = slot - CGFloat(index)
            edge = EdgePull(index: index, offset: excess / (1 + abs(excess) / EdgePull.limit))
        } else {
            edge = nil
        }
        vitesse = 0
        scrollCible = sFocal - slot * VS.pitch
        clampScroll()
        scrollValeur = scrollCible
        generation &+= 1
        wake()
    }
}

/// A front-facing case between two mirrored stacks. The artwork stays mounted
/// at its full resolution while the shell and its contents rotate together.
private struct VerticalCrate {
    let centerX, height, width: CGFloat
    private var caseH: CGFloat { width * JewelCase.caseHeight / JewelCase.caseWidth }
    private var thickness: CGFloat { width * JewelCase.caseDepth / JewelCase.caseWidth }
    var spacing: CGFloat { min(caseH * 0.20, (height - caseH) / 6.4) }
    var travel: CGFloat { min(96, max(72, caseH * 0.27)) }

    init(size: CGSize, leading: CGFloat, trailing: CGFloat) {
        centerX = (size.width + leading - trailing) / 2
        height = max(1, size.height)
        width = max(1, min((size.width - leading - trailing) * 0.85, height * 0.65, 500))
    }

    func poses(count: Int, position: CGFloat) -> [CratePose] {
        let spacing = self.spacing
        let angle: CGFloat = 64 * .pi / 180
        let halfTurnCenter = caseH * 0.93 * cos(angle * sqrt(0.5)) / 2
        let parkedCenter = caseH / 2 + spacing - 0.86 * (caseH * cos(angle) / 2 + thickness * sin(angle))
        return VS.verticalIndices(count: count, position: position).map { index in
            let offset = CGFloat(index) - position
            let d = abs(offset), below = offset >= 0
            let turn = sin(min(d, 1) * .pi / 2)
            let pitch = turn * angle
            let scale = (1 - 0.14 * turn * turn) / (1 + 0.035 * max(0, d - 1))
            let h = caseH * scale * cos(pitch)
            let lip = thickness * scale * sin(pitch)

            // The two faces share a seam at the depth handoff. Ease the center
            // into the stack afterwards so the shrinking face never backs up.
            let seam = caseH * (d - 0.5)
            let inner: CGFloat
            if d <= 0.5 {
                inner = seam
            } else if d < 1 {
                let t = (d - 0.5) * 2
                let center = halfTurnCenter + (parkedCenter - halfTurnCenter) * t * (2 - t)
                inner = min(seam, center - h / 2)
            } else {
                inner = caseH / 2 + spacing * d - h - lip
            }
            let y = height / 2 + (below ? inner : -inner - h)
            let edgeY = below ? lip : -lip
            let half = width * scale / 2
            let taper = half * sin(pitch) * (below ? -0.075 : 0.075)
            let a = half + taper, b = half - taper
            return CratePose(index: index, caseW: width, caseH: caseH, thickness: thickness,
                             faceTL: CGPoint(x: centerX - a, y: y), faceTR: CGPoint(x: centerX + a, y: y),
                             faceBL: CGPoint(x: centerX - b, y: y + h), faceBR: CGPoint(x: centerX + b, y: y + h),
                             backTL: CGPoint(x: centerX - a, y: y + edgeY), backTR: CGPoint(x: centerX + a, y: y + edgeY),
                             backBL: CGPoint(x: centerX - b, y: y + h + edgeY),
                             bounds: CGRect(x: centerX - max(a,b), y: min(y, y + edgeY),
                                            width: 2 * max(a,b), height: h + lip),
                             stackOffset: offset, opacity: Double(1 - VS.smooth(4, 5, d)))
        }
    }

    func hit(at point: CGPoint, in poses: [CratePose]) -> CratePose? {
        guard point.y > 4, point.y < height - 4 else { return nil }
        return poses.lazy.filter { $0.contains(point) }.max { $0.stackOrder < $1.stackOrder }
    }

    func landing(from slot: CGFloat, translation: CGFloat, predicted: CGFloat) -> Int {
        // Ignore a slow release, then ease the projected glide into a bounded throw.
        let extra = predicted - translation
        let momentum = 4.35 * tanh(max(0, abs(extra) - 40) / 205) * (extra < 0 ? -1 : 1)
        return Int((slot - translation / travel - momentum).rounded())
    }
}

/// Both racks open outwards from the selected album. Dragging takes over
/// immediately, while the remaining offset settles independently of the drag.
private struct CrateEntrance: ViewModifier, Animatable {
    let pose: CratePose
    let spacing: CGFloat
    let center: CGPoint
    var progress: CGFloat
    var takeover: CGFloat
    var keepCaseSize = false
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(progress, takeover) }
        set { progress = newValue.first; takeover = newValue.second }
    }

    static let stagger = 0.075

    static func delay(for pose: CratePose, focus: Int) -> Double {
        if let slot = pose.stackOffset {
            return Double(min(2, abs(slot).rounded())) * stagger
        }
        // The diagonal shelf fits many more cases. Bound its wave on wider screens.
        return min(2 * stagger, Double(abs(pose.index - focus)) * 0.014)
    }

    private var remaining: CGFloat { (1 - progress) * (1 - takeover) }

    var transform: CATransform3D {
        guard remaining != 0 else { return CATransform3DIdentity }
        guard let slot = pose.stackOffset else {
            // The expanded Duo launches at its final magnification. Move the
            // cases apart without shrinking the shells under the fading logo.
            let size = keepCaseSize ? 0 : 0.16 * remaining
            let travel = 0.34 * remaining
            var t = CATransform3DMakeScale(1 - size, 1 - size, 1)
            t.m41 = pose.bounds.midX * size + (center.x - pose.bounds.midX) * travel
            t.m42 = pose.bounds.midY * size + (center.y - pose.bounds.midY) * travel
            return t
        }
        // Pivot the complete projected shell around its own center. Only the
        // featured album turns face-on. Its neighbours already have a pitch.
        let x = pose.bounds.midX, y = pose.bounds.midY
        let scale = 1 - 0.14 * remaining
        let pitch = (1 - min(1, abs(slot))) * remaining * .pi / 6
        var t = CATransform3DMakeTranslation(-x, -y, 0)
        t = CATransform3DConcat(t, CATransform3DMakeScale(scale, scale, 1))
        if pitch != 0 {
            var camera = CATransform3DIdentity
            camera.m34 = -1 / (pose.caseH * 9)
            t = CATransform3DConcat(t, CATransform3DMakeRotation(pitch, 1, 0, 0))
            t = CATransform3DConcat(t, camera)
        }
        return CATransform3DConcat(t, CATransform3DMakeTranslation(x, y - slot * spacing * remaining, 0))
    }

    func body(content: Content) -> some View {
        content
            .projectionEffect(ProjectionTransform(transform))
            // Only geometry should bounce. Keep the cover opaque as it settles.
            .opacity(pose.vertical ? min(1, max(0, 1.5 * Double(1 - remaining))) : 1)
    }
}

private struct VerticalCrateFade: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.mask {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.065),
                                       .init(color: .black, location: 0.935), .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
        } else {
            content
        }
    }
}

/// Only visible, turned sleeves subscribe to playback and load their inlays.
/// Its closed lid never enters the detail presentation or playback pipeline.
private struct VerticalCasePreview: View {
    let album: MusicCollection
    let sessionID: UUID
    let width: CGFloat
    let degrees: Double
    @EnvironmentObject private var music: AppleMusicStore
    @State private var songs: [Song] = []
    @State private var ink = DetailTheme.onColor.ink
    @State private var snapshot: MiniArtworkSnapshot?

    var body: some View {
        let playing = songs.firstIndex { music.isCurrent($0) }
        SleeveArtwork(artwork: album.artwork, official: album.officialQuery, snapshot: snapshot,
                      pull: 0, flip: degrees, spin: .zero, pageWidth: width,
                      backTracks: CaseTrackPage(songs, playingIndex: playing),
                      backInlayAccent: PlayheadColor.tint(for: album) ?? ink,
                      backInlaySeed: album.id,
                      backInlayFooter: [AlbumDetailView.inlayLegalCopy(collection: album,
                                                                       title: album.title, artist: album.artist)])
            .environment(\.crateCase, true)
            .scaleEffect(width / JewelCase.detailCaseRect.width)
            .allowsHitTesting(false)
            .task {
                let source = HomeCrateCoverSession.shared.source(for: album, sessionID: sessionID)
                let image = source.cachedArtwork(for: album)
                if case .apple(let url) = source, let image {
                    snapshot = MiniArtworkSnapshot(coverName: "", artwork: album.artwork, homeURL: url, image: image)
                }
                guard PlayheadColor.tint(for: album) == nil, let cg = image?.cgImage else { return }
                let sampled = await Task.detached(priority: .utility) { ThemeColor.fromCoverPixels(cg) }.value
                if let sampled, !Task.isCancelled { ink = ThemeColor.color(ThemeColor.uniformPlaybackInk(sampled)) }
            }
            .task {
                let initial: [Song]
                if let group = music.homeSingleGroups[album.id] {
                    initial = (try? await group.load()) ?? []
                } else {
                    initial = (try? await TrackPrefetch.shared.firstSongs(album)) ?? []
                }
                guard !Task.isCancelled else { return }
                songs = initial
                if case .album(_, catalog: false) = album, !DemoLibrary.isDemo(album),
                   music.homeSingleGroups[album.id] == nil,
                   let full = await TrackPrefetch.shared.completedCatalog(album, shown: initial),
                   !Task.isCancelled { songs = full }
            }
    }
}

private struct CrateTurn {
    let initialWidth: CGFloat
    let widthChange: CGFloat
    let initialPivot: CGPoint

    init?(from start: CGSize, to end: CGSize, pivot: CGPoint) {
        guard start.width > 0, end.width > 0,
              (start.width > start.height) != (end.width > end.height),
              start.width != end.width else { return nil }
        initialWidth = start.width
        widthChange = end.width - start.width
        initialPivot = pivot
    }

    /// 0...1 from the window presentation width along the system turn.
    func progress(at width: CGFloat) -> CGFloat {
        guard widthChange != 0 else { return 1 }
        return min(1, max(0, (width - initialWidth) / widthChange))
    }

    /// 0 = keep the original pivot, 1 = fully settled on the live pivot.
    /// First half holds; second half releases with a continuous smoothstep.
    func settleAmount(at width: CGFloat) -> CGFloat {
        let u = min(1, max(0, (progress(at: width) - 0.5) / 0.5))
        return u * u * (3 - 2 * u)
    }

    func pinned(currentPivot: CGPoint, at width: CGFloat) -> CGPoint {
        let s = settleAmount(at: width)
        return CGPoint(
            x: initialPivot.x + (currentPivot.x - initialPivot.x) * s,
            y: initialPivot.y + (currentPivot.y - initialPivot.y) * s
        )
    }
}

/// During an inner-screen turn UIKit keeps the outgoing artwork relative to
/// the window origin. Pin the live shelf to that pivot for the first half of
/// the system turn, then ease the whole-row compensation to zero with the
/// presentation progress so it never hands off through a separate spring.
private struct CrateTurnObserver: UIViewControllerRepresentable {
    let pivot: CGPoint
    @Binding var pinned: CGPoint?

    func makeUIViewController(context: Context) -> Observer { Observer() }

    func updateUIViewController(_ controller: Observer, context: Context) {
        controller.pivot = pivot
        controller.pin = $pinned
    }

    static func dismantleUIViewController(_ controller: Observer, coordinator: ()) {
        controller.stop()
    }

    final class Observer: UIViewController {
        var pivot = CGPoint.zero
        var pin: Binding<CGPoint?> = .constant(nil)
        private var link: CADisplayLink?
        private var turn: CrateTurn?

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
            super.viewWillTransition(to: size, with: coordinator)
            guard let window = viewIfLoaded?.window, coordinator.isAnimated,
                  abs(coordinator.targetTransform.b) > 0.99, !UIAccessibility.isReduceMotionEnabled else { return }
            // Continue from the currently applied pin when a turn reverses mid-flight,
            // so the row does not snap to the live layout pivot.
            let startPivot = pin.wrappedValue ?? pivot
            guard let turn = CrateTurn(from: window.bounds.size, to: size, pivot: startPivot) else { return }
            stop()
            self.turn = turn
            applyPin(startPivot)
            // Sample the window presentation layer so compensation tracks the
            // real system turn instead of a delayed independent settle spring.
            let timer = CADisplayLink(target: self, selector: #selector(step))
            link = timer
            timer.add(to: .main, forMode: .common)
            let accepted = coordinator.animate(alongsideTransition: nil) { [weak self] context in
                guard let self, self.link === timer else { return }
                self.finish()
            }
            if !accepted { finish() }
        }

        @objc private func step() {
            guard let turn,
                  let width = viewIfLoaded?.window?.layer.presentation()?.bounds.width else { return }
            applyPin(turn.pinned(currentPivot: pivot, at: width))
        }

        func stop() {
            link?.invalidate()
            link = nil
            turn = nil
        }

        private func finish() {
            stop()
            // Presentation progress should already have driven compensation to
            // zero; clear without a second settle animation.
            applyPin(nil)
        }

        private func applyPin(_ value: CGPoint?) {
            withoutAnimation { pin.wrappedValue = value }
        }
    }
}

struct HomeCrateStackView: View {
    let items: [MusicCollection]
    /// Identity belongs to the input snapshot, not to each engine-driven render.
    private let itemIDs: [String]
    var itemsRevision: Int = 0
    var coverSessionID: UUID
    var playbackSelection: CratePlaybackSelection? = nil
    var lastPlayedAlbum: CratePlaybackSelection? = nil
    let initialFocusID: String?
    @Binding var playbackFollow: CratePlaybackFollowState
    @Binding var revealPending: Bool
    var browseRequest: CrateBrowseRequest? = nil
    var timelineScrubbing = false
    let innerDisplay: Bool
    let vertical: Bool
    let launchScreenCleared: Bool
    var isActive = true
    var titlesVisible = true
    var onInitialCrateSettled: () -> Void = {}
    var onFocus: ((MusicCollection) -> Void)? = nil
    /// 471: true while the file is dragging, coasting or mid-spring, so the
    /// full-screen wash can pause its blob timeline during a scroll.
    var onMotion: ((Bool) -> Void)? = nil
    var onBackChange: (Bool) -> Void
    /// t1975u: reports whether the shelf case is magnified (free play).
    var onFreePlayChange: (Bool) -> Void = { _ in }
    let onOpen: (MusicCollection) -> Void

    @Environment(\.discBackStyle) private var backStyle
    @Environment(\.homeToolsEdge) private var toolsEdge
    @Environment(\.homeCenterInsets) private var centerInsets
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var engine = VinyleCrateEngine()
    @State private var revealAxis: Axis?
    @State private var mountedDuringLaunch = false
    @State private var pinnedPivot: CGPoint?
    @State private var freePlayPhase: CrateFreePlayPhase = .idle
    @State private var freePlayProgress: CGFloat = 0
    @State private var freePlayAlbumID: String?
    @State private var freePlayDragLast: CGSize?
    // Plain @State: the crate body must never re-render on spin / light ticks.
    @State private var freePlayInertia = CrateFreePlayInertia()
    @State private var freePlayLight = CrateFreePlayLight()
    @State private var freePlayPinchFrom: CGFloat = 0
    @GestureState private var freePlayPinching = false
    @State private var camera = VinyleCamera(width: 390, height: 640)
    @State private var dragging = false
    @GestureState private var verticalDragLive = false
    @State private var dragState = CrateDragState()
    // Orientation belongs to the album, not the moving focus or a recycled slot.
    // Keep only angles here. Offscreen cases can release their artwork and tracks.
    @State private var previewAngles: [String: Double] = [:]
    @State private var didLayout = false
    @State private var didPositionInitialAlbum = false
    /// Until the first restored playback selection of this launch has been
    /// absorbed into the initial focus, it must not start a second glide.
    @State private var launchSelectionOpen = true
    @State private var didObserveInitialMotion = false
    @State private var didReportInitialCrateSettled = false
    @State private var lastReportedBusy = false
    @State private var browseTargetID: String?
    @State private var appliedBrowseToken: UUID?

    init(items: [MusicCollection], snapshotIDs: [String]? = nil, itemsRevision: Int = 0, coverSessionID: UUID,
         playbackSelection: CratePlaybackSelection? = nil,
         lastPlayedAlbum: CratePlaybackSelection? = nil,
         initialFocusID: String? = nil, playbackFollow: Binding<CratePlaybackFollowState>,
         revealPending: Binding<Bool>,
         browseRequest: CrateBrowseRequest? = nil, timelineScrubbing: Bool = false,
         innerDisplay: Bool = false, vertical: Bool = false, launchScreenCleared: Bool = true,
         isActive: Bool = true, titlesVisible: Bool = true,
         onInitialCrateSettled: @escaping () -> Void = {},
         onFocus: ((MusicCollection) -> Void)? = nil,
         onMotion: ((Bool) -> Void)? = nil,
         onBackChange: @escaping (Bool) -> Void = { _ in },
         onFreePlayChange: @escaping (Bool) -> Void = { _ in },
         onOpen: @escaping (MusicCollection) -> Void) {
        self.items = items
        // A focus change re-creates this view, but the displayed snapshot hasn't changed.
        if let snapshotIDs, snapshotIDs.count == items.count {
            self.itemIDs = snapshotIDs
        } else {
            self.itemIDs = items.map(\.id)
        }
        self.itemsRevision = itemsRevision
        self.coverSessionID = coverSessionID
        self.playbackSelection = playbackSelection
        self.lastPlayedAlbum = lastPlayedAlbum
        self.initialFocusID = initialFocusID
        self._playbackFollow = playbackFollow
        self._revealPending = revealPending
        self.browseRequest = browseRequest
        self.timelineScrubbing = timelineScrubbing
        self.innerDisplay = innerDisplay
        self.vertical = vertical
        self.launchScreenCleared = launchScreenCleared
        self.isActive = isActive
        self.titlesVisible = titlesVisible
        self.onInitialCrateSettled = onInitialCrateSettled
        self.onFocus = onFocus
        self.onMotion = onMotion
        self.onBackChange = onBackChange
        self.onFreePlayChange = onFreePlayChange
        self.onOpen = onOpen
    }

    private var count: Int { items.count }
    private var current: Int { engine.chosen ?? 0 }
    private var shouldRunEngine: Bool { isActive && scenePhase == .active }

    /// Match the renderer's initial camera and culling, including partially
    /// visible cases at the edges. The focused case gets first priority.
    static func initialArtworkIndices(count: Int, focusedIndex: Int, viewport: CGSize, sideTools: Bool = false,
                                      innerDisplay: Bool = false, vertical: Bool = false) -> [Int] {
        if vertical {
            return VS.verticalIndices(count: count, position: CGFloat(focusedIndex))
                .sorted { abs($0 - focusedIndex) < abs($1 - focusedIndex) }
        }
        let camera = VinyleCamera(width: viewport.width, height: viewport.height, innerDisplay: innerDisplay)
        let scroll = camera.sampleFocal() - CGFloat(focusedIndex) * VS.pitch
        let worldHeight = VS.pochetteH
        let caseHeight = camera.caseSize.height
        let caseWidth = camera.caseSize.width
        let reach = camera.restingReach(caseWidth: caseWidth)
        return VS.visibleIndices(count: count, scroll: scroll).filter { index in
            let nominal = CGFloat(index) * VS.pitch + scroll
            guard abs(index - focusedIndex) <= 2 || abs(nominal - VS.avant) <= reach else { return false }
            let variation = CrateVariation(index: index)
            let slot = nominal + variation.stepOffset
            guard slot > 1, slot < VS.total - 1 else { return false }
            if abs(index - focusedIndex) <= 2 { return true }
            let center = camera.project(SIMD3<Float>(Float(slot - VS.avant), Float(worldHeight / 2),
                                                     Float(variation.sideOffset)))
            let y = center.y + VS.rowLiftY(sideTools: sideTools)
            return center.x >= -caseWidth && center.x <= viewport.width + caseWidth
                && y >= -caseHeight && y <= viewport.height + caseHeight
        }.sorted { abs($0 - focusedIndex) < abs($1 - focusedIndex) }
    }

    var body: some View {
        GeometryReader { g in
            let engine = engine, width = g.size.width
            let _ = engine.generation
            let rack = vertical ? VerticalCrate(size: g.size, leading: centerInsets.leading,
                                                trailing: centerInsets.trailing) : nil
            let axis: Axis = vertical ? .vertical : .horizontal
            let openingStack = revealPending && !reduceMotion && !dragging && !timelineScrubbing
            let started = revealAxis == axis
            let center = CGPoint(x: width / 2, y: g.size.height / 2 + VS.rowLiftY(sideTools: toolsEdge != nil))
            let poses = didLayout ? (rack?.poses(count: count, position: engine.verticalPosition)
                                    ?? poses(in: g.size, sideTools: toolsEdge != nil, innerDisplay: innerDisplay)) : []
            ZStack(alignment: .topLeading) {
                // Rigid row push: every neighbour on one side shares ONE direction
                // and ONE distance, so each side slides out as a whole row and keeps
                // its spacing, order and perspective exactly. Left row: down-left
                // along the shelf's extension; right row: up-right. The distance is
                // the largest travel any case of that row needs to clear the screen
                // plus a shadow margin, scaled continuously by freePlayProgress.
                let rigidPush: (left: CGSize, right: CGSize) = {
                    guard !vertical, freePlayProgress > 0.001,
                          let locked = freePlayAlbumID,
                          let focus = itemIDs.firstIndex(of: locked) else { return (.zero, .zero) }
                    let t = max(0, freePlayProgress)
                    let margin = CrateFreePlay.neighborClearMargin
                    let height = g.size.height
                    func center(_ q: CratePose) -> CGPoint {
                        CGPoint(x: (q.faceTL.x + q.faceTR.x + q.faceBL.x + q.faceBR.x) / 4,
                                y: (q.faceTL.y + q.faceTR.y + q.faceBL.y + q.faceBR.y) / 4)
                    }
                    func row(_ step: Int) -> CGSize {
                        let side = poses.filter { step < 0 ? $0.index < focus : $0.index > focus }
                            .sorted { $0.index < $1.index }
                        guard !side.isEmpty else { return .zero }
                        // Outward direction: innermost -> outermost slot of this row.
                        let inner = step < 0 ? side[side.count - 1] : side[0]
                        let outer = step < 0 ? side[0] : side[side.count - 1]
                        var ux: CGFloat = 0, uy: CGFloat = 0
                        if inner.index != outer.index {
                            let a = center(inner), b = center(outer)
                            ux = b.x - a.x; uy = b.y - a.y
                        } else if let f = poses.first(where: { $0.index == focus }) {
                            let a = center(f), b = center(inner)
                            ux = b.x - a.x; uy = b.y - a.y
                        }
                        if hypot(ux, uy) < 1e-3 {
                            ux = camera.filAxis.dx * CGFloat(step); uy = camera.filAxis.dy * CGFloat(step)
                        }
                        let len = hypot(ux, uy)
                        guard len > 1e-6 else { return .zero }
                        ux /= len; uy /= len
                        var dist: CGFloat = 0
                        for q in side {
                            let b = q.bounds
                            var d = CGFloat.greatestFiniteMagnitude
                            if ux > 1e-6 { d = min(d, max(0, width + margin - b.minX) / ux) }
                            if ux < -1e-6 { d = min(d, max(0, b.maxX + margin) / -ux) }
                            if uy > 1e-6 { d = min(d, max(0, height + margin - b.minY) / uy) }
                            if uy < -1e-6 { d = min(d, max(0, b.maxY + margin) / -uy) }
                            if d.isFinite { dist = max(dist, d) }
                        }
                        return CGSize(width: ux * dist * t, height: uy * dist * t)
                    }
                    return (row(-1), row(1))
                }()
                let followTurn = innerDisplay && !vertical && !reduceMotion && shouldRunEngine
                let origin = followTurn ? g.frame(in: .global).origin : .zero
                let pivot = CGPoint(x: center.x + origin.x, y: center.y + origin.y)
                let pinned = followTurn ? (pinnedPivot ?? pivot) : pivot
                ZStack(alignment: .topLeading) {
                    // Keep the full pose list for hit tests. Offscreen cases
                    // still prefetch through the home artwork queue. Allow a margin for shadows.
                    ForEach(poses.filter { $0.bounds.maxX >= -32 && $0.bounds.minX <= width + 32 },
                            id: \.index) { pose in
                        let lift = pose.stackOffset.map { sin(min(1, abs($0)) * .pi) * 0.55 }
                            ?? min(1, max(0, engine.pull(pose.index)))
                        let next = pose.index + 1
                        let contact = vertical ? 0.75 : (next < items.count ? max(0, 1 - abs(lift - engine.pull(next))) : 0)
                        let angle = vertical ? previewAngles[itemIDs[pose.index]] : nil
                        let freePlayLift = (!vertical && freePlayPhase != .idle
                                           && freePlayAlbumID == itemIDs[pose.index])
                        let neighborPush: CGSize = {
                            guard !vertical, freePlayProgress > 0.001,
                                  let locked = freePlayAlbumID,
                                  let focus = itemIDs.firstIndex(of: locked),
                                  pose.index != focus else { return .zero }
                            return pose.index < focus ? rigidPush.left : rigidPush.right
                        }()
                        HomeCrateCase(collection: items[pose.index], pose: pose, tray: JewelCaseArt.loadedTray(for: backStyle),
                                      coverSessionID: coverSessionID, lift: lift, contact: contact)
                            .opacity(freePlayLift ? 0 : (angle == nil ? 1 : 0))
                            .offset(x: neighborPush.width, y: neighborPush.height)
                            .overlay(alignment: .topLeading) {
                                if let angle {
                                    let followsTilt = shouldRunEngine && pose.index == current && angle == 180
                                        && !dragging && !engine.isBusy
                                    // Both projections start at the same origin. Centering the
                                    // thinner rail here would shift it across the disc.
                                    ZStack(alignment: .topLeading) {
                                        VerticalCasePreview(album: items[pose.index], sessionID: coverSessionID,
                                                            width: pose.caseW, degrees: angle)
                                            .modifier(GyroTilt(active: followsTilt, lightOnly: true))
                                            .frame(width: pose.caseW, height: pose.caseH)
                                            .projectionEffect(ProjectionTransform(pose.face))
                                            .id(itemIDs[pose.index])
                                            .transition(.identity)
                                        if pose.showsRail {
                                            CaseEdgeStyle.horizontal
                                                .frame(width: pose.caseW, height: pose.thickness)
                                                .projectionEffect(ProjectionTransform(pose.rail))
                                        }
                                    }
                                }
                            }
                            .modifier(CrateEntrance(
                                pose: pose, spacing: rack?.spacing ?? 0, center: center,
                                progress: openingStack && !started ? 0 : 1,
                                takeover: openingStack ? 0 : 1,
                                keepCaseSize: innerDisplay && mountedDuringLaunch
                            ))
                            .animation(openingStack && started ? Animation.spring(Motion.crateOpen)
                                .delay(CrateEntrance.delay(for: pose, focus: current)) : nil, value: started)
                            .animation((dragging || timelineScrubbing) && !reduceMotion ? Motion.poolClose : nil, value: openingStack)
                            .opacity(pose.opacity)
                            // Crossing the viewport edge is clipping, not an album change.
                            .transition(innerDisplay ? .identity : .opacity)
                            .zIndex(pose.stackOrder)
                    }
                }
                .offset(x: pinned.x - pivot.x, y: pinned.y - pivot.y)
                .background {
                    if followTurn {
                        CrateTurnObserver(pivot: pivot, pinned: $pinnedPivot)
                            .allowsHitTesting(false)
                    }
                }
                .onChange(of: followTurn) { _, _ in pinnedPivot = nil }
                if !vertical, items.indices.contains(current) {
                    // Album title above the artist, under the tabs.
                    // A focus change replaces this whole pair immediately; only
                    // the first home reveal gets the separate visibility fade.
                    HomeCrateTitles(collection: items[current],
                                    width: g.size.width,
                                    height: g.size.height,
                                    visible: titlesVisible && freePlayProgress < 0.2)
                        .id(itemIDs[current])
                        .opacity(1 - min(1, freePlayProgress * 1.4))
                        .allowsHitTesting(freePlayPhase == .idle)
                }
                if !vertical, freePlayPhase != .idle,
                   let locked = freePlayAlbumID,
                   let album = items.first(where: { $0.id == locked }) {
                    let targetW = JewelCase.detailCaseRect.width   // t1987u: same size as the album detail case
                    let shelf = poses.first(where: { itemIDs.indices.contains($0.index) && itemIDs[$0.index] == locked })
                    let startW = shelf?.caseW ?? camera.caseSize.width
                    let startCenter = shelf.map { CGPoint(x: $0.bounds.midX, y: $0.bounds.midY) }
                        ?? CGPoint(x: g.size.width / 2, y: g.size.height / 2)
                    let endCenter = CGPoint(x: g.size.width / 2,
                                            y: g.size.height / 2 + VS.rowLiftY(sideTools: toolsEdge != nil))
                    CrateFreePlayStage(progress: freePlayProgress, collection: album, coverSessionID: coverSessionID,
                                       tray: JewelCaseArt.loadedTray(for: backStyle), inertia: freePlayInertia,
                                       light: freePlayLight, size: g.size, startW: startW, startCenter: startCenter,
                                       targetW: targetW, endCenter: endCenter,
                                       interactive: freePlayPhase == .expanded,
                                       onPinch: { scale, velocity, ended in
                                           freePlayUIKitPinch(scale, velocity: velocity, ended: ended,
                                                              startW: startW, targetW: targetW)
                                       },
                                       onTapBlank: { dismissFreePlay() })
                        .frame(width: g.size.width, height: g.size.height)
                        .zIndex(10_000)
                }
            }
            // Cases project from a zero-sized origin, including when there is no title.
            // On resize the case faces and their pivot compensation commit
            // together. Only the subsequent whole-row offset is animated.
            .transaction(value: g.size) { transaction in
                guard innerDisplay else { return }
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
            .modifier(VerticalCrateFade(enabled: vertical))
            .contentShape(Rectangle())
            .highPriorityGesture(crateDrag(poses: poses, rack: rack),
                                   including: (!vertical && freePlayPhase != .idle) ? .subviews : .all)
            .simultaneousGesture(freePlayMagnify(size: g.size,
                                                 shelfW: poses.first(where: { $0.index == current })?.caseW
                                                     ?? camera.caseSize.width),
                                   including: (!vertical && shouldRunEngine) ? .all : .subviews)
            .onChange(of: freePlayPinching) { _, active in
                if !active { finishFreePlayPinch() }
            }
            .onChange(of: freePlayPhase) { _, phase in
                onFreePlayChange(phase != .idle)
            }
            .onChange(of: vertical) { _, isVertical in
                if isVertical { hardResetFreePlay() }
            }
            .onChange(of: isActive) { _, active in
                if !active { hardResetFreePlay() }
            }
            .onChange(of: verticalDragLive) { _, live in
                if vertical && !live && dragging { cancelCrateDrag() }
            }
            // Keep the engine running behind the launch screen: its first
            // settled selection is what allows the launch screen to dismiss.
            .task(id: openingStack && didLayout && shouldRunEngine && launchScreenCleared ? axis : nil) {
                guard !Task.isCancelled else { return }
                guard openingStack else { finishEntrance(); return }
                guard didLayout, shouldRunEngine, launchScreenCleared else { return }
                await withCheckedContinuation { continuation in
                    FrameRamp.nextFrame { continuation.resume() }
                }
                guard !Task.isCancelled, revealPending, !dragging, !timelineScrubbing else { return }
                revealAxis = axis
                // The running entrance counts as motion, so background list
                // refreshes wait until every case has reached its final pose.
                reportMotion()
                let duration = Motion.crateOpen.settlingDuration + 2 * CrateEntrance.stagger
                try? await Task.sleep(for: .seconds(duration))
                if !Task.isCancelled { finishEntrance() }
            }
            .onChange(of: engine.generation) { _, _ in reportMotion() }
            .onChange(of: dragging) { _, active in
                if active {
                    launchSelectionOpen = false
                    finishEntrance()
                }
                if !active { followPlayback() }
                reportMotion()
            }
            .onAppear {
                // The entrance runs after launchScreenCleared changes. Capture
                // the initial mount before the first set of poses is drawn.
                mountedDuringLaunch = !launchScreenCleared
                engine.reduceMotion = reduceMotion
                engine.vertical = vertical
                applySize(g.size)
                if shouldRunEngine { engine.start() }
                reportFocus()
            }
            .onDisappear {
                clearPreview()
                engine.stop()
                cancelCrateDrag()
                lastReportedBusy = false
                onMotion?(false)
            }
            .onChange(of: g.size) { _, size in applySize(size) }
            .onChange(of: innerDisplay) { _, _ in applySize(g.size) }
            .onChange(of: vertical) { _, _ in
                revealAxis = nil
                clearPreview()
                cancelCrateDrag()
                engine.vertical = vertical
                if let index = engine.chosen { engine.positionInitially(on: index) }
                reportMotion()
            }
        }
        .onChange(of: engine.chosen) { _, _ in
            reportFocusedBack()
            reportFocus()
        }
        // 484: one selection haptic per focused album change, not per scroll frame.
        .sensoryFeedback(.selection, trigger: engine.chosen) { _, _ in
            !timelineScrubbing && browseTargetID == nil
        }
        .onChange(of: browseRequest) { _, _ in followBrowseRequest() }
        .onChange(of: timelineScrubbing) { _, active in
            if active {
                launchSelectionOpen = false
                finishEntrance()
            }
            reportMotion()
        }
        .onChange(of: itemIDs) { _, _ in
            if !previewAngles.isEmpty {
                let retained = Set(itemIDs)
                previewAngles = previewAngles.filter { retained.contains($0.key) }
            }
            refreshItems()
            reportFocusedBack()
        }
        .onChange(of: itemsRevision) { _, _ in refreshItems() }
        .onChange(of: playbackSelection) { _, _ in followPlayback() }
        .onChange(of: shouldRunEngine) { _, active in
            if active {
                engine.start()
                followPlayback()
                reportMotion()
            } else {
                clearPreview()
                if revealAxis != nil { finishEntrance() }
                cancelCrateDrag()
                engine.stop()
            }
        }
        .onChange(of: isActive) { _, active in
            guard active else {
                launchSelectionOpen = false
                return
            }
            // The crate remains mounted beneath 收藏. Keep its follow record so
            // returning to the same song preserves the user's browsed position;
            // a song that changed while hidden still produces a new target below.
            followPlayback()
            reportFocus()
        }
        .onChange(of: reduceMotion) { _, v in
            engine.reduceMotion = v
            engine.wake()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessLabel)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(L("打开专辑"))
        .accessibilityAction(.default) {
            guard isActive else { return }
            openCurrent()
        }
        .accessibilityActions {
            if vertical && isActive {
                Button(AlbumHint.flipCase.text) { turnPreview(at: current) }
            }
        }
        .accessibilityAdjustableAction { direction in
            guard isActive else { return }
            switch direction {
            case .increment: jump(to: current + 1)
            case .decrement: jump(to: current - 1)
            @unknown default: break
            }
        }
    }

    private var accessLabel: String {
        guard items.indices.contains(current) else { return "" }
        return "\(items[current].title)，\(items[current].artist)"
    }

    private func applySize(_ size: CGSize) {
        let cam = VinyleCamera(width: size.width, height: size.height, innerDisplay: innerDisplay)
        camera = cam
        let previousFocal = engine.sFocal
        engine.sFocal = cam.sampleFocal()
        if didLayout {
            engine.scrollValeur += engine.sFocal - previousFocal
            engine.scrollCible += engine.sFocal - previousFocal
        }
        didLayout = true
        refreshItems()
    }

    private func refreshItems() {
        let retainedSelection = engine.prepare(ids: itemIDs)
        if !retainedSelection {
            // Cached data no longer contains the focused album. Resolve the
            // fresh entry from live playback, listening history, or the middle.
            didPositionInitialAlbum = false
            playbackFollow = CratePlaybackFollowState()
        }
        engine.clampScroll()
        positionInitialAlbum()
        followPlayback()
        reportFocus()
    }


    private func positionInitialAlbum() {
        guard didLayout, !didPositionInitialAlbum, !items.isEmpty else { return }
        let live = playbackFollow.target(for: playbackSelection, in: items, dragging: false)
        let restored = initialFocusID.flatMap { itemIDs.firstIndex(of: $0) }
        let index = restored ?? live ?? lastPlayedAlbum?.index(in: items) ?? count / 2
        engine.positionInitially(on: index)
        didPositionInitialAlbum = true
        if live != nil { launchSelectionOpen = false }
        reportMotion()
        #if targetEnvironment(simulator)
        // The continuous scroll probe never rests, so let it measure the visible shelf.
        if CrateScrollProfile.enabled { reportInitialCrateSettled() }
        #endif
        if reduceMotion { reportInitialCrateSettled() }
    }

    private func poses(in size: CGSize, sideTools: Bool = false, innerDisplay: Bool = false) -> [CratePose] {
        #if targetEnvironment(simulator)
        let profileStart = CrateScrollProfile.measuring ? CACurrentMediaTime() : 0
        defer { CrateScrollProfile.recordPose(since: profileStart) }
        #endif
        let n = count
        guard n > 0 else { return [] }
        // GeometryReader proposes the turned viewport before onChange commits
        // the camera. Project and cull this frame around the same focused CD.
        let resizing = innerDisplay && (camera.W != size.width || camera.H != size.height)
        let cam = resizing ? VinyleCamera(width: size.width, height: size.height, innerDisplay: true) : camera
        let engine = engine
        let scroll = engine.scrollValeur + (resizing ? cam.sampleFocal() - engine.sFocal : 0)
        let rowLiftY = VS.rowLiftY(sideTools: sideTools)
        let caseH = cam.caseSize.height
        let caseW = cam.caseSize.width
        let worldH = VS.pochetteH
        let worldW = caseW / cam.base
        let worldT = worldH * JewelCase.caseDepth / JewelCase.caseHeight
        let thickness = worldT * cam.base
        let reach = cam.restingReach(caseWidth: caseW)
        var out: [CratePose] = []
        out.reserveCapacity(min(n, 64))
        for i in VS.visibleIndices(count: n, scroll: scroll) {
            let nominal = CGFloat(i) * VS.pitch + scroll
            let ge = engine.neighborPull(i)
            let g = engine.pull(i)
            // Moving cases and their neighbours still get the full projection.
            if ge == 0 && g == 0 && abs(nominal - VS.avant) > reach { continue }
            let variation = engine.variation(i)
            let s = nominal + variation.stepOffset
            guard s > 1, s < VS.total - 1 else { continue }
            let x = s - VS.avant
            let lift = VS.pullLift * VS.smooth(0, 0.12, g)
            // groupe.position.set(c.x, C.h/2 + lift, ge * cote + alea.cote)
            let world = SIMD3<Float>(Float(x), Float(worldH / 2 + lift), Float(ge * VS.pullCote + variation.sideOffset))
            var screen = cam.project(world)
            screen.y += rowLiftY
            if screen.x < -caseW || screen.x > size.width + caseW { continue }
            if screen.y < -caseH || screen.y > size.height + caseH { continue }
            let hw = Float(worldW / 2), hh = Float(worldH / 2), ht = Float(worldT / 2)
            let rotation = variation.rotation(pull: g)
            func corner(_ offset: SIMD3<Float>) -> CGPoint {
                var p = cam.project(world + offset)
                p.y += rowLiftY
                return p
            }
            // Opposite vertices are negatives in world space relative to the
            // case centre. Rotate four offsets, then project each corner once.
            let tr = rotation.act(SIMD3(hw, hh, ht))
            let bl = rotation.act(SIMD3(-hw, -hh, ht))
            let br = rotation.act(SIMD3(hw, -hh, ht))
            let faceTL = corner(rotation.act(SIMD3(-hw, hh, ht)))
            let faceTR = corner(tr), faceBL = corner(bl), faceBR = corner(br)
            let backTL = corner(-br), backTR = corner(-bl), backBL = corner(-tr)
            // Accumulate the seven distinct projected corners without allocating
            // coordinate arrays for each sleeve on every animation frame.
            var low = SIMD2(Double(faceTL.x), Double(faceTL.y))
            var high = low
            func include(_ point: CGPoint) {
                let xy = SIMD2(Double(point.x), Double(point.y))
                low = simd_min(low, xy)
                high = simd_max(high, xy)
            }
            include(faceTR)
            include(faceBL)
            include(faceBR)
            include(backTL)
            include(backBL)
            include(backTR)
            let bounds = CGRect(x: low.x, y: low.y, width: high.x - low.x, height: high.y - low.y)
            out.append(CratePose(index: i,
                                 caseW: caseW, caseH: caseH, thickness: thickness,
                                 faceTL: faceTL, faceTR: faceTR, faceBL: faceBL, faceBR: faceBR,
                                 backTL: backTL, backTR: backTR, backBL: backBL, bounds: bounds))
        }
        return out
    }

    private func finishEntrance() {
        if revealPending { revealPending = false }
        if revealAxis != nil {
            revealAxis = nil
            reportMotion()
        }
    }

    private func reportFocusedBack() {
        guard vertical else { return }
        onBackChange(itemIDs.indices.contains(current) && previewAngles[itemIDs[current]] == 180)
    }

    private func clearPreview() {
        guard !previewAngles.isEmpty else { return }
        previewAngles.removeAll()
        dragState.feedback.stop()
        onBackChange(false)
    }

    private func turnPreview(at index: Int) {
        guard vertical, shouldRunEngine, itemIDs.indices.contains(index) else { return }
        let id = itemIDs[index]
        let toBack = previewAngles[id] != 180
        if previewAngles[id] == nil { previewAngles[id] = 0 }
        jump(to: index)
        // Commit the closed front first, including its cached booklet. The same
        // projection as detail then exposes the spine and finally the inlay.
        FrameRamp.nextFrame {
            let target = toBack ? 180.0 : 0.0
            guard let angle = previewAngles[id], angle != target else { return }
            let turn: Animation = toBack
                ? .timingCurve(0.33, 0, 0.55, 0.92, duration: Lyrics.flip)
                : .spring(duration: Lyrics.flip, bounce: 0)
            if !reduceMotion { dragState.feedback.play(.turning, duration: Lyrics.flip) }
            withAnimation(reduceMotion ? nil : turn) { previewAngles[id] = target } completion: {
                guard previewAngles[id] == target else { return }
                if !toBack { previewAngles[id] = nil }
                reportFocusedBack()
            }
        }
    }

    private func crateDrag(poses: [CratePose], rack: VerticalCrate?) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .updating($verticalDragLive) { _, live, _ in live = vertical }
            .onChanged { v in
                if dragState.origin == nil {
                    dragState.origin = v.startLocation
                    dragState.scrollBase = vertical ? engine.dragStartSlot : engine.scrollCible
                    dragState.previousAlong = 0
                    dragState.lastAlongDelta = 0
                    dragState.lastTime = CACurrentMediaTime()
                    engine.noteCoastAtDown()
                    dragState.heldIndex = nil
                    if let rack, !engine.wasCoasting, let hit = rack.hit(at: v.startLocation, in: poses) {
                        dragState.hold = Task { @MainActor in
                            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                            guard !Task.isCancelled, dragState.origin != nil else { return }
                            dragState.heldIndex = hit.index
                            turnPreview(at: hit.index)
                        }
                    }
                    browseTargetID = nil
                    dragging = true
                    // Publish touch-down immediately, before an idle refresh task
                    // can commit during the next SwiftUI observation pass.
                    reportMotion()
                }
                let dx = v.translation.width
                let dy = v.translation.height
                if let rack, let base = dragState.scrollBase {
                    guard dragState.heldIndex == nil else { return }
                    if dragState.hold != nil {
                        guard hypot(dx, dy) >= 10 else { return }
                        dragState.cancelHold()
                    }
                    let from = base
                    engine.dragToSlot(from - dy / rack.travel)
                    return
                }
                let axis = camera.filAxis
                // entrees.js: along = (dx*ux + dy*uy) * drag; cible += along.
                let along = (dx * axis.dx + dy * axis.dy) * VS.drag
                let now = CACurrentMediaTime()
                let frames = max((now - dragState.lastTime) / VS.frameDt, 0.5)
                dragState.lastAlongDelta = (along - dragState.previousAlong) / CGFloat(frames)
                dragState.previousAlong = along
                dragState.lastTime = now
                engine.vitesse = 0
                engine.scrollCible = (dragState.scrollBase ?? engine.scrollCible) + along
                engine.clampScroll()
                engine.wake()
            }
            .onEnded { v in
                let travel = hypot(v.translation.width, v.translation.height)
                if let rack, let base = dragState.scrollBase {
                    if let held = dragState.heldIndex {
                        cancelCrateDrag(landing: held)
                        return
                    }
                    let from = base
                    // Crossing the drag threshold cancels the press for good,
                    // even if an edge pull ends right back at its starting point.
                    let tap = dragState.hold != nil && travel < 10 && !engine.wasCoasting
                    let target = rack.landing(from: from, translation: v.translation.height,
                                              predicted: tap ? 0 : v.predictedEndTranslation.height)
                    cancelCrateDrag(landing: target)
                    if tap, let hit = rack.hit(at: v.startLocation, in: poses),
                       items.indices.contains(hit.index) {
                        if previewAngles[itemIDs[hit.index]] != nil { turnPreview(at: hit.index) }
                        else { onOpen(items[hit.index]) }
                    }
                    return
                }
                let axis = camera.filAxis
                if let base = dragState.scrollBase {
                    let along = (v.translation.width * axis.dx + v.translation.height * axis.dy) * VS.drag
                    engine.scrollCible = base + along
                    engine.clampScroll()
                }
                // entrees.js relacher: vitesse = last move's along * 1.6
                engine.vitesse = dragState.lastAlongDelta * 1.6
                let coasting = engine.wasCoasting
                dragState.origin = nil
                dragState.scrollBase = nil
                dragging = false
                dragState.lastAlongDelta = 0
                if travel < 10 {
                    engine.vitesse = 0
                    if !coasting, freePlayPhase == .idle {
                        // The frontmost case has the lowest index. Keep the
                        // focused album as the fallback for empty space.
                        if let hit = poses.first(where: { $0.contains(v.startLocation) }),
                           hit.index != current, items.indices.contains(hit.index) {
                            onOpen(items[hit.index])
                        } else {
                            openCurrent()
                        }
                    }
                }
                engine.wake()
            }
    }

    private func cancelCrateDrag(landing: Int? = nil) {
        let snap = vertical && dragging
        dragState.cancelHold()
        dragState.heldIndex = nil
        dragging = false
        dragState.origin = nil
        dragState.scrollBase = nil
        dragState.lastAlongDelta = 0
        if snap { jump(to: engine.edgeLanding ?? landing ?? current, glide: landing != nil) }
    }

    private func jump(to index: Int, glide: Bool = false) {
        guard count > 0 else { return }
        let i = min(max(index, 0), count - 1)
        engine.focus(on: i, glide: glide)
        reportMotion()
    }

    private func followPlayback() {
        guard isActive, didLayout, !timelineScrubbing,
              let index = playbackFollow.target(for: playbackSelection, in: items, dragging: dragging) else { return }
        engine.prepare(ids: itemIDs)
        if launchSelectionOpen {
            // Playback restored during a cold launch belongs to the initial
            // selection. Behind the launch screen it becomes the entrance album;
            // once the shelf is on screen it never replays a locating glide.
            launchSelectionOpen = false
            if !launchScreenCleared && revealAxis == nil, index != engine.chosen {
                engine.positionInitially(on: index)
            }
            reportMotion()
            return
        }
        engine.focus(on: index)
        reportMotion()
    }

    private func followBrowseRequest() {
        guard isActive, didLayout, !dragging,
              let request = browseRequest, appliedBrowseToken != request.token,
              let index = itemIDs.firstIndex(of: request.collectionID) else { return }
        appliedBrowseToken = request.token
        launchSelectionOpen = false
        browseTargetID = request.collectionID
        engine.focus(on: index)
        reportMotion()
    }

    private func openCurrent() {
        guard freePlayPhase == .idle, items.indices.contains(current) else { return }
        onOpen(items[current])
    }

    private func freePlayMagnify(size: CGSize, shelfW: CGFloat) -> some Gesture {
        MagnifyGesture(minimumScaleDelta: 0.01)
            .updating($freePlayPinching) { _, active, _ in active = true }
            .onChanged { value in
                guard !vertical else { return }
                trackFreePlayPinch(value.magnification, size: size, shelfW: shelfW)
            }
            .onEnded { value in
                guard !vertical else { return }
                trackFreePlayPinch(value.magnification, size: size, shelfW: shelfW)
                finishFreePlayPinch(velocity: value.velocity)
            }
    }

    /// Pinch-in on the expanded case (UIKit, so a one-finger turn can never swallow it).
    /// Follows the fingers the whole way; release decides by progress and speed.
    private func freePlayUIKitPinch(_ scale: CGFloat, velocity: CGFloat, ended: Bool,
                                    startW: CGFloat, targetW: CGFloat) {
        guard freePlayPhase == .expanded else { return }
        let p = CrateFreePlay.follow(scale: scale, from: 1, startW: startW, targetW: targetW)
        freePlayProgress = p
        guard ended else { return }
        if CrateFreePlay.shouldExpand(progress: p, velocity: velocity) {
            freePlayProgress = 1
        } else {
            dismissFreePlay()
        }
    }

    private func trackFreePlayPinch(_ magnification: CGFloat, size: CGSize, shelfW: CGFloat) {
        guard !vertical, shouldRunEngine, magnification.isFinite, magnification > 0 else { return }
        if freePlayPhase == .idle {
            // Start tracking on the first spread, no threshold jump.
            guard magnification > 1, items.indices.contains(current) else { return }
            freePlayAlbumID = itemIDs[current]
            freePlayInertia.reset()
            freePlayPinchFrom = 0
            freePlayPhase = .pinching
            cancelCrateDrag()
            engine.vitesse = 0
        } else if freePlayPhase == .dismissing || freePlayPhase == .expanded {
            // Pinch-in on the shown case (fingers anywhere on the crate) follows the hand too.
            freePlayInertia.grab()
            freePlayPinchFrom = max(0, freePlayProgress)
            freePlayPhase = .pinching
        }
        guard freePlayPhase == .pinching else { return }
        // Same start width the stage animates from, so the hand maps 1:1.
        let startW = max(1, shelfW)
        let targetW = JewelCase.detailCaseRect.width   // t1987u: same size as the album detail case
        freePlayProgress = CrateFreePlay.follow(scale: magnification, from: freePlayPinchFrom,
                                                startW: startW, targetW: targetW)
    }

    private func finishFreePlayPinch(velocity: CGFloat = 0) {
        guard freePlayPhase == .pinching else { return }
        if CrateFreePlay.shouldExpand(progress: freePlayProgress, velocity: velocity) {
            freePlayPhase = .expanded
            freePlayProgress = 1
        } else {
            dismissFreePlay()
        }
    }

    private func dismissFreePlay() {
        guard freePlayPhase != .idle else { return }
        freePlayPhase = .dismissing
        freePlayInertia.grab()
        freePlayDragLast = nil
        freePlayProgress = 0
        let album = freePlayAlbumID
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(Motion.freePlayCloseDuration + 0.05))
            guard freePlayPhase == .dismissing, freePlayAlbumID == album else { return }
            hardResetFreePlay()
        }
    }

    private func hardResetFreePlay() {
        freePlayPhase = .idle
        freePlayProgress = 0
        freePlayAlbumID = nil
        freePlayDragLast = nil
        freePlayInertia.reset()
    }

    private func reportFocus() {
        guard items.indices.contains(current) else { return }
        onFocus?(items[current])
    }

    private func reportInitialCrateSettled() {
        guard !didReportInitialCrateSettled else { return }
        didReportInitialCrateSettled = true
        Task { @MainActor in
            await Task.yield()
            onInitialCrateSettled()
        }
    }

    private func reportMotion() {
        let busy = dragging || timelineScrubbing || engine.isBusy || revealAxis != nil
        if !busy { browseTargetID = nil }
        if !didReportInitialCrateSettled {
            if busy {
                didObserveInitialMotion = true
            } else if didObserveInitialMotion {
                reportInitialCrateSettled()
            }
        }
        guard busy != lastReportedBusy else { return }
        lastReportedBusy = busy
        onMotion?(busy)
    }
}

/// Touch bookkeeping is consumed by the engine, not by the view layout.
/// Only drag start/end invalidate SwiftUI; position publishes at display rate.
private final class CrateDragState {
    var hold: Task<Void, Never>?
    var heldIndex: Int?
    lazy var feedback = CaseMotionHaptics()
    func cancelHold() {
        hold?.cancel()
        hold = nil
    }
    var origin: CGPoint?
    var scrollBase: CGFloat?
    var lastAlongDelta: CGFloat = 0
    var previousAlong: CGFloat = 0
    var lastTime: CFTimeInterval = 0
}

/// 506: title chrome only depends on the focused album and the crate size.
private struct HomeCrateTitles: View, Equatable {
    @Environment(\.homeCenterInsets) private var centerInsets
    @Environment(\.expandedHomeHeaderHeight) private var expandedHeaderHeight
    @Environment(\.homeToolsEdge) private var toolsEdge
    let collection: MusicCollection
    let width: CGFloat
    let height: CGFloat
    let visible: Bool
    var overArtwork = false
    @State private var theme = DetailTheme.onColor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct ThemeRequest: Equatable {
        let id: String
        let artwork: Artwork?
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.collection.id == rhs.collection.id
            && lhs.collection.title == rhs.collection.title
            && lhs.collection.artist == rhs.collection.artist
            && lhs.collection.artwork == rhs.collection.artwork
            && lhs.width == rhs.width && lhs.height == rhs.height && lhs.visible == rhs.visible
            && lhs.overArtwork == rhs.overArtwork
    }

    var body: some View {
        let _ = CrateScrollProfile.record("titles")
        VStack(spacing: DS.albumHeadingGap) {
            // Hard cut: the focused album's name / artist replace each other with no word float.
            Text(collection.title)
                .sideATextStyle(.title3, weight: .semibold)
                .foregroundStyle(theme.ink)
                .lineLimit(1)
                .truncationMode(.tail)
            Text(collection.artist)
                .sideATextStyle(.footnote)
                .foregroundStyle(overArtwork ? theme.ink.opacity(0.82) : theme.dim)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, DS.contentInset)
        // A single cover already spans both horizontal safe areas.
        .padding(overArtwork ? EdgeInsets() : centerInsets)
        .padding(.top, toolsEdge == nil || (overArtwork && expandedHeaderHeight == nil) ? 32 : 12)
        .frame(width: width, height: height, alignment: .top)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityHidden(!visible)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: visible)
        .task(id: ThemeRequest(id: collection.id, artwork: collection.artwork)) { await loadTheme() }
    }

    /// Same Apple hue, 92% perceptual lightness and secondary opacity as detail.
    /// Sampling only happens on album/artwork changes, never on scroll frames.
    private func loadTheme() async {
        guard !Task.isCancelled else { return }
        if let (ink, _) = PlayheadColor.inkRGB(for: collection) {
            theme = .tinted(ThemeColor.color(ThemeColor.uniformPlaybackInk(ink)))
            return
        }
        if let image = OfficialCoverStore.shared.cachedImage(for: collection.id) {
            await applyCoverTheme(image)
            return
        }
        theme = .onColor
        var image = ArtworkCache.shared.preview(for: collection.artwork)
        if image == nil, let url = collection.artwork?.url(width: 160, height: 160),
           ["http", "https", "vinyl-demo"].contains(url.scheme ?? "") {
            image = await ArtworkCache.shared.image(for: url, pixelSize: 160)
        }
        guard !Task.isCancelled else { return }
        if let image { await applyCoverTheme(image) }
        // The case may replace its Apple image with official artwork later.
        // Reuse that lookup so the fallback hue follows the final displayed cover.
        guard !Task.isCancelled,
              let official = await OfficialCoverStore.shared.image(for: collection.officialQuery, pixelSize: 160),
              !Task.isCancelled else { return }
        await applyCoverTheme(official)
    }

    private func applyCoverTheme(_ image: UIImage) async {
        guard let cg = image.cgImage else { return }
        let sampled = await Task.detached(priority: .utility) { ThemeColor.fromCoverPixels(cg) }.value
        guard !Task.isCancelled else { return }
        theme = sampled.map { .tinted(ThemeColor.color(ThemeColor.uniformPlaybackInk($0))) } ?? .onColor
    }
}

private enum HomeCrateCoverSource: Hashable {
    case official
    case apple(URL)
    case local
    case placeholder

    func cachedArtwork(for collection: MusicCollection) -> UIImage? {
        switch self {
        case .official:
            return OfficialCoverStore.shared.cachedImage(for: collection.id)
        case let .apple(url):
            return ArtworkCache.shared.cachedHomeCover(for: url)
        case .local, .placeholder:
            return nil
        }
    }
}

/// Keeps a browsing pass on the first source selected for each CD. A later
/// official-cover download can warm the next visit, but never replaces a cover
/// already shown in the active crate.
final class HomeCrateCoverSession: @unchecked Sendable {
    static let shared = HomeCrateCoverSession()

    private let lock = NSLock()
    private var activeSessionID: UUID?
    private var sources = [String: HomeCrateCoverSource]()

    private init() {}

    func begin(id: UUID, collections: [MusicCollection]) {
        var eligibleOfficialIDs = [String: HomeCrateCoverSource]()
        for collection in collections {
            let key = collection.id
            if OfficialCoverStore.shared.cachedImage(for: key) != nil { eligibleOfficialIDs[key] = .official }
        }
        lock.withLock {
            activeSessionID = id
            sources = eligibleOfficialIDs
        }
    }

    func appleURL(for collection: MusicCollection, sessionID: UUID) -> URL? {
        guard case let .apple(url) = source(for: collection, sessionID: sessionID) else { return nil }
        return url
    }

    fileprivate func source(for collection: MusicCollection, sessionID: UUID) -> HomeCrateCoverSource {
        let key = collection.id
        if let existing = lock.withLock({ activeSessionID == sessionID ? sources[key] : nil }) {
            return existing
        }
        let artwork = collection.artwork
        let resolved: HomeCrateCoverSource
        if let url = artwork?.url(width: ArtworkCache.homeCrateCoverPixelSize,
                                  height: ArtworkCache.homeCrateCoverPixelSize),
           ["http", "https", "vinyl-demo"].contains(url.scheme ?? "") {
            resolved = .apple(url)
        } else {
            resolved = artwork == nil ? .placeholder : .local
        }
        return lock.withLock {
            guard activeSessionID == sessionID else { return resolved }
            if let existing = sources[key] { return existing }
            sources[key] = resolved
            return resolved
        }
    }
}

private enum CrateLighting {
    @MainActor static let rearPlate = Image(uiImage: JewelCaseArt.rearPlate).resizable()
    static let reflection = Gradient(stops: [
        .init(color: .white.opacity(0), location: 0.21),
        .init(color: .white.opacity(0.045), location: 0.43),
        .init(color: .white.opacity(0.105), location: 0.50),
        .init(color: .white.opacity(0.024), location: 0.54),
        .init(color: .white.opacity(0), location: 0.72)
    ])

    static let contactShadow: Image = {
        let pad = JewelCase.caseDepth
        let rect = CGRect(x: pad, y: pad, width: JewelCase.caseWidth, height: JewelCase.caseHeight)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: rect.insetBy(dx: -pad, dy: -pad).size, format: format).image { renderer in
            let c = renderer.cgContext
            c.setShadow(offset: CGSize(width: 1.5, height: -1), blur: 6, color: UIColor(white: 0, alpha: 0.45).cgColor)
            c.fill(rect)
            c.clear(rect)
        }
        return Image(uiImage: image).resizable()
    }()
}

/// Draw through the transparent base from far to near. The front booklet
/// occludes the seated disc naturally as the case turns towards the viewer.
private struct HomeCrateCase: View {
    let collection: MusicCollection
    let pose: CratePose
    let tray: Image
    var coverSessionID: UUID
    let lift: CGFloat
    let contact: CGFloat

    var body: some View {
        let _ = CrateScrollProfile.record("case")
        let w = pose.caseW, h = pose.caseH, d = pose.thickness
        let side = CaseEdgeStyle.side.frame(width: d, height: h)
        // t1942u: the coloured card + vertical album title lives on the LEFT side
        // wall only ("在侧面不是前面" / "左侧的侧面"); the right wall stays clear.
        let spineLeft = CrateSpineSide(collection: collection, w: d, h: h, leading: true)
        let spineRight = side
        let edge = CaseEdgeStyle.horizontal.frame(width: w, height: d)
        // The strip light crosses the lid as it turns out of the stack.
        // Keep this outside the artwork group so the cached print stays still.
        let face = pose.face, back = pose.back
        let glint = 0.22 + lift * 0.38 + (face.m11 - 0.71) * 1.5
        return ZStack(alignment: .topLeading) {
            // Cast from the rear edge onto the next case, not onto this cover.
            CrateLighting.contactShadow
                .padding(-d)
                .frame(width: w, height: h, alignment: .topLeading)
                .opacity(contact)
                .projectionEffect(ProjectionTransform(back))
            CrateLighting.rearPlate
                .frame(width: w, height: h)
                .projectionEffect(ProjectionTransform(back))
            if !pose.vertical {
                spineLeft.projectionEffect(ProjectionTransform(pose.left))
                    .zIndex(6)
                edge.projectionEffect(ProjectionTransform(pose.bottom))
            }
            tray
                .frame(width: w, height: h)
                .projectionEffect(ProjectionTransform(pose.plane(atDepth: JewelCase.dataDepth, face: face, back: back)))
            // The label is behind the booklet. Its raised cut edge and the
            // reflective surface are separated by the thickness of the CD.
            let k = w / JewelCase.caseWidth
            Circle().strokeBorder(.white.opacity(0.8), lineWidth: 0.42 * k)
                .frame(width: JewelCase.discDiameter * k, height: JewelCase.discDiameter * k)
                .position(x: w / 2 + JewelCase.discOffsetX * k, y: h / 2)
                .frame(width: w, height: h)
                .projectionEffect(ProjectionTransform(pose.plane(atDepth: JewelCase.dataDepth - JewelCase.discThickness, face: face, back: back)))
            CrateBooklet(collection: collection, w: w, h: h, coverSessionID: coverSessionID)
                .overlay {
                    if lift > 0.01 {
                        LinearGradient(gradient: CrateLighting.reflection,
                                       startPoint: UnitPoint(x: glint - 0.45, y: 0.28),
                                       endPoint: UnitPoint(x: glint + 0.45, y: 0.72))
                            .opacity(lift)
                    }
                }
                .projectionEffect(ProjectionTransform(face))
                .zIndex(3)
            if pose.showsRail {
                edge
                    .overlay {
                        if lift > 0.01 {
                            LinearGradient(gradient: CrateLighting.reflection,
                                           startPoint: UnitPoint(x: glint - 0.28, y: 0.5),
                                           endPoint: UnitPoint(x: glint + 0.72, y: 0.5))
                                .opacity(lift)
                        }
                    }
                    .projectionEffect(ProjectionTransform(Self.withZ(pose.rail, 1)))
                    .zIndex(4)
            }
            if !pose.vertical {
                spineRight
                    .projectionEffect(ProjectionTransform(Self.withZ(pose.right, 2)))
                    .zIndex(5)
            }
        }
        .frame(width: 0, height: 0, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private static func withZ(_ t: CATransform3D, _ z: CGFloat) -> CATransform3D {
        var t = t
        t.m43 = z
        return t
    }
}

/// Material changes only move the mounted booklet. Re-enter the source and
/// artwork caches when the item or size changes, not on every lighting frame.
private struct CrateBooklet: View {
    let collection: MusicCollection
    let w: CGFloat
    let h: CGFloat
    let coverSessionID: UUID

    var body: some View {
        HomeCrateCoverFace(collection: collection, width: w, height: h, coverSessionID: coverSessionID)
            .id("\(collection.id)|\(coverSessionID.uuidString)")
    }
}

/// Cover + jewel chrome + grain, isolated from the per-frame pose.
private struct HomeCrateCoverFace: View, Equatable {
    let collection: MusicCollection
    let width: CGFloat
    let height: CGFloat
    let coverSessionID: UUID
    @Environment(\.scenePhase) private var scenePhase
    @State private var source: HomeCrateCoverSource
    @State private var displayedArtwork: UIImage?

    init(collection: MusicCollection, width: CGFloat, height: CGFloat, coverSessionID: UUID) {
        self.collection = collection
        self.width = width
        self.height = height
        self.coverSessionID = coverSessionID
        let source = HomeCrateCoverSession.shared.source(for: collection, sessionID: coverSessionID)
        _source = State(initialValue: source)
        _displayedArtwork = State(initialValue: source.cachedArtwork(for: collection))
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.collection.id == rhs.collection.id
            && lhs.width == rhs.width
            && lhs.height == rhs.height
            && lhs.coverSessionID == rhs.coverSessionID
            && lhs.collection.artwork?.url(width: 1, height: 1) == rhs.collection.artwork?.url(width: 1, height: 1)
    }

    // The wall can still hold an image after the source cache evicts it.
    // Keep this fallback out of displayedArtwork so a smaller preview can upgrade.
    private var visibleArtwork: UIImage? {
        if let displayedArtwork { return displayedArtwork }
        guard source != .local else { return nil }
        return ShownCover.image(artwork: collection.artwork, official: collection.officialQuery,
                                pixels: [ArtworkCache.homeCrateCoverPixelSize])
    }

    var body: some View {
        let _ = CrateScrollProfile.record("cover")
        let bookletSide = width / JewelCase.caseWidth * JewelCase.bookletSize
        JewelCaseCell(cover: Group {
            if let visibleArtwork {
                Image(uiImage: visibleArtwork)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else if let artwork = collection.artwork {
                ArtworkImage(artwork, width: bookletSide, height: bookletSide)
            } else {
                Rectangle().fill(DS.paper)
            }
        }
        .frame(width: bookletSide, height: bookletSide)
        .clipped(),
                      large: true, lidOnly: true)
            .frame(width: width, height: height)
            .compositingGroup()
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await loadMissingArtwork()
            }
    }

    private func loadMissingArtwork() async {
        guard displayedArtwork == nil, !Task.isCancelled else { return }
        let pixelSize = ArtworkCache.homeCrateCoverPixelSize
        let image: UIImage?
        switch source {
        case let .apple(url):
            image = await ArtworkCache.shared.homeCrateImage(for: url, pixelSize: pixelSize)
        case .official:
            await OfficialCoverStore.shared.warmCached([collection.officialQuery], pixelSize: pixelSize)
            guard !Task.isCancelled else { return }
            if let cached = OfficialCoverStore.shared.cachedImage(for: collection.id,
                                                                  pixelSize: pixelSize) {
                image = cached
            } else if let url = collection.artwork?.url(width: pixelSize, height: pixelSize),
                      ["http", "https", "vinyl-demo"].contains(url.scheme ?? "") {
                image = await ArtworkCache.shared.homeCrateImage(for: url, pixelSize: pixelSize)
            } else {
                image = nil
            }
        case .local, .placeholder:
            return
        }
        guard let image, !Task.isCancelled, displayedArtwork == nil else { return }
        displayedArtwork = image
    }
}

/// Opt-in, simulator-only comparison with the same 240-album localhost fixture.
/// Launch with --profile-grid --profile-crate -homeVinyleCratePreview YES.
/// The first eight seconds warm the same path; the next twelve are measured.
@MainActor private enum CrateScrollProfile {
    static func record(_ name: String) {
        #if targetEnvironment(simulator)
        guard measuring else { return }
        bodies[name, default: 0] += 1
        #endif
    }

    #if targetEnvironment(simulator)
    static let enabled = ProcessInfo.processInfo.arguments.contains("--profile-crate")
    static var measuring = false
    private static var started: Double = 0
    private static var previous: Double = 0
    private static var cpu: Double = 0
    private static var finished = false
    private static var samples: [Double] = []
    private static var budgets: [Double] = []
    private static var poseTimes: [Double] = []
    private static var bodies: [String: Int] = [:]

    static func recordPose(since start: Double) {
        guard start > 0 else { return }
        poseTimes.append(CACurrentMediaTime() - start)
    }

    static func tick(_ link: CADisplayLink, engine: VinyleCrateEngine, count: Int) {
        guard enabled, !finished, count > 0 else { return }
        let now = CACurrentMediaTime()
        if started == 0 { started = now }
        let elapsed = now - started
        // Same middle 36 albums in both directions; never hits a library end.
        engine.scrollCible = engine.sFocal - CGFloat(count / 2) * VS.pitch
            + CGFloat(sin(elapsed * .pi / 3)) * min(18, CGFloat(count - 1) / 2) * VS.pitch
        engine.vitesse = 0
        engine.clampScroll()
        guard elapsed >= 8 else { return }
        if !measuring {
            measuring = true
            previous = now
            cpu = DiscProfile.threadCPU()
            GridScrollProfile.viewUpdates = [:]
            GridScrollProfile.measuring = true
            return
        }
        samples.append(now - previous)
        budgets.append(link.targetTimestamp - link.timestamp)
        previous = now
        guard elapsed >= 20 else { return }
        let cpuSeconds = DiscProfile.threadCPU() - cpu
        measuring = false
        finished = true
        GridScrollProfile.measuring = false
        let seconds = samples.reduce(0, +)
        let sorted = samples.sorted()
        let budget = budgets.sorted()[budgets.count / 2]
        let poses = poseTimes.sorted()
        let result: [String: Any] = [
            "seconds": seconds, "callbacks": samples.count,
            "callbackFPS": Double(samples.count) / seconds,
            "frameBudgetMS": budget * 1000,
            "p95CallbackMS": sorted[Int(Double(sorted.count - 1) * 0.95)] * 1000,
            "lateCallbackPercent": Double(samples.filter { $0 > budget * 1.5 }.count) / Double(samples.count) * 100,
            "mainThreadCPUPercent": cpuSeconds / seconds * 100,
            "poseCalls": poses.count, "poseTotalMS": poses.reduce(0, +) * 1000,
            "poseP95MS": poses.isEmpty ? 0 : poses[Int(Double(poses.count - 1) * 0.95)] * 1000,
            "viewBodies": bodies, "artworkBodies": GridScrollProfile.viewUpdates,
            "collectionCount": count,
            "note": "Simulator CADisplayLink scheduling and CPU proxy; not device compositor FPS."
        ]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            try? data.write(to: documents.appendingPathComponent("crate-profile.json"), options: .atomic)
            print("[perf-crate] \(String(decoding: data, as: UTF8.self))")
        }
    }
    #endif
}

// MARK: - Home crate free-play (pinch out + 3D orbit)

private enum CrateFreePlay {
    /// Extra clearance past the screen edge for case shadows.
    static let neighborClearMargin: CGFloat = 40
    static let rotationRadiansPerPoint: CGFloat = 0.012

    /// Follow the fingers: the case width tracks width-at-touch × pinch scale,
    /// mapped from the shelf width to the detail width, with a rubber band past either end.
    static func follow(scale: CGFloat, from p0: CGFloat, startW: CGFloat, targetW: CGFloat) -> CGFloat {
        let span = max(1, targetW - startW)
        let w0 = startW + span * p0
        let raw = (w0 * scale - startW) / span
        if raw > 1 { return 1 + 0.12 * (1 - exp(-(raw - 1) * 2.5)) }
        if raw < 0 { return -0.06 * (1 - exp(raw * 3)) }
        return raw
    }

    /// Release: a decisive flick wins, otherwise the nearer end.
    static func shouldExpand(progress: CGFloat, velocity: CGFloat) -> Bool {
        if velocity > 0.8 { return true }
        if velocity < -0.8 { return false }
        return progress >= 0.5
    }
}

private enum CrateFreePlayPhase: Equatable {
    case idle, pinching, expanded, dismissing
}

/// Drives inertial orbit after a flick. Stops the display link when rates settle.
private final class CrateFreePlayInertia: ObservableObject {
    /// Not published: the 3D box view listens through onRotate so a spin never
    /// re-evaluates the whole crate body.
    private(set) var rotation = simd_quatf(angle: 0, axis: SIMD3<Float>(0, 1, 0))
    var onRotate: (() -> Void)?
    private var yawRate: Float = 0
    private var pitchRate: Float = 0
    private var link: CADisplayLink?
    private var proxy: Proxy?
    private var lastTimestamp: CFTimeInterval = 0

    func grab() {
        stopLink()
        yawRate = 0
        pitchRate = 0
    }

    /// Screen-space drag: right turns the face to the right, down tips the top toward the viewer.
    func applyDrag(dx: CGFloat, dy: CGFloat) {
        let k = CrateFreePlay.rotationRadiansPerPoint
        turn(yaw: Float(dx * k), pitch: Float(-dy * k))
        onRotate?()
    }

    /// Velocity in points per second.
    func fling(vx: CGFloat, vy: CGFloat) {
        let k = CrateFreePlay.rotationRadiansPerPoint
        let limit: Float = 24
        yawRate = max(-limit, min(limit, Float(vx * k)))
        pitchRate = max(-limit, min(limit, Float(-vy * k)))
        guard abs(yawRate) > 0.05 || abs(pitchRate) > 0.05 else { return }
        startLink()
    }

    func reset() {
        stopLink()
        yawRate = 0
        pitchRate = 0
        rotation = simd_quatf(angle: 0, axis: SIMD3<Float>(0, 1, 0))
        onRotate?()
    }

    private func turn(yaw: Float, pitch: Float) {
        let qYaw = simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0))
        let qPitch = simd_quatf(angle: pitch, axis: SIMD3<Float>(1, 0, 0))
        rotation = simd_normalize(qYaw * qPitch * rotation)
    }

    private func startLink() {
        guard link == nil else { return }
        let proxy = Proxy(owner: self)
        self.proxy = proxy
        let timer = CADisplayLink(target: proxy, selector: #selector(Proxy.tick(_:)))
        link = timer
        lastTimestamp = 0
        timer.add(to: .main, forMode: .common)
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
        proxy = nil
        lastTimestamp = 0
    }

    fileprivate func step(_ link: CADisplayLink) {
        if lastTimestamp == 0 { lastTimestamp = link.timestamp; return }
        let dt = Float(max(1.0 / 120.0, min(link.timestamp - lastTimestamp, 1.0 / 20.0)))
        lastTimestamp = link.timestamp
        let decay = exp(-dt / Float(Motion.freePlayInertiaDecay))
        yawRate *= decay
        pitchRate *= decay
        // Rest: stop the display link so a still case costs nothing per frame.
        if abs(yawRate) < 0.05 && abs(pitchRate) < 0.05 {
            yawRate = 0
            pitchRate = 0
            stopLink()
            return
        }
        turn(yaw: yawRate * dt, pitch: pitchRate * dt)
        onRotate?()
    }

    private final class Proxy: NSObject {
        weak var owner: CrateFreePlayInertia?
        init(owner: CrateFreePlayInertia) { self.owner = owner }
        @objc func tick(_ link: CADisplayLink) { owner?.step(link) }
    }
}

/// Light direction derived from the box orientation. Only the two printed
/// faces observe it (acrylic glints and the disc foil shader).
private final class CrateFreePlayLight: ObservableObject {
    @Published private(set) var frontYaw: CGFloat = 0
    @Published private(set) var pitch: CGFloat = 0
    @Published private(set) var rearDegrees: Double = 0

    func update(rotation q: simd_quatf) {
        let f = q.act(SIMD3<Float>(0, 0, 1))
        // Compare clamped values: past the clamp the raw angle never matches the
        // stored one, which used to republish on every call.
        let yaw = max(-1.4, min(1.4, CGFloat(atan2(f.x, f.z))))
        let tip = max(-1.4, min(1.4, CGFloat(asin(max(-1, min(1, f.y))))))
        let rear = max(-80, min(80, Double(atan2(-f.x, -f.z)) * 180 / .pi))
        guard abs(yaw - frontYaw) > 0.004 || abs(tip - pitch) > 0.004
                || abs(rear - rearDegrees) > 0.25 else { return }
        frontYaw = yaw
        pitch = tip
        rearDegrees = rear
    }
}

/// Interpolates the pulled case between its shelf slot and the centred
/// display pose. Animatable so the expand / retract springs reach UIKit per frame.
private struct CrateFreePlayStage: View, Animatable {
    var progress: CGFloat
    let collection: MusicCollection
    let coverSessionID: UUID
    let tray: Image
    let inertia: CrateFreePlayInertia
    let light: CrateFreePlayLight
    let size: CGSize
    let startW: CGFloat
    let startCenter: CGPoint
    let targetW: CGFloat
    let endCenter: CGPoint
    let interactive: Bool
    let onPinch: (CGFloat, CGFloat, Bool) -> Void
    let onTapBlank: () -> Void
    @Environment(\.discBackStyle) private var backStyle
    @EnvironmentObject private var music: AppleMusicStore

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let p = progress
        let caseW = startW + (targetW - startW) * p
        let center = CGPoint(x: startCenter.x + (endCenter.x - startCenter.x) * p,
                             y: startCenter.y + (endCenter.y - startCenter.y) * p)
        CrateFreePlayBox(collection: collection, coverSessionID: coverSessionID, tray: tray,
                         backStyle: backStyle, music: music, inertia: inertia, light: light,
                         targetW: targetW, boxScale: max(0.01, caseW / max(1, targetW)),
                         center: center, progress: p, interactive: interactive,
                         onPinch: onPinch, onTapBlank: onTapBlank)
            .frame(width: size.width, height: size.height)
            .allowsHitTesting(interactive)
    }
}

/// One rigid closed jewel case: six faces in a CATransformLayer share a single
/// 3D transform and perspective. Back-facing faces are culled, so the convex
/// shell never shows a mirrored or interpenetrating plane.
private struct CrateFreePlayBox: UIViewRepresentable {
    let collection: MusicCollection
    let coverSessionID: UUID
    let tray: Image
    let backStyle: DiscBackStyle
    let music: AppleMusicStore
    let inertia: CrateFreePlayInertia
    let light: CrateFreePlayLight
    let targetW: CGFloat
    let boxScale: CGFloat
    let center: CGPoint
    let progress: CGFloat
    let interactive: Bool
    let onPinch: (CGFloat, CGFloat, Bool) -> Void
    let onTapBlank: () -> Void

    func makeUIView(context: Context) -> CrateFreePlayBoxView {
        CrateFreePlayBoxView(frame: .zero)
    }

    func updateUIView(_ view: CrateFreePlayBoxView, context: Context) {
        view.inertia = inertia
        inertia.onRotate = { [weak view] in view?.apply() }
        view.light = light
        view.targetW = targetW
        view.boxScale = boxScale
        view.boxCenter = center
        view.progress = progress
        view.onPinch = onPinch
        view.onTapBlank = onTapBlank
        view.isUserInteractionEnabled = interactive
        view.setWindowPinchActive(interactive)
        let w = targetW.rounded()
        let h = (w * JewelCase.caseHeight / JewelCase.caseWidth).rounded()
        let t = max(2, (w * JewelCase.caseDepth / JewelCase.caseWidth).rounded())
        let key = "\(collection.id)|\(coverSessionID.uuidString)|\(Int(w))|\(backStyle.rawValue)"
        let collection = collection, coverSessionID = coverSessionID, tray = tray
        let music = music, light = light, backStyle = backStyle
        view.build(key: key) {
            func dressed<V: View>(_ v: V) -> AnyView {
                AnyView(v.environmentObject(music).environment(\.discBackStyle, backStyle))
            }
            typealias M = CrateFreePlayBoxView
            let y = SIMD3<Float>(0, 1, 0), x = SIMD3<Float>(1, 0, 0)
            let hw = Float(w / 2), hh = Float(h / 2), ht = Float(t / 2)
            return [
                (dressed(CrateFreePlayFrontFace(collection: collection, coverSessionID: coverSessionID,
                                                tray: tray, w: w, h: h, light: light)),
                 CGSize(width: w, height: h), M.matrix(simd_quatf(angle: 0, axis: y), SIMD3(0, 0, ht))),
                (dressed(CrateFreePlayRearFace(collection: collection, coverSessionID: coverSessionID,
                                               w: w, h: h, style: backStyle, light: light)),
                 CGSize(width: w, height: h), M.matrix(simd_quatf(angle: .pi, axis: y), SIMD3(0, 0, -ht))),
                // t1939u: spine card (cover colour + vertical album title) behind the clear side walls.
                (AnyView(CaseEdgeStyle.side.frame(width: t, height: h)),
                 CGSize(width: t, height: h), M.matrix(simd_quatf(angle: .pi / 2, axis: y), SIMD3(hw, 0, 0))),
                // t1948u: the left wall is seen from outside; its plane arrives turned 180°,
                // so pre-rotate the card to keep the vertical title upright and readable.
                (dressed(CrateSpineSide(collection: collection, w: t, h: h, leading: true)
                            .rotationEffect(.degrees(180))),
                 CGSize(width: t, height: h), M.matrix(simd_quatf(angle: -.pi / 2, axis: y), SIMD3(-hw, 0, 0))),
                (AnyView(CaseEdgeStyle.horizontal.frame(width: w, height: t)),
                 CGSize(width: w, height: t), M.matrix(simd_quatf(angle: .pi / 2, axis: x), SIMD3(0, -hh, 0))),
                (AnyView(CaseEdgeStyle.horizontal.frame(width: w, height: t)),
                 CGSize(width: w, height: t), M.matrix(simd_quatf(angle: -.pi / 2, axis: x), SIMD3(0, hh, 0))),
            ]
        }
        view.apply()
    }

    static func dismantleUIView(_ view: CrateFreePlayBoxView, coordinator: ()) {
        view.inertia?.onRotate = nil
        view.setWindowPinchActive(false)
    }
}

private final class CrateFreePlayBoxView: UIView, UIGestureRecognizerDelegate {
    private final class Stage: UIView {
        override class var layerClass: AnyClass { CATransformLayer.self }
    }

    private let stage = Stage()
    private var faces: [(view: UIView, local: CATransform3D)] = []
    private var hosts: [UIViewController] = []
    private var builtKey: String?
    weak var inertia: CrateFreePlayInertia?
    var light: CrateFreePlayLight?
    var targetW: CGFloat = 1
    var boxScale: CGFloat = 1
    var boxCenter = CGPoint.zero
    var progress: CGFloat = 0
    var onPinch: ((CGFloat, CGFloat, Bool) -> Void)?
    var onTapBlank: (() -> Void)?
    private var lastPan = CGPoint.zero
    private let pan = UIPanGestureRecognizer()
    private let pinch = UIPinchGestureRecognizer()
    private let tap = UITapGestureRecognizer()
    /// Pinch on the whole window while the case is shown, so a pinch-in whose
    /// fingers start far apart (on the header, the player bar or blank space
    /// outside the crate view) still shrinks the case with the fingers.
    private let windowPinch = UIPinchGestureRecognizer()
    private weak var windowPinchHost: UIWindow?
    private var windowPinchActive = false
    private var pinchOwner: UIPinchGestureRecognizer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        stage.isUserInteractionEnabled = false
        addSubview(stage)
        pan.maximumNumberOfTouches = 1
        pan.addTarget(self, action: #selector(handlePan(_:)))
        pinch.addTarget(self, action: #selector(handlePinch(_:)))
        tap.addTarget(self, action: #selector(handleTap(_:)))
        addGestureRecognizer(pan)
        addGestureRecognizer(pinch)
        addGestureRecognizer(tap)
        windowPinch.addTarget(self, action: #selector(handlePinch(_:)))
        windowPinch.cancelsTouchesInView = false
        windowPinch.delegate = self
    }

    func setWindowPinchActive(_ active: Bool) {
        windowPinchActive = active
        attachWindowPinch()
    }

    private func attachWindowPinch() {
        let host = windowPinchActive ? window : nil
        if windowPinchHost !== host {
            windowPinchHost?.removeGestureRecognizer(windowPinch)
            windowPinchHost = host
            host?.addGestureRecognizer(windowPinch)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        attachWindowPinch()
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil {
            windowPinchHost?.removeGestureRecognizer(windowPinch)
            windowPinchHost = nil
        }
        super.willMove(toWindow: newWindow)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        stage.frame = bounds
        let mid = CGPoint(x: bounds.midX, y: bounds.midY)
        for face in faces { face.view.center = mid }
        apply()
    }

    func build(key: String, faces make: () -> [(AnyView, CGSize, CATransform3D)]) {
        guard key != builtKey else { return }
        builtKey = key
        faces.forEach { $0.view.removeFromSuperview() }
        faces = []
        hosts = []
        let mid = CGPoint(x: bounds.midX, y: bounds.midY)
        for (content, size, local) in make() {
            let host = UIHostingController(rootView: content)
            host.view.backgroundColor = .clear
            host.view.isUserInteractionEnabled = false
            if #available(iOS 16.4, *) { host.safeAreaRegions = [] }
            let wrap = UIView(frame: CGRect(origin: .zero, size: size))
            wrap.isUserInteractionEnabled = false
            wrap.backgroundColor = .clear
            wrap.layer.isDoubleSided = false
            wrap.layer.allowsEdgeAntialiasing = true
            host.view.frame = wrap.bounds
            wrap.addSubview(host.view)
            wrap.center = mid
            stage.addSubview(wrap)
            faces.append((wrap, local))
            hosts.append(host)
        }
        apply()
    }

    /// simd rotation + translation as a Core Animation (row-vector) matrix.
    static func matrix(_ q: simd_quatf, _ t: SIMD3<Float>) -> CATransform3D {
        let r = simd_float3x3(q)
        var m = CATransform3DIdentity
        m.m11 = CGFloat(r.columns.0.x); m.m12 = CGFloat(r.columns.0.y); m.m13 = CGFloat(r.columns.0.z)
        m.m21 = CGFloat(r.columns.1.x); m.m22 = CGFloat(r.columns.1.y); m.m23 = CGFloat(r.columns.1.z)
        m.m31 = CGFloat(r.columns.2.x); m.m32 = CGFloat(r.columns.2.y); m.m33 = CGFloat(r.columns.2.z)
        m.m41 = CGFloat(t.x); m.m42 = CGFloat(t.y); m.m43 = CGFloat(t.z)
        return m
    }

    func apply() {
        guard !faces.isEmpty, bounds.width > 0 else { return }
        let p = Float(min(1, max(0, progress)))
        let identity = simd_quatf(angle: 0, axis: SIMD3<Float>(0, 1, 0))
        // The case leaves the shelf with a slight yaw, squares up, then follows the hand.
        let shelf = simd_quatf(angle: -18 * .pi / 180 * (1 - p), axis: SIMD3<Float>(0, 1, 0))
        let q = simd_slerp(shelf, inertia?.rotation ?? identity, p)
        // Never publish from inside a SwiftUI update pass (updateUIView calls apply).
        if let light { DispatchQueue.main.async { light.update(rotation: q) } }
        var box = Self.matrix(q, .zero)
        box = CATransform3DConcat(box, CATransform3DMakeScale(boxScale, boxScale, boxScale))
        box = CATransform3DConcat(box, CATransform3DMakeTranslation(boxCenter.x - bounds.midX,
                                                                     boxCenter.y - bounds.midY, 0))
        var lens = CATransform3DIdentity
        lens.m34 = -1 / max(1, targetW * boxScale / 0.55)
        box = CATransform3DConcat(box, lens)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for face in faces { face.view.layer.transform = CATransform3DConcat(face.local, box) }
        CATransaction.commit()
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            inertia?.grab()
            lastPan = g.translation(in: self)
        case .changed:
            let t = g.translation(in: self)
            inertia?.applyDrag(dx: t.x - lastPan.x, dy: t.y - lastPan.y)
            lastPan = t
        case .ended:
            let v = g.velocity(in: self)
            inertia?.fling(vx: v.x, vy: v.y)
        default:
            break
        }
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began:
            // The view pinch and the window pinch see the same two fingers;
            // only the first one to begin drives the case.
            if let owner = pinchOwner, owner !== g,
               owner.state == .began || owner.state == .changed { return }
            pinchOwner = g
            // Two fingers take over from a one-finger turn.
            pan.isEnabled = false
            pan.isEnabled = true
            inertia?.grab()
            onPinch?(g.scale, 0, false)
        case .changed:
            guard pinchOwner === g else { return }
            onPinch?(g.scale, g.velocity, false)
        case .ended, .cancelled, .failed:
            guard pinchOwner === g else { return }
            pinchOwner = nil
            onPinch?(g.scale, g.velocity, true)
        default:
            break
        }
    }

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        let half = targetW * boxScale / 2
        if abs(p.x - boxCenter.x) < half && abs(p.y - boxCenter.y) < half * 0.9 { return }
        onTapBlank?()
    }
}

private struct CrateFreePlayFrontFace: View {
    let collection: MusicCollection
    let coverSessionID: UUID
    let tray: Image
    let w: CGFloat
    let h: CGFloat
    @ObservedObject var light: CrateFreePlayLight

    var body: some View {
        let k = w / JewelCase.caseWidth
        ZStack(alignment: .topLeading) {
            tray.frame(width: w, height: h)
            Circle().strokeBorder(.white.opacity(0.8), lineWidth: 0.42 * k)
                .frame(width: JewelCase.discDiameter * k, height: JewelCase.discDiameter * k)
                .position(x: w / 2 + JewelCase.discOffsetX * k, y: h / 2)
                .frame(width: w, height: h)
            HomeCrateCoverFace(collection: collection, width: w, height: h, coverSessionID: coverSessionID)
            AcrylicGlints(yaw: light.frontYaw, pitch: light.pitch)
                .scaleEffect(w / JewelCase.detailCaseRect.width)
                .frame(width: w, height: h)
        }
        .frame(width: w, height: h)
    }
}

private struct CrateFreePlayRearFace: View {
    let collection: MusicCollection
    let coverSessionID: UUID
    let w: CGFloat
    let h: CGFloat
    let style: DiscBackStyle
    @ObservedObject var light: CrateFreePlayLight
    @EnvironmentObject private var music: AppleMusicStore
    @State private var songs: [Song] = []
    @State private var ink = DetailTheme.onColor.ink

    var body: some View {
        let playing = songs.firstIndex { music.isCurrent($0) }
        let tracks = CaseTrackPage(songs, playingIndex: playing)
        // Drawn exactly as the detail page shows the rear to the viewer; the
        // layer's 180° turn about Y keeps the print readable from behind.
        CaseRearPanel(width: JewelCase.detailCaseRect.width, style: style,
                      turn: JewelCaseTurn(degrees: 180 + light.rearDegrees)) {
            if let tracks {
                CaseBackTrackInlay(tracks: tracks,
                                   accent: PlayheadColor.tint(for: collection) ?? ink,
                                   seed: collection.id,
                                   footer: [AlbumDetailView.inlayLegalCopy(collection: collection,
                                                                           title: collection.title,
                                                                           artist: collection.artist)],
                                   cover: nil)
                    .equatable()
            }
        }
        .environment(\.caseLightTilt, CGSize(width: light.pitch, height: 0))
        .scaleEffect(w / JewelCase.detailCaseRect.width)
        .frame(width: w, height: h)
        .task(id: collection.id) { await load() }
    }

    private func load() async {
        let source = HomeCrateCoverSession.shared.source(for: collection, sessionID: coverSessionID)
        if PlayheadColor.tint(for: collection) == nil, let cg = source.cachedArtwork(for: collection)?.cgImage {
            let sampled = await Task.detached(priority: .utility) { ThemeColor.fromCoverPixels(cg) }.value
            if let sampled, !Task.isCancelled { ink = ThemeColor.color(ThemeColor.uniformPlaybackInk(sampled)) }
        }
        let initial: [Song]
        if let group = music.homeSingleGroups[collection.id] {
            initial = (try? await group.load()) ?? []
        } else {
            initial = (try? await TrackPrefetch.shared.firstSongs(collection)) ?? []
        }
        guard !Task.isCancelled else { return }
        songs = initial
        if case .album(_, catalog: false) = collection, !DemoLibrary.isDemo(collection),
           music.homeSingleGroups[collection.id] == nil,
           let full = await TrackPrefetch.shared.completedCatalog(collection, shown: initial),
           !Task.isCancelled {
            songs = full
        }
    }
}

// MARK: - t1939u: coloured spine insert with the vertical album title
// A real jewel case carries a printed spine card behind the clear side wall.
// The card takes the cover's extracted colour; the title is printed along it.

/// Spine card colour per album, derived from the same cover colour extraction
/// the home backdrop uses (AlbumColorBackdrop → ColorBlobBackdrop.dominantColors),
/// falling back to Apple's artwork colour metadata until the cover is sampled.
@MainActor enum CrateSpinePalette {
    struct Style: Equatable {
        var red: Double, green: Double, blue: Double
        var darkInk: Bool
        var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }
        var ink: Color { darkInk ? Color(.sRGB, red: 0.10, green: 0.09, blue: 0.09) : .white }
    }

    private static var sampled: [String: Style] = [:]
    private static var loading: Set<String> = []

    static func style(for collection: MusicCollection) -> Style {
        if let hit = sampled[collection.id] { return hit }
        if let pal = AlbumColorBackdrop.palettes[collection.id], !pal.isEmpty {
            let s = make(pal)
            sampled[collection.id] = s
            return s
        }
        if let art = collection.artwork, let bg = ThemeColor.RGB(art.backgroundColor) {
            return make([SIMD3(Double(bg.r), Double(bg.g), Double(bg.b))])
        }
        return make([SIMD3(0.32, 0.31, 0.30)])
    }

    static func load(_ collection: MusicCollection) async -> Style {
        let id = collection.id
        if sampled[id] == nil {
            if AlbumColorBackdrop.palettes[id] == nil {
                _ = await AlbumColorBackdrop.compute(key: id, collection: collection, coverName: "", seed: nil)
            }
            if let pal = AlbumColorBackdrop.palettes[id], !pal.isEmpty { sampled[id] = make(pal) }
        }
        return style(for: collection)
    }

    /// Pick the cover's characteristic colour: the dominant bin, unless it is a
    /// dull neutral while another well-represented bin carries a clear hue.
    static func make(_ pal: [SIMD3<Double>]) -> Style {
        func chroma(_ c: SIMD3<Double>) -> Double { (c.max() ?? 0) - (c.min() ?? 0) }
        var c = pal[0]
        if chroma(c) < 0.10, let vivid = pal.dropFirst().first(where: { chroma($0) >= 0.16 }) { c = vivid }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(red: c.x, green: c.y, blue: c.z, alpha: 1).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        if s >= 0.08 {
            s = min(0.78, max(0.34, s * 1.12))
            b = min(0.80, max(0.40, b))
        } else {
            s = min(s, 0.06)
            b = min(0.78, max(0.30, b))
        }
        var r: CGFloat = 0, g: CGFloat = 0, bl: CGFloat = 0
        UIColor(hue: h, saturation: s, brightness: b, alpha: 1).getRed(&r, green: &g, blue: &bl, alpha: &a)
        let lum = ThemeColor.RGB(r: r, g: g, b: bl).luminance
        let whiteContrast = 1.05 / (Double(lum) + 0.05)
        let darkContrast = (Double(lum) + 0.05) / 0.058
        return Style(red: Double(r), green: Double(g), blue: Double(bl), darkInk: whiteContrast < 3.2 && darkContrast > whiteContrast)
    }
}

/// The printed spine card: colour strip inset inside the clear shell, title
/// set vertically and read from top to bottom (as on a shelf spine).
private struct CrateSpineInsert: View {
    let collection: MusicCollection
    let w: CGFloat
    let h: CGFloat
    @State private var style: CrateSpinePalette.Style?

    var body: some View {
        let s = style ?? CrateSpinePalette.style(for: collection)
        let insetX = w * 0.10
        let insetY = h * 0.012
        let cardW = max(1, w - insetX * 2)
        let cardH = max(1, h - insetY * 2)
        ZStack {
            RoundedRectangle(cornerRadius: w * 0.04, style: .continuous)
                .fill(s.color)
                .overlay {
                    // Paper shading: a touch darker toward the front seam.
                    LinearGradient(colors: [.black.opacity(0.10), .clear, .white.opacity(0.06)],
                                   startPoint: .leading, endPoint: .trailing)
                        .clipShape(RoundedRectangle(cornerRadius: w * 0.04, style: .continuous))
                }
                .frame(width: cardW, height: cardH)
            // t1939u: lay the title out along the spine HEIGHT first, then turn it.
            GeometryReader { geo in
                let gw = geo.size.width, gh = geo.size.height
                let verticalPad = gh * 0.07
                let font = max(3, gw * 0.80)   // t1939u: fuller spine print (cap height ≈ 0.7 em)
                Text(collection.title)
                    .font(.system(size: font, weight: .semibold))
                    .tracking(min(0.8, font * 0.07))
                    .lineLimit(1)
                    .minimumScaleFactor(0.45)
                    .truncationMode(.tail)
                    .foregroundStyle(s.ink)
                    .frame(width: max(1, gh - 2 * verticalPad), height: max(1, gw))
                    .rotationEffect(.degrees(90))
                    .frame(width: gw, height: gh)
            }
            .frame(width: cardW, height: cardH)
        }
        .frame(width: w, height: h)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: collection.id) { style = await CrateSpinePalette.load(collection) }
    }
}

/// Clear side wall with the coloured spine card behind it. `leading`: this is
/// the case's left wall, whose projection runs from the back edge forward, so
/// the card is mirrored horizontally to read correctly from outside.
private struct CrateSpineSide: View {
    let collection: MusicCollection
    let w: CGFloat
    let h: CGFloat
    var leading = false

    var body: some View {
        ZStack {
            CrateSpineInsert(collection: collection, w: w, h: h)
                // t1946: the left wall is seen from outside with its front edge on
                // the right; the extra mirror made the title read backwards.
            CaseEdgeStyle.side.frame(width: w, height: h)
        }
        .frame(width: w, height: h)
    }
}
