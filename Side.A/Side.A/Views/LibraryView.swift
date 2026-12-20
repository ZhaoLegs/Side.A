import SwiftUI
import UIKit
import CoreHaptics
import os
import MusicKit
import StoreKit

/// Native presentation can evaluate detail content before inherited scene objects arrive.
/// Bind the existing player's dependencies at the content root for every detail entry.
@MainActor
struct DetailPlaybackEnvironment: ViewModifier {
    let music: AppleMusicStore

    func body(content: Content) -> some View {
        content
            .environmentObject(music)
            .environmentObject(music.timeline)
            .environmentObject(music.sleep)
    }
}

/// The window may resize while detail is open. A drag never changes this geometry.
struct DetailSheetViewport: Equatable {
    let size: CGSize
    let topInset: CGFloat
    let bottomInset: CGFloat
    var leftInset: CGFloat = 0
    var rightInset: CGFloat = 0
}

/// Watch the stationary scene window, never the safe area of the moving sheet.
/// The native cover can obscure its presenter during a fold, so both hosts report.
private struct DetailWindowReader: UIViewRepresentable {
    let model: LibraryZoomModel
    func makeUIView(context: Context) -> Reader {
        let reader = Reader()
        reader.isUserInteractionEnabled = false
        reader.model = model
        return reader
    }
    func updateUIView(_ reader: Reader, context: Context) {}

    final class Reader: UIView {
        weak var model: LibraryZoomModel?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { model?.detailWindow = window }
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let model, model.presented, let window, window === model.detailWindow,
                  model.sheetViewport != DetailSheetViewport(window) else { return }
            DispatchQueue.main.async { [weak model] in
                guard let model, model.presented else { return }
                model.captureSheetViewport()
            }
        }
        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            setNeedsLayout()
        }
    }
}

extension DetailSheetViewport {
    @MainActor init(_ window: UIWindow) {
        let inset = window.safeAreaInsets
        self.init(size: window.bounds.size, topInset: inset.top, bottomInset: inset.bottom,
                  leftInset: inset.left, rightInset: inset.right)
    }
}

/// Keep the safe-area expansion stationary; only its child follows the finger.
struct DetailSheetContainer<Content: View>: View {
    let viewport: DetailSheetViewport?
    let offset: CGFloat
    @ViewBuilder var content: () -> Content

    /// A pull can change the proposed height without resizing the window. On
    /// rotation the host has already turned before the window reader publishes.
    private func pageSize(in proposed: CGSize) -> CGSize {
        guard let captured = viewport?.size else { return proposed }
        guard proposed.width > 0, proposed.height > 0, proposed.width != captured.width,
              (proposed.width > proposed.height) != (captured.width > captured.height)
        else { return captured }
        return proposed
    }

    var body: some View {
        GeometryReader { host in
            let size = pageSize(in: host.size)
            content()
                .frame(width: size.width, height: size.height, alignment: .top)
                .offset(y: offset)
        }
        .ignoresSafeArea()
    }
}

/// Five RGB blobs, their base colour and veil share one animation vector.
/// Keeping the base in the vector avoids jumps when the darkest blob changes.
private struct CrateBackdropPalette: VectorArithmetic {
    private var values: SIMD32<Double>

    private init(values: SIMD32<Double>) { self.values = values }
    static var zero: Self { Self(values: .zero) }

    init?(colors: [SIMD3<Double>], veil: Double) {
        guard !colors.isEmpty else { return nil }
        values = .zero
        for slot in 0..<5 {
            let position = Double(slot) * Double(colors.count - 1) / 4
            let lower = Int(position)
            let upper = min(lower + 1, colors.count - 1)
            let fraction = position - Double(lower)
            let color = colors[lower] + (colors[upper] - colors[lower]) * fraction
            for channel in 0..<3 { values[slot * 3 + channel] = color[channel] }
        }
        func luminance(_ c: SIMD3<Double>) -> Double { c.x * 0.2126 + c.y * 0.7152 + c.z * 0.0722 }
        let base = colors.min { luminance($0) < luminance($1) } ?? colors[0]
        for channel in 0..<3 { values[15 + channel] = base[channel] }
        values[18] = veil
    }

    var colors: [SIMD3<Double>] {
        (0..<5).map { SIMD3(values[$0 * 3], values[$0 * 3 + 1], values[$0 * 3 + 2]) }
    }
    var base: SIMD3<Double> { SIMD3(values[15], values[16], values[17]) }
    var veil: Double { values[18] }
    static func + (lhs: Self, rhs: Self) -> Self { Self(values: lhs.values + rhs.values) }
    static func - (lhs: Self, rhs: Self) -> Self { Self(values: lhs.values - rhs.values) }
    mutating func scale(by rhs: Double) { values *= rhs }
    var magnitudeSquared: Double { (0..<32).reduce(0) { $0 + values[$1] * values[$1] } }
}

/// A throttle, not a debounce: changing CD during the wait preserves its deadline.
private struct CrateBackdropCadence {
    private var nextStart: TimeInterval = 0
    func delay(at now: TimeInterval) -> TimeInterval { max(0, nextStart - now) }
    mutating func didStart(at now: TimeInterval) { nextStart = now + 0.12 }
}

struct HomeTimelineNode: Equatable, Identifiable {
    let label: String
    let collectionID: String
    let firstIndex: Int
    var id: String { collectionID }

    static func make(labels: [String?], collectionIDs: [String]) -> [Self] {
        var seen = Set<String>()
        return zip(labels, collectionIDs).enumerated().compactMap { index, item in
            let label = item.0 ?? "—"
            guard seen.insert(label).inserted else { return nil }
            return Self(label: label, collectionID: item.1, firstIndex: index)
        }
    }
}

/// A wider exit boundary keeps a selected letter steady around the midpoint.
struct HomeTimelineScrubState {
    private(set) var selectedIndex: Int?
    mutating func begin(index: Int, count: Int) -> Bool {
        guard count > 0 else { return false }
        selectedIndex = min(max(0, index), count - 1)
        return true
    }
    mutating func update(position: CGFloat, count: Int) -> Int? {
        guard let selectedIndex, count > 0, position.isFinite else { return nil }
        let bounded = min(max(0, position), CGFloat(count - 1))
        guard abs(bounded - CGFloat(selectedIndex)) > 0.62 else { return nil }
        let next = min(max(0, Int(bounded.rounded())), count - 1)
        guard next != selectedIndex else { return nil }
        self.selectedIndex = next
        return next
    }
    mutating func finish() { selectedIndex = nil }
}

enum HomeTimelineDotWindow {
    static let dotSize: CGFloat = 7
    static let overflowDotSize: CGFloat = 4
    static let dotSpacing: CGFloat = 8
    // Reach full size before a neighboring node crosses the 0.62 selection boundary.
    private static let edgeGrowthDistance: CGFloat = 0.35

    static func visibleRange(count: Int, selectedIndex: Int) -> Range<Int> {
        visibleRange(count: count, position: CGFloat(selectedIndex))
    }

    static func windowStart(count: Int, position: CGFloat) -> CGFloat {
        guard count > 4, position.isFinite else { return 0 }
        return min(max(0, position - 1), CGFloat(count - 4))
    }

    static func visibleRange(count: Int, position: CGFloat) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let visibleCount = min(4, count)
        let start = Int(windowStart(count: count, position: position).rounded())
        return start..<(start + visibleCount)
    }

    static func offset(at index: Int, count: Int, position: CGFloat) -> CGFloat {
        let center = CGFloat(max(0, min(4, count) - 1)) / 2
        return (CGFloat(index) - windowStart(count: count, position: position) - center)
            * (dotSize + dotSpacing)
    }

    static func diameter(at index: Int, selectedIndex: Int,
                         visibleRange: Range<Int>, count: Int) -> CGFloat {
        diameter(at: index, selectedIndex: selectedIndex,
                 position: CGFloat(selectedIndex), count: count)
    }

    static func diameter(at index: Int, selectedIndex: Int,
                         position: CGFloat, count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        let slot = CGFloat(index) - windowStart(count: count, position: position)
        let lastSlot = CGFloat(min(4, count) - 1)
        // Replace an edge node only after it has shrunk to zero at the half-slot boundary.
        let visibility = min(1, max(0, 1 + 2 * slot),
                             max(0, 1 + 2 * (lastSlot - slot)))
        guard index != selectedIndex else { return dotSize }
        var size = dotSize
        if index > 0 {
            size = min(size, overflowDotSize + (dotSize - overflowDotSize)
                       * min(1, max(0, slot / edgeGrowthDistance)))
        }
        if index < count - 1 {
            size = min(size, overflowDotSize + (dotSize - overflowDotSize)
                       * min(1, max(0, (lastSlot - slot) / edgeGrowthDistance)))
        }
        return size * visibility
    }
}

enum HomeTimelineLayout {
    static let footerHeight: CGFloat = 48
    static let touchHeight: CGFloat = 92
    static let touchWidth: CGFloat = 180
    static let expandedHeight: CGFloat = 32
    static let playerSpacing: CGFloat = 16
    static let labelSpacing: CGFloat = 12
    static let labelHeight: CGFloat = 17
    static let dotSpacing = HomeTimelineDotWindow.dotSpacing

    static func expandedWidth(count: Int) -> CGFloat {
        let dots = min(4, max(0, count))
        return 32 + CGFloat(dots) * HomeTimelineDotWindow.dotSize
            + CGFloat(max(0, dots - 1)) * dotSpacing
    }

    static func railHeight(active: Bool) -> CGFloat {
        active ? expandedHeight : 3
    }

    static func railOffset(active: Bool) -> CGFloat {
        footerHeight / 2 - playerSpacing - railHeight(active: active) / 2
    }

    static func labelOffset(active: Bool) -> CGFloat {
        railOffset(active: active) - railHeight(active: active) / 2
            - labelSpacing - labelHeight / 2
    }

    static var contentOffset: CGFloat { (touchHeight - footerHeight) / 2 }
}

@MainActor
final class HomeTimelineTouchCoordinator: NSObject {
    var enabled = true
    var onBegin: () -> Bool = { false }
    var onMove: (CGFloat) -> Void = { _ in }
    var onEnd: () -> Void = {}
    private var originX: CGFloat?

    @objc func handlePress(_ press: UILongPressGestureRecognizer) {
        switch press.state {
        case .began:
            guard enabled, originX == nil, onBegin() else { return }
            originX = press.location(in: press.view?.window).x
        case .changed:
            guard enabled, let originX else { return }
            onMove(press.location(in: press.view?.window).x - originX)
        case .ended, .cancelled, .failed:
            cancel()
        default:
            break
        }
    }

    func cancel() {
        guard originX != nil else { return }
        originX = nil
        onEnd()
    }
}

private struct HomeTimelineTouchSurface: UIViewRepresentable {
    let enabled: Bool
    var onBegin: () -> Bool
    var onMove: (CGFloat) -> Void
    var onEnd: () -> Void

    func makeCoordinator() -> HomeTimelineTouchCoordinator { HomeTimelineTouchCoordinator() }
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let press = UILongPressGestureRecognizer(target: context.coordinator,
                                                action: #selector(HomeTimelineTouchCoordinator.handlePress(_:)))
        press.minimumPressDuration = 0.25
        press.allowableMovement = 18
        press.cancelsTouchesInView = true
        view.addGestureRecognizer(press)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onBegin = onBegin
        coordinator.onMove = onMove
        coordinator.onEnd = onEnd
        coordinator.enabled = enabled
        view.isUserInteractionEnabled = enabled
        if !enabled { coordinator.cancel() }
    }
    static func dismantleUIView(_ view: UIView, coordinator: HomeTimelineTouchCoordinator) {
        coordinator.cancel()
    }
}

private struct HomeTimelineDots: View, Animatable {
    let count: Int
    let selectedIndex: Int
    var position: CGFloat

    var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    var body: some View {
        let visible = HomeTimelineDotWindow.visibleRange(count: count, position: position)
        ZStack {
            ForEach(visible, id: \.self) { index in
                Circle()
                    .fill(Color.primary.opacity(index == selectedIndex ? 1 : 0.45))
                    .frame(width: HomeTimelineDotWindow.dotSize,
                           height: HomeTimelineDotWindow.dotSize)
                    .scaleEffect(HomeTimelineDotWindow.diameter(
                        at: index, selectedIndex: selectedIndex, position: position, count: count
                    ) / HomeTimelineDotWindow.dotSize)
                    .offset(x: HomeTimelineDotWindow.offset(at: index, count: count, position: position))
                    .transition(.identity)
            }
        }
        .frame(width: HomeTimelineLayout.expandedWidth(count: count),
               height: HomeTimelineLayout.expandedHeight)
    }
}

private struct HomeTimelineScrubber<Indicator: View>: View {
    let nodes: [HomeTimelineNode]
    let selectedIndex: Int
    var onSelect: (HomeTimelineNode) -> Void
    var onActiveChange: (Bool) -> Void
    @ViewBuilder var indicator: () -> Indicator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var scrub = HomeTimelineScrubState()
    @State private var originIndex = 0
    @State private var scrubPosition: CGFloat = 0
    @State private var selectionTick = 0
    private var active: Bool { scrub.selectedIndex != nil }
    // Keep the same finger travel across the full alphabet when the visible capsule is compact.
    private var step: CGFloat { 240 / CGFloat(max(1, nodes.count - 1)) }

    var body: some View {
        ZStack {
            indicator()
                .offset(y: HomeTimelineLayout.contentOffset + HomeTimelineLayout.railOffset(active: false))
                .opacity(active ? 0 : 1)
                .allowsHitTesting(false)
            if active {
                expandedRail
                .offset(y: HomeTimelineLayout.contentOffset + HomeTimelineLayout.railOffset(active: true))
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
                .allowsHitTesting(false)
            }
        }
            .frame(width: HomeTimelineLayout.touchWidth,
                   height: HomeTimelineLayout.touchHeight)
            .overlay {
                HomeTimelineTouchSurface(enabled: !nodes.isEmpty,
                                         onBegin: {
                                             guard scrub.begin(index: selectedIndex, count: nodes.count) else { return false }
                                             originIndex = scrub.selectedIndex ?? 0
                                             scrubPosition = CGFloat(originIndex)
                                             onActiveChange(true)
                                             ZoomLog.log("TIMELINE_PRESS_BEGIN index=\(originIndex) nodes=\(nodes.count)")
                                             return true
                                         },
                                         onMove: { translation in
                                             guard active, translation.isFinite else { return }
                                             scrubPosition = min(max(0, CGFloat(originIndex) + translation / step),
                                                                 CGFloat(max(0, nodes.count - 1)))
                                             guard let index = scrub.update(position: scrubPosition,
                                                                            count: nodes.count) else { return }
                                             select(index)
                                         }, onEnd: finish)
                    .transaction { $0.animation = nil }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: active)
            .sensoryFeedback(.impact(weight: .light), trigger: active) { _, new in new }
            .sensoryFeedback(.selection, trigger: selectionTick)
            .onChange(of: nodes) { _, _ in finish() }
            .onChange(of: scenePhase) { _, phase in if phase != .active { finish() } }
            .onDisappear { finish() }
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("home-timeline-scrubber")
            .accessibilityLabel(L("专辑"))
            .accessibilityValue(nodes.indices.contains(selectedIndex) ? nodes[selectedIndex].label : "—")
            .accessibilityAdjustableAction { direction in
                guard !nodes.isEmpty else { return }
                let next = min(max(0, selectedIndex + (direction == .increment ? 1 : -1)), nodes.count - 1)
                if next != selectedIndex { select(next) }
            }
    }

    private var dots: some View {
        HomeTimelineDots(count: nodes.count, selectedIndex: scrub.selectedIndex ?? selectedIndex,
                         position: scrubPosition)
            .animation(reduceMotion ? nil : .linear(duration: 0.08), value: scrubPosition)
    }

    @ViewBuilder private var expandedRail: some View {
        if #available(iOS 26.0, *) {
            dots.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            dots.background(.ultraThinMaterial, in: Capsule())
        }
    }

    private func select(_ index: Int) {
        guard nodes.indices.contains(index) else { return }
        selectionTick &+= 1
        ZoomLog.log("TIMELINE_SELECT index=\(index) label=\(nodes[index].label)")
        onSelect(nodes[index])
    }
    private func finish() {
        guard active else { return }
        scrub.finish()
        ZoomLog.log("TIMELINE_PRESS_END")
        onActiveChange(false)
    }
}

private enum HomeLayout: String, CaseIterable {
    case shelf, vertical, wall

    static let key = "vinyl.homeLayout"
    static var saved: Self {
        if let raw = UserDefaults.standard.string(forKey: key) {
            return Self(rawValue: raw) ?? .shelf
        }
        return UserDefaults.standard.bool(forKey: "vinyl.homeCoverWall") ? .wall : .shelf
    }

    var title: String {
        switch self {
        case .shelf: L("CD 架")
        case .vertical: L("竖排 CD 架")
        case .wall: L("封面墙")
        }
    }

    var systemImage: String {
        switch self {
        case .shelf: "square.stack.3d.down.right"
        case .vertical: "square.stack"
        case .wall: "square.grid.2x2"
        }
    }

    static func available(onDuo: Bool) -> [Self] {
        // t1961u: the vertical shelf is hidden everywhere.
        [.shelf, .wall]
    }

    /// Preserve the stored selection for phones that still offer the vertical shelf.
    func resolved(onDuo: Bool) -> Self {
        self == .vertical ? .shelf : self
    }

    var usesShelf: Bool { self != .wall }
}

extension EnvironmentValues {
    /// Equalize the unused space on either side of the tabs and shelf titles.
    @Entry var homeCenterInsets = EdgeInsets()
    /// The full-bleed wall ignores the top safe area reserved by the shelf.
    @Entry var expandedHomeHeaderHeight: CGFloat? = nil
    @Entry var alignsSearchWithStatus = false

    /// Follow the window's current edge, including a leading bar in Split View.
    var homeToolsEdge: HorizontalEdge? {
        #if canImport(SwiftUI, _version: 8.1)
        if #available(iOS 27.1, *) { return toolbarVerticalEdge }
        #endif
        return nil
    }
}

/// Both the shelf and the presented player use the stationary home window.
struct PlayerBarPlacement: Equatable {
    var width: CGFloat?
    var insets = EdgeInsets()
    var sideTools = false
    var portraitTools = false
    var usesDisplayBottom: Bool { sideTools || width != nil }
    var tabTop: CGFloat { portraitTools ? DS.innerStatusTopInset : sideTools ? DS.sideBarEdgeInset : DS.homeTabTopInset }
    var bottom: CGFloat { usesDisplayBottom ? DS.contentInset : DS.miniPlayerBottomPadding }

    var detailCaseScale: CGFloat {
        // The expanded display has a fixed-width player in both orientations.
        if width != nil { return DS.duoDetailCaseScale }
        return sideTools ? DS.duoOuterDetailCaseScale : 1
    }

    /// The projector removes the two content insets before fitting the open lid.
    func casePageWidth(_ pageWidth: CGFloat) -> CGFloat {
        guard let width else { return pageWidth }
        let limit = width + 2 * DS.contentInset
        return pageWidth > 100 ? min(pageWidth, limit) : limit
    }

    /// Center the whole bottom group in the window, compensating for either side rail.
    /// In a narrow window keep the standard insets and let the controls shrink.
    static func resolve(in viewport: GeometryProxy, toolsEdge: HorizontalEdge?) -> PlayerBarPlacement {
        #if canImport(SwiftUI, _version: 8.1)
        let width = DS.innerPlayerWidth + 2 * DS.tabBarSideInset
        if #available(iOS 27.1, *), viewport.size.width > width,
           toolsEdge != nil || !viewport.reservedRegions(kind: .division, options: .includeInactive).isEmpty {
            let margin = (viewport.size.width - width) / 2
            let insets = viewport.safeAreaInsets
            let difference = insets.trailing - insets.leading
            let extra = EdgeInsets(top: 0, leading: min(2 * margin, max(0, difference)),
                                   bottom: 0, trailing: min(2 * margin, max(0, -difference)))
            // Leave room for the buttons beside the centered player, even in a resized window.
            let portraitTools = toolsEdge == nil && viewport.size.width >= width + 2 * (DS.sideToolSize + DS.miniPlayerGap)
            return PlayerBarPlacement(width: width, insets: extra, sideTools: toolsEdge != nil, portraitTools: portraitTools)
        }
        #endif
        return PlayerBarPlacement(sideTools: toolsEdge != nil)
    }
}

struct LibraryView: View {

    @Environment(\.homeToolsEdge) private var toolsEdge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.scenePhase) private var scenePhase   // 298
    @EnvironmentObject private var music: AppleMusicStore
    @AppStorage("vinyl.homeAlbumSort") private var homeAlbumSortRaw = HomeAlbumSort.addedDate.rawValue
    @AppStorage(HomeLayout.key) private var savedHomeLayout = HomeLayout.saved
    @State private var isDuo = false
    private var homeLayout: HomeLayout { savedHomeLayout.resolved(onDuo: isDuo) }
    @AppStorage("vinyl.wallDensity") private var savedWallDensity = CoverWallDensity.random
    // A fold limits the visible grid without overwriting the user's expanded preference.
    @State private var expandedHome = false
    private var wallLimit: CoverWallDensity { expandedHome ? .seven : .five }
    private var wallDensity: CoverWallDensity { savedWallDensity.limited(to: wallLimit) }
    @State private var showingSleeveLyrics = false
    @State private var wallMenuSelection: (session: UUID, index: Int)?
    @State private var miniWallEntryID: String?
    @State private var wallPinchOrigin: (session: UUID, index: Int, crop: CGFloat, page: (id: String, size: CGSize, tile: CGRect)?)?
    @State private var wallPinchHandoff: (token: UUID, items: [MusicCollection], sessionID: UUID, pinch: CoverWallPinch, baseSide: CGFloat)?
    @State private var wallPinchFeedback = UISelectionFeedbackGenerator()
    @State private var wallRevealPending = HomeLayout.saved == .wall
    @State private var wallLaunch = true
    @State private var shelfRevealPending = HomeLayout.saved.usesShelf
    @State private var showingVerticalBack = false
    /// t1975u: the shelf case is magnified; the bottom date and scrubber fade out.
    @State private var homeCrateFreePlay = false
    @AppStorage("vinyl.homeAlbumScope") private var homeAlbumScopeRaw = HomeAlbumScope.all.rawValue
    private enum HomeAlbumScope: String {
        case all
        case followed
    }
    private enum HomeAlbumSort: String {
        case title
        case addedDate
        case artist
        case year
    }
    /// 没有添加日期的，按这次连接所在的月份算。
    private static var currentConnectionMonth: Date {
        let calendar = Calendar(identifier: .gregorian)
        let parts = calendar.dateComponents([.year, .month], from: Date())
        return calendar.date(from: DateComponents(year: parts.year, month: parts.month, day: 1)) ?? Date()
    }
    /// The shelf and its alphabet label use exactly the same cross-language key.
    private struct HomeAlphabeticalKey {
        private static let locale = Locale(identifier: "en_US_POSIX")
        private let text: String
        let initial: String

        init(_ value: String) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let latin = trimmed.applyingTransform(.toLatin, reverse: false) ?? trimmed
            text = latin.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Self.locale)
                .uppercased(with: Self.locale)
            if let first = text.unicodeScalars.first, (65...90).contains(first.value) {
                initial = String(first)
            } else {
                initial = "#"
            }
        }

        func compare(_ other: Self) -> ComparisonResult {
            if (initial == "#") != (other.initial == "#") {
                return initial == "#" ? .orderedDescending : .orderedAscending
            }
            return text.compare(other.text, options: [.numeric], locale: Self.locale)
        }
    }
    private struct HomeCratePreparationKey: Hashable {
        let sessionID: UUID
        let revision: Int
        let sort: HomeAlbumSort
        var scope: HomeAlbumScope = .all
    }
    private struct HomeCrateArtworkTaskKey: Hashable {
        let preparation: HomeCratePreparationKey
        let active: Bool
        let canShowAlbums: Bool
    }
    private struct HomeCrateSnapshot {
        let key: HomeCratePreparationKey
        let items: [MusicCollection]
        let itemIDs: [String]
        let firstIndexByID: [String: Int]
        let demoOnly: Bool

        init(key: HomeCratePreparationKey, items: [MusicCollection]) {
            self.key = key
            self.items = items
            let ids = items.map(\.id)
            itemIDs = ids
            firstIndexByID = Dictionary(ids.indices.lazy.map { (ids[$0], $0) }, uniquingKeysWith: min)
            demoOnly = firstIndexByID.keys.allSatisfy(DemoLibrary.isDemoID)
        }

        func filtered(_ include: (MusicCollection) -> Bool) -> Self? {
            let kept = items.filter(include)
            return kept.count == items.count ? nil : Self(key: key, items: kept)
        }
    }
    /// The clock advances only on input/data events, never on animation frames.
    private struct HomeCrateRefreshGate: Hashable {
        private(set) var motionActive = false
        private var quietUntil: TimeInterval = 0

        mutating func noteMotion(_ busy: Bool, at now: TimeInterval) {
            guard motionActive != busy else { return }
            motionActive = busy
            if !busy { postpone(at: now) }
        }

        mutating func postpone(at now: TimeInterval) {
            quietUntil = now + 0.4
        }

        func delay(at now: TimeInterval, active: Bool) -> TimeInterval? {
            guard active, !motionActive else { return nil }
            return max(0, quietUntil - now)
        }
    }
    private struct HomeCrateRefreshKey: Equatable {
        let latest: HomeCratePreparationKey
        let prepared: HomeCratePreparationKey?
        let gate: HomeCrateRefreshGate
        let active: Bool
    }
    private struct HomeSearchFollowRefresh: Equatable {
        enum Phase { case idle, collecting, fadingOut, loading }
        enum Action { case wait, fadeOut, publish }
        private(set) var phase = Phase.idle
        var pending: Bool { phase != .idle }
        var hidesCrate: Bool { phase == .fadingOut || phase == .loading }
        var showsSpinner: Bool { phase == .loading }

        mutating func noteAddition() {
            if !pending { phase = .collecting }
        }

        mutating func request(searchOpen: Bool, active: Bool,
                              fetchBusy: Bool, artworkReady: Bool) -> Action {
            guard pending, !searchOpen, active else { return .wait }
            if !fetchBusy, artworkReady {
                return phase == .fadingOut ? .wait : .publish
            }
            if phase == .collecting {
                phase = .fadingOut
                return .fadeOut
            }
            return .wait
        }

        mutating func didFadeOut() {
            if phase == .fadingOut { phase = .loading }
        }

        mutating func complete() { phase = .idle }
    }
    private struct HomeSearchFollowRefreshKey: Equatable {
        let refresh: HomeSearchFollowRefresh
        let searchOpen: Bool
        let active: Bool
        let fetchBusy: Bool
        let latest: HomeCratePreparationKey
        let prepared: HomeCratePreparationKey?
    }
    /// Sorting the complete home list inside `body` turns a filter change into
    /// repeated main-thread work during each CD-rack animation frame.
    private final class HomeAlbumItemsCache {
        private struct Key: Equatable {
            let revision: Int
            let language: String
            let followedArtistNames: [String: String]
            let onlyFollowed: Bool
            let pinnedIDs: Set<String>
        }

        private typealias Entry = (item: MusicCollection, title: HomeAlphabeticalKey, artist: HomeAlphabeticalKey,
                                   added: Date?, released: Date?)
        private var key: Key?
        private var entries: [Entry] = []
        private var cachedSort: HomeAlbumSort?
        private var cachedItems = [MusicCollection]()
        private var artistNamesByCollection = [String: String]()

        func items(source: [MusicCollection], sort: HomeAlbumSort,
                   revision: Int, language: String = AppLanguage.resolved,
                   followedArtistNames: [String: String] = [:],
                   artistOwnership: [String: Set<String>] = [:],
                   onlyFollowed: Bool = false, pinnedIDs: Set<String> = [],
                   groupSingles: (([MusicCollection]) -> [MusicCollection])? = nil) -> [MusicCollection] {
            let nextKey = Key(revision: revision, language: language,
                              followedArtistNames: followedArtistNames, onlyFollowed: onlyFollowed, pinnedIDs: pinnedIDs)
            if key != nextKey {
                // Sort changes reuse the same release grouping and transliterated names.
                let aliases = SearchSoloAlbums.artistAliases(in: source, query: "",
                    preferredChinese: language.hasPrefix("zh"), followedArtistNames: followedArtistNames,
                    artistIDsByCollection: artistOwnership)
                let scoped = HomeFollowFilter.scoped(source, onlyFollowed: onlyFollowed,
                    followedArtistNames: followedArtistNames, artistOwnership: artistOwnership)
                let unique = distinctReleases(scoped, pinnedIDs: pinnedIDs, aliases: aliases,
                                                artistOwnership: artistOwnership)
                let releases = groupSingles?(unique) ?? unique
                entries = prepare(releases, aliases: aliases)
                key = nextKey
            } else if cachedSort == sort {
                return cachedItems
            }
            cachedItems = ordered(by: sort)
            cachedSort = sort
            return cachedItems
        }

        /// One tile per release. Saved copies often expose only a subset of
        /// the tracks. Pick the fullest copy unless the user pinned another.
        private func distinctReleases(_ items: [MusicCollection], pinnedIDs: Set<String>,
                                      aliases: [String: String], artistOwnership: [String: Set<String>]) -> [MusicCollection] {
            var firstByKey = [String: Int]()
            var byName = [String: [Int]]()
            var credits = [String: String]()
            var parent = Array(items.indices)
            var preferred = parent
            var counts = Array(repeating: 0, count: items.count)
            func root(_ index: Int) -> Int {
                var i = index
                while parent[i] != i {
                    parent[i] = parent[parent[i]]
                    i = parent[i]
                }
                return i
            }
            func join(_ index: Int, _ other: Int) {
                let a = root(index), b = root(other)
                guard a != b else { return }
                let first = min(a, b), second = max(a, b)
                let x = preferred[first], y = preferred[second]
                let pinnedX = pinnedIDs.contains(items[x].id), pinnedY = pinnedIDs.contains(items[y].id)
                if pinnedX != pinnedY {
                    preferred[first] = pinnedX ? x : y
                } else if pinnedX || counts[x] == counts[y] {
                    preferred[first] = min(x, y)
                } else {
                    preferred[first] = counts[x] > counts[y] ? x : y
                }
                parent[second] = first
            }
            for (index, item) in items.enumerated() {
                guard let release = item.homeAlbumRelease else { continue }
                counts[index] = release.tracks
                for key in release.identifiers {
                    if let other = firstByKey[key] { join(index, other) }
                    else { firstByKey[key] = index }
                }
                // Keep the full title (including edition) and credit. Only use
                // aliases established by a shared release or artist identity.
                let raw = item.artist
                let artist = credits[raw] ?? {
                    let name = SearchSoloAlbums.normalize(raw)
                    let credit = aliases[name] ?? name
                    credits[raw] = credit
                    return credit
                }()
                let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty, !artist.isEmpty else { continue }
                let name = title.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) }
                    ? SearchSoloAlbums.normalize(title) : title
                byName[HomeFeed.albumTitleArtistKey(title: name, artist: artist), default: []].append(index)
            }
            // A library copy without artist IDs must not bridge two different
            // artists who happen to share a name and an album title.
            func joinNames(_ group: [Int]) {
                let byOwner = Dictionary(grouping: group) { index -> Set<String> in
                    let item = items[index]
                    if let id = item.catalogArtistID { return [id] }
                    return artistOwnership[item.id] ?? []
                }
                if byOwner.keys.lazy.filter({ !$0.isEmpty }).count <= 1 {
                    for index in group.dropFirst() { join(index, group[0]) }
                } else {
                    for (owner, copies) in byOwner where !owner.isEmpty {
                        for index in copies.dropFirst() { join(index, copies[0]) }
                    }
                }
            }
            for group in byName.values where group.count > 1 { joinNames(group) }
            // Only inspect variant labels when all five artwork colors and both
            // dimensions match. Retain guest names, mix names and part numbers.
            let covers = Dictionary(grouping: items.indices) { items[$0].homeCoverStamp }
            for (stamp, group) in covers where stamp != nil && group.count > 1 {
                guard group.contains(where: { root($0) != root(group[0]) }) else { continue }
                var variants = [String: [Int]]()
                for i in group where counts[i] > 0 {
                    let artist = items[i].artist.trimmingCharacters(in: .whitespacesAndNewlines)
                    let title = items[i].title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    guard !title.isEmpty, !artist.isEmpty else { continue }
                    let part = title.replacingOccurrences(of: #",? +(?:pt\.?|part) +(?=[0-9])"#,
                                                         with: " part ", options: .regularExpression)
                    let label = part.replacingOccurrences(of: #"\(remix\) \[(feat\. [^\]]+)\]"#,
                                                          with: "($1) [remix]", options: .regularExpression)
                        .replacingOccurrences(of: #" - (?:ep|single)$"#, with: " - single/ep", options: .regularExpression)
                    variants["\(counts[i])|\(artist)|\(label)", default: []].append(i)
                }
                for matches in variants.values where matches.count > 1 { joinNames(matches) }
            }
            return items.indices.compactMap { parent[$0] == $0 ? items[preferred[$0]] : nil }
        }

        func artistName(for collection: MusicCollection) -> String {
            artistNamesByCollection[collection.id] ?? collection.artist
        }

        private func localizedArtist(_ raw: String, aliases: [String: String]) -> String {
            if let name = aliases[SearchSoloAlbums.normalize(raw)] { return name }
            let separated = raw.replacingOccurrences(
                of: #"(?i)\s*(?:&|＆|,|，|、|;|；|\s+feat\.?\s+|\s+ft\.?\s+|\s+featuring\s+)\s*"#,
                with: "\u{1F}", options: .regularExpression)
            let primary = (separated.components(separatedBy: "\u{1F}").first ?? raw)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let name = aliases[SearchSoloAlbums.normalize(primary)],
                  let range = raw.range(of: primary), !primary.isEmpty else { return raw }
            return raw.replacingCharacters(in: range, with: name)
        }

        private func prepare(_ source: [MusicCollection], aliases: [String: String]) -> [Entry] {
            artistNamesByCollection = [:]
            var artists: [String: (name: String, key: HomeAlphabeticalKey)] = [:]
            return source.map { item in
                let rawArtist = item.artist
                let artist = artists[rawArtist] ?? {
                    let name = localizedArtist(rawArtist, aliases: aliases)
                    let value = (name: name, key: HomeAlphabeticalKey(name))
                    artists[rawArtist] = value
                    return value
                }()
                artistNamesByCollection[item.id] = artist.name
                return (item: item, title: HomeAlphabeticalKey(item.title), artist: artist.key,
                        added: item.libraryAddedDate, released: item.releaseDate)
            }
        }

        private func ordered(by sort: HomeAlbumSort) -> [MusicCollection] {
            let connectionMonth = sort == .addedDate ? LibraryView.currentConnectionMonth : nil
            return entries.sorted { left, right in
                switch sort {
                case .addedDate:
                    let added = newestDateOrder(left.added ?? connectionMonth, right.added ?? connectionMonth)
                    if added != .orderedSame { return added == .orderedAscending }
                    let release = newestDateOrder(left.released, right.released)
                    if release != .orderedSame { return release == .orderedAscending }
                case .year:
                    let release = newestDateOrder(left.released, right.released)
                    if release != .orderedSame { return release == .orderedAscending }
                case .title, .artist:
                    break
                }
                let primary = sort == .title ? left.title.compare(right.title) : left.artist.compare(right.artist)
                if primary != .orderedSame { return primary == .orderedAscending }
                let secondary = sort == .title ? left.artist.compare(right.artist) : left.title.compare(right.title)
                if secondary != .orderedSame { return secondary == .orderedAscending }
                return left.item.id.localizedStandardCompare(right.item.id) == .orderedAscending
            }.map(\.item)
        }

        private func newestDateOrder(_ left: Date?, _ right: Date?) -> ComparisonResult {
            switch (left, right) {
            case let (lhs?, rhs?) where lhs != rhs:
                return lhs > rhs ? .orderedAscending : .orderedDescending
            case (.some, nil):
                return .orderedAscending
            case (nil, .some):
                return .orderedDescending
            default:
                return .orderedSame
            }
        }
    }

    private final class HomeSortTimelineCache {
        private enum Value: Equatable {
            case alphabet(String)
            case month(Date)
            case year(Date)
        }
        private var cachedValue: Value?
        private var cachedLabel: String?
        private var nodesKey: String?
        private var cachedNodes: [HomeTimelineNode] = []

        func nodes(for items: [MusicCollection], sort: HomeAlbumSort, revision: Int,
                   artistName: (MusicCollection) -> String) -> [HomeTimelineNode] {
            let key = "\(revision)|\(sort.rawValue)|\(AppLanguage.resolved)|\(items.count)|\(items.first?.id ?? "")|\(items.last?.id ?? "")"
            guard key != nodesKey else { return cachedNodes }
            var labels = items.map { label(for: $0, sort: sort, artistName: artistName($0)) }
            // Keep long listening histories selectable: dense month groups expand as years.
            if sort == .addedDate, Set(labels.compactMap { $0 }).count > 28 {
                labels = labels.map { $0.map { String($0.prefix(4)) } }
            }
            cachedNodes = HomeTimelineNode.make(labels: labels, collectionIDs: items.map(\.id))
            nodesKey = key
            return cachedNodes
        }

        func label(for collection: MusicCollection, sort: HomeAlbumSort, artistName: String? = nil) -> String? {
            let value: Value
            switch sort {
            case .title:
                value = .alphabet(collection.title)
            case .artist:
                value = .alphabet(artistName ?? collection.artist)
            case .addedDate:
                value = .month(collection.libraryAddedDate ?? LibraryView.currentConnectionMonth)
            case .year:
                guard let date = collection.releaseDate else { return nil }
                value = .year(date)
            }
            guard value != cachedValue else { return cachedLabel }
            cachedValue = value
            switch value {
            case .alphabet(let text):
                cachedLabel = HomeAlphabeticalKey(text).initial
            case .month(let date):
                let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: date)
                cachedLabel = parts.year.flatMap { year in
                    parts.month.map { month in String(format: "%04d.%02d", year, month) }
                }
            case .year(let date):
                cachedLabel = String(Calendar.current.component(.year, from: date))
            }
            return cachedLabel
        }
    }
    /// 313: home presentation — 315: the 3-per-row jewel-case grid (default) or the crate (top-left button, persisted)
    /// 319: home is always the horizontal case row (the grid ⇄ row toggle and its stored key are gone)
    /// 313 → 315 (every entry): the detail's jewel case keeps its lid closed until the user taps it (or presses play / a track)
    private var crateHold: Bool { zm.crateDetail && !zm.crateLidWanted }
    @State private var showingSearch = false
    @State private var homeSortMenuScale: CGFloat = 1
    private static let searchCloseButtonStartScale: CGFloat = 0.55
    private static let searchCloseButtonPop = Animation.spring(response: 0.32, dampingFraction: 0.86)
    /// t125u：转场状态放在共享模型里 —— Tab 里的实例画首页，ContentView 叠在 TabView 之上的实例画详情层
    @EnvironmentObject private var zm: LibraryZoomModel
    var overlayMode = false
    var launchScreenCleared = true
    /// Build the home crate after the first frame to keep scene creation responsive.
    @State private var caseRowReady = false
    /// The rack is ready once its complete album snapshot can be shown.
    @State private var homeCrateSnapshotReady = false
    @State private var homeCrateLoading = false
    @State private var homeCrateFadingOut = false
    @State private var homeCrateFilterTransition = false
    @State private var homeCrateFadingItems = [MusicCollection]()
    @State private var homeCrateFadingSort = HomeAlbumSort.addedDate
    @State private var homeCrateFadingSessionID: UUID?
    @State private var homeCrateReloadGeneration = 0
    @State private var homeCratePreparedSessionID: UUID?
    @State private var homeCrateWarmedArtworkKeys: Set<String>?
    @State private var homeCrateCoverSessionID = UUID()
    @State private var homeCrateDisplayedSnapshot: HomeCrateSnapshot?
    @State private var homeCratePendingSnapshot: HomeCrateSnapshot?
    @State private var homeCrateRefreshGate = HomeCrateRefreshGate()
    @State private var homeSearchFollowRefresh = HomeSearchFollowRefresh()
    @State private var homeSearchFollowBaselineRevision = 0
    @State private var homeOfficialPrefetchSessionID: UUID?
    @State private var homeAlbumItemsCache = HomeAlbumItemsCache()
    @State private var homeSortTimelineCache = HomeSortTimelineCache()
    /// The first home title follows the crate's initial pull animation.
    @State private var homeCrateContentReady = false
    /// 被点开的真实 Apple Music 集合；nil = 演示封面
    private var selectedCollection: MusicCollection? { get { zm.selectedCollection } nonmutating set { zm.selectedCollection = newValue } }
    private var collectionSongs: [Song]? { get { zm.collectionSongs } nonmutating set { zm.collectionSongs = newValue } }
    private var presented: Bool { get { zm.presented } nonmutating set { zm.presented = newValue } }
    /// 翻面三段动画进行中：期间忽略点击，避免叠加
    private var flipBusy: Bool { get { zm.flipBusy } nonmutating set { zm.flipBusy = newValue } }
    private var closing: Bool { get { zm.closing } nonmutating set { zm.closing = newValue } }
    private var autoplay: Bool { get { zm.autoplay } nonmutating set { zm.autoplay = newValue } }
    private var zoom: CGFloat { get { zm.zoom } nonmutating set { zm.zoom = newValue } }
    private var contentAlpha: Double { get { zm.contentAlpha } nonmutating set { zm.contentAlpha = newValue } }
    /// 首页网格变暗程度（打开时随封面一起到 1；关闭时瞬间归 0，由详情背景的自上而下擦除露出清晰网格）
    private var gridDim: CGFloat { get { zm.gridDim } nonmutating set { zm.gridDim = newValue } }
    /// 关闭时详情模糊背景的自上而下擦除进度：0 = 全覆盖，1 = 全部消失
    private var wipe: CGFloat { get { zm.wipe } nonmutating set { zm.wipe = newValue } }
    // t144u：几何类代理相同值不写回（@Published 无论值是否相等都会发 objectWillChange，导致两棵视图树整树失效）
    private var origin: CGRect { get { zm.origin } nonmutating set { if zm.origin != newValue { zm.origin = newValue } } }
    private var sleeveFrame: CGRect { get { zm.sleeveFrame } nonmutating set { if zm.sleeveFrame != newValue { zm.sleeveFrame = newValue } } }
    private var cellFrames: [Int: CGRect] {
        get { zm.gridGeometry.cellFrames }
        nonmutating set { zm.gridGeometry.cellFrames = newValue }
    }
    private var selectedIndex: Int { get { zm.selectedIndex } nonmutating set { zm.selectedIndex = newValue } }

    private var pull: CGFloat { get { zm.pull } nonmutating set { FrameRamp.cancel(.lid); zm.pull = newValue; if newValue < 0.99, zm.lidSettled { zm.lidSettled = false } } }
    private var flip: Double { get { zm.flip } nonmutating set { zm.flip = newValue } }
    private var lyricsMode: Bool { get { zm.lyricsMode } nonmutating set { zm.lyricsMode = newValue } }
    private var lyricsParked: Bool { get { zm.lyricsParked } nonmutating set { zm.lyricsParked = newValue } }
    private var demoToken: Int { get { zm.demoToken } nonmutating set { zm.demoToken = newValue } }
    private var motionStart: Date { get { zm.motionStart } nonmutating set { zm.motionStart = newValue } }
    private var recordingStarted: Bool { get { zm.recordingStarted } nonmutating set { zm.recordingStarted = newValue } }
    // t364u: launch arguments never change → read once (was an array scan on every body pass)
    private static let inlineSearchMotion = Animation.smooth(duration: 0.3)
    private static let recordingRequestedArg = ProcessInfo.processInfo.arguments.contains("--record-demo")
    private static let debugMiniOfficialArg = ProcessInfo.processInfo.arguments.contains("--debug-mini-cycle")
        && ProcessInfo.processInfo.arguments.contains("--debug-mini-official")
    private var recordingRequested: Bool { Self.recordingRequestedArg }

    // 网格几何：4 列、列间距 / 行间距 16pt、左右 DS.contentInset（21pt）
    private let columns = Array(repeating: GridItem(.flexible(), spacing: DS.coverGap), count: DS.gridColumns)
    @State private var artworkPrefetcher = GridArtworkPrefetcher()
    @State private var detailArtworkWarmup: Task<Void, Never>?
    @State private var localDetailCovers: [Artwork] = []
    /// 首页长按「播放」：先让该格封面消失，完成后再把封面换回去并开始播放
    @State private var menuCoverSwapID: String? = nil
    @State private var menuCoverHidden = false
    @State private var menuCoverSwapToken = 0
    /// t1122u (337): the overlay's top safe-area inset (measured by a background reader, see detailLayer's host)
    @State private var pageTopInset: CGFloat = 0
    @State private var detailBars = PlayerBarPlacement()
    /// 339 (t1143u): the overlay's bottom inset (home indicator), fixed padding for the mini-bar sheet
    @State private var pageBottomInset: CGFloat = 0
    /// Invalidate stale requests while preparing the initial tracks and backdrop.
    @State private var sheetOpenGeneration = 0
    @State private var albumSwipeInFlight = false
    @State private var pendingSwipeAutoplayAlbumID: MusicCollection.ID?
    @State private var detailPageLoadGeneration = 0
    @State private var trackRowsSettledGeneration = -1
    /// UI only: the actual swipe-play request owns this token, never metadata prefetch.
    @State private var swipePlaybackPending: (generation: Int, request: Int)?
    /// True while a non-sheet detail is using the mini-bar sheet chrome for a pull-down
    /// (corners, no scale, home tabs stay visible). Not an original mini-bar sheetEntry.
    /// 392: 收藏 sheet is being handed to the overlay so 收起 can shrink; do not treat unpresent as a close.
    @State private var sheetDemoting = false

    var body: some View {
        let _ = GridScrollProfile.recordUpdate(overlayMode ? "LibraryView.overlay" : "LibraryView.home")
        if overlayMode {
            detailLayer
                // Read safe-area insets from the proposed window. The stacked
                // content can temporarily be taller than the window mid-rotation.
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
                // 340 (user t1146u): the mini-bar detail is presented natively — UIKit drives the slide (same rhythm as
                // 设置), so nothing relayouts as it passes the status bar. The overlay page is hidden for this entry.
                // 341 (user t1155u): full screen (.fullScreenCover, cover-vertical) — covers to the very top, home not
                // scaled / dimmed. Clear presentation background so the page's own 12pt top corners show home behind.
                // The page ignores every safe-area edge and pads by the measured window insets (fixed → no relayout).
                // 392: interactive swipe-down dismiss is disabled; 收起 is the only close.
                .fullScreenCover(isPresented: Binding(get: { zm.sheetEntry && presented && !closing && !sheetDemoting },
                                                      set: { if !$0, presented, !closing, !sheetDemoting { close() } })) {
                    DetailSheetContainer(viewport: zm.sheetViewport, offset: zm.sheetDrag) {
                        detailPage(native: true)
                    }
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                        .ignoresSafeArea()
                        .modifier(DetailPullGeometryProbe(label: "nativeHost"))
                        .presentationBackground(.clear)
                        .interactiveDismissDisabled(true)
                        .background(DetailWindowReader(model: zm))
                }
                .background(DetailWindowReader(model: zm))
                .background(GeometryReader { g in
                    Color.clear
                        .onAppear { pageTopInset = g.safeAreaInsets.top; pageBottomInset = g.safeAreaInsets.bottom }
                        .onChange(of: g.safeAreaInsets.top) { _, t in pageTopInset = t }
                        .onChange(of: g.safeAreaInsets.bottom) { _, b in pageBottomInset = b }
                        .onChange(of: PlayerBarPlacement.resolve(in: g, toolsEdge: toolsEdge), initial: true) { _, value in detailBars = value }
                })
                .onPreferenceChange(SleeveFrameKey.self) { sleeveFrame = $0 }
                // 342 (user t1159u): keep the mini bar's album detail data warm (launch + every now-playing change)
                .task(id: "\(miniAlbum?.id ?? "-")|\(music.collections.count)") { preloadMiniAlbum() }
                // t612u: the album shown is the one playing → pause tucks the disc into the sleeve (existing retract
                // spring), resume slides it out again (existing pull spring). Not during open / close, a flip or lyrics.
                .onChange(of: music.isPlaying) { _, playing in
                    discFollowsPlayback(playing, coast: music.playbackEndedNaturally ? Motion.spinCoast : 0)
                }
                .onChange(of: presented) { _, open in
                    if !open {
                        detailArtworkWarmup?.cancel()
                        detailArtworkWarmup = nil
                        localDetailCovers = []
                        zm.homeSingleGroups = [:]
                        zm.miniEntryAlbumID = nil
                        zm.caseHaptics.stop()
                        albumSwipeInFlight = false
                        pendingSwipeAutoplayAlbumID = nil
                        detailPageLoadGeneration &+= 1
                        followAutoAdvance("closed")
                    }
                }
                // t738u: entering a detail whose album is already playing (mini player / search / re-entry) — the disc is
                // reconciled at landing instead of relying on an isPlaying edge that already happened before the open
                .onChange(of: landed) { _, now in if now { ensureDiscOutIfPlaying(after: 0.15) } }
                // 294: 自动播放下一张专辑 — playback moved into the next album: the mini player / now-playing follows, and a
                // detail page showing the album that just ended switches in place (CD tucks in, page swaps, CD comes out);
                // no zoom. targetKey / origin move to the new album's tile so a later close lands there.
                // 298: one entry point (followAutoAdvance) re-checked on every event that can unblock it — the token
                // itself, landing, a flip finishing, the close ending and the app returning to the foreground (the token
                // may have been bumped while the page was mid-flip / in lyrics, or while the app was suspended).
                .onChange(of: music.autoAdvanceToken) { _, _ in followAutoAdvance("token") }
                .onChange(of: selectedCollection?.id) { _, _ in followAutoAdvance("page changed") }
                .onChange(of: landed) { _, now in if now { followAutoAdvance("landed") } }
                .onChange(of: zm.flipBusy) { _, busy in if !busy { followAutoAdvance("flip done") } }
                .onChange(of: scenePhase) { _, ph in
                    guard ph == .active else { zm.caseHaptics.stop(); return }
                    followAutoAdvance("foreground")
                }
                // t223u：在详情里点了某首歌 / 播放键 → 这张专辑才成为「正在播放」的专辑（mini player 打开 / 封面来源随之更新）
                .onChange(of: music.currentSongID) { _, _ in
                    guard presented, music.isPlaying, !music.isPreparing,
                          let c = selectedCollection, let songs = collectionSongs,
                          songs.contains(where: { music.isCurrent($0) }) else { return }
                    nowPlayingCollection = music.currentQueueCollection ?? c
                }
                .allowsHitTesting(presented)
                .task { if PerfRun.enabled { await perfRun() } }
        } else {
            homeBody
                // t540u: the keyboard covers the bottom bar instead of pushing the mini player up
                .ignoresSafeArea(.keyboard, edges: .bottom)
                // t196u：原生搜索 sheet（.searchable）
                // t484u: search is full screen
                .fullScreenCover(isPresented: Binding(get: { Features.searchEnabled && showingSearch },
                                                      set: { showingSearch = $0 })) {
                    LibrarySearchSheet(
                        onOpen: { c in
                            showingSearch = false
                            zm.searchOpenedID = c.id   // t480u
                            PinLog.write("search onOpen \(c.title)")
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                // 421: search-result opens slide up; 关注 / 收藏 CD paths are unchanged.
                                openAsSheet(c, startPlayback: true)
                            }
                        },
                        onPlay: { song, list, fromCatalog in
                            showingSearch = false
                            PinLog.write("search onPlay \(song.title)")
                            Task {
                                guard await music.play(song, in: list, fromCatalog: fromCatalog) else { return }
                                PinLog.write("play returned \(song.title)")
                                // t477u: its album becomes the first home tile and the now-playing album
                                if let c = await music.pinAlbumToFront(of: song, fromCatalog: fromCatalog) {
                                    nowPlayingCollection = c
                                }
                            }
                        }
                    )
                    .overlay {
                        Color.clear.collectionFeedback(music.actionFeedback).ignoresSafeArea(.container)
                    }
                    .environmentObject(music)
                }
                // Only a committed dismissal of a paged mini-player sheet changes
                // the wall. A cancelled pull or a search result leaves it alone.
                .onChange(of: closing) { _, closing in
                    guard closing, miniWallEntryID != nil, zm.detailPaged, zm.tab == .library,
                          homeLayout == .wall, wallDensity == .one, !zm.inlineSearch,
                          let album = selectedCollection, homeIndex(of: album.id, in: homeItems) != nil else { return }
                    withoutAnimation { focusPreviewAlbum(album) }
                }
                // t502u: freeze home order while a detail is open / closing (released after the close lands)
                .onChange(of: presented) { _, open in
                    if !open {
                        miniWallEntryID = nil
                        zm.crateDetail = false; zm.rowEntry = false; zm.caseEntry = false; zm.crateLidWanted = false; zm.sheetEntry = false; zm.searchSheetPresent = false; zm.sheetDrag = 0; zm.slideChrome = false
                        // 388: hide the standing-in bar copy only after the primary bar has
                        // committed at rest. A same-update hide() swaps glass hosts and flashes.
                        releaseBarCopyAfterPrimaryCommits()
                    }
                    if !open && zm.barOut != 0 { withAnimation(Motion.poolOpen) { zm.barOut = 0 } }   // 314: never left out
                    // t518u: stay frozen until the close push springs have settled (no reorder under them)
                    if open { music.homeFrozen = true }
                    else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { if !presented { music.homeFrozen = false } } }
                }
                // t490u: requests from the 收藏 / 搜索 tabs
                .onChange(of: zm.homeRequest?.id) { _, id in
                    guard id != nil, let r = zm.homeRequest else { return }
                    switch r.kind {
                    case .widgetOpen(let c):
                        openWidgetAlbum(c, requestID: r.id)
                    case .nowPlaying:
                        // t528u: mini player tapped on 收藏 / 搜索
                        openNowPlaying()
                    case .open(let c):
                        if zm.searchResultOpen {
                            // 421: search-result → detail slides up; do not change 关注 / 收藏 CD zoom.
                            zm.searchResultOpen = false
                            zm.searchSheetPresent = true
                            zm.searchOpenedID = c.id
                            zm.openFromMini = false
                            zm.caseEntry = false
                            openAsSheet(c, startPlayback: true)
                            return
                        }
                        // 402: this is a zoom-from-tile open, not a sheet
                        zm.sheetEntry = false
                        zm.slideChrome = false
                        zm.searchOpenedID = c.id
                        // t742u: no source tile frame (song → album, tile frame not reported yet): fly from this album's home
                        // tile if it is on screen, else from a small cover at screen centre — never from a stale origin
                        let screen = UIScreen.main.bounds
                        zm.flyToTile = true
                        if let i = music.collections.firstIndex(where: { $0.id == c.id }), let f = cellFrames[1000 + i], f.intersects(screen) {
                            origin = f; targetKey = 1000 + i
                        } else {
                            origin = CGRect(x: screen.midX - 40, y: screen.midY - 40, width: 80, height: 80); targetKey = nil
                            OpenLog.log("open: no source frame → centre placeholder origin")
                        }
                        zm.openFromMini = false
                        openCollection(c)   // 393: album tap autoplays; shouldAutoplay skips if already playing
                    case .openAt(let c, let rect):
                        // t506u: opened from 搜索 / 收藏 — zoom from that tile in place, no push, close flies back to it
                        // 392: 收藏 taps only slide up as a sheet; 首页 / 搜索 keep the zoom-from-tile open.
                        if presented {   // t638u: still closing → re-send once the close has completed
                            if closing { zm.pendingOpen = { zm.homeRequest = HomeRequest(kind: .openAt(c, rect)) } }
                            return
                        }
                        zm.searchOpenedID = c.id
                        zm.externalOrigin = rect
                        zm.openFromMini = false
                        if zm.searchResultOpen {
                            // 421: search-result → detail slides up; 收藏 still uses fromFavorites below, 关注 crate stays zoom.
                            zm.searchResultOpen = false
                            zm.searchSheetPresent = true
                            zm.caseEntry = false
                            openAsSheet(c, startPlayback: true)
                            return
                        }
                        zm.flyToTile = true
                        origin = rect
                        targetKey = nil
                        // 393: restore openCollection's documented autoplay (first playable track).
                        // 313 routed the home crate (and later 收藏) through this search-tile
                        // path, which always passed startPlayback: false; 315 did the same for
                        // the grid ("plays on the next tap"). shouldAutoplay still skips if
                        // something is already playing or this album is already current.
                        // 394: 收藏 uses the same native cover-vertical sheet as the mini-bar
                        // (`openAsSheet`); home crate / 搜索 keep the zoom-from-tile open.
                        if zm.fromFavorites {
                            openAsSheet(c, startPlayback: true)
                        } else {
                            // 402: leftover mini / 收藏 sheet chrome must not turn this zoom into a sheet
                            zm.sheetEntry = false
                            zm.slideChrome = false
                            openCollection(c)
                        }
                        // t513u: 搜索 tiles push away like home. 收藏 is a sheet, so the list stays put underneath.
                        if !zm.fromFavorites, !zm.extPushFrames.isEmpty && !reduceMotion {
                            withAnimation(TilePushAway.open) { zm.extPushAway = true }
                            withAnimation(TilePushAway.fade) { zm.extPushOpacity = 0 }
                        }
                    case .play(let song, let list, let fromCatalog):
                        Task {
                            guard await music.play(song, in: list, fromCatalog: fromCatalog) else { return }
                            if let c = await music.pinAlbumToFront(of: song, fromCatalog: fromCatalog) {
                                nowPlayingCollection = c
                            }
                        }
                    }
                }
                // t184u：懒加载首页建议专辑的曲目（给默认 mini player 用）
                // 414: follow the focused 关注 row album (intro land + later swipes) until the user taps play
                .task(id: miniSuggestionRequestID) {
                    guard !GridScrollProfile.enabled else { return }
                    guard let requestID = miniSuggestionRequestID,
                          let c = suggestedCollection, c.id == requestID, !DemoLibrary.isDemo(c) else { return }
                    let songs = (try? await TrackPrefetch.shared.firstSongs(c)) ?? []
                    guard !Task.isCancelled, miniSuggestionRequestID == requestID else { return }
                    suggestID = c.id; suggestSongs = songs
                }
                // t729u: `--stress-open` (simulator diagnostics): open / close many demo tiles, some rapid, and log per open
                // how many frames the zoom actually drew (FlightCounter)
                .task {
                    OpenHaptic.prepare()   // 308
                    _ = JewelCaseArt.underLarge; _ = JewelCaseArt.overLarge   // 317: the flight's case chrome drawn at launch, never on the first tap
                    // Warm the detail case layers and CD chrome before the first landing.
                    await Task.yield()
                    _ = JewelCaseArt.detailBody; await Task.yield()
                    _ = JewelCaseArt.detailTabs; await Task.yield()
                    _ = JewelCaseArt.detailLid; await Task.yield()
                    _ = JewelCaseArt.rearPlate; await Task.yield()
                    _ = JewelCaseArt.rearCarrier; await Task.yield()
                    _ = (DiscBackStyle(rawValue: UserDefaults.standard.string(forKey: DiscBackStyle.key) ?? "") ?? .silver).image
                    await Task.yield()
                    _ = CaseCDArt.chrome; _ = FeatherMask.image
                    #if targetEnvironment(simulator)
                    guard ProcessInfo.processInfo.arguments.contains("--stress-open") else { return }
                    try? await Task.sleep(for: .seconds(0.6))   // t742u: first open right after launch
                    let keys = cellFrames.keys.sorted().filter { $0 < 1000 }
                    var n = 0
                    for (i, k) in keys.prefix(24).enumerated() {
                        guard let f = cellFrames[k] else { continue }
                        origin = f; targetKey = k; selectedIndex = k; selectedCollection = nil; collectionSongs = nil
                        n += 1
                        NSLog("%@", "[stress] open #\(n) key=\(k)")
                        open()
                        let rapid = i % 5 == 4
                        try? await Task.sleep(for: .seconds(rapid ? 0.15 : 1.1))
                        close()
                        if i % 7 == 6 {   // tap the next tile while this close is still flying → queued open
                            try? await Task.sleep(for: .seconds(0.1))
                            if let f2 = cellFrames[k + 1] {
                                let k2 = k + 1
                                zm.pendingOpen = { origin = f2; targetKey = k2; selectedIndex = k2; open() }
                                n += 1
                                NSLog("%@", "[stress] queued open #\(n) key=\(k2)")
                                try? await Task.sleep(for: .seconds(1.4))
                                close()
                            }
                        }
                        try? await Task.sleep(for: .seconds(0.9))
                    }
                    NSLog("%@", "[stress] done, \(n) opens")
                    #endif
                }
                // t747u: `--stress-real` (+ `--profile-grid`): the REAL-album grid path — MusicKit `Album` values decoded from
                // catalog JSON, artwork from a slow localhost CDN (flight sizes arrive 1.2s late, every 4th never) — tapped
                // through the same closure as the tile Button (origin from cellFrames, targetKey, openCollection)
                .task {
                    #if targetEnvironment(simulator)
                    guard ProcessInfo.processInfo.arguments.contains("--stress-real") else { return }
                    try? await Task.sleep(for: .seconds(1.0))
                    let screen = UIScreen.main.bounds
                    var n = 0
                    for round in 0..<2 {
                        let keys = cellFrames.filter { $0.key >= 1000 && $0.value.intersects(screen) && $0.value.maxY < screen.height - 120 }
                            .keys.sorted()
                        NSLog("%@", "[stress] real round \(round): \(keys.count) visible real tiles")
                        for (i, key) in keys.prefix(12).enumerated() {
                            let idx = key - 1000
                            guard music.collections.indices.contains(idx) else { continue }
                            let c = music.collections[idx]
                            n += 1
                            NSLog("%@", "[stress] real open #\(n) key=\(key) id=\(c.id) art=\(c.artwork?.url(width: 960, height: 960)?.absoluteString.suffix(24) ?? "nil")")
                            origin = cellFrames[key] ?? origin; targetKey = key
                            openCollection(c)
                            try? await Task.sleep(for: .seconds(i % 5 == 4 ? 0.15 : 1.1))
                            close()
                            try? await Task.sleep(for: .seconds(1.0))
                        }
                    }
                    NSLog("%@", "[stress] real done, \(n) opens")
                    #endif
                }
                // t742u: `--stress-mini` — 20 mini-player opens / closes, the first right after launch, some rapid
                .task {
                    #if targetEnvironment(simulator)
                    guard ProcessInfo.processInfo.arguments.contains("--stress-mini") else { return }
                    try? await Task.sleep(for: .seconds(0.8))
                    for i in 0..<20 {
                        NSLog("%@", "[stress] mini open #\(i + 1)")
                        openNowPlaying()
                        try? await Task.sleep(for: .seconds(i % 5 == 4 ? 0.15 : 1.1))
                        close()
                        try? await Task.sleep(for: .seconds(1.0))
                    }
                    NSLog("%@", "[stress] mini done")
                    #endif
                }
                // t222u：诊断 —— --debug-mini-cycle：启动 3s 后模拟点 mini player 打开详情，4s 后关闭（录屏取帧用）
                .task {
                    guard ProcessInfo.processInfo.arguments.contains("--debug-mini-cycle") else { return }
                    if ProcessInfo.processInfo.arguments.contains("--debug-mini-paused") {
                        try? await Task.sleep(for: .seconds(1))
                        music.selectDemo(music.demoTrack)
                        try? await Task.sleep(for: .seconds(2))
                    } else {
                        try? await Task.sleep(for: .seconds(3))
                    }
                    print("[t222u] mini open, disc frame \(zm.miniDiscFrame)")
                    print("[mini-flight] label=\(zm.miniLabelFrame), angle=\(zm.miniPhase.presentedAngle)")
                    if ProcessInfo.processInfo.arguments.contains("--debug-mini-tile") {
                        origin = cellFrames[AlbumData.featuredIndex] ?? origin
                        targetKey = AlbumData.featuredIndex
                        selectedIndex = AlbumData.featuredIndex
                        open()
                    } else {
                        openNowPlaying()
                    }
                    try? await Task.sleep(for: .seconds(4))
                    print("[t222u] close → \(zm.openFromMini ? "mini" : "tile")")
                    close()
                }
                .onChange(of: zm.miniOwner) { _, owner in
                    guard ProcessInfo.processInfo.arguments.contains("--debug-mini-cycle") else { return }
                    print("[mini-owner] time=\(Date().timeIntervalSince1970) owner=\(owner)")
                }
                // t219u：诊断 —— --debug-open=<标题片段> 启动参数：首页加载后直接打开匹配的专辑 / 歌单（不播放），用于设备截图量间距
                .task(id: music.homePageRevision) {
                    guard let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--debug-open=") }),
                          !presented else { return }
                    let q = String(arg.dropFirst("--debug-open=".count)).lowercased()
                    print("[t221u] home titles: " + music.collections.map(\.title).joined(separator: " | "))
                    guard let i = music.collections.firstIndex(where: { $0.title.lowercased().contains(q) }) else { return }
                    try? await Task.sleep(for: .seconds(1))
                    // t287u: this task re-runs when playback bumps homePageRevision, and a cancelled `try? sleep`
                    // falls straight through — fire the diagnostic open only once (it used to open + flip twice)
                    guard !DebugOnce.opened else { return }
                    DebugOnce.opened = true
                    origin = cellFrames[1000 + i] ?? origin
                    targetKey = 1000 + i
                    // t240u：--debug-play 时打开即播放（截播放态歌词）；默认不播放
                    let debugPlay = ProcessInfo.processInfo.arguments.contains("--debug-play")
                    LyricsTrace.mark("debug-open \(music.collections[i].title)")
                    openCollection(music.collections[i], startPlayback: debugPlay)
                    // t231u：诊断 —— 加 --debug-lyrics 时落定后翻到歌词页（截图顶部过渡用）
                    // 不随 .task 取消（开始播放会刷新 homePageRevision → 本 task 被取消重跑）
                    if ProcessInfo.processInfo.arguments.contains("--debug-lyrics") { Task { @MainActor in
                        try? await Task.sleep(for: .seconds(2.5))
                        toggleArtwork()
                        // t287u: --debug-lyrics-bench — 8s later, time lookups for tracks 2–4 one by one (what a track switch waits for)
                        if ProcessInfo.processInfo.arguments.contains("--debug-lyrics-bench"),
                           let songs = try? await music.collections[i].songs() {
                            try? await Task.sleep(for: .seconds(8))
                            for s in songs.dropFirst().prefix(3) {
                                let t = CFAbsoluteTimeGetCurrent()
                                let r = try? await LyricsStore.shared.lyrics(title: s.title, artist: s.artistName,
                                                                            album: s.albumTitle,
                                                                            duration: DemoLibrary.lyricsDuration(for: s))
                                print("[t287] BENCH \(s.title): \(LyricsTrace.ms(since: t))ms → \(r.map(LyricsTrace.kind) ?? "FAILED")")
                            }
                        }
                        if debugPlay {
                            try? await Task.sleep(for: .seconds(2))
                            if music.duration > 60 { music.seek(to: 50) }
                        }
                    } }
                }
                // Third-party official art is deliberately lower priority than
                // the Apple Music artwork used by the interactive crate.
                .task(id: "\(homeCrateCoverSessionID.uuidString)|\(homeCrateSnapshotReady)|\(homeCrateContentReady)|\(homeBackgroundWorkActive)") {
                    guard homeCrateSnapshotReady, homeCrateContentReady,
                          homeBackgroundWorkActive,
                          homeOfficialPrefetchSessionID != homeCrateCoverSessionID else { return }
                    let sessionID = homeCrateCoverSessionID
                    let prefetch = OfficialCoverStore.shared.prefetchAfterHomeSettles(homeCoverPrefetchQueries())
                    await withTaskCancellationHandler {
                        await prefetch.value
                    } onCancel: {
                        prefetch.cancel()
                    }
                    guard !Task.isCancelled, sessionID == homeCrateCoverSessionID else { return }
                    homeOfficialPrefetchSessionID = sessionID
                }
                // t169u：开始播放一首歌 → 预取它 + 队列里接下来 2 首的歌词
                // t295u: --debug-lyrics-hitrate — cold lookups (temp cache dir) for ~20 songs across home albums / playlists,
                // one line per song with the outcome; miss reasons come from the [t295] lines in the repository
                .task(id: music.homePageRevision) {
                    guard ProcessInfo.processInfo.arguments.contains("--debug-lyrics-hitrate"),
                          !music.collections.isEmpty, !DebugOnce.hitrate else { return }
                    DebugOnce.hitrate = true
                    // unstructured: a homePageRevision bump must not cancel the run halfway
                    Task { @MainActor in
                    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyrics-hitrate-\(UUID())")
                    var picked: [(Song, MusicCollection)] = []
                    // one track (the middle one) from each of the first 20 home collections: playlists + library albums
                    for c in music.collections.prefix(30) where picked.count < 20 {
                        guard let songs = try? await c.songs(), !songs.isEmpty else { continue }
                        picked.append((songs[songs.count / 2], c))
                    }
                    for legacy in [true, false] {
                    LyricsTrace.legacy = legacy
                    let mode = legacy ? "BEFORE(b180 matching)" : "AFTER"
                    let repo = LyricsRepository(directory: dir.appendingPathComponent(mode))
                    var hits = 0, synced = 0
                    let t0 = CFAbsoluteTimeGetCurrent()
                    for (n, pair) in picked.enumerated() {
                        let (s, c) = pair
                        let q = LyricsQuery(title: s.title, artist: s.artistName, album: s.albumTitle,
                                               duration: DemoLibrary.lyricsDuration(for: s))
                        let t = CFAbsoluteTimeGetCurrent()
                        do {
                            let f = try await repo.load(q)
                            let kind = LyricsTrace.kind(f.result)
                            if f.isFound { hits += 1 }
                            if case .synced = f.result { synced += 1 }
                            print("[t295] \(legacy ? "B" : "A")#\(n + 1) \(f.isFound ? "HIT " : "MISS") \(s.title) — \(s.artistName) [\(Int(s.duration ?? 0))s, \(c.isCatalog ? "catalog" : "library") \(c.title)] → \(kind) via \(f.source) in \(LyricsTrace.ms(since: t))ms")
                        } catch {
                            print("[t295] \(legacy ? "B" : "A")#\(n + 1) FAIL \(s.title) — \(s.artistName) [\(Int(s.duration ?? 0))s, \(c.title)] → error \(error.localizedDescription) in \(LyricsTrace.ms(since: t))ms")
                        }
                    }
                    print("[t295] RESULT \(mode) \(hits)/\(picked.count) found (\(synced) synced) in \(LyricsTrace.ms(since: t0))ms")
                    }
                    LyricsTrace.legacy = false
                    try? FileManager.default.removeItem(at: dir)
                    }
                }
                // 调试参数 --log-themes：打印前 8 个首页专辑的主题色选取 + 预取第一张专辑歌词（不改界面）
                .task(id: music.homePageRevision) {
                    guard ProcessInfo.processInfo.arguments.contains("--log-themes"), !music.collections.isEmpty else { return }
                    for c in music.collections.prefix(8) {
                        let r = c.artwork.map(ThemeColor.fromArtwork) ?? (nil, "no-artwork")
                        print("[t172u] \(c.title) — \(c.artist): \(r.1) \(r.0?.hex ?? "default black")")
                    }
                    for c in music.collections.prefix(10) {
                        do { let songs = try await c.songs(); print("[t181u] \(c.title): \(songs.count) songs, catalog=\(c.isCatalog)") }
                        catch { print("[t181u] \(c.title): FAILED \(error)") }
                    }
                    if let c = music.collections.first, let songs = try? await c.songs() {
                        LyricsStore.shared.prefetch(songs, reason: "debug album \(c.title)")
                    }
                }
                .task(id: music.currentSongID) {
                    guard music.currentSongID != nil else { return }
                    let entries = Array(ApplicationMusicPlayer.shared.queue.entries)
                    let cur = ApplicationMusicPlayer.shared.queue.currentEntry
                    let i = entries.firstIndex(where: { $0.id == cur?.id }) ?? 0
                    let songs = entries.dropFirst(i).prefix(3).compactMap { e -> Song? in
                        if case .song(let s) = e.item { return s } else { return nil }
                    }
                    LyricsStore.shared.prefetch(songs, reason: "queue")
                    await music.loadQueueSongAlbum()
                }
        }
    }

    private var homeBody: some View {
        GeometryReader { viewport in
            ZStack(alignment: .topLeading) {
                Group {
                    if homeLayout == .wall || (homeItems.isEmpty && !homeHoldsDemoWhileLoading) {
                        DS.homeBackground
                    } else {
                        HomeCrateAurora()
                    }
                }
                    .ignoresSafeArea()
                    .opacity(zm.tab == .library ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: zm.tab)
                if zm.homeCratePreview && homeLayout.usesShelf {
                    HomeCrateAlbumBackdrop(collection: suggestedCollection, paused: homeBackdropPaused)
                        .opacity(zm.tab == .library ? 1 : 0)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: zm.tab)
                }
                libraryScroller(in: viewport)
                    .onPreferenceChange(SleeveLyricsVisible.self) { showingSleeveLyrics = $0 }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // t85u: while searching, keep the results sheet opaque. Dimming this
                    // whole layer (0.28) punched through to 收藏 sitting under LibraryView.
                    .opacity(zm.inlineSearch ? 1 : Double(1 - 0.72 * gridDim))

            }
            // The detail overlay measures its own safe area in a separate
            // LibraryView. Full-bleed home covers need the home inset too.
            .onChange(of: viewport.safeAreaInsets.top, initial: true) { _, inset in
                pageTopInset = inset
            }
            // Keep the home palette local; no window-level colour-scheme override.
            .task {
                // Mount the shelf behind the launch screen after the first frame.
                await Task.yield()
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) {
                    if !launchScreenCleared && homeLayout == .vertical { shelfRevealPending = false }
                    caseRowReady = true
                }
            }
            .task(id: homeCrateArtworkTaskID) {
                guard scenePhase == .active, !DemoMode.enabled, homeCrateArtworkTaskID.canShowAlbums,
                      homeCrateSnapshotReady || homeCrateLoading || !homeIncomingItems.isEmpty else { return }
                await prepareHomeCrateArtwork()
            }
            .task(id: homeCrateRefreshID) {
                await applyPreparedHomeCrateRefresh()
            }
            .task(id: homeSearchFollowRefreshID) {
                updateHomeSearchFollowRefresh()
            }
            .task(id: homeSearchFollowRefresh.phase == .fadingOut) {
                guard homeSearchFollowRefresh.phase == .fadingOut else { return }
                do {
                    if !reduceMotion { try await Task.sleep(for: .milliseconds(180)) }
                } catch { return }
                guard !Task.isCancelled else { return }
                homeSearchFollowRefresh.didFadeOut()
            }
            .onChange(of: music.homeFollowAdditionRevision) { _, _ in
                guard zm.inlineSearch || showingSearch || homeSearchFollowRefresh.pending else { return }
                beginHomeSearchFollowRefresh()
            }
            .onChange(of: zm.inlineSearch || showingSearch) { _, open in
                if open {
                    homeSearchFollowBaselineRevision = music.homeFollowAdditionRevision
                } else if homeSearchFollowBaselineRevision != music.homeFollowAdditionRevision {
                    // Also catch a follow tap and search close in the same
                    // observation pass, before the addition's onChange runs.
                    beginHomeSearchFollowRefresh()
                }
                if !open {
                    // Decide before the footer's search-close reveal can draw
                    // a frame between the search and Loading presentations.
                    updateHomeSearchFollowRefresh()
                }
            }
            .onChange(of: homeBackgroundWorkActive) { _, active in
                if active { homeCrateRefreshGate.postpone(at: CACurrentMediaTime()) }
            }
            .onChange(of: music.currentSongID) { _, _ in
                releaseHomeMiniPlaybackLocks()
            }
            .onChange(of: music.homeListRevision) { _, _ in
                let hidden = music.hiddenHome
                if !hidden.isEmpty { pruneHomeCrateSnapshots { !hidden.contains($0.id) } }
                if homeAlbumScope == .followed {
                    let retained = Set(homeIncomingItems.map(\.id))
                    pruneHomeCrateSnapshots { retained.contains($0.id) }
                }
            }
            .onChange(of: music.followedArtists.map(\.name)) { old, new in
                guard !Set(old).subtracting(new).isEmpty else { return }
                // Explicit removal must finish before its detail-close handoff.
                // Discovery albums still present in the store remain visible.
                let retained = Set(homeIncomingItems.map(\.id))
                pruneHomeCrateSnapshots { retained.contains($0.id) }
            }
            .onChange(of: music.authorized) { _, _ in resetHomeCratePresentation() }
            .onChange(of: music.showingDemo) { _, _ in resetHomeCratePresentation() }
            .onChange(of: homeStartupReady, initial: true) { _, ready in
                if ready, !zm.homeStartupReady { zm.homeStartupReady = true }
            }
            .overlay(alignment: .top) {
                if let curveLabel {
                    Text(curveLabel)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.black.opacity(0.75), in: Capsule())
                        .padding(.top, 60)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .coordinateSpace(name: "library")
            .background {
                if GridScrollProfile.enabled { GridScrollProbe(music: music) }
            }
            // t573u: tile frames are reported per tile by GridTileFrame (the close-flight live origin moved there too)
            .task(id: demoToken) {
                await runDemo()
            }
            .task {
                guard (recordingRequested || DiscProfile.enabled) && !recordingStarted else { return }   // t397u
                recordingStarted = true
                let requiredImages = (1...AlbumData.coverCount).map(DS.coverName)
                    + ["planet", "planet_back", "small_art", "sleeve_cutout"]
                let missing = requiredImages.filter { UIImage(named: $0) == nil }
                guard missing.isEmpty else {
                    recordingMarker("failed: missing images: " + missing.joined(separator: ", "))
                    return
                }
                // Give the scene time to report actual cover and sleeve geometry.
                do { try await Task.sleep(nanoseconds: 1_500_000_000) }
                catch { return }
                guard let measuredOrigin = cellFrames[AlbumData.featuredIndex],
                      sleeveFrame != .zero, !reduceMotion else {
                    recordingMarker("failed")
                    return
                }
                origin = measuredOrigin
                selectedIndex = AlbumData.featuredIndex; targetKey = AlbumData.featuredIndex
                recordingMarker("started")
                open()
                if DiscProfile.enabled { Task { await DiscProfile.run() } }   // t397u
            }
        }
    }

    // MARK: - 首页

    /// Fallback for the crate while the first album colour backdrop resolves.
    private struct HomeCrateAurora: View {
        private struct Light {
            let x: CGFloat
            let y: CGFloat
            let radius: CGFloat
            let opacity: Double
            let color: Color
        }

        private let lights: [Light] = [
            .init(x: 0.10, y: 0.10, radius: 138, opacity: 0.48, color: Color(hex: 0xFFD4DD)),
            .init(x: 0.90, y: 0.14, radius: 174, opacity: 0.46, color: Color(hex: 0xD2E6FF)),
            .init(x: 0.76, y: 0.54, radius: 196, opacity: 0.42, color: Color(hex: 0xFFE0B5)),
            .init(x: 0.16, y: 0.80, radius: 212, opacity: 0.42, color: Color(hex: 0xD5F0DF)),
            .init(x: 0.52, y: 1.02, radius: 184, opacity: 0.36, color: Color(hex: 0xE7D8FF))
        ]

        var body: some View {
            ZStack {
                DS.homeBackground
                GeometryReader { geometry in
                    ForEach(Array(lights.enumerated()), id: \.offset) { _, light in
                        RadialGradient(colors: [light.color.opacity(light.opacity), .clear],
                                       center: .center, startRadius: 0, endRadius: light.radius)
                            .frame(width: light.radius * 2, height: light.radius * 2)
                            .position(x: geometry.size.width * light.x, y: geometry.size.height * light.y)
                            .blur(radius: 34)
                    }
                }
                .opacity(0.3)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// Shares the detail palette cache. Only this home surface continuously
    /// interpolates colours while swiping, without replacing the full-screen layer.
    private struct HomeCrateAlbumBackdrop: View {
        let collection: MusicCollection?
        let paused: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var palette: CrateBackdropPalette?
        @State private var cadence = CrateBackdropCadence()
        private static let paletteTransition = Animation.easeInOut(duration: 0.65)
        private static let homeWashSaturation: Double = 0.56
        private static let homePaperVeilOpacity: Double = 0.28

        var body: some View {
            let metadataPalette = Self.metadataPalette(for: collection)
            Color.clear
                .overlay {
                    if collection != nil, let palette = palette ?? metadataPalette {
                        CrateBackdropSurface(palette: palette, paused: paused || reduceMotion)
                            .saturation(Self.homeWashSaturation)
                            .overlay(DS.paper.opacity(Self.homePaperVeilOpacity))
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .task(id: collection?.id) { await load() }
        }

        private func load() async {
            guard let collection else { return }
            let delay = cadence.delay(at: ProcessInfo.processInfo.systemUptime)
            if delay > 0 {
                do { try await Task.sleep(for: .seconds(delay)) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            cadence.didStart(at: ProcessInfo.processInfo.systemUptime)
            let result = await AlbumColorBackdrop.compute(
                key: collection.id, collection: collection, coverName: "", seed: nil)
            guard !Task.isCancelled else { return }
            // Retain the visible palette on a miss/failure. A cancelled old
            // album may fill the shared cache but must never repaint this home.
            guard let result,
                  let colors = AlbumColorBackdrop.palettes[collection.id],
                  let next = CrateBackdropPalette(colors: colors, veil: min(max(0.3, result.1) * 0.55, 0.28)) else { return }
            let didChange = palette != next
            // A final focused CD can resolve after the crate stops. Continue from
            // the visible palette with the same gentle curve instead of snapping.
            if didChange {
                if palette == nil {
                    // A synchronous artwork-colour seed already fills the launch frame.
                    // Blend the sampled cover palette over it instead of flashing from white.
                    if Self.metadataPalette(for: collection) != nil {
                        withAnimation(reduceMotion ? nil : Self.paletteTransition) {
                            palette = next
                        }
                    } else {
                        withoutAnimation {
                            palette = next
                        }
                    }
                } else {
                    withAnimation(reduceMotion ? nil : Self.paletteTransition) {
                        palette = next
                    }
                }
            }
        }

        /// Apple Music's artwork colour metadata is decoded with the collection, so it can colour
        /// the first home frame without waiting for image IO or the 48 px backdrop renderer.
        private static func metadataPalette(for collection: MusicCollection?) -> CrateBackdropPalette? {
            guard let artwork = collection?.artwork else { return nil }
            let raw = [artwork.backgroundColor, artwork.primaryTextColor, artwork.secondaryTextColor,
                       artwork.tertiaryTextColor, artwork.quaternaryTextColor]
                .compactMap { ThemeColor.RGB($0) }
            let colored = raw.filter { $0.chroma > 0.025 }
            let source = colored.isEmpty ? raw : colored
            guard !source.isEmpty else { return nil }
            let colors = source.map { SIMD3(Double($0.r), Double($0.g), Double($0.b)) }
            return CrateBackdropPalette(colors: colors, veil: 0.21)
        }
    }

    private struct CrateBackdropSurface: View, Animatable {
        var palette: CrateBackdropPalette
        let paused: Bool
        var animatableData: CrateBackdropPalette {
            get { palette }
            set { palette = newValue }
        }

        var body: some View {
            ColorBlobBackdrop(colors: palette.colors, paused: paused, baseColor: palette.base)
                .overlay(Color.black.opacity(palette.veil))
        }
    }


    /// 左右上角的工具移到侧边时，保留同一组原生标签与搜索栏。
    private func header(sideTools: Bool) -> some View {
        // UIKit owns search expansion, keyboard focus, and presentation. This
        // fixed-height host never changes the page's safe-area reservation.
        ZStack(alignment: .leading) {
            if zm.tab == .library, !sideTools {
                homeAlbumSortMenu
                    .scaleEffect(homeSortMenuScale)
                    .padding(.leading, DS.contentInset)
                    .opacity(zm.inlineSearch ? 0 : 1)
                    .allowsHitTesting(!zm.inlineSearch && !presented)
            }
            NativeSearchChrome(zm: zm, sideTools: sideTools)
                .modifier(HomeTopChromeHide(out: zm.homeKeep ? 0 : zm.barOut))
                .zIndex(1)
        }
            .frame(height: DS.barButtonSize + DS.homeTabTopInset)
            .onChange(of: zm.inlineSearch) { _, active in
                guard zm.tab == .library, !presented else {
                    homeSortMenuScale = 1
                    return
                }
                if active {
                    withoutAnimation {
                        homeSortMenuScale = Self.searchCloseButtonStartScale
                    }
                } else {
                    withAnimation(reduceMotion ? nil : Self.searchCloseButtonPop) {
                        homeSortMenuScale = 1
                    }
                }
            }
    }

    private var homeAlbumSortMenu: some View {
        let hidden = showingSleeveLyrics || homeCrateFreePlay
        return GlassCircleMenu(systemImage: homeLayout.systemImage,
                        accessibilityText: L("布局与筛选")) {
            Picker(selection: homeLayoutSelection) {
                ForEach(HomeLayout.available(onDuo: isDuo), id: \.self) { layout in
                    Label(layout.title, systemImage: layout.systemImage)
                        .tag(layout)
                }
            } label: { EmptyView() }
            .pickerStyle(.inline)
            Divider()
            if homeLayout == .wall {
                Menu {
                    wallDensityOption(.random, title: L("随机"))
                    Divider()
                    wallDensityOption(.one, title: L("每屏 1 张"))
                    ForEach(CoverWallDensity.fixed(upTo: wallLimit).dropFirst(), id: \.self) { level in
                        wallDensityOption(level, title: String(format: L("每行 %lld 张"), Int64(level.columns)))
                    }
                } label: {
                    Label(L("每行数量"), systemImage: "rectangle.split.3x1")
                }
                .menuOrder(.fixed)
            }
            Menu {
                Picker(selection: Binding(
                    get: { homeAlbumScope },
                    set: { selectHomeAlbumScope($0) }
                )) {
                    Text(L("全部专辑")).tag(HomeAlbumScope.all)
                    Text(L("已关注")).tag(HomeAlbumScope.followed)
                } label: { EmptyView() }
                .pickerStyle(.inline)
                Divider()
                Picker(selection: Binding(
                    get: { homeAlbumSort },
                    set: { selectHomeAlbumSort($0) }
                )) {
                    homeMenuOption(title: L("年份"), subtitle: homeAlbumSort == .year ? L("最新的排最前") : nil)
                        .tag(HomeAlbumSort.year)
                    homeMenuOption(title: L("添加日期"), subtitle: homeAlbumSort == .addedDate ? L("最新的排最前") : nil)
                        .tag(HomeAlbumSort.addedDate)
                    homeMenuOption(title: L("名称"), subtitle: homeAlbumSort == .title ? "A-Z" : nil)
                        .tag(HomeAlbumSort.title)
                    homeMenuOption(title: L("艺人"), subtitle: homeAlbumSort == .artist ? "A-Z" : nil)
                        .tag(HomeAlbumSort.artist)
                } label: { EmptyView() }
                .pickerStyle(.inline)
            } label: {
                Label(L("筛选"), systemImage: "line.3.horizontal.decrease")
            }
        }
        .menuOrder(.fixed)
        .accessibilityValue(homeLayout.title)
        .opacity(hidden ? 0 : 1)
        .animation(reduceMotion ? nil : Motion.poolClose, value: showingSleeveLyrics)
        .allowsHitTesting(!hidden)
        .accessibilityHidden(hidden)
    }

    /// Resolve once per menu action. Playback changes must not pull a wall being browsed.
    private func prepareLayoutSwitch() {
        wallPinchOrigin = nil
        let items = homeItems
        let playing = music.isPlaying ? homeIndex(of: resolvedPlayingCollection?.id, in: items) : nil
        guard let index = playing ?? homeIndex(of: focusCrateID, in: items) else {
            wallMenuSelection = nil
            return
        }
        focusCrateID = items[index].id
        wallMenuSelection = (homeCrateCoverSessionID, index)
    }

    private var homeLayoutSelection: Binding<HomeLayout> {
        Binding(get: { homeLayout }, set: { layout in
            guard layout != homeLayout, layout == layout.resolved(onDuo: isDuo) else { return }
            // Keep the same artwork session. Only the new layout moves.
            wallLaunch = false
            prepareLayoutSwitch()
            wallRevealPending = layout == .wall && !reduceMotion
            shelfRevealPending = layout.usesShelf && !reduceMotion
            savedHomeLayout = layout
        })
    }

    private func wallDensityOption(_ density: CoverWallDensity, title: String) -> some View {
        // Native menu checkmarks allow a divider between the random and fixed choices.
        Toggle(title, isOn: Binding(get: { wallDensity == density }, set: { _ in
            guard density != wallDensity, density.columns <= wallLimit.columns else { return }
            prepareLayoutSwitch()
            wallLaunch = false
            wallRevealPending = !reduceMotion
            savedWallDensity = density
        }))
    }

    @ViewBuilder
    private func homeMenuOption(title: String, subtitle: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
            if let subtitle {
                Text(subtitle)
                    .sideATextStyle(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
    }

    @ViewBuilder
    private var homeSearchButton: some View {
        if music.authorized && !zm.inlineSearch && !music.freezesCatalogSearchWithoutMembership {
            GlassCircleButton(systemImage: "magnifyingglass", accessibilityText: L("搜索")) {
                guard !music.freezesCatalogSearchWithoutMembership else { return }
                let now = CACurrentMediaTime()
                guard now - zm.lastSearchTap > 0.45 else { return }
                zm.lastSearchTap = now
                ZoomLog.log("SEARCH tap (inline=\(zm.inlineSearch), tab=\(zm.tab))")
                if zm.inlineSearch { closeInlineSearchFromBackground() }
                else { zm.inlineSearch = true }
            }
            .transition(.opacity)
        }
    }

    /// Keep Settings on the player baseline. Extra controls always stack upwards.
    private func sideTools(on edge: HorizontalEdge) -> some View {
        VStack(spacing: DS.sideToolGap) {
            homeSearchButton
                .allowsHitTesting(!homeHoldsDemoWhileLoading)
            if zm.tab == .library {
                homeAlbumSortMenu.scaleEffect(homeSortMenuScale)
            }
            GlassCircleButton(systemImage: "gearshape", accessibilityText: L("设置")) {
                zm.showSettings = true
            }
            .accessibilityIdentifier("gearshape")
        }
        .modifier(SideToolPlacement(edge: edge))
        .modifier(HomeTopChromeHide(out: zm.homeKeep ? 0 : zm.barOut))
        .opacity(zm.inlineSearch ? 0 : 1)
        .allowsHitTesting(!zm.inlineSearch && !presented)
    }

    private var reservesHomeTimeline: Bool {
        zm.tab == .library && homeLayout == .shelf && !homeHoldsDemoWhileLoading
            && caseRowReady && (homeCrateHasVisibleSnapshot || homeCrateFadingOut)
    }

    /// Both bars belong to the scroll view, so the system can soften both edges.
    @ViewBuilder
    private func libraryScroller(in viewport: GeometryProxy) -> some View {
        if #available(iOS 26.0, *) {
            let bars = PlayerBarPlacement.resolve(in: viewport, toolsEdge: toolsEdge)
            let edge: HorizontalEdge? = bars.portraitTools ? .trailing : toolsEdge
            let tabTop = bars.tabTop
            crateOrGrid   // 315: grid by default, the crate via the top-left button
                .environment(\.homeCenterInsets, bars.insets)
                .environment(\.expandedHomeHeaderHeight, bars.width == nil ? nil : DS.barButtonSize + tabTop)
                // The outer side rail and inner display division identify the
                // same device. Ignore temporary missing insets during rotation.
                .onChange(of: bars.usesDisplayBottom, initial: true) { _, detected in
                    if detected { isDuo = true }
                }
                .onChange(of: bars.width != nil, initial: true) { _, expanded in
                    expandedHome = expanded
                }
                // The larger bar owns the whole press area; retain the CD viewport.
                .padding(.bottom, reservesHomeTimeline ? -2 * HomeTimelineLayout.contentOffset : 0)
                // 首页顶部保持清晰，收藏和搜索沿用系统渐变模糊。
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
                .scrollEdgeEffectHidden(zm.tab == .library && !zm.inlineSearch,
                                        for: homeLayout == .wall ? [.top, .bottom] : .top)
                .safeAreaBar(edge: .top, spacing: 0) {
                    // Reserve the same space as the floating tabs, outside the edge mask.
                    Color.clear.frame(height: DS.barButtonSize + tabTop)
                        .allowsHitTesting(false)
                }
                // safeAreaBar 会把 mini player 贴到底部安全区，并**自动把滚动边缘效果延伸到它**，
                // 所以不需要再手写 LinearGradient mask。
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    // Subscribe / connect card sits just above the mini row (8pt), not above the timeline.
                    VStack(spacing: 0) {
                    if reservesHomeTimeline {
                        homeSortTimeline
                    }
                    accessCardAboveMiniPlayer
                    demoBannerAboveMiniPlayer
                    HStack(alignment: .center, spacing: 10) {
                        if showMini {
                            homeMiniPlayer
                                // Keep light labels readable over bright album covers.
                                .background(DS.homeBackground.opacity(zm.tab == .library && homeLayout == .wall ? 0.54 : 0),
                                            in: Capsule())
                                // 299: no fade while searching (was t567u's opacity 0 on inlineSearch) — stays as is
                                .transition(.opacity)
                        } else {
                            Spacer(minLength: 0)
                        }
                        if edge == nil { homeSearchButton }
                    }
                    .padding(.horizontal, DS.tabBarSideInset)
                    .padding(.bottom, bars.bottom)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { y in
                        if zm.barOut == 0, abs(zm.barRestMinY - y) > 0.5 { zm.barRestMinY = y }
                    }
                    // 393: hide the primary only while a stand-in covers a not-yet-resting bar,
                    // so 首页 and 收藏 收起 appear the same way as the 388 mini-bar close.
                    .opacity(shouldHidePrimaryMiniBar ? 0 : 1)
                    }
                    .frame(maxWidth: bars.width)
                    .frame(maxWidth: .infinity)
                    .padding(bars.insets)
                    .animation(.spring(duration: 0.4, bounce: 0), value: music.authorization)   // t642u: card slides in on 不允许
                    .animation(.spring(duration: 0.4, bounce: 0), value: music.showingDemo)
                    .animation(.easeOut(duration: 0.35), value: music.demoBannerVisible)
                    // Isolate this implicit animation to the bar *content* (card fade,
                    // search-button removal, mini-player width). It must not retarget the
                    // favorites bottom material, which otherwise flickers or drops out.
                    .animation(Self.inlineSearchMotion, value: zm.inlineSearch)   // t571u: same curve as the search field
                    .background {
                        // 531: the new crate home shows its album backdrop directly beneath the bar.
                        // Keep the material mounted across tabs so UIKit never
                        // creates an outgoing glass snapshot for its removal.
                        BottomGradientBlur()
                            // t2057u: the duo outer screen reserves a trailing rail; carry the same
                            // bottom blur across it so the band reaches the screen's right edge.
                            .ignoresSafeArea(.container, edges: toolsEdge != nil && bars.width == nil ? .horizontal : [])
                            .opacity((zm.tab != .library || !zm.homeCratePreview)
                                     && (zm.tab == .library || zm.tab == .favorites)
                                     && (showMini || music.authorized) ? 1 : 0)
                            .transaction { $0.animation = nil }
                    }
                    // t498u: the mini player is pushed away with the grid on open, and comes back on close
                    .modifier(BarPushAway(zm: zm))
                    .allowsHitTesting(!homeHoldsDemoWhileLoading)
                }
                .overlay(alignment: .top) {
                    header(sideTools: edge != nil)
                        .environment(\.alignsSearchWithStatus, bars.portraitTools)
                        .padding(bars.insets)
                        .padding(.top, tabTop - DS.homeTabTopInset)
                }
                .overlay {
                    if let edge { sideTools(on: edge) }
                }
                .ignoresSafeArea(.container, edges: bars.portraitTools ? .vertical : bars.usesDisplayBottom ? .bottom : [])
                // t499u: tab bar hide removed — it changed the bottom safe area mid-flight and broke push / close
        } else {
            // iOS 17–25 没有该 API：退回渐变遮罩（纯外观降级）。
            // 需要真模糊时接 VariableBlur / Variablur，见 README「底部渐变模糊」一节。
            VStack(spacing: 0) {
                header(sideTools: false).zIndex(1)
                crateOrGrid   // 322: no grid on home
                    .mask(
                        LinearGradient(stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.86),
                            .init(color: homeLayout == .wall && zm.tab == .library ? .black : .clear, location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                    )
                Group {
                if showMini {
                    if reservesHomeTimeline {
                        homeSortTimeline
                    }
                    accessCardAboveMiniPlayer
                    demoBannerAboveMiniPlayer
                    homeMiniPlayer
                        .padding(.horizontal, DS.tabBarSideInset)   // t634u (iOS < 26 path)
                        .padding(.bottom, 10)
                }
                }
                .allowsHitTesting(!homeHoldsDemoWhileLoading)
            }
        }
    }

    private var homeMiniPlayer: some View {
        let cover = miniCover
        // The capsule fills the remaining row width. Measure its two title rows
        // once at the final width, outside the safe-area bar's sizing passes.
        return Color.clear.frame(height: MiniBar.height).overlay {
            MiniPlayer(open: openNowPlaying, suggestion: miniSuggestion,
                       previewingSelection: !miniUsesCurrentTrack,
                       hideDisc: presented && !zm.sheetEntry && !zm.flyToTile,
                       onDiscFrame: { frame in
                           guard !zm.presented, zm.barOut == 0 else { return }
                           zm.miniDiscFrame = frame
                           zm.miniLabelFrame = frame
                       },
                       coverArtwork: cover.0, coverOfficial: cover.1,
                       homeCoverURL: miniHomeCoverURL(for: cover.1),
                       lockedTitle: zm.closeBarLockedTitle, lockedArtist: zm.closeBarLockedArtist,
                       frozenContent: homeTimelineMiniContent,
                       onNext: releaseHomeMiniPlaybackLocks)
        }
    }

    /// Subscribe / connect card — same 8 pt gap above the mini player as DemoModeBanner.
    /// Kept under the timeline so a reserved 92 pt rail cannot float the card mid-screen.
    @ViewBuilder
    private var accessCardAboveMiniPlayer: some View {
        // t1844u: the no-subscription bar waits for the live home, then appears
        // with that reveal (opacity), not as a later slide-up from the bottom.
        AppleMusicCard(revealsNoSubscription: !homeHoldsDemoWhileLoading)
            .padding(.horizontal, DS.tabBarSideInset)
            .padding(.bottom, 8)
            .opacity(zm.inlineSearch ? 0 : 1)
            .allowsHitTesting(!zm.inlineSearch)
    }

    /// Demo connect bar is laid out inside the bottom safeAreaBar (8 pt above the mini player).
    /// An overflowing `.overlay` + `alignmentGuide` drew it on top but outside the bar's hit-test
    /// bounds, so taps fell through to HomeCrateStackView's full-rect `highPriorityGesture`, which
    /// treats a short press as `openCurrent()` (album / song details).
    /// When already authorized, the subscribe card replaces this connect strip.
    @ViewBuilder
    private var demoBannerAboveMiniPlayer: some View {
        if !zm.inlineSearch, music.showingDemo, music.demoBannerVisible, !music.authorized {
            DemoModeBanner()
                .padding(.horizontal, DS.tabBarSideInset)
                .padding(.bottom, 8)
        }
    }

    /// All home layouts consume the same prepared snapshot and detail queue.
    @ViewBuilder private var crateOrGrid: some View {
        // The launch wall supplies its own fade. A second crossfade would
        // hide the first cover behind the outgoing loading indicator.
        let wallOpening = homeLayout == .wall && wallDensity != .one && wallLaunch
            && wallRevealPending && !reduceMotion
        let crateItems = homeCrateFadingOut ? homeCrateFadingItems : homeItems
        let crateCoverSessionID = homeCrateFadingOut
            ? (homeCrateFadingSessionID ?? homeCrateCoverSessionID)
            : homeCrateCoverSessionID
        let crate = !crateItems.isEmpty && !DemoMode.enabled && (!homeCrateFadingOut || canShowHomeCrate(crateItems))
        // 322: 「首页的旧网格闪一下」 — the old 3-per-row grid is no longer in the home tree at all (it sat under the case
        // row at opacity `crate ? 0 : 1`: whenever music.collections was empty for a moment — launch before the library
        // arrives, a library refresh / reload — `crate` went false and the grid drew; and the collections-arrival
        // animations faded its tiles out instead of cutting). Only the demo / simulator path (DemoMode) still builds it.
        Group {
            if DemoMode.enabled { gridScroll } else { homeHost }
        }
            .overlay {
                if crate && caseRowReady && (homeCrateSnapshotReady || homeCrateFadingOut) {
                    Group {
                        switch homeLayout {
                        case .wall:
                            let active = zm.tab == .library && !zm.showSettings && !zm.presented
                                && !zm.inlineSearch && !homeCrateFadingOut && !homeCrateShowsLoading
                                && scenePhase == .active
                            let motion: (Bool) -> Void = { busy in
                                homeCrateRefreshGate.noteMotion(busy, at: CACurrentMediaTime())
                            }
                            let resize: (CoverWallPinch) -> Void = { pinch in
                                guard active, pinch.density.columns <= wallLimit.columns, crateItems.indices.contains(pinch.focus) else { return }
                                // Reuse the loaded covers. A pinch changes the grid in place,
                                // without replaying the entrance or opening an album.
                                // Seed pinch origin before density flips so the remounted wall's
                                // first frame lands on the same tile the zoom plane just left.
                                wallLaunch = false
                                wallRevealPending = false
                                let page = pinch.openedTile.map { (crateItems[pinch.focus].id, pinch.viewport, $0) }
                                wallMenuSelection = nil
                                wallPinchOrigin = (crateCoverSessionID, pinch.origin, pinch.topCrop, page)
                                focusPreviewAlbum(crateItems[pinch.focus])
                                let handoffToken = UUID()
                                let baseSide = max(pinch.fromFrame.width, pinch.viewport.width / 3)
                                wallPinchHandoff = (handoffToken, crateItems, crateCoverSessionID, pinch, baseSide)
                                let source = wallDensity
                                savedWallDensity = pinch.density
                                completeWallPinch(from: source, to: pinch.density)
                                // Keep the exact same ZoomCovers plane above .id(wallDensity) for 2 frames
                                // while the remounted destination ScrollView settles at firstGroup=0.
                                FrameRamp.afterFrames(2) {
                                    guard wallPinchHandoff?.token == handoffToken else { return }
                                    withoutAnimation { wallPinchHandoff = nil }
                                }
                                wallPinchFeedback.selectionChanged()
                            }
                            ZStack {
                                Group {
                                    if wallDensity == .one {
                                        // Read both bars before the artwork expands underneath them.
                                        GeometryReader { area in
                                            SingleAlbumWall(maximum: wallLimit, items: crateItems, coverSessionID: crateCoverSessionID,
                                                            revision: homeCrateDisplayedSnapshot?.key.revision ?? music.homeListRevision,
                                                            menuSelection: wallMenuSelection.flatMap { $0.session == crateCoverSessionID ? $0.index : nil },
                                                            focusID: focusCrateID,
                                                            playbackFocusID: singlePlaybackFocusID,
                                                            playingAlbumID: music.currentQueueAlbumID,
                                                            gridReturn: wallPinchOrigin.flatMap { $0.session == crateCoverSessionID ? $0.page : nil },
                                                            onPinch: resize, tracklistInsets: area.safeAreaInsets,
                                                            revealPending: $wallRevealPending, isActive: active,
                                                            covered: zm.showSettings || zm.inlineSearch,
                                                            onMotion: motion, onFocus: focusPreviewAlbum,
                                                            onPlayedAlbum: { album in
                                                                nowPlayingCollection = album
                                                                browseAutoplayID = nil
                                                            })
                                                .ignoresSafeArea(.all, edges: .vertical)
                                        }
                                    } else {
                                        HomeCoverWall(items: crateItems, coverSessionID: crateCoverSessionID,
                                                      density: wallDensity, maximum: wallLimit,
                                                      menuSelection: wallMenuSelection.flatMap { $0.session == crateCoverSessionID ? $0.index : nil },
                                                      pinchOrigin: wallPinchOrigin.flatMap { $0.session == crateCoverSessionID ? ($0.index, $0.crop) : nil },
                                                      onPinch: resize,
                                                      revealPending: $wallRevealPending,
                                                      isActive: active && (!wallOpening || launchScreenCleared),
                                                      onMotion: motion, onFocus: focusPreviewAlbum, onOpen: openFromCrate)
                                            // Include the covers visible beneath the floating player in the first screen.
                                            .ignoresSafeArea(.container, edges: .vertical)
                                    }
                                }
                                .ignoresSafeArea(.container, edges: toolsEdge == nil ? [] : .horizontal)
                                // Session remounts the cover source; density remounts ScrollView so
                                // pinchOrigin crop/origin apply on a fresh firstGroup. Cover art stays
                                // warm via WallImages pins across this identity change.
                                .id(crateCoverSessionID)
                                .id(wallDensity)

                                if let h = wallPinchHandoff, h.sessionID == crateCoverSessionID {
                                    let targetLanding: CoverWallDensity? = h.pinch.density == .one ? nil : h.pinch.density
                                    GeometryReader { _ in
                                        ZoomCovers(items: h.items, sessionID: h.sessionID, pinch: h.pinch,
                                                   frame: h.pinch.toFrame, presentation: ZoomPresentation(),
                                                   landing: targetLanding, mix: targetLanding == nil ? 0 : 1,
                                                   baseSide: h.baseSide)
                                            .clipped()
                                    }
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                                    .transition(.identity)
                                    .ignoresSafeArea(.container, edges: toolsEdge == nil ? .vertical : [.vertical, .horizontal])
                                }
                            }
                            .onAppear { homeCrateContentReady = true }
                        case .shelf, .vertical:
                            HomeCrateStackView(items: crateItems,
                                               snapshotIDs: homeCrateFadingOut ? nil : homeCrateDisplayedSnapshot?.itemIDs,
                                               itemsRevision: homeCrateDisplayedSnapshot?.key.revision ?? music.homeListRevision,
                                               coverSessionID: crateCoverSessionID,
                                               playbackSelection: cratePlaybackSelection,
                                               lastPlayedAlbum: music.lastPlayedAlbum,
                                               initialFocusID: focusCrateID,
                                               playbackFollow: $cratePlaybackFollow,
                                               revealPending: $shelfRevealPending,
                                               browseRequest: homeTimelineBrowseRequest,
                                               timelineScrubbing: homeTimelineScrubbing,
                                               innerDisplay: expandedHome,
                                               vertical: homeLayout == .vertical,
                                               launchScreenCleared: launchScreenCleared,
                                               isActive: zm.tab == .library && !zm.presented && !zm.showSettings,
                                               titlesVisible: homeCrateContentReady,
                                               onInitialCrateSettled: { homeCrateContentReady = true },
                                               onFocus: { c in
                                                   focusCrateID = c.id
                                                   // Do not start MusicKit track prefetch mid-swipe.
                                                   if !crateWashPaused {
                                                       warmCrateAlbum(c)
                                                   }
                                               },
                                               onMotion: { busy in
                                                   let was = crateWashPaused
                                                   crateWashPaused = busy
                                                   homeCrateRefreshGate.noteMotion(busy, at: CACurrentMediaTime())
                                                   if !busy { releaseHomeTimelineMiniSnapshotIfSettled() }
                                                   if was && !busy, let c = suggestedCollection {
                                                       warmCrateAlbum(c)
                                                   }
                                               },
                                               onBackChange: { showing in
                                                   showingVerticalBack = showing
                                                   if showing {
                                                       let scope = DetailHintHistory.scope(authorized: music.authorized, isDemo: music.showingDemo)
                                                       DetailHintHistory.complete(.flipCase, scope: scope)
                                                   }
                                               },
                                               onFreePlayChange: { active in
                                                   withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.28)) {
                                                       homeCrateFreePlay = active
                                                   }
                                               },
                                               onOpen: openFromCrate)
                        }
                    }
                        .compositingGroup()
                        .opacity(homeCrateFadingOut ? 0 : 1)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: homeCrateFadingOut)
                        // Keep the engine mounted so Loading cannot reset its
                        // selected CD, scroll position or settled pull.
                        .opacity(homeSearchFollowRefresh.hidesCrate ? 0 : 1)
                        .animation(reduceMotion ? nil : .easeOut(
                            duration: homeSearchFollowRefresh.hidesCrate ? 0.18 : 0.2),
                                   value: homeSearchFollowRefresh.hidesCrate)
                        .opacity(zm.tab == .library ? 1 : 0)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: zm.tab)
                        // Cut the source case in the same frame the flight appears.
                        .opacity(zm.presented && !zm.homeKeep ? 0 : 1)
                        .animation(nil, value: zm.presented)
                        .allowsHitTesting(zm.tab == .library && !zm.inlineSearch && !zm.presented && !zm.showSettings
                                          && !homeCrateFadingOut && !homeSearchFollowRefresh.hidesCrate
                                          && !homeHoldsDemoWhileLoading)
                        .accessibilityHidden(zm.tab != .library || zm.inlineSearch || zm.presented
                                             || zm.showSettings || homeCrateFadingOut || homeSearchFollowRefresh.hidesCrate)
                        .transition(.asymmetric(insertion: wallOpening ? .identity : .opacity, removal: .opacity))
                }
            }
            .overlay {
                // Only in-session work (e.g. changing a filter) needs a spinner.
                if zm.tab == .library, !zm.inlineSearch, !zm.presented, homeCrateShowsLoading, launchScreenCleared {
                    ProgressView()
                        .accessibilityIdentifier("home-crate-loading")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                        .transition(.asymmetric(insertion: .opacity, removal: wallOpening ? .identity : .opacity))
                }
            }
            // 320: the search layers sit over whichever home is showing — they were overlays of gridScroll, which the
            // case row sets to opacity 0 / no hit testing, so since 319 (row always on) results were invisible and dead
            // t533u / t539u: results layer only once there is text; blurred background, header stays on top
            .overlay {
                if zm.inlineSearch && (zm.searchBackdrop || !zm.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                    LibrarySearchSheet(showsClose: false, inline: true,
                                       onOpen: { c in zm.searchResultOpen = true; zm.homeRequest = HomeRequest(kind: .open(c)) },
                                       onPlay: { song, list, cat in zm.homeRequest = HomeRequest(kind: .play(song, list, cat)) },
                                       onOpenAt: { c, r in zm.searchResultOpen = true; zm.homeRequest = HomeRequest(kind: .openAt(c, r)) })   // t604u: paging list set by the sheet
                        .overlay {
                            // 378: zoom-from-tile dim. 426: a search-result sheet slides up
                            // over the still-visible piles — do not flash black or dim them.
                            let dim: Double = {
                                if zm.sheetEntry { return 0 }
                                let hold = closing && !zm.fromFavorites
                                return hold ? 0.72 : 0.72 * min(max(Double(zoom), 0), 1)
                            }()
                            Color.black.opacity(dim)
                                .ignoresSafeArea()
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                        .transition(.opacity)
                }
            }
            // t601u: search up but nothing submitted → a tap on the empty grid area closes search like the ✕ button
            // (keyboard down, same Self.inlineSearchMotion). Only over the grid: the search pill lives in the top bar and the
            // keyboard in its own window; gone as soon as a search is submitted (results own their taps).
            .overlay {
                if zm.inlineSearch && zm.searchSubmitted.isEmpty {   // 332: on 收藏 too (search no longer switches tabs)
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { closeInlineSearchFromBackground() }
                        .accessibilityHidden(true)
                }
            }
            .overlay {
                let scope = crate ? DetailHintHistory.scope(authorized: music.authorized, isDemo: music.showingDemo) : nil
                AlbumGestureHint(step: homeHint(scope), scope: scope)
                    .collectionFeedback(music.actionFeedback, visible: !zm.presented && !showingSearch)
                    .ignoresSafeArea(.container)
            }
            .animation(.easeOut(duration: 0.2), value: zm.searchQuery.isEmpty)
    }

    private func focusPreviewAlbum(_ album: MusicCollection) {
        focusCrateID = album.id
        if !presented && !zm.inlineSearch && zm.tab == .library { warmCrateAlbum(album) }
    }

    /// 493: crate taps share `openAsSheet`, which waits briefly when tracks
    /// or the backdrop are not ready. The wash already prefetches the focused
    /// backdrop; this warms tracks (and neighbours) the same way the mini bar
    /// is preloaded, so the sheet can present on the instant path.
    private func warmCrateAlbum(_ c: MusicCollection) {
        let items = homeItems
        var window = [c]
        if let i = homeIndex(of: c.id, in: items) {
            if i > 0 { window.append(items[i - 1]) }
            if i + 1 < items.count { window.append(items[i + 1]) }
        }
        TrackPrefetch.shared.prefetch(window)
        // The focused CD and its immediate neighbours are the only likely next opens.
        // Precompute their blurred palette while the user is browsing the crate.
        for item in window { AlbumColorBackdrop.prefetch(item) }
    }

    private func completeWallPinch(from source: CoverWallDensity, to target: CoverWallDensity) {
        let scope = DetailHintHistory.scope(authorized: music.authorized, isDemo: music.showingDemo)
        DetailHintHistory.complete(target.columns < source.columns ? .spread : .pinch, scope: scope)
    }

    private func homeHint(_ scope: DetailHintHistory.Scope?) -> AlbumHint? {
        guard let scope, homeCrateSnapshotReady, homeCrateContentReady, launchScreenCleared,
              !homeCrateShowsLoading, !homeCrateFadingOut, !homeHoldsDemoWhileLoading,
              zm.tab == .library, !zm.inlineSearch, !zm.presented, !zm.showSettings else { return nil }
        if homeLayout == .wall {
            return wallRevealPending ? nil : DetailHintHistory.wallStep(wallDensity, scope: scope, maximum: wallLimit)
        }
        guard !shelfRevealPending, !homeTimelineReturn.hidden, !homeCrateFilterTransition else { return nil }
        if homeLayout == .vertical {
            return DetailHintHistory.verticalStep(showingBack: showingVerticalBack, scope: scope)
        }
        if homeSortTimelineVisible, !DetailHintHistory.completed(.timeline, scope: scope),
           homeTimelineNodes.count > 1 { return .timeline }
        return .shelf
    }

    private func openFromCrate(_ c: MusicCollection) {
        guard !presented else { return }
        if homeLayout == .wall { focusPreviewAlbum(c) }
        // 481: the new crate-dig preview opens detail as a native cover-vertical
        // sheet (same class as the mini bar / search results). Close slides down.
        // Do not zoom via the crate takeoff, shrink back, or promoteToSheetThenClose.
        ZoomLog.log("CRATE preview sheet \(c.title)")
        zm.fromFavorites = false
        zm.slideChrome = false
        zm.rowEntry = false
        zm.rowGyro = .zero
        zm.crateLidWanted = false
        zm.caseEntry = false
        zm.openFromMini = false
        zm.searchResultOpen = false
        zm.searchSheetPresent = false
        zm.extPushFrames = [:]
        zm.extPageList = homeItems
        zm.homeSingleGroups = music.homeSingleGroups
        // A home cover is an explicit choice. Reopening the current album
        // (including a restored queue without an owner) must preserve its time.
        let restoredCurrent = nowPlayingCollection == nil && hidesCurrentPlayback(c)
        openAsSheet(c, startPlayback: !restoredCurrent, homeCoverTap: true)
    }

    /// 322: what the home tab keeps of the grid without the grid — the full-area frame (zoom anchors use gridFrame) and
    /// the empty-state notice
    private var homeHost: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                guard !zm.inlineSearch else { return }
                gridFrame = frame
            }
            .overlay {
                if zm.tab == .library, homeItems.isEmpty, !homeCrateShowsLoading,
                   !homeSearchFollowRefresh.pending, let notice = homeNotice {
                    EmptyNotice(text: notice, globalCenterY: gridFrame.midY)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .allowsHitTesting(false)
    }

    private var gridScroll: some View {
        gridScrollCore
            // t556u: on 收藏 the home grid is hidden and lets touches through; its bottom bar (mini player) stays shared
            .opacity(zm.tab == .library ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: zm.tab)
            // t572u: while the search field is up the grid underneath can't be tapped or scrolled
            .allowsHitTesting(zm.tab == .library && !zm.inlineSearch)
            // t595u: empty-state notice centered on screen (was 160pt from the top inside the scroll)
            .overlay {
                if zm.tab == .library, let notice = homeNotice, music.collections.isEmpty, !DemoMode.enabled {
                    EmptyNotice(text: notice)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
    }

    /// t601u: same steps as the inline search bar's ✕ (its FocusState is private → resign the keyboard directly)
    private func closeInlineSearchFromBackground() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        zm.searchQuery = ""; zm.searchSubmitted = ""; zm.searchBackdrop = false
        withAnimation(Self.inlineSearchMotion) { zm.inlineSearch = false }
    }

    private var gridScrollCore: some View {
        ScrollViewReader { proxy in
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 0) {
            LazyVGrid(columns: columns, spacing: DS.coverGap) {
                let real = music.collections
                if real.isEmpty && DemoMode.enabled {
                    // t158u：内置演示封面只在 --record-demo（模拟器录屏）里出现
                    ForEach(1...AlbumData.coverCount, id: \.self) { index in
                        coverCell(index).id(index)
                    }
                } else if real.isEmpty {
                    // t158u：真实数据到达前 = 同网格的浅色圆角占位（无文字）；授权被拒 / 加载失败另见 homeEmptyNotice
                    // 321: 「首页预加载的灰色方块去掉」 — nothing while the library loads (was a screen of grey squares)
                    EmptyView()
                } else {
                    ForEach(Array(real.enumerated()), id: \.element.id) { index, collection in
                        // t211u：视图身份 = 集合 id（原来 .id(1000 + index) 按位置复用视图：
                        // 隐藏一个后，该位置的格子继承了被隐藏专辑的 @State 封面图，看起来「没隐藏」）
                        musicCell(index, collection)
                            .id(collection.id)
                            .transition(.scale(scale: 0.85).combined(with: .opacity))
                    }
                }
            }
            .padding(.horizontal, DS.contentInset)
            // t322u: the push blur, one layer for the whole grid (driven by pushAway on the push springs)
            // t573u: the whole-grid push blur (TilePushAway.layerBlur, always false) is no longer attached at radius 0
            .background { if PushFPS.on { PushFPSProbe(active: zm.pushAway) } }
            // t525u / t529u: home is the reference; first row at y 137 (bar 118 + 19)
            .padding(.top, 19)
            .padding(.bottom, 8)
            // t158u：真实封面 0.25s 淡入替换占位
            .animation(.easeOut(duration: 0.25), value: music.collections.isEmpty)
            if music.hasMoreHome, !music.collections.isEmpty {
                // 即使下一页只有重复封面或更多歌曲，也能继续推进；打开详情时暂停分页。
                Color.clear
                    .frame(height: 1)
                    .task(id: "\(music.homePageRevision)-\(presented)") {
                        guard !presented else { return }
                        await music.loadMoreHome()
                    }
            }
            }
        }
        // t366u: while the detail covers the grid, a programmatic scroll moves every tile by the same dy; shift the
        // push snapshot (anchor + rest frames) with it so push geometry is unchanged and close targets stay exact
        .modifier(GridScrollShift { dy in
            guard presented, !closing, zm.pushAnchor != nil, dy != 0 else { return }
            zm.pushAnchor = zm.pushAnchor?.offsetBy(dx: 0, dy: dy)
            zm.pushFrames = zm.pushFrames.mapValues { $0.offsetBy(dx: 0, dy: dy) }
        })
        .onChange(of: scrollRequest) { _, key in
            guard let key else { return }
            // t211u：真实格子的滚动 id = 集合 id（key 仍是 1000 + 位置）
            if key >= 1000, music.collections.indices.contains(key - 1000) {
                proxy.scrollTo(music.collections[key - 1000].id, anchor: .center)
            } else {
                proxy.scrollTo(key, anchor: .center)
            }
        }
        }
        // t146u：详情打开 / 飞行期间首页网格不可滚动、不接收触摸
        .scrollDisabled(presented)
        .allowsHitTesting(!presented)
        // t138u：原片关闭时网格整体从 0.955 放大回 1（打开时缩到 0.955），与飞行封面同一进度驱动。
        // 用 visualEffect（纯渲染变换，不影响布局 / 不改格子测得的 frame）。
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { gridFrame = $0 }
        // t210u：去掉网格整体缩放（open 0.95 / close 0.943→1）——网格在封面飞入飞出时始终保持 1.0 静止
    }

    /// t184u：真实资料加载完成后 mini player 常驻；占位阶段（还没有真实数据）隐藏
    /// t1819u: while the live library is still paging in, keep the demo mini bar visible (non-interactive).
    private var showMini: Bool { music.hasCurrentTrack || DemoMode.enabled || resumablePlayback != nil || !music.collections.isEmpty || homeHoldsDemoWhileLoading }
    /// Same strings the on-screen MiniPlayer is showing right now. The standing-in
    /// copy must use these, or 收起 swaps in a different title (f049 "Toxic Pony - Single"
    /// on the copy, f050 "Toxic Pony" on the primary) when nothing changed.
    private var miniBarTitle: String {
        homeTimelineMiniContent?.title
            ?? (miniUsesCurrentTrack ? music.currentTitle : (miniSuggestion?.title ?? music.demoMiniTitle))
    }
    private var miniBarArtist: String {
        homeTimelineMiniContent?.artist
            ?? (miniUsesCurrentTrack ? music.currentArtistDisplay : (miniSuggestion?.artist ?? AlbumData.artist))
    }
    @State private var suggestSongs: [Song]? = nil
    @State private var suggestID: String? = nil
    /// 414: the 关注 row album currently in focus (intro land or a later swipe).
    @State private var focusHomeID: String? = nil
    /// The legacy row stays mounted; its intro must not change the crate's mini-player suggestion.
    @State private var focusCrateID: String? = nil
    /// Persists the handled playback selection when the home CD stack is rebuilt behind a detail page.
    @State private var cratePlaybackFollow = CratePlaybackFollowState()
    @State private var homeTimelineBrowseRequest: CrateBrowseRequest?
    @State private var homeTimelineScrubbing = false
    @State private var homeTimelinePreviewLabel: String?
    private struct HomeTimelineMiniSnapshot {
        let collection: MusicCollection?
        let content: MiniPlayerContentSnapshot
    }
    @State private var homeTimelineMiniSnapshot: HomeTimelineMiniSnapshot?
    @State private var homeTimelineReturn = HomeTimelineReturnState()
    /// Pause background drift during motion; colour interpolation keeps following focus.
    @State private var crateWashPaused = false
    private var homeAlbumSort: HomeAlbumSort {
        HomeAlbumSort(rawValue: homeAlbumSortRaw) ?? .addedDate
    }
    private var homeAlbumScope: HomeAlbumScope {
        HomeAlbumScope(rawValue: homeAlbumScopeRaw) ?? .all
    }
    private var preparedHomeItems: [MusicCollection] {
        homeCrateDisplayedSnapshot?.items ?? homeIncomingItems
    }

    private var homeItems: [MusicCollection] {
        let items = preparedHomeItems
        return canShowHomeCrate(items, demoOnly: homeCrateDisplayedSnapshot?.demoOnly) ? items : []
    }

    private func canShowHomeCrate(_ items: @autoclosure () -> [MusicCollection], demoOnly: Bool? = nil) -> Bool {
        music.authorized || ProcessInfo.processInfo.arguments.contains("--no-connect")
            || (demoOnly ?? items().allSatisfy(DemoLibrary.isDemo))
    }

    private var homeIncomingItems: [MusicCollection] {
        return homeAlbumItemsCache.items(
            source: music.collections,
            sort: homeAlbumSort,
            revision: music.homeListRevision,
            followedArtistNames: music.followedArtists.reduce(into: [String: String]()) { $0[$1.id] = $1.name },
            artistOwnership: music.homeArtistOwnership,
            onlyFollowed: homeAlbumScope == .followed, pinnedIDs: Set(music.topPins.map(\.id)),
            groupSingles: music.groupHomeSingles
        )
    }

    private func selectHomeAlbumSort(_ sort: HomeAlbumSort) {
        guard homeAlbumSort != sort else { return }
        startHomeCrateReload()
        homeAlbumSortRaw = sort.rawValue
    }

    private func selectHomeAlbumScope(_ scope: HomeAlbumScope) {
        guard homeAlbumScope != scope else { return }
        startHomeCrateReload()
        homeAlbumScopeRaw = scope.rawValue
    }

    private func startHomeCrateReload() {
        guard !homeCrateLoading else { return }
        homeCrateFadingItems = homeItems
        homeCrateFadingSort = homeAlbumSort
        homeCrateFadingSessionID = homeCrateCoverSessionID
        homeCrateFadingOut = homeCrateSnapshotReady && !homeCrateFadingItems.isEmpty
        homeCrateFilterTransition = true
        homeCrateLoading = true
        homeCrateReloadGeneration &+= 1
        let generation = homeCrateReloadGeneration
        beginHomeCrateCoverSession()
        guard homeCrateFadingOut else { return }
        Task { @MainActor in
            if !reduceMotion {
                try? await Task.sleep(for: .milliseconds(180))
            }
            guard generation == homeCrateReloadGeneration else { return }
            withoutAnimation {
                homeCrateFadingOut = false
                homeCrateFadingItems = []
                homeCrateFadingSessionID = nil
            }
            finishHomeCratePreparationIfReady()
        }
    }

    private var homeCratePreparationID: HomeCratePreparationKey {
        HomeCratePreparationKey(
            sessionID: homeCrateCoverSessionID,
            revision: music.homeListRevision,
            sort: homeAlbumSort,
            scope: homeAlbumScope
        )
    }

    private var homeCrateArtworkTaskID: HomeCrateArtworkTaskKey {
        HomeCrateArtworkTaskKey(preparation: homeCratePreparationID, active: scenePhase == .active,
                                canShowAlbums: canShowHomeCrate(homeIncomingItems))
    }

    private func beginHomeCrateCoverSession() {
        homeCrateCoverSessionID = UUID()
        homeCrateDisplayedSnapshot = nil
        homeCratePendingSnapshot = nil
        homeCrateRefreshGate = HomeCrateRefreshGate()
        crateWashPaused = false
        homeCrateSnapshotReady = false
        homeCratePreparedSessionID = nil
        homeCrateWarmedArtworkKeys = nil
        homeOfficialPrefetchSessionID = nil
    }

    private func homeCrateArtworkItems() -> [MusicCollection] {
        homeIncomingItems
    }

    private func prepareHomeCrateArtwork() async {
        let key = homeCratePreparationID
        let sessionID = homeCrateCoverSessionID
        let artworkItems = homeCrateArtworkItems()
        let pixels = ArtworkCache.homeCrateCoverPixelSize
        let artworkKeys = Set(artworkItems.compactMap { collection -> String? in
            guard let url = collection.artwork?.url(width: pixels, height: pixels) else { return nil }
            return "\(collection.id)|\(url.absoluteString)"
        })
        let displayed = homeCrateDisplayedSnapshot?.key == key && homeCratePreparedSessionID == sessionID
        let needsSnapshot = !displayed && homeCratePendingSnapshot?.key != key
        let needsArtwork = homeCrateWarmedArtworkKeys != artworkKeys
        guard needsSnapshot || needsArtwork else { return }

        let prioritizedItems = prioritizedHomeArtwork(artworkItems)
        if needsSnapshot {
            if homeCrateHasVisibleSnapshot && !launchScreenCleared {
                // The shelf is still under the launch screen. Warm this list's
                // first screen so the entrance itself uses the refreshed data.
                await ArtworkCache.shared.warmInitialHomeAppleArtwork(initialHomeCrateArtwork(artworkItems))
                guard !Task.isCancelled, key == homeCratePreparationID else { return }
            } else if homeCrateHasVisibleSnapshot {
                homeCrateRefreshGate.postpone(at: CACurrentMediaTime())
            } else {
                let firstScreen = initialHomeCrateArtwork(artworkItems)
                await ArtworkCache.shared.warmInitialHomeAppleArtwork(firstScreen)
                guard !Task.isCancelled, key == homeCratePreparationID,
                      canShowHomeCrate(artworkItems) else { return }
                HomeCrateCoverSession.shared.begin(id: sessionID, collections: artworkItems)
            }
            guard !Task.isCancelled, key == homeCratePreparationID else { return }
            receivePreparedHomeCrateSnapshot(HomeCrateSnapshot(key: key, items: artworkItems))
        }

        // Keep the rest of the collection and any late covers off the reveal path.
        guard needsArtwork, !Task.isCancelled else { return }
        let complete = await ArtworkCache.shared.warmHomeAppleArtwork(prioritizedItems)
        guard !Task.isCancelled, key == homeCratePreparationID else { return }
        if complete { homeCrateWarmedArtworkKeys = artworkKeys }
    }

    private func receivePreparedHomeCrateSnapshot(_ snapshot: HomeCrateSnapshot) {
        guard snapshot.key == homeCratePreparationID else { return }
        // A list that is ready before the launch screen clears replaces the
        // hidden one, so the entrance never ends with a second rearrangement.
        if (homeCrateHasVisibleSnapshot && launchScreenCleared) || homeSearchFollowRefresh.pending {
            homeCratePendingSnapshot = snapshot
        } else {
            homeCratePendingSnapshot = nil
            homeCrateDisplayedSnapshot = snapshot
            music.setHomePlaybackOrder(snapshot.items)
            homeCratePreparedSessionID = snapshot.key.sessionID
            finishHomeCratePreparationIfReady()
        }
    }

    private var homeCrateRefreshID: HomeCrateRefreshKey {
        HomeCrateRefreshKey(latest: homeCratePreparationID,
                            prepared: homeCratePendingSnapshot?.key,
                            gate: homeCrateRefreshGate,
                            active: homeBackgroundWorkActive && !homeSearchFollowRefresh.pending)
    }

    private func applyPreparedHomeCrateRefresh() async {
        let request = homeCrateRefreshID
        guard request.active else { return }
        guard request.prepared == request.latest else { return }
        while !Task.isCancelled, request == homeCrateRefreshID {
            guard let delay = homeCrateRefreshGate.delay(at: CACurrentMediaTime(),
                                                        active: homeBackgroundWorkActive) else { return }
            if delay == 0 {
                commitHomeCrateRefresh(at: CACurrentMediaTime())
                return
            }
            do { try await Task.sleep(for: .seconds(delay)) }
            catch { return }
        }
    }

    private func commitHomeCrateRefresh(at now: TimeInterval) {
        guard let snapshot = homeCratePendingSnapshot,
              snapshot.key == homeCratePreparationID, homeCrateSnapshotReady,
              !homeSearchFollowRefresh.pending,
              homeCrateRefreshGate.delay(at: now, active: homeBackgroundWorkActive) == 0 else { return }
        withoutAnimation {
            homeCrateDisplayedSnapshot = snapshot
            music.setHomePlaybackOrder(snapshot.items)
            homeCratePendingSnapshot = nil
        }
    }

    private var readyHomeSearchFollowSnapshot: HomeCrateSnapshot? {
        if homeCratePendingSnapshot?.key == homeCratePreparationID { return homeCratePendingSnapshot }
        if let displayed = homeCrateDisplayedSnapshot, displayed.key == homeCratePreparationID,
           homeCrateSnapshotReady || displayed.items.isEmpty { return displayed }
        return nil
    }

    private func beginHomeSearchFollowRefresh() {
        guard zm.homeStartupReady else { return }
        // Keep even an empty home as a presentation snapshot. Incoming
        // artist/catalog batches prepare separately behind search.
        if homeCrateDisplayedSnapshot == nil {
            homeCrateDisplayedSnapshot = HomeCrateSnapshot(key: homeCratePreparationID, items: homeItems)
        }
        homeSearchFollowRefresh.noteAddition()
    }

    private var homeSearchFollowRefreshID: HomeSearchFollowRefreshKey {
        HomeSearchFollowRefreshKey(
            refresh: homeSearchFollowRefresh, searchOpen: zm.inlineSearch || showingSearch,
            active: homeBackgroundWorkActive && !homeCrateFadingOut,
            fetchBusy: music.isAddingHomeFollows || music.isRefreshingFollowedHome,
            latest: homeCratePreparationID, prepared: readyHomeSearchFollowSnapshot?.key)
    }

    private func updateHomeSearchFollowRefresh() {
        let request = homeSearchFollowRefreshID
        var refresh = homeSearchFollowRefresh
        let action = refresh.request(searchOpen: request.searchOpen, active: request.active,
                                     fetchBusy: request.fetchBusy,
                                     artworkReady: request.prepared == request.latest)
        switch action {
        case .wait: break
        case .fadeOut:
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { homeSearchFollowRefresh = refresh }
        case .publish:
            finishHomeSearchFollowRefresh()
        }
    }

    private func finishHomeSearchFollowRefresh() {
        guard let snapshot = readyHomeSearchFollowSnapshot else { return }
        withoutAnimation {
            homeCrateDisplayedSnapshot = snapshot
            music.setHomePlaybackOrder(snapshot.items)
            homeCratePendingSnapshot = nil
            homeCratePreparedSessionID = snapshot.key.sessionID
            homeCrateSnapshotReady = true
        }
        withAnimation(reduceMotion ? nil : .easeIn(duration: 0.2)) {
            homeCrateLoading = false
            homeCrateFilterTransition = false
            homeSearchFollowRefresh.complete()
        }
    }

    private func pruneHomeCrateSnapshots(keeping include: (MusicCollection) -> Bool) {
        if let displayed = homeCrateDisplayedSnapshot?.filtered(include) {
            homeCrateDisplayedSnapshot = displayed
            music.setHomePlaybackOrder(displayed.items)
        }
        if let pending = homeCratePendingSnapshot?.filtered(include) {
            homeCratePendingSnapshot = pending
        }
        if homeCrateFadingOut { homeCrateFadingItems.removeAll { !include($0) } }
    }

    private func resetHomeCratePresentation() {
        homeCrateReloadGeneration &+= 1
        homeCrateFadingOut = false
        homeCrateFadingItems = []
        homeCrateFadingSessionID = nil
        homeCrateFilterTransition = false
        homeCrateLoading = false
        homeSearchFollowRefresh.complete()
        beginHomeCrateCoverSession()
    }

    private func finishHomeCratePreparationIfReady() {
        guard homeCratePreparedSessionID == homeCrateCoverSessionID,
              homeCrateDisplayedSnapshot?.key == homeCratePreparationID,
              !homeCrateFadingOut else { return }
        withAnimation(reduceMotion ? nil : .easeIn(duration: 0.2)) {
            homeCrateSnapshotReady = true
            homeCrateLoading = false
            homeCrateFilterTransition = false
        }
    }

    private func homeCoverPrefetchQueries() -> [OfficialCoverQuery] {
        guard homeCrateDisplayedSnapshot?.demoOnly != true else { return [] }
        return prioritizedHomeArtwork(homeItems).map(\.officialQuery)
    }

    private func initialHomeCrateArtwork(_ items: [MusicCollection]) -> [MusicCollection] {
        guard !items.isEmpty else { return [] }
        let size = gridFrame.width > 1 && gridFrame.height > 1 ? gridFrame.size : UIScreen.main.bounds.size
        if homeLayout == .wall {
            // Warm the visible rows for denser grids under the same deadline.
            guard wallDensity.columns > 3 else { return Array(items.prefix(18)) }
            let columns = wallDensity.columns
            let rows = Int(ceil(size.height * CGFloat(columns) / max(size.width, 1)))
            return Array(items.prefix(rows * columns))
        }
        let focused = cratePlaybackSelection?.index(in: items)
            ?? music.lastPlayedAlbum?.index(in: items)
            ?? items.count / 2
        return HomeCrateStackView.initialArtworkIndices(count: items.count, focusedIndex: focused,
                                                       viewport: size, sideTools: toolsEdge != nil,
                                                       innerDisplay: expandedHome,
                                                       vertical: homeLayout == .vertical)
            .map { items[$0] }
            .filter { OfficialCoverStore.shared.cachedImage(for: $0.officialQuery.id) == nil }
    }

    private func prioritizedHomeArtwork(_ collections: [MusicCollection]) -> [MusicCollection] {
        guard !collections.isEmpty else { return [] }
        let anchor = cratePlaybackSelection?.index(in: collections)
            ?? music.lastPlayedAlbum?.index(in: collections)
            ?? collections.count / 2
        let count = min(OfficialCoverStore.initialHomePrefetchCount, collections.count)
        let start = min(max(0, anchor - count / 2), collections.count - count)
        let firstScreen = Array(collections[start..<(start + count)])
        let firstScreenIDs = Set(firstScreen.map(\.id))
        return firstScreen + collections.filter { !firstScreenIDs.contains($0.id) }
    }
    private var homeBackdropPaused: Bool {
        crateWashPaused || scenePhase != .active || zm.tab != .library
            || zm.presented || zm.showSettings || !zm.homeStartupReady
            || (zm.inlineSearch && zm.searchBackdrop)
    }
    private var homeBackgroundWorkActive: Bool {
        scenePhase == .active && zm.tab == .library && !zm.presented
            && !zm.showSettings && !zm.inlineSearch && zm.homeStartupReady
    }
    private var homeCrateHasVisibleSnapshot: Bool {
        homeCrateSnapshotReady && !homeItems.isEmpty
    }

    private var homeCrateInitialLoading: Bool {
        guard !DemoMode.enabled, !homeCrateHasVisibleSnapshot, !homeCrateFadingOut else { return false }
        let incoming = homeIncomingItems
        if (!incoming.isEmpty && canShowHomeCrate(incoming)) || music.isConnecting || music.isLoading {
            return true
        }
        let skipsConnection = ProcessInfo.processInfo.arguments.contains("--no-connect")
        return (music.authorized && !music.homeLoadedOnce)
            || (!skipsConnection && music.authorization == .notDetermined)
    }

    /// t1819u: after connect, keep the demo wash and bottom chrome on screen
    /// (non-interactive) while the live library pages in — don't swap to a blank white home.
    /// t1822u: the held demo crate stays off so the live albums and the date/letter
    /// rail can appear together when the live snapshot is ready.
    private var homeHoldsDemoWhileLoading: Bool {
        guard !DemoMode.enabled, !homeCrateHasVisibleSnapshot, !homeCrateFadingOut else { return false }
        return music.isConnecting || music.isLoading || (music.authorized && !music.homeLoadedOnce)
    }

    private var homeCrateShowsLoading: Bool {
        homeCrateInitialLoading || (homeCrateLoading && !homeCrateFadingOut)
            || homeSearchFollowRefresh.showsSpinner
            || (homeItems.isEmpty && !homeSearchFollowRefresh.pending
                && (music.isLoading || (music.isRefreshingFollowedHome && !music.followedArtists.isEmpty)))
    }

    /// Both the launch screen and a queued widget open wait for the first usable home.
    private var homeStartupReady: Bool {
        guard caseRowReady else { return false }
        if DemoMode.enabled { return true }
        guard !music.isConnecting else { return false }
        let skipsConnection = ProcessInfo.processInfo.arguments.contains("--no-connect")
        let items = preparedHomeItems
        if !items.isEmpty {
            // Revocation can be observed before the previous collections have
            // been cleared. Only bundled demo albums can show without consent.
            guard canShowHomeCrate(items, demoOnly: homeCrateDisplayedSnapshot?.demoOnly) else { return false }
            return homeCrateSnapshotReady && homeCrateContentReady
        }
        guard !music.isLoading else { return false }
        if skipsConnection || music.showingDemo { return true }
        return !homeCrateShowsLoading && music.authorization != .notDetermined && (!music.authorized || music.homeLoadedOnce)
    }
    private var cratePlaybackSelection: CratePlaybackSelection? {
        guard music.hasCurrentTrack, let trackID = music.currentSongID?.rawValue else { return nil }
        let albumTitle = music.currentAlbumTitle
        // The clock can publish the new song before auto-next updates the queue owner.
        let owner = nowPlayingCollection.flatMap { collection in
            albumTitle.isEmpty || collection.title.caseInsensitiveCompare(albumTitle) == .orderedSame
                ? collection.id : nil
        }
        return CratePlaybackSelection(trackID: trackID, collectionID: owner,
                                      albumTitle: albumTitle, artist: music.currentArtist)
    }
    // During a crossfade the timeline still belongs to the outgoing list.
    private func homeIndex(of id: String?, in items: [MusicCollection]) -> Int? {
        guard let id, !items.isEmpty else { return nil }
        if !homeCrateFadingOut, let snapshot = homeCrateDisplayedSnapshot {
            return snapshot.firstIndexByID[id]
        }
        return items.firstIndex { $0.id == id }
    }

    /// Pre-play mini-bar album: the focused home/关注 case, falling back to the first.
    private var suggestedCollection: MusicCollection? {
        // t1822u: no placeholder album during the hold; live crate + timeline appear together.
        guard !homeHoldsDemoWhileLoading else { return nil }
        let items = homeItems
        let focusedID = zm.homeCratePreview ? focusCrateID : focusHomeID
        if let index = homeIndex(of: focusedID, in: items) { return items[index] }
        return homeLayout.usesShelf ? homeSortTimelineCollection : items.first
    }
    /// Browsing never mutates the playback queue. A paused position remains
    /// resumable when the user returns to that CD.
    private var idleHomeAlbum: MusicCollection? {
        guard zm.tab == .library, !zm.inlineSearch, !DemoMode.enabled,
              !music.isPlaying, !music.isRestoringPlayback,
              !(music.hasCurrentTrack && music.isPreparing) else { return nil }
        return suggestedCollection
    }
    private var miniUsesCurrentTrack: Bool {
        guard music.hasCurrentTrack else { return false }
        if music.isPlaying { return true }
        if let snapshot = homeTimelineMiniContent { return snapshot.suggestion == nil }
        guard let album = idleHomeAlbum else { return true }
        if let owner = music.currentQueueCollection ?? nowPlayingCollection { return owner.id == album.id }
        return hidesCurrentPlayback(album)
    }
    private var miniSuggestedCollection: MusicCollection? {
        if homeTimelineMiniContent != nil { return homeTimelineMiniSnapshot?.collection }
        if let bookmark = resumablePlayback { return bookmark.context.collection }
        return suggestedCollection
    }
    private var resumablePlayback: PlaybackBookmark? {
        guard music.authorized, !music.hasCurrentTrack, !DemoMode.enabled, !DemoLibrary.shouldShow else { return nil }
        guard let bookmark = music.rememberedPlayback else { return nil }
        if let album = idleHomeAlbum, album.id != bookmark.context.collection.id { return nil }
        return bookmark
    }
    private var homeTimelineMiniContent: MiniPlayerContentSnapshot? {
        guard let content = homeTimelineMiniSnapshot?.content,
              content.playbackID == music.currentSongID?.rawValue,
              !music.isPlaying || content.suggestion == nil else { return nil }
        return content
    }
    private func releaseHomeMiniPlaybackLocks() {
        homeTimelineMiniSnapshot = nil
        zm.closeBarLockedTitle = nil
        zm.closeBarLockedArtist = nil
    }
    /// Cancelling this task at press-begin also rejects an in-flight old album response.
    private var miniSuggestionRequestID: String? {
        guard homeTimelineMiniSnapshot == nil, !miniUsesCurrentTrack, resumablePlayback == nil else { return nil }
        return suggestedCollection?.id
    }
    private func captureHomeTimelineMiniSnapshot() {
        // A new hold during the previous release's inertia must keep the same visible content.
        guard homeTimelineMiniSnapshot == nil else { return }
        let suggestion = !miniUsesCurrentTrack && !DemoMode.enabled ? miniSuggestion : nil
        let cover = miniCover
        homeTimelineMiniSnapshot = HomeTimelineMiniSnapshot(
            collection: miniSuggestedCollection,
            content: MiniPlayerContentSnapshot(
                playbackID: music.currentSongID?.rawValue,
                title: miniBarTitle, artist: miniBarArtist,
                duration: miniUsesCurrentTrack ? music.duration
                    : (suggestion?.duration ?? AppleMusicStore.demoDuration),
                coverName: music.demoCoverName,
                artwork: cover.0 ?? (miniUsesCurrentTrack ? music.currentArtwork : suggestion?.artwork),
                official: cover.1, suggestion: suggestion))
    }
    private func releaseHomeTimelineMiniSnapshotIfSettled() {
        guard !homeTimelineScrubbing, !crateWashPaused else { return }
        homeTimelineMiniSnapshot = nil
    }
    /// 没播过任何歌：默认显示首页当前聚焦的专辑（封面 + 第一首歌名 + 艺人 · 时长，暂停态）；歌曲未读到前先显示专辑名 / 艺人
    private var miniSuggestion: MiniSuggestion? {
        if let content = homeTimelineMiniContent { return content.suggestion }
        guard !miniUsesCurrentTrack else { return nil }
        if let bookmark = resumablePlayback, let song = bookmark.song {
            return MiniSuggestion(key: "resume-\(bookmark.context.id)", title: song.title,
                artist: song.artistName, duration: song.duration ?? bookmark.checkpoint.duration,
                artwork: song.artwork, play: { offset in
                    Task { @MainActor in
                        if await music.resumeRememberedPlayback(next: offset > 0) {
                            nowPlayingCollection = bookmark.context.collection
                            browseAutoplayID = nil
                        }
                    }
                }, canPlayNext: bookmark.hasNextSong)
        }
        guard let c = suggestedCollection else { return nil }
        // The bundled song list is already local. Publish the correct title,
        // duration and playable action in the same update as the selected case.
        let songs = DemoLibrary.songs(for: c) ?? (suggestID == c.id ? suggestSongs : nil)
        let first = songs?.first(where: { $0.playParameters != nil })
        return MiniSuggestion(key: c.id + (first?.id.rawValue ?? ""),
                              title: first?.title ?? c.title,
                              artist: first?.artistName ?? c.artist,
                              duration: first?.duration ?? 0,
                              artwork: c.artwork,
                              play: { i in
                                  let request = music.reservePlaybackRequest()
                                  Task { @MainActor in
                                      var accepted = false
                                      defer {
                                          music.releasePlaybackRequest(request)
                                          if music.isCurrentPlaybackRequest(request) { music.finishPlaybackFeedback(accepted: accepted) }
                                      }
                                      var list = songs ?? []
                                      if let group = music.homeSingleGroups[c.id] {
                                          list = (try? await group.load()) ?? list
                                      } else if list.isEmpty {
                                          do { list = try await TrackPrefetch.shared.firstSongs(c) }
                                          catch {
                                              guard music.isCurrentPlaybackRequest(request), !MusicRequestFailure.isCancellation(error) else { return }
                                              music.errorMessage = MusicRequestFailure.message(error)
                                              return
                                          }
                                      }
                                      guard music.isCurrentPlaybackRequest(request) else { return }
                                      let playable = list.filter { $0.playParameters != nil }
                                      guard !playable.isEmpty else {
                                          music.errorMessage = L("暂无可播放的歌曲")
                                          return
                                      }
                                      accepted = await music.play(playable[min(i, playable.count - 1)], in: list, fromCatalog: c.isCatalog, collection: c, request: request)
                                      if accepted, music.isCurrentPlaybackRequest(request) {
                                          nowPlayingCollection = c
                                          browseAutoplayID = nil
                                      }
                                  }
                              })
    }

    private var homeSortTimelineItems: [MusicCollection] {
        homeCrateFadingOut ? homeCrateFadingItems : homeItems
    }

    private var homeSortTimelineCollection: MusicCollection? {
        let items = homeSortTimelineItems
        guard !items.isEmpty else { return nil }
        let focusedID = zm.homeCratePreview ? focusCrateID : focusHomeID
        if let index = homeIndex(of: focusedID, in: items) { return items[index] }
        let initialIndex = cratePlaybackSelection?.index(in: items)
            ?? music.lastPlayedAlbum?.index(in: items)
            ?? items.count / 2
        return items[initialIndex]
    }

    private var homeSortTimelineVisible: Bool {
        reservesHomeTimeline && !zm.inlineSearch && !homeCrateFilterTransition
            && !homeSearchFollowRefresh.hidesCrate
    }

    // Preview albums have no library addition date. Their release years
    // preserve the existing shelf order and give the scrubber real stops.
    private var timelineSort: HomeAlbumSort {
        let sort = homeCrateFadingOut ? homeCrateFadingSort : homeAlbumSort
        return music.showingDemo && sort == .addedDate ? .year : sort
    }

    private var homeSortTimelineValue: String? {
        guard zm.tab == .library, !zm.inlineSearch else { return nil }
        guard let collection = homeSortTimelineCollection else { return "—" }
        return homeSortTimelineCache.label(for: collection, sort: timelineSort,
            artistName: homeAlbumItemsCache.artistName(for: collection)) ?? "—"
    }

    private var homeSortTimelineLabel: some View {
        Text(homeTimelinePreviewLabel ?? homeSortTimelineValue ?? " ")
            .font(.system(size: 14, weight: .regular, design: .monospaced))
            .foregroundStyle(Color.white.opacity(0.8))
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .frame(height: HomeTimelineLayout.labelHeight)
            .allowsHitTesting(false)
    }

    private var homeCDPositionIndicator: some View {
        let items = homeSortTimelineItems
        let selectedID = homeSortTimelineCollection?.id
        let index = homeIndex(of: selectedID, in: items) ?? 0
        let fraction = items.count > 1 ? CGFloat(index) / CGFloat(items.count - 1) : 0.5
        let offset = (120.0 - 16.0) * fraction
        return ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.20))
            Capsule().fill(Color.white.opacity(0.70))
                .frame(width: 16, height: 3)
                .offset(x: offset)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: offset)
        }
        .frame(width: 120, height: 3)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var homeTimelineNodes: [HomeTimelineNode] {
        homeSortTimelineCache.nodes(
            for: homeSortTimelineItems,
            sort: timelineSort,
            revision: homeCrateDisplayedSnapshot?.key.revision ?? music.homeListRevision,
            artistName: { homeAlbumItemsCache.artistName(for: $0) })
    }

    private var homeSortTimeline: some View {
        let nodes = homeTimelineNodes
        let focusedLabel = homeSortTimelineValue ?? "—"
        let selectedNode = nodes.firstIndex { $0.label == focusedLabel }
            ?? nodes.firstIndex { $0.label == String(focusedLabel.prefix(4)) }
            ?? 0
        return ZStack {
            HomeTimelineScrubber(nodes: nodes, selectedIndex: selectedNode,
                                 onSelect: { node in
                                     homeTimelinePreviewLabel = homeTimelineScrubbing ? node.label : nil
                                     homeTimelineBrowseRequest = CrateBrowseRequest(collectionID: node.collectionID)
                                     let scope = DetailHintHistory.scope(authorized: music.authorized, isDemo: music.showingDemo)
                                     DetailHintHistory.complete(.timeline, scope: scope)
                                 },
                                 onActiveChange: { active in
                                     if active { captureHomeTimelineMiniSnapshot() }
                                     homeTimelineScrubbing = active
                                     if !active {
                                         homeTimelinePreviewLabel = nil
                                         releaseHomeTimelineMiniSnapshotIfSettled()
                                     }
                                 }) {
                homeCDPositionIndicator
            }
            homeSortTimelineLabel
                .offset(y: HomeTimelineLayout.contentOffset
                        + HomeTimelineLayout.labelOffset(active: homeTimelineScrubbing))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16),
                           value: homeTimelineScrubbing)
                .allowsHitTesting(false)
        }
            .frame(height: HomeTimelineLayout.touchHeight)
            .opacity(homeSortTimelineVisible ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(
                duration: homeCrateFilterTransition || homeSearchFollowRefresh.hidesCrate ? 0.18 : 0.2),
                       value: homeSortTimelineVisible)
            // Keep the reserved timeline height while the capsule returns from a slide close.
            // Only opacity changes: its year/time label and rail appear at the resting position.
            .opacity(homeTimelineReturn.hidden ? 0 : 1)
            // t1975u: magnified shelf case hides the date and the scrubber; both return on dismiss.
            .opacity(homeCrateFreePlay ? 0 : 1)
            .accessibilityHidden(!homeSortTimelineVisible || homeTimelineReturn.hidden || homeCrateFreePlay)
            .allowsHitTesting(homeSortTimelineVisible && !homeTimelineReturn.hidden && !presented && !homeCrateFadingOut && !homeCrateFreePlay)
    }

    /// t158u：首页无内容时的简短中文提示（nil = 仍在加载，显示占位格）
    private var homeNotice: String? {
        switch music.authorization {
        case .denied: return L("尚未连接 Apple Music\n点击下方授权按钮，连接你的音乐资料库。")   // 307: the 授权 button is on the bottom card
        case .restricted: return L("Apple Music 访问受限\n当前设备限制了 Apple Music 的访问权限。")
        default: break
        }
        guard music.authorized else { return nil }
        // t531u: home only shows followed artists' albums
        // t596u: with no follows home shows Apple Music recommendations — placeholders while they load, the notice
        // only when they came back empty / failed (e.g. no subscription)
        if music.followedArtists.isEmpty {
            guard music.homeLoadedOnce, !music.isLoading else { return nil }
            return L("还没有关注歌手\n前往专辑页，点击「更多」关注歌手。")
        }
        guard music.homeLoadedOnce, !music.isLoading else { return nil }
        if music.errorMessage != nil {
            return L("加载失败\n点击左上角按钮重试。")
        }
        return L("暂无专辑\n前往搜索页，发现并关注更多歌手。")
    }

    /// 真实 Apple Music 封面格：与演示封面同尺寸、同圆角、同投影。
    private var nowPlayingCollection: MusicCollection? { get { zm.nowPlayingCollection } nonmutating set { zm.nowPlayingCollection = newValue } }
    /// Legacy browse autoplay leaves its disc closed; the opt-in swipe setting clears this once playback starts.
    private var browseAutoplayID: MusicCollection.ID? { get { zm.browseAutoplayID } nonmutating set { zm.browseAutoplayID = newValue } }

    private func musicCell(_ index: Int, _ collection: MusicCollection) -> some View {
        let key = 1000 + index
        return Button {
            if zm.inlineSearch {   // t538u: tapping the grid while searching just works (keyboard goes away)
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
            // t638u: a tap during the previous close's tail used to retarget the closing detail (selection / origin)
            // and then get dropped by open()'s guard → queue it until the close completes instead
            let go = {
                origin = cellFrames[key] ?? origin
                targetKey = key
                music.markNewReleaseSeen(collection)   // t493u
                openCollection(collection)   // 393: restore autoplay on album tap (315 had deferred play to a second tap)
            }
            if presented {
                OpenLog.log("tile tap while presented: \(closing ? "queued after close" : "DROPPED")")
                if closing { zm.pendingOpen = go }; return
            }
            OpenLog.log("tile tap key=\(key) frame=\(cellFrames[key].map { "\($0)" } ?? "MISSING → stale origin")")
            go()
        } label: {
            // 315: every album is a closed jewel case (prerendered chrome); the cover is its booklet
            JewelCaseCell(cover:
            ArtworkFill(artwork: collection.artwork, official: collection.officialQuery, useDisplaySize: true)
                .clipped()   // 316: square booklet corners in the case (was DS.gridCoverCorner)
                // t493u: new release from a followed artist
                .overlay(alignment: .topTrailing) {
                    if music.isNewRelease(collection) {
                        Text(L("新"))
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4).padding(.vertical, 1.5)
                            .background(.red, in: Capsule())
                            .padding(4)
                            .accessibilityLabel(L("新专辑"))
                    }
                }
                .opacity(menuCoverSwapID == collection.id && menuCoverHidden ? 0 : 1)
                .modifier(GridTileFrame(zm: zm, key: key)))   // t573u
        }
        .buttonStyle(.plain)
        // 转场期间源格子隐藏：屏幕上始终只有一个封面 — 316: the whole case (it is what flies)
        .modifier(TileReveal(progress: zoom, isTarget: presented && zm.flyToTile && selectedCollection?.id == collection.id,
                             closing: closing))
        .modifier(TilePushAway(zm: zm, key: key))
        .accessibilityLabel("\(collection.title)，\(collection.artist)")
        .onAppear {
            let side = max(1, (gridFrame.width - 2 * DS.contentInset - CGFloat(DS.gridColumns - 1) * DS.coverGap) / CGFloat(DS.gridColumns))
            artworkPrefetcher.update(music.collections, around: index, side: side, scale: displayScale)
        }
        // t192u：长按 = 系统原生上下文菜单（抬起预览 + 玻璃材质由系统渲染）；点按仍是 Button 打开详情，滚动不受影响
        // t573u: menu items live in their own view (built when the menu is asked for, not inline in every tile pass)
        .contextMenu {
            AlbumMenuContent(c: collection,
                             isPlayingAlbum: music.hasCurrentTrack && (zm.nowPlayingCollection?.id == collection.id ||
                                 music.currentAlbumTitle.caseInsensitiveCompare(collection.title) == .orderedSame),   // 294 #12: id match too
                             play: { playFromHomeMenu(collection) },
                             hide: { withAnimation(.spring(duration: 0.4, bounce: 0)) { music.hideFromHome(collection) } })
                .menuItemDefaults()
        } preview: {
            ArtworkFill(artwork: collection.artwork, official: collection.officialQuery)
                .frame(width: 280, height: 280)
                .clipShape(RoundedRectangle(cornerRadius: DS.gridCoverCorner(scale: displayScale) * 280 / 76.5))
        }
    }

    /// 首页长按「播放」：该格封面先消失，消失完成后再把封面换上，并从头播放这张专辑。
    private func playFromHomeMenu(_ c: MusicCollection) {
        let request = music.reservePlaybackRequest()
        menuCoverSwapToken += 1
        let token = menuCoverSwapToken
        menuCoverSwapID = c.id
        let fadeOut: Double = reduceMotion ? 0 : 0.22
        let fadeIn: Double = reduceMotion ? 0 : 0.25
        withAnimation(.easeOut(duration: fadeOut)) { menuCoverHidden = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + fadeOut) {
            guard token == menuCoverSwapToken, music.isCurrentPlaybackRequest(request) else {
                music.releasePlaybackRequest(request)
                if token == menuCoverSwapToken { menuCoverHidden = false; menuCoverSwapID = nil }
                return
            }
            withAnimation(.easeIn(duration: fadeIn)) { menuCoverHidden = false }
            Task {
                await music.playCollection(c, shuffle: false, request: request, homeOrder: true)
                guard music.isCurrentPlaybackRequest(request), music.playbackRequestAccepted else { return }
                nowPlayingCollection = c
                browseAutoplayID = nil
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + fadeIn) {
                guard token == menuCoverSwapToken else { return }
                menuCoverSwapID = nil
                menuCoverHidden = false
            }
        }
    }

    /// 点开真实集合：沿用同一套放大转场 + 唱片自动滑出，同时读取曲目并从第一首可播放的歌开始播。
    private func openCollection(_ collection: MusicCollection, startPlayback: Bool = true, request: Int? = nil) {
        detailPageLoadGeneration &+= 1
        AlbumColorBackdrop.prefetch(collection, seed: zm.miniArtwork?.image)   // t652u / t662u
        selectedCollection = collection
        // t223u：只有真的开始播放这张时才记为 nowPlayingCollection（打开但不播放 ≠ 正在播放）
        // A sheet already reserved its play intent at tap time, before warming.
        // Rechecking a later player snapshot can silently turn that intent into a preview.
        let startPlayback = startPlayback && (request != nil || shouldAutoplay(collection))
        let request = startPlayback ? (request ?? music.reservePlaybackRequest()) : nil
        zm.coverPlaybackPending = request.map { (collection.id, $0) }
        let generation = detailPageLoadGeneration
        let group = zm.homeSingleGroups[collection.id]
        if let group { collectionSongs = group.cached() }
        else { collectionSongs = TrackPrefetch.shared.cached(collection) }
        open()
        prefetchNeighbours()
        Task {
            defer {
                if let request {
                    finishCoverPlayback(request)
                    music.releasePlaybackRequest(request)
                }
            }
            do {
                let songs: [Song]
                if let group { songs = try await group.load() }
                else { songs = try await TrackPrefetch.shared.firstSongs(collection) }
                guard generation == detailPageLoadGeneration, selectedCollection?.id == collection.id else { return }
                collectionSongs = songs
                if group == nil { upgradeToCatalogTracks(collection, shown: songs) }
                guard startPlayback, let request, music.isCurrentPlaybackRequest(request) else { return }
                // MusicKit queue setup / playback-state syncs are main-thread work.
                // The list is already published; only playback waits for landing.
                await waitForLanding()
                guard presented, !closing, selectedCollection?.id == collection.id,
                      music.isCurrentPlaybackRequest(request),
                      let first = songs.first(where: { $0.playParameters != nil }) else { return }
                zm.playbackStarting += 1; defer { zm.playbackStarting -= 1 }   // t738u
                let started = await music.play(first, in: songs, fromCatalog: collection.isCatalog, collection: collection, request: request)
                // Keep the previous queue's owner through a failed or superseded switch.
                guard started, music.isCurrentPlaybackRequest(request) else { return }
                nowPlayingCollection = collection
                browseAutoplayID = nil
                expandDiscIfCurrent(collection)
            } catch {
                if OpenLog.trace { NSLog("%@", "[open] TMPSONGSFAIL t=\(String(format: "%.3f", CACurrentMediaTime().truncatingRemainder(dividingBy: 1000)))") }
                guard generation == detailPageLoadGeneration, selectedCollection?.id == collection.id else { return }
                collectionSongs = []
                if let request, !music.isCurrentPlaybackRequest(request) { return }
                music.errorMessage = String(format: L("读取曲目失败：%@"), error.localizedDescription)
            }
        }
    }

    /// t725u: suspends until the open has landed (max 0.6s)
    private func waitForLanding() async {
        // 393: do not treat `!presented` as landed. Favorites sheets arm `sheetEntry` first
        // and flip `presented` on the next turn; returning here would start playback
        // immediately or, worse, race the open. Wait for landed, or abort only on close.
        for _ in 0..<30 {
            if landed || closing { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Widget entry returns to the ready home before using the existing bottom-up sheet.
    /// No widget-specific dismissal: sheetEntry keeps both close controls on the shared slide path.
    private func openWidgetAlbum(_ c: MusicCollection, requestID: UUID) {
        guard zm.homeRequest?.id == requestID, zm.homeStartupReady else { return }
        if presented || closing {
            zm.pendingOpen = { [self] in openWidgetAlbum(c, requestID: requestID) }
            if !closing { close() }
            return
        }
        zm.tab = .library
        zm.inlineSearch = false
        zm.showSettings = false
        // Match the root's existing home handoff delay. The cold-launch overlay fades
        // for 0.2s; do not present its replacement in that same transaction/frame.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
            guard zm.homeRequest?.id == requestID, zm.homeStartupReady,
                  zm.tab == .library, !presented, !closing else { return }
            zm.fromFavorites = false
            zm.searchResultOpen = false
            zm.searchSheetPresent = false
            zm.searchOpenedID = c.id
            zm.externalOrigin = nil
            zm.extPageList = nil
            zm.rowEntry = false
            zm.caseEntry = false
            zm.crateDetail = false
            zm.openFromMini = false
            zm.flyToTile = false
            openAsSheet(c, startPlayback: true)
        }
    }

    /// 迷你播放条点击：打开正在播放的专辑（不重新开始播放）；演示模式打开演示专辑。
    private func openNowPlaying() {
        guard !presented else { return }
        let collection = miniAlbum
        guard collection != nil || !music.hasCurrentTrack else { return }
        // Mini-player details always use the native sheet.
        withoutAnimation {
            zm.fromFavorites = false   // 392: mini-bar sheet is not a 收藏 shrink target
            zm.sheetEntry = true
            zm.sheetDrag = 0
            zm.openFromMini = false
            zm.flyToTile = true
        }
        if let collection {
            openPreloaded(collection)
        } else {
            let index = AlbumData.featuredIndex
            origin = cellFrames[index] ?? origin
            targetKey = index
            selectedIndex = index
            selectedCollection = nil
            collectionSongs = nil
            open()
        }
    }

    /// A queue may outlive the home filter, or own a grouped single whose title
    /// differs from the release displayed on the shelf. Never guess by title alone.
    private var resolvedPlayingCollection: MusicCollection? {
        guard music.hasCurrentTrack else { return nil }
        let owner = music.currentQueueCollection
        if let owner, case .album = owner { return owner }
        if let album = music.currentSong?.albums?.first {
            return .album(album, catalog: !album.id.rawValue.hasPrefix("l."))
        }
        if owner == nil, let id = music.currentSongID,
           let saved = music.rememberedPlayback, saved.song?.id == id,
           case .album = saved.context.collection { return saved.context.collection }
        if let song = music.currentSong, DemoLibrary.isDemo(song),
           let c = music.collections.first(where: { DemoLibrary.songs(for: $0)?.contains { $0.id == song.id } == true }) {
            return c
        }
        let title = music.currentAlbumTitle, artist = music.currentArtist
        if !title.isEmpty, !artist.isEmpty {
            func matches(_ c: MusicCollection) -> Bool {
                guard case .album = c else { return false }
                return c.title.caseInsensitiveCompare(title) == .orderedSame &&
                    c.artist.caseInsensitiveCompare(artist) == .orderedSame
            }
            if let c = nowPlayingCollection, matches(c) { return c }
            if let c = music.collections.first(where: matches) ?? music.displayedLovedItems.first(where: matches) { return c }
        }
        return music.currentSong.map { .librarySongs([$0]) } ?? owner
    }

    // A search result can start playing before its album enters the home
    // snapshot. Publish the target only once it has a page to land on.
    private var singlePlaybackFocusID: String? {
        guard music.isPlaying, let id = resolvedPlayingCollection?.id,
              homeIndex(of: id, in: homeItems) != nil else { return nil }
        return id
    }

    private var miniAlbum: MusicCollection? {
        if miniUsesCurrentTrack { return resolvedPlayingCollection }
        return DemoMode.enabled ? nil : miniSuggestedCollection
    }
    private func preloadMiniAlbum() {
        guard homeTimelineMiniSnapshot == nil else { return }
        guard let c = miniAlbum else { return }
        TrackPrefetch.shared.warm(c)
        AlbumColorBackdrop.prefetch(c, seed: zm.miniArtwork?.image)
        ZoomLog.log("PRELOAD mini album \(c.title) cached=\(TrackPrefetch.shared.cached(c) != nil)")
    }
    /// A paused preview belongs to the bar at tap time, even if the wall
    /// finishes scrolling while tracks load. Only live playback can retarget it.
    private func openPreloaded(_ c: MusicCollection) {
        let tappedCurrentTrack = miniUsesCurrentTrack
        openAsSheet(c, startPlayback: false) { [self] in
            let queue = (music.isPlaying || tappedCurrentTrack) ? resolvedPlayingCollection : nil
            let target = music.isPlaying ? (queue ?? c) : c
            let index = music.collections.firstIndex { $0.id == target.id }
            targetKey = index.map { 1000 + $0 }
            if let key = targetKey, let frame = cellFrames[key] { origin = frame }
            zm.extPageList = index == nil ? [target] : nil
            zm.homeSingleGroups = [:]
            zm.miniEntryAlbumID = queue?.id == target.id ? target.id : nil
            if zm.miniEntryAlbumID != nil {
                nowPlayingCollection = target
                browseAutoplayID = nil
            }
            if let group = music.homeSingleGroups[target.id],
               !music.browsingFavorites || music.currentSongID.map({ group.sources[$0] != nil }) == true {
                if homeItems.contains(where: { $0.id == target.id }) { zm.extPageList = homeItems }
                zm.homeSingleGroups = music.homeSingleGroups
            }
            return target
        }
    }

    /// 394: one present path for the mini-bar and 收藏 — native `.fullScreenCover`
    /// cover-vertical, tracks/backdrop warmed so the first sliding frame is complete.
    /// Do not add a second custom slide / zoom on top of this.
    private func openAsSheet(_ c: MusicCollection, startPlayback: Bool, homeCoverTap: Bool = false,
                             miniTarget: (() -> MusicCollection)? = nil) {
        sheetOpenGeneration &+= 1
        let generation = sheetOpenGeneration
        let request = startPlayback && shouldAutoplay(c, homeCoverTap: homeCoverTap) ? music.reservePlaybackRequest() : nil
        // Only a direct cover tap that survives prefetch and actually opens the sheet counts.
        let layout = homeLayout
        let scope = DetailHintHistory.scope(authorized: music.authorized, isDemo: music.showingDemo)
        func presentAlbum() {
            let c = miniTarget?() ?? c
            miniWallEntryID = miniTarget != nil && layout == .wall && wallDensity == .one && zm.tab == .library ? c.id : nil
            openCollection(c, startPlayback: request != nil, request: request)
            if homeCoverTap {
                DetailHintHistory.complete(layout == .wall ? .wall : .shelf, scope: scope)
            }
        }
        AlbumColorBackdrop.prefetch(c, seed: zm.miniArtwork?.image)
        var snap = Transaction(); snap.disablesAnimations = true
        withTransaction(snap) {
            zm.sheetEntry = true
            zm.sheetDrag = 0
            zm.homeKeep = true
            zoom = 1
            contentAlpha = 1
        }
        if TrackPrefetch.shared.cached(c) != nil && AlbumColorBackdrop.isReady(c) {
            presentAlbum()
            return
        }
        Task {
            var handedOff = false
            defer { if !handedOff, let request { music.releasePlaybackRequest(request) } }
            let t0 = CACurrentMediaTime()
            let budget = 0.10
            let songs = await TrackPrefetch.shared.ready(c, timeout: budget)
            while !AlbumColorBackdrop.isReady(c), AlbumColorBackdrop.isPending(c), CACurrentMediaTime() - t0 < budget {
                try? await Task.sleep(for: .milliseconds(15))
                guard generation == sheetOpenGeneration, !Task.isCancelled else { return }
            }
            ZoomLog.log("PRELOAD sheet open waited \(Int((CACurrentMediaTime() - t0) * 1000))ms tracks=\(songs?.count ?? -1) backdrop=\(AlbumColorBackdrop.isReady(c))")
            guard generation == sheetOpenGeneration, !Task.isCancelled,
                  !presented, zm.sheetEntry else { return }
            if let songs, TrackPrefetch.shared.cached(c) == nil { TrackPrefetch.shared.store(c, songs) }
            handedOff = true
            presentAlbum()
        }
    }

    private func coverCell(_ index: Int) -> some View {
        Button {
            // 起点 = 被点击那一格在 library 坐标系里的真实 frame
            origin = cellFrames[index] ?? origin
            targetKey = index
            selectedIndex = index
            selectedCollection = nil
            collectionSongs = nil
            open()
        } label: {
            Image(DS.coverName(index))
                .resizable()
                .aspectRatio(1, contentMode: .fill)
                .clipShape(RoundedRectangle(cornerRadius: DS.gridCoverCorner(scale: displayScale)))
                // 原片首页封面带一层柔和投影（网格左右留有 21pt 边距，不会被裁切）
                .shadow(color: .black.opacity(0.18), radius: 8, x: 0, y: 4)
                .modifier(GridTileFrame(zm: zm, key: index))   // t573u
        }
        .buttonStyle(.plain)
        .modifier(TileReveal(progress: zoom, isTarget: presented && zm.flyToTile && selectedCollection == nil && selectedIndex == index,
                             closing: closing))
        .modifier(TilePushAway(zm: zm, key: index))
    }


    /// 340: the detail page — drawn in the overlay layer (zoom entries) or inside the native mini-bar sheet (`native`).
    @ViewBuilder
    private func detailPage(native: Bool) -> some View {
        AlbumDetailView(
            coverName: DS.coverName(selectedIndex),
            collection: selectedCollection,
            songs: collectionSongs,
            singleVersionAlbums: selectedCollection.flatMap { zm.homeSingleGroups[$0.id]?.sources } ?? [:],
            title: selectedCollection?.title
                  ?? (selectedIndex == AlbumData.featuredIndex ? AlbumData.title
                      : String(format: "Album %02d", selectedIndex)),
            artist: selectedCollection?.artist
                  ?? (selectedIndex == AlbumData.featuredIndex ? AlbumData.artist
                      : "Various Artists"),
            pull: pull,
            lid: zm.lid,   // 343: the sleeve / case observe the lid progress themselves
            flip: flip,
            waveProgress: 0.18,
            contentAlpha: contentAlpha,
            zoom: (zm.sheetEntry || zm.slideChrome) ? 1 : zoom,   // 326/390: sheet and slide-chrome keep content unscaled
            isPresented: native ? presented : presented && !zm.sheetEntry,
            closing: closing,   // 321: NOT `|| closeQueued` (320) — that hid the detail case for the lid phase while the
                                // flight (shown only once `closing`) wasn't up yet → the case vanished, no close animation
            closeIntent: closeQueued,
            lyricsClosePending: lyricsClosePending,
            lyricsParked: Binding(get: { zm.lyricsParked }, set: { zm.lyricsParked = $0 }),
            flipBusy: flipBusy,
            lidOpenSettled: zm.lidSettled,
            sheet: zm.sheetEntry || zm.slideChrome,   // 324/390: pull-down reuses the mini-bar sheet clip and unscaled card
            locatePlayingTrack: native && !zm.detailPaged && zm.miniEntryAlbumID != nil && zm.miniEntryAlbumID == selectedCollection?.id,
            landed: landed,
            miniOwner: zm.openFromMini && !reduceMotion ? zm.miniOwner : nil,
            miniArtwork: zm.openFromMini ? zm.miniArtwork : nil,
            lyricsMode: lyricsMode,
            holdSleeveScale: zm.mergeHold,
            wipe: wipe,
            topInset: (native || zm.slideChrome) ? (zm.sheetViewport?.topInset ?? pageTopInset) : pageTopInset,
            bottomInset: (native || zm.slideChrome) ? (zm.sheetViewport?.bottomInset ?? pageBottomInset) : 0,
            sheetViewport: (native || zm.slideChrome) ? zm.sheetViewport : nil,
            openingViewport: zm.sheetViewport,
            bars: detailBars,
            motionStart: motionStart,
            onClose: { close(haptic: true, reason: .button) },
            onLyricsClose: { closeLyricsDirectly(haptic: true) },
            onHideFromHome: { hideDetailFromHome($0) },
            onGestureClose: { closeFromGesture() },
            allowsSheetPullDismiss: zm.sheetEntry,
            onToggleArtwork: { toggleArtwork() },
            canPage: { dir in zm.extPageList != nil ? extNeighbor(dir) != nil : pageNeighbor(dir) != nil },
            neighbour: { dir in
                if zm.extPageList != nil {
                    guard let c = extNeighbor(dir) else { return nil }
                    return PagerPeek(coverName: DS.coverName(selectedIndex), artwork: c.artwork, official: c.officialQuery,
                                     collectionID: c.id, hasCollection: true, discPulled: shouldShowPulledDisc(for: c))
                }
                guard let key = pageNeighbor(dir) else { return nil }
                if key >= 1000 {
                    let c = music.collections[key - 1000]
                    return PagerPeek(coverName: DS.coverName(selectedIndex), artwork: c.artwork, official: c.officialQuery,
                                     collectionID: c.id, hasCollection: true, discPulled: shouldShowPulledDisc(for: c))
                }
                return PagerPeek(coverName: DS.coverName(key), artwork: nil, official: nil,
                                 discPulled: shouldShowPulledDisc(for: nil))
            },
            onSwipeBegan: { swipeBegan() },
            onPage: { dir in pageAlbum(dir) },
            onSwipeSettled: { swipeSettled() },
            pagingGeneration: detailPageLoadGeneration,
            autoplayPending: autoplayControlsPending,
            onTrackRowsSettled: { pageID, generation in
                guard generation == detailPageLoadGeneration, selectedCollection?.id == pageID else { return }
                trackRowsSettledGeneration = generation
            },
            onDismissDrag: { dy in dismissDrag(dy) },
            onDismissCancel: { completion in dismissDragCancel(completion: completion) },
            onJump: { c in jumpToAlbum(c) },
            autoFollowTick: zm.autoFollowTick,
            onAutoFollowFallback: {
                guard zm.autoFollowScheduledToken == music.autoAdvanceToken,
                      let to = zm.autoFollowTarget else { return }
                withAnimation(.easeInOut(duration: 0.25)) { jumpToAlbum(to) }
                ensureDiscOutIfPlaying(after: 0.3)
                swipeSettled()
            },
            playingPage: { playingPage() },
            onPlayedAlbum: { c in nowPlayingCollection = c; browseAutoplayID = nil; expandDiscIfCurrent(c) }
        )
        .modifier(DetailPlaybackEnvironment(music: music))
        .background {
            // Only MusicKit can read local library artwork. Mount its image at
            // the same point size as the incoming booklet before the first drag.
            if presented && native == zm.sheetEntry && !localDetailCovers.isEmpty {
                ZStack {
                    ForEach(localDetailCovers, id: \.self) { cover in
                        ArtworkImage(cover, width: ArtworkFill.detailSide, height: ArtworkFill.detailSide)
                    }
                }
                .hidden()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .environment(\.crateCase, zm.crateDetail)   // 315: jewel case in the detail (every entry)
        // 343 perf: the zoom-entry detail page stays mounted while closed; its per-frame clocks (now-playing row
        // equalizer, karaoke wipe) kept running invisibly for as long as music played
        .environment(\.detailLive, native ? presented : presented && !zm.sheetEntry)
        .allowsHitTesting(zm.pendingHomeHide == nil)
    }

    /// 叠在 TabView 之上的详情层：详情页（遵守安全区）+ 飞行封面（全局坐标，忽略安全区）
    private var detailLayer: some View {
        ZStack {
        // t586u: no HiddenFreeze around the page any more (t573u). Frozen while closed, the whole page caught up in the
        // open frame (~170ms main-thread stall) — the push-away and the cover flight were swallowed by that one frame.
        // Keep the view alive while SwiftUI interpolates the target state.
        // Testing `zoom < 1` here removes it as soon as open() sets zoom = 1.
        // Idle at launch (presented == false, closing == false): omit the detail tree so scene-create can finish.
        // The native sheet owns the visible detail. Keep the home hierarchy
        // mounted for dismissal, but don't lay out a second copy on rotation.
        if (presented || closing) && !(zm.sheetEntry && detailBars.width != nil && !sheetDemoting) {
        detailPage(native: false)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: zm.slideChrome ? .all : .top)
        .offset(y: zm.sheetEntry ? 0 : zm.sheetDrag)
        .modifier(DetailPullGeometryProbe(label: "overlayHost"))
        // t203u：详情层（含顶部专辑名 / 艺人）只在打开 / 关闭转场期间渲染，关闭后绝不残留在首页顶部
        // 340: the mini-bar entry lives in the native sheet → the overlay page stays hidden
        .opacity(presented && !zm.sheetEntry ? 1 : 0)
        // t146u：详情页整屏吃掉触摸（空白背景也算），上下滑不会穿透到首页网格
        .contentShape(Rectangle())
        .allowsHitTesting(contentAlpha > 0.5 && !zm.sheetEntry)

            // t128u：飞行封面用全局坐标定位 —— 减去本容器的全局原点（之前漏减了顶部安全区 62pt，
            // 导致整条轨迹下移 62pt、落定时跳回）。
            GeometryReader { g in
                let o = g.frame(in: .global).origin
                flyingCover
                    .offset(x: -o.x, y: -o.y)
                    .opacity(zm.sheetEntry ? 0 : 1)   // 326: no flight for the sheet
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .allowsHitTesting(false)

            // Front cascade cases are painted in this overlay, above the shrinking flight, for the whole close
            // including spring settle. Not a destinationOut punch through the overlay (that did not cover the
            // flight on device). Instant opacity; no viewport clip.
            CascadeOccluderLayer()
                .opacity(cascadeOccluding && closing && !CascadeProbe.noOccluder ? 1 : 0)
                .animation(nil, value: closing)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            // 393: do not stand in an in-window overlay copy here. Home shrink, 收藏 shrink,
            // and mini-bar sheet close all use the single 388 passthrough SheetBarWindow
            // (above the app window, occluders, and the native sheet) so the handoff is one path.
        }
        }
    }

    /// 397: the primary mini + search bar is the only Liquid Glass host. A second
    /// `SheetBarWindow` copy (340) and a later hide() swap caused the close flash.
    /// The same bar slides back on 首页 and 收藏 via `barOut` / `BarSlideDown`.
    private var shouldHidePrimaryMiniBar: Bool { false }

    /// After the real bar is shown at rest, keep the standing-in copy on top for two
    /// committed frames so its Liquid Glass can be replaced without a dark/thick flash.
    /// Favorites occluder stacking is unchanged; only the teardown is deferred.
    /// 392: do not start those two frames until the primary bar has actually reached
    /// rest (`barOut == 0`). 389/390 reused the mini-bar close path, so `presented = false`
    /// can land while the bar is still returning — hiding the copy then flashes the glass.
    private func releaseBarCopyAfterPrimaryCommits() {
        var tries = 0
        func waitUntilRestThenHide() {
            if zm.barOut == 0 || tries >= 45 {
                FrameRamp.nextFrame {
                    FrameRamp.nextFrame {
                        SheetBarWindow.hide()
                        if zm.barCopyHold { zm.barCopyHold = false }
                    }
                }
                return
            }
            tries += 1
            FrameRamp.nextFrame { waitUntilRestThenHide() }
        }
        waitUntilRestThenHide()
    }

    /// 收藏 cascade close: there are cases in front of the landing album that must stay above the flight
    private var cascadeOccluding: Bool {
        zm.fromFavorites && zm.caseEntry && zm.externalOrigin != nil && !zm.openFromMini && !zm.sheetEntry
            && !CascadeOccluders.frontIDs(for: selectedCollection?.id).isEmpty
    }

    // MARK: - Zoom 转场中的飞行封面

    private var flightStart: CGRect {
        origin == .zero ? CGRect(x: 27, y: 385, width: 72, height: 72) : origin
    }
    private var flightEnd: CGRect {
        // 318: every detail is a jewel case as wide as the sleeve frame → flights land on its booklet
        JewelCase.bookletRect(inCaseSlot: sleeveFrame == .zero ? CGRect(x: 43.5, y: 130 - JewelCase.detailLift, width: DS.sleeve, height: DS.sleeve) : sleeveFrame)
    }


    /// 316: a home-grid tile flight → the whole jewel case flies (not search / 收藏 / crate / mini / demo tiles)
    private var caseFlight: Bool { !zm.openFromMini && ((zm.externalOrigin == nil && (targetKey ?? 0) >= 1000) || zm.rowEntry || zm.caseEntry) }

    @ViewBuilder private var flyingCover: some View {
        let start = flightStart
        let end = flightEnd
        if zm.openFromMini, let snapshot = zm.miniArtwork {
            snapshot.content
                .modifier(MiniCoverFlight(progress: zoom, start: start, end: end, angle: zm.miniAngle,
                                          snapshot: snapshot, closing: closing))
                .opacity(presented && !reduceMotion && zm.miniOwner == .flight ? 1 : 0)
        } else {
        Group {
            if caseFlight, let selectedCollection {
                // 316: grid entry — the whole jewel case (case + the CD inside + the booklet) flies as one unit: two
                // prerendered chrome bitmaps + the cover, laid out once at the end size; the flight only transforms it
                JewelCaseFlightBody(base: end.width,
                    cover: ArtworkFill(artwork: selectedCollection.artwork, official: selectedCollection.officialQuery,
                                       onResolved: { FlightArtLog.resolved($0); HandoffProbe.flightImage = $0 })
                        // 335: the tapped cell's own bitmap on top until the open lands (same aspect-fill crop as the cell)
                        .overlay { if let img = zm.handoffImage, !landed, !closing, !(zm.handoffTakeoffOnly && zoom > 0.001) { HandoffCoverImage(image: img) } }
                        .overlay { if let snap = zm.tapSnapshot, !landed || closing { TapSnapshotView(snap: snap.view, rect: snap.rect) } }
                        .clipped())   // square, like the grid booklet
                    // 320: from the row the case leaves in the row's pose and eases flat (reverse on close); flat elsewhere
                    .modifier(CaseFlightTilt(progress: zoom, fromRow: zm.rowEntry, base: end.width,
                                             offset: zm.rowEntry && !closing ? zm.rowOffset : 0,
                                             gyro: zm.rowEntry && !closing ? zm.rowGyro : .zero))
            } else if let selectedCollection {
                ArtworkFill(artwork: selectedCollection.artwork, official: selectedCollection.officialQuery,
                            onResolved: { FlightArtLog.resolved($0); HandoffProbe.flightImage = $0 })   // 294: when the flight cover's own image arrives
                    .overlay { if let img = zm.handoffImage, !landed, !closing, !(zm.handoffTakeoffOnly && zoom > 0.001) { HandoffCoverImage(image: img) } }   // 335
                    // t742u: the tapped tile's own pixels on top when the artwork has no synchronous image → the flight is
                    // never an empty / still-loading frame (that made the zoom look "skipped" on real library albums)
                    .overlay { if let snap = zm.tapSnapshot, !landed || closing { TapSnapshotView(snap: snap.view, rect: snap.rect) } }   // 294: never left over the page (a UIKit view there swallowed the pull-down)
            } else {
                Image(DS.coverName(selectedIndex)).resizable()
                    // `--force-tap-snapshot` (simulator check of the t742u snapshot flight on demo tiles)
                    .overlay { if let snap = zm.tapSnapshot, !landed || closing { TapSnapshotView(snap: snap.view, rect: snap.rect) } }   // 294: never left over the page (a UIKit view there swallowed the pull-down)
            }
        }
            .modifier(CoverFlight(progress: zoom, start: start, end: end, closing: closing, landed: landed,
                                 startCorner: zm.flyToTile ? DS.gridCoverCorner(scale: displayScale) : start.width / 2,   // t222u：mini 端 = 圆形唱片；格子圆角 = 6px
                                 endCorner: DS.detailCoverCorner(scale: displayScale),   // 311
                                 caseFlight: caseFlight))   // 316
            .opacity(presented && !reduceMotion ? 1 : 0)
        }
    }

    // MARK: - 动效时序（对应原片 185 帧 / 30fps）

    private func open() {
        guard !presented else { OpenLog.log("open: DROPPED (already presented, closing=\(closing))"); return }
        // Invalidate a previous return/fade before any queued frame can present a new detail.
        var timelineSnap = Transaction(); timelineSnap.disablesAnimations = true
        withTransaction(timelineSnap) { homeTimelineReturn.interruptForOpen() }
        zm.captureSheetViewport()
        if zm.barHoldP != nil || zm.barHoldO != nil {   // 311: never carry a bar hold into a new open
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { zm.barHoldP = nil; zm.barHoldO = nil }
        }
        zm.detailPaged = false
        zm.slideClosing = false
        zm.pendingCloseReason = .button
        zm.barCopyHold = false
        zm.closeBarLockedTitle = nil
        zm.closeBarLockedArtist = nil
        if zm.fromFavorites {
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) {
                zm.sheetEntry = true
                zm.sheetDrag = 0
                zm.homeKeep = true
            }
        }
        OpenHaptic.fire()   // 308: every entry (grid / grouped / 收藏 / search / mini) funnels through here; no timing change
        LandingProbe.tapped()   // t291: `--log-landing` only
        // t652u: GridBackdrop.capture() removed — the detail page no longer shows the grid snapshot (286 uses the album's
        // own colours), but the window drawHierarchy + CIAreaAverage still ran on the main thread at every tap
        // t742u: capture before presented = true (search / 收藏 tiles hide themselves once presented)
        zm.tapSnapshot = nil
        // 335: take off with the tapped cell's own bitmap. No window snapshot when we have it, and never for the carousel:
        // there the snapshot (a flat crop of the screen) holds the already-tilted case, which the flight then tilted
        // again → the "double / offset" cover at take-off (device log: 6 of 61 opens took that path).
        zm.handoffImage = HandoffFix.on && !zm.openFromMini && !zm.sheetEntry && !HandoffProbe.forceNoSync
            ? selectedCollection.flatMap { ShownCover.image(artwork: $0.artwork, official: $0.officialQuery, pixels: ShownCover.sourcePixels(origin.width, scale: displayScale)) } : nil
        let snapshotAllowed = !HandoffFix.on || (zm.handoffImage == nil && !zm.rowEntry)
        // the flight draws its own (sharper, 320 pt) copy in its first frame → the cell's bitmap only covers the take-off
        // frames (same art, same crop, same size); otherwise it stays until the flight lands (like the old snapshot did)
        let flightSync = selectedCollection.map { !HandoffProbe.forceNoSync && FlightArtwork.drawsSynchronously($0) } ?? false
        zm.handoffTakeoffOnly = flightSync
        HandoffProbe.opened(rowEntry: zm.rowEntry, cell: selectedCollection.flatMap { ShownCover.image(artwork: $0.artwork, official: $0.officialQuery, pixels: ShownCover.sourcePixels(origin.width, scale: displayScale)) })
        if snapshotAllowed, !zm.openFromMini, !zm.sheetEntry, selectedCollection.map({ HandoffProbe.forceNoSync || !FlightArtwork.drawsSynchronously($0) }) ?? FlightArtwork.forceSnapshot {   // 326: no flight → no snapshot
            zm.tapSnapshot = TapSnapshot.capture(origin)
            OpenLog.log("open: artwork not cached → tap snapshot \(zm.tapSnapshot == nil ? "FAILED" : "ok")")
        }
        do {   // 294: one context line per open (Documents/zoom-log.txt)
            let entry = zm.openFromMini ? "mini" : (zm.externalOrigin != nil ? "search/收藏" : (selectedCollection == nil ? "demo-grid" : "grid"))
            let c = selectedCollection
            let rid = c.map { $0.id } ?? "demo-\(selectedIndex)"
            let idType = c.map { $0.isCatalog ? "catalog" : ($0.id.hasPrefix("i.") || $0.id.hasPrefix("l.") || $0.id.hasPrefix("p.") ? "library" : "library?") } ?? "demo"
            let screen = UIScreen.main.bounds
            let o = origin
            let originKind = o == .zero ? "ZERO→default" : (abs(o.midX - screen.midX) < 1 && abs(o.midY - screen.midY) < 1 && o.width == 80 ? "centre-placeholder" : (zm.openFromMini ? "mini-frame" : "tile-frame"))
            let artSync = c.map { FlightArtwork.drawsSynchronously($0) } ?? true
            FlightArtLog.begin()
            ZoomLog.event("open", "OPEN entry=\(entry) id=\(rid) type=\(idType) origin=\(originKind) \(Int(o.minX)),\(Int(o.minY)) \(Int(o.width))x\(Int(o.height)) artSync=\(artSync) snapshot=\(zm.tapSnapshot != nil) lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled) reduceMotion=\(UIAccessibility.isReduceMotionEnabled) screenMaxFPS=\(UIScreen.main.maximumFramesPerSecond) thermal=\(ProcessInfo.processInfo.thermalState.rawValue)")
        }
        // 315: every entry opens the jewel-case detail (the 313 crate-detail flow); an album that is playing opens with
        // its lid open (pausing closes it, resuming reopens it — discFollowsPlayback)
        zm.crateDetail = true
        zm.crateLidWanted = selectedCollection.map { c in nowPlayingCollection?.id == c.id && music.hasCurrentTrack && music.isPlaying } ?? false
        zm.rowOffset = zm.rowEntry && HandoffFix.on ? CaseRow.pendingOffset : 0   // 335
        CaseRow.pendingOffset = 0
        zm.openFromPress = zm.rowEntry && CaseRow.takePressLaunch()   // 343
        // 402: source-tile hide is armed in commitPresentedOpen in the same transaction as
        // presented = true (the frame the flight appears). Do not wait for FrameGate, and
        // do not key the hide on handoffImage / flightSync — a late arm left the in-place
        // sleeve visible under the flight (the visible double).
        demoToken += 1
        openToken += 1
        let token = openToken
        // Every native sheet uses the same prepare → present → animate frames.
        // `openAsSheet` warms the content before this shared presentation path.
        commitPresentedOpen(token: token)
    }

    /// Second half of `open()` — flips `presented` and starts the open animations.
    private func commitPresentedOpen(token: Int) {
        guard token == openToken, !presented, !closing else { return }
        if zm.sheetEntry {
            // 收藏 was excluded from the isolated sheet path: its `presented = true`
            // shared a frame with armPresentedOpen's no-animation wipe reset, so
            // fullScreenCover appeared instantly. Never branch by sheet origin here.
            closing = false
            if zm.searchSheetPresent {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
            armPresentedOpen()
            // A main-queue turn is not a display-frame boundary. Commit preparation
            // first, then enable the native cover-vertical presentation explicitly.
            FrameRamp.nextFrame {
                guard token == self.openToken, !self.presented, !self.closing, self.zm.sheetEntry else { return }
                var t = Transaction()
                t.disablesAnimations = false
                withTransaction(t) { self.presented = true }
                FrameRamp.nextFrame {
                    guard token == self.openToken, self.presented, !self.closing, self.zm.sheetEntry else { return }
                    self.beginOpenSprings(token: token)
                }
            }
            return
        }
        var present = Transaction(); present.disablesAnimations = true
        withTransaction(present) {
            presented = true
            closing = false
            // 402 / 384: hide the in-place sleeve in the same frame the flight appears.
            // Mini-bar and 收藏 sheets float over a live surface — never hide their source tile.
            if !zm.openFromMini, !zm.fromFavorites, !zm.sheetEntry, (zm.externalOrigin != nil || zm.rowEntry) {
                zm.extTileHideArmed = true
            }
        }
        finishPresentedOpen(token: token)
    }

    private func finishPresentedOpen(token: Int) {
        armPresentedOpen()
        beginOpenSprings(token: token)
    }

    /// State that must be in place before the cover slides, written while
    /// `presented` is still false for every native sheet so it cannot eat the slide.
    private func armPresentedOpen() {
        autoplay = true
        pull = 0
        flip = 0
        lyricsMode = false
        lyricsParked = false
        zm.mergeHold = false   // t356u
        motionStart = Date()
        // t187u：原片打开 = 整个网格同步缩到 0.95（f5→f9，≈0.13s，无逐格错峰），模糊在缩小之后才开始
        // t210u：打开时网格不再整体缩小、不再发涟漪
        // 一条主 spring 驱动封面缩放与背景模糊（同一进度，不再各跑一条曲线）；
        // 详情文字用带 delay 的从曲线错峰淡入，形成「先放大 → 再显内容」的节奏。
        landed = false
        var noAnim = Transaction(); noAnim.disablesAnimations = true
        withTransaction(noAnim) { wipe = 0 }
        // t149u：按本次格子 → 封套的距离决定弹簧时长（封面、网格缩放、模糊、抽唱片延迟共用）
        Motion.setFlight(start: flightStart, end: flightEnd)
    }

    private func beginOpenSprings(token: Int) {
        // t638u: the springs start on the next main-queue turn, after the frame that builds the detail page for
        // presented = true (backdrop capture + first AlbumDetailView pass, at times 100–250ms on device). Started in
        // the same turn, that stall ate most of the 0.24–0.30s open spring → the page seemed to "just appear".
        // The flight cover already sits exactly on the tile (zoom 0), so the one-frame wait is invisible.
        // t729u: the zoom spring is time-based — if the frames right after it starts are stalled (first detail build,
        // artwork decode, MusicKit work), the spring is already finished when the next frame draws and the page just
        // "appears". So the springs start only once the display link sees smooth frames again (the heavy frame(s) of
        // building the page are behind us); the flight cover already sits exactly on the tile, so the wait is invisible.
        FrameGate.whenSmooth(timeout: 0.35) { waited, reason in
            OpenLog.log("open gate: \(reason) after \(Int(waited * 1000))ms origin=\(origin == .zero ? "ZERO" : "ok") fromMini=\(zm.openFromMini)")
            guard token == openToken, presented, !closing else { OpenLog.log("open gate: SKIPPED (state changed)"); return }
            // 402: tile hide is already armed in commitPresentedOpen; this gate only starts the zoom spring.
            startOpenAnimations()
        }
    }

    private var openToken: Int { get { zm.openToken } nonmutating set { zm.openToken = newValue } }

    /// t747u guardrail: the zoom spring must actually run. A spring 0.30/0.97 is logically complete after ~0.35s; when its
    /// completion arrives within 0.15s the animation was dropped (reproduced on the real-album path in the simulator:
    /// completion after 20–45ms, 0 frames drawn → landed = true → the detail page just appeared). Then the flight is
    /// restarted once from the tile (zoom 0 → 1) instead of landing; the drop is logged so a regression is visible.
    private func runZoom(attempt: Int) {
        let t0 = CACurrentMediaTime()
        let fromPress = zm.openFromPress && attempt == 0   // 343: a press-release launch (a dropped-retry restarts plain)
        let token = openToken
        func driveZoom(_ noAnim: SwiftUI.Transaction) {
            ZoomDriver.run(curve: fromPress ? Motion.zoomEaseFromPress : Motion.zoomEase, duration: Motion.zoomOpenDuration) { p in   // 342: eased (was spring 0.30 / 0.97, settle 0.38); 343: press launch
                guard token == openToken, presented, !closing else { return false }
                withTransaction(noAnim) { zoom = p }
                return true
            } done: {
                guard token == openToken else { return }
                FlightCounter.end()
                if presented && !closing {
                    withTransaction(noAnim) { zoom = 1; landed = true }
                }
            }
        }
        // t747u: grid / 搜索 / 收藏 opens are frame-driven from the start (the same 0.30 / 0.97 spring, sampled per display
        // frame). In the simulator the SwiftUI spring for `zoom` was dropped on the first frame in up to 20/20 opens
        // (completion after 8–60ms, nothing drawn); the frame-driven flight cannot be dropped.
        if attempt == 0 && !zm.openFromMini && !reduceMotion {
            var noAnim = Transaction(); noAnim.disablesAnimations = true
            // 326: the sheet slides up on a native-feeling critically damped spring; the zoom keeps 0.30 / 0.97
            let sheet = zm.sheetEntry
            if sheet {
                // 338 (user t1138u / t1139u): the sheet slide is a SwiftUI spring on `zoom` (same curve: response 0.42,
                // critically damped) instead of the per-frame ZoomDriver. The driver wrote `zoom` into the shared model
                // every display frame → every view observing it re-ran its body each frame (36–76ms frames on the
                // phone near the top; a late frame makes the time-based curve jump ahead = the "speed-up", then the
                // landing hitch). Now `zoom` is written once and only the page's offset is interpolated. `landed`
                // still flips at the same 0.5s (the spring is ~99.5% there; it finishes on its own — no 4pt cut).
                withAnimation(.spring(response: 0.42, dampingFraction: 1.0)) { zoom = 1 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    guard token == openToken else { return }
                    FlightCounter.end()
                    if presented && !closing { withTransaction(noAnim) { landed = true } }
                }
                return
            }
            driveZoom(noAnim)
            return
        }
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : Motion.poolOpen,
                      completionCriteria: zm.openFromMini ? .removed : .logicallyComplete) {
            zoom = 1
        } completion: {
            let elapsed = CACurrentMediaTime() - t0
            if DetailReveal.log { print("[t251u] zoom complete → landed t=\(Date().timeIntervalSince1970)") }
            if OpenLog.trace { NSLog("%@", "[open] TMPDONE after \(Int(elapsed * 1000))ms zoom=\(zoom)") }
            guard token == openToken else { return }
            if !reduceMotion, elapsed < 0.15, attempt < 2, presented, !closing {
                NSLog("%@", "[open] ZOOM DROPPED after \(Int(elapsed * 1000))ms (attempt \(attempt)) → \(zm.openFromMini ? "restarting the spring" : "frame-driven flight")")
                var noAnim = Transaction(); noAnim.disablesAnimations = true
                withTransaction(noAnim) { zoom = 0 }
                if zm.openFromMini {
                    DispatchQueue.main.async {
                        guard token == openToken, presented, !closing else { return }
                        runZoom(attempt: attempt + 1)
                    }
                } else {
                    // the same spring (0.30 / 0.97), evaluated per display frame and written without animation — nothing
                    // can drop it; lands at the spring's settle time like the animated path
                    driveZoom(noAnim)   // 342 / 343
                }
                return
            }
            FlightCounter.end()
            if presented && !closing {
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) {
                    landed = true
                    if zm.openFromMini { zm.miniOwner = .detail }
                }
            }
        }
    }

    private func startOpenAnimations() {
        FlightCounter.begin(zm.openFromMini ? "zoom-mini" : "zoom")   // t729u (`--log-open` only)
        if OpenLog.trace { NSLog("%@", "[open] TMPSTART t=\(String(format: "%.3f", CACurrentMediaTime().truncatingRemainder(dividingBy: 1000)))") }
        // t290u: Cove.X push-away of the other tiles (not when opening from the mini player / reduce motion)
        if !zm.openFromMini && !zm.sheetEntry && !reduceMotion && zm.externalOrigin == nil {
            zm.pushAnchor = origin
            // 294: only tiles near the screen (the lazy grid's frame store also keeps tiles scrolled far away)
            let near = UIScreen.main.bounds.insetBy(dx: -200, dy: -400)
            zm.pushFrames = cellFrames.filter { $0.value.intersects(near) }
            PushLog.log("open", anchor: origin, frames: zm.pushFrames)
            if TilePushAway.pushOut {
                withAnimation(TilePushAway.open) { zm.pushAway = true }
                // t327u: Cove.X 0.38s easeOut fade restored (removed in t322u)
                withAnimation(TilePushAway.fade) { zm.pushOpacity = TilePushAway.outOpacity }
            }
        } else { zm.pushAnchor = nil }
        // 314: every entry — mini player pill + search button slide straight down together; top bar fades out
        // 337 (user t1132u): mini-bar sheet → the home page underneath stays exactly as it is (top bar, carousel title /
        // artist, no dim); only the bottom bar slides down and the sheet slides over it. Zoom entries keep their fades.
        if !zm.slideChrome, zm.homeKeep != zm.sheetEntry { zm.homeKeep = zm.sheetEntry }
        if zm.barOut != 1 {
            ZoomLog.log("OPEN → home chrome out (entry=\(zm.openFromMini ? "mini" : (zm.externalOrigin != nil ? "search/收藏/crate" : "grid")))")
            withAnimation(reduceMotion ? .easeOut(duration: 0.15) : Motion.poolOpen) { zm.barOut = 1 }
        }
        if DetailReveal.log { print("[t251u] zoom start t=\(Date().timeIntervalSince1970) fluidOpen=\(Motion.fluidOpen)") }
        runZoom(attempt: 0)
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : Motion.poolOpen.delay(Motion.backdropDelay)) {
            if !zm.sheetEntry { gridDim = 1 }   // 337 (t1132u): no home dim under the mini-bar sheet
        }
        // Detail copy fades in after the cover has started moving (reference frames 9–16).
        withAnimation(.easeInOut(duration: 7.0 / 30).delay(4.0 / 30)) {
            contentAlpha = 1
        }
    }

    private var closeQueued: Bool { get { zm.closeQueued } nonmutating set { zm.closeQueued = newValue } }
    private var lyricsClosePending: Bool { get { zm.lyricsClosePending } nonmutating set { zm.lyricsClosePending = newValue } }
    private var curveLabel: String? { get { zm.curveLabel } nonmutating set { zm.curveLabel = newValue } }
    /// 打开弹簧逻辑完成（已落定）→ 详情封套接手
    private var landed: Bool { get { zm.landed } nonmutating set { zm.landed = newValue } }
    /// 关闭飞行的目标格子（cellFrames 的 key），滚动时实时跟踪它的 frame
    private var gridFrame: CGRect { get { zm.gridFrame } nonmutating set { if zm.gridFrame != newValue { zm.gridFrame = newValue } } }
    private var scrollRequest: Int? { get { zm.scrollRequest } nonmutating set { zm.scrollRequest = newValue } }
    private var targetKey: Int? { get { zm.targetKey } nonmutating set { zm.targetKey = newValue } }

    /// 332: simulator-only measurement pass (see PerfRun)
    private func perfRun() async {
        let m = PerfMeter.shared
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        await wait(4)
        if ProcessInfo.processInfo.arguments.contains("--bar-probe2"), let c = music.collections.first {
            BarProbe.on = true
            zm.crateDetail = true; zm.rowEntry = true; zm.crateLidWanted = false
            zm.extPushFrames = [:]; zm.extPageList = music.collections
            NSLog("%@", "[bar334] open t=\(CACurrentMediaTime())")
            zm.homeRequest = HomeRequest(kind: .openAt(c, PerfRun.rowCover))
            await wait(1.5); NSLog("%@", "[bar334] close t=\(CACurrentMediaTime())"); close(); await wait(1.5)
            BarProbe.on = false; NSLog("%@", "[bar334] done"); PerfMeter.write(); return
        }
        if ProcessInfo.processInfo.arguments.contains("--bar-probe") {
            // 334: does the bottom bar (mini + search) actually move when barOut changes?
            PerfRun.shot("bar0"); withAnimation(Motion.poolOpen) { zm.barOut = 1 }
            await wait(0.08); PerfRun.shot("bar1"); await wait(0.6); PerfRun.shot("bar2")
            withAnimation(Motion.poolOpen) { zm.barOut = 0 }; await wait(0.6); PerfRun.shot("bar3")
            NSLog("%@", "[bar334] done"); PerfMeter.write(); return
        }
        if ProcessInfo.processInfo.arguments.contains("--mini-probe") {
            NSLog("%@", "[mini333] open from mini"); openNowPlaying()
            if PerfRun.shots { for k in 0..<12 { await wait(0.05); PerfRun.shot(String(format: "mini%02d", k)) }; await wait(1.4) } else { await wait(2.0) }
            NSLog("%@", "[mini333] close"); close()
            if PerfRun.shots { for k in 0..<8 { await wait(0.04); PerfRun.shot(String(format: "miniC%02d", k)) }; await wait(1.6) } else { await wait(2.0) }
            NSLog("%@", "[mini333] done"); return
        }
        if CascadeProbe.close {
            // 350 (t1244u/t1245u): CascadeView pulls + opens a case; close it once landed (sim recording check)
            for _ in 0..<200 where !presented { await wait(0.1) }
            await wait(2.0); NSLog("%@", "[casc350] close"); close()
            for k in 0..<24 { await wait(0.05); PerfRun.shot(String(format: "casc%02d", k)) }
            await wait(1.5)
            NSLog("%@", "[casc350] done"); return
        }
        if ProcessInfo.processInfo.arguments.contains("--flip-probe2"), let c = music.collections.first {
            // 350 (t1243u): the flip while the album is ALREADY playing — start playback first, then open (home row /
            // mini bar), open the lid if closed, tap (retract + flip). FlipProbe logs the rendered flip values.
            func st(_ s: String) { NSLog("%@", "[flip350] \(s) playing=\(music.isPlaying) demo=\(music.demoPlaying) pull=\(String(format: "%.2f", pull)) flip=\(flip) busy=\(flipBusy) mergeHold=\(zm.mergeHold)") }
            nowPlayingCollection = c; browseAutoplayID = nil
            await music.playCollection(c, shuffle: false)
            await wait(4); st("before open")
            let fromMini = ProcessInfo.processInfo.arguments.contains("--from-mini")
            if fromMini { openNowPlaying() } else {
                zm.crateDetail = true; zm.rowEntry = true; zm.crateLidWanted = false
                zm.extPushFrames = [:]; zm.extPageList = music.collections
                zm.homeRequest = HomeRequest(kind: .openAt(c, PerfRun.rowCover))
            }
            await wait(2.5); st("landed")
            if ProcessInfo.processInfo.arguments.contains("--paused") {
                await music.togglePlayback(); await wait(1.5); st("paused")
                if pull > 0.5 { animatePull(to: 0, pullAnim(false)); await wait(1.5) }
                st("tap (flip, paused)"); FlipProbe.on = true; toggleArtwork()
                for _ in 0..<8 { await wait(0.2); st("…") }
                FlipProbe.on = false; NSLog("%@", "[flip350] done"); return
            }
            if pull < 0.5 { st("tap (lid)"); toggleArtwork(); await wait(1.8) }
            st("tap (retract + flip)"); FlipProbe.on = true; toggleArtwork()
            for _ in 0..<12 { await wait(0.2); st("…") }
            FlipProbe.on = false; NSLog("%@", "[flip350] done"); return
        }
        if ProcessInfo.processInfo.arguments.contains("--flip-probe"), let c = music.collections.first {
            // 333: simulator check of the detail flip (lid open → tap → retract + flip); SleeveArtwork logs its flip values
            zm.crateDetail = true; zm.rowEntry = true; zm.crateLidWanted = false
            zm.extPushFrames = [:]; zm.extPageList = music.collections
            zm.homeRequest = HomeRequest(kind: .openAt(c, PerfRun.rowCover))
            await wait(2.5)
            NSLog("%@", "[flip333] tap 1 (lid)"); toggleArtwork(); await wait(1.8)
            NSLog("%@", "[flip333] tap 2 (retract + flip)"); FlipProbe.on = true; toggleArtwork(); await wait(2.5)
            NSLog("%@", "[flip333] tap 3 (flip back)"); toggleArtwork(); await wait(2.0)
            FlipProbe.on = false; NSLog("%@", "[flip333] done"); return
        }
        if ProcessInfo.processInfo.arguments.contains("--intro-probe") {
            await wait(1.0); NSLog("%@", "[intro335] probe: open/close after intro")
            PerfRun.rowTap?(); await wait(1.4); close(); await wait(1.6)
            zm.tab = .favorites; await wait(1.2); zm.tab = .library; await wait(1.5)
            NSLog("%@", "[intro335] done"); PerfMeter.write(); return
        }
        if HandoffProbe.on {
            // 335: automated carousel / 收藏 take-offs under every condition that can misalign the hand-off
            HandoffProbe.zm = zm
            let legacy = !HandoffFix.on
            func landedClose() async { close(); for _ in 0..<60 { await wait(0.05); if !presented { break } } }
            func tapRow(_ sc: String) async {
                HandoffProbe.scenario = (legacy ? "LEGACY " : "FIXED ") + sc
                PerfRun.rowTap?(); await wait(1.4)
                if !presented { HandoffProbe.log("\(HandoffProbe.scenario): tap did not open") }
                await landedClose(); await wait(0.9)
            }
            for k in 0..<4 { PerfRun.rowStep?(k == 0 ? 0 : 1); await wait(1.0); await tapRow("settled") }
            for t in [0.06, 0.12, 0.2, 0.28, 0.36, 0.46] {
                PerfRun.rowStep?(1); await wait(t); await tapRow("mid-snap \(Int(t * 1000))ms")
            }
            PerfRun.rowStep?(-3); await wait(1.0)
            for t in [0.08, 0.2, 0.35] {
                PerfRun.rowStep?(-1); await wait(t); await tapRow("mid-snap-back \(Int(t * 1000))ms")
                PerfRun.rowStep?(2); await wait(1.0)
            }
            for d in [0.05, 0.15, 0.3, 0.5] {   // tap during the landing kick
                PerfRun.rowTap?(); await wait(1.4); close()
                for _ in 0..<60 { await wait(0.02); if !presented { break } }
                await wait(d)
                HandoffProbe.scenario = (legacy ? "LEGACY " : "FIXED ") + "after-land \(Int(d * 1000))ms"
                PerfRun.rowTap?(); await wait(1.4); await landedClose(); await wait(0.9)
            }
            for k in 0..<3 {   // cold memory caches: the cell keeps its bitmap, the 960 px flight key is gone
                ArtworkCache.shared.purgeMemoryForProbe()
                PerfRun.rowStep?(1); await wait(1.0); await tapRow("purged-cache #\(k)")
            }
            HandoffProbe.forceNoSync = true
            for k in 0..<3 { PerfRun.rowStep?(1); await wait(1.0); await tapRow("no-sync (snapshot path) #\(k)") }
            HandoffProbe.forceNoSync = false
            zm.tab = .favorites; await wait(1.4)
            for j in 0..<6 {
                HandoffProbe.scenario = (legacy ? "LEGACY " : "FIXED ") + "收藏 #\(j)"
                if j >= 3 { ArtworkCache.shared.purgeMemoryForProbe() }
                PerfRun.favOpen?(j); await wait(1.4); await landedClose(); await wait(0.9)
            }
            HandoffProbe.write(); return
        }
        m.start("idle-home"); await wait(1.0); m.stop()
        for i in 0..<4 {
            m.start("carousel-snap#\(i)"); PerfRun.rowStep?(1); await wait(0.9); m.stop()
        }
        PerfRun.rowStep?(-4); await wait(1.2)
        for i in 0..<4 {
            guard music.collections.indices.contains(i) else { break }
            PerfRun.rowStep?(i == 0 ? 0 : 1); await wait(1.0)
            let c = music.collections[i]
            zm.crateDetail = true; zm.rowEntry = true; zm.crateLidWanted = false
            zm.extPushFrames = [:]; zm.extPageList = music.collections
            m.start("open#\(i)")
            zm.homeRequest = HomeRequest(kind: .openAt(c, PerfRun.rowCover))
            if i == 0 && PerfRun.shots { for k in 0..<4 { await wait(0.1); PerfRun.shot("open\(k)") }; await wait(0.9) } else { await wait(1.3) }
            m.stop()
            m.start("detail-rest#\(i)"); await wait(1.5); m.stop()
            m.start("close#\(i)"); close()
            if i == 0 && PerfRun.shots { for k in 0..<4 { await wait(0.12); PerfRun.shot("close\(k)") }; await wait(1.12) } else { await wait(1.6) }
            m.stop()
            await wait(0.6)
        }
        m.start("tab-reveal"); zm.tab = .favorites; await wait(1.4); m.stop()
        for j in 0..<3 {
            m.start("fav-open#\(j)"); PerfRun.favOpen?(j); await wait(1.3); m.stop()
            m.start("fav-rest#\(j)"); await wait(1.0); m.stop()
            m.start("fav-close#\(j)"); close()
            if j == 0 && PerfRun.shots {
                for k in 0..<5 { await wait(0.05); PerfRun.shot("favclose\(k)") }
                await wait(1.3)
            } else { await wait(1.6) }
            m.stop(); await wait(0.6)
        }
        if let w = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first {
            func all(_ v: UIView) -> [UIScrollView] { ((v as? UIScrollView).map { [$0] } ?? []) + v.subviews.flatMap(all) }
            if let sv = all(w).filter({ $0.contentSize.height > $0.bounds.height + 200 && !$0.isHidden }).max(by: { $0.contentSize.height < $1.contentSize.height }) {
                m.start("favorites-scroll")
                let t0 = CACurrentMediaTime(), top = sv.contentOffset.y, span = min(2400, sv.contentSize.height - sv.bounds.height)
                while CACurrentMediaTime() - t0 < 2.0 {
                    let k = (CACurrentMediaTime() - t0) / 2.0
                    sv.contentOffset.y = top + span * CGFloat(k)
                    try? await Task.sleep(for: .milliseconds(8))
                }
                m.stop()
                sv.contentOffset.y = top
            } else { NSLog("%@", "[perf332] no favorites scroll view") }
        }
        await wait(0.8)
        m.start("tab-back"); zm.tab = .library; await wait(1.0); m.stop()
        PerfMeter.write()
    }

    private func hideDetailFromHome(_ c: MusicCollection) {
        guard presented, !closing, !closeQueued, zm.pendingHomeHide == nil,
              selectedCollection?.id == c.id else { return }
        zm.pendingHomeHide = c
        autoplay = false
        demoToken += 1
        music.pausePlayback()
        close(haptic: true, reason: .button)
    }

    /// Called after the CD has retracted, before the detail starts revealing home.
    private func applyPendingHomeHide() {
        guard let c = zm.pendingHomeHide else { return }
        let hidesPlayback = hidesCurrentPlayback(c)
        music.hideFromHome(c)
        if hidesPlayback {
            music.discardPlaybackForHiddenHome()
            nowPlayingCollection = nil
            browseAutoplayID = nil
        }
        zm.searchOpenedID = nil
        zm.inlineSearch = false
        zm.tab = .library
        zm.pendingHomeHide = nil
    }

    /// A hide only clears the bottom player when it belongs to the hidden album.
    /// Do not stop an unrelated album the user is listening to while browsing.
    private func hidesCurrentPlayback(_ c: MusicCollection) -> Bool {
        guard music.hasCurrentTrack else { return false }
        if nowPlayingCollection?.id == c.id { return true }
        guard music.currentAlbumTitle.caseInsensitiveCompare(c.title) == .orderedSame else { return false }
        return music.currentArtist.isEmpty
            || music.currentArtist.caseInsensitiveCompare(c.artist) == .orderedSame
    }

    private func close() {
        close(haptic: true, reason: .button)
    }
    private func closeFromGesture() {
        // All bottom-up details reuse the controlled cover-vertical close.
        if lyricsMode || flip >= 90 {
            closeLyricsDirectly(haptic: true, reason: .gesture)
            return
        }
        guard zm.sheetEntry else { return }
        close(haptic: true, reason: .gesture)
    }

    /// The explicit close button on the lyrics side skips the cosmetic unpark / flip-back sequence.
    /// `beginCloseFlight` already snaps the flight artwork to its front-facing geometry before shrinking it away.
    private func closeLyricsDirectly(haptic: Bool, reason: DetailCloseReason = .button) {
        guard presented && !closing && !closeQueued else { return }
        guard lyricsMode || flip >= 90 else {
            close(haptic: haptic, reason: reason)
            return
        }
        zm.pendingCloseReason = reason
        if haptic { OpenHaptic.fire() }
        ZoomLog.log("CLOSE lyrics direct → shrink without flip back")
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) {
            lyricsClosePending = false
            flipBusy = false
            lyricsMode = false
            lyricsParked = false
            flip = 0
            pull = 0
            zm.mergeHold = false
        }
        beginCloseFlight()
    }

    /// Lyrics mode: unpark + straighten (back still facing), then flip to the front, then lid close if needed, then shrink.
    /// Does not snap the park off, skip the flip, or start the flight until that sequence has settled.
    private func close(haptic: Bool, reason: DetailCloseReason) {
        guard presented && !closing && !closeQueued else { return }
        zm.pendingCloseReason = reason
        if lyricsMode || flip >= 90 {
            // A cover-tap return may already be running — request shrink when that sequence finishes.
            if flipBusy {
                if !lyricsClosePending {
                    if haptic { OpenHaptic.fire() }
                    lyricsClosePending = true
                }
                return
            }
            if lyricsClosePending { return }
            prepareLyricsThenClose(haptic: haptic)
            return
        }
        if lyricsClosePending { return }
        // 337 (t1124u): close haptic — same generator / style as the open (OpenHaptic, medium impact). Every close path
        // (collapse button, swipe-down / sheet pull-down, edge swipe; every entry) funnels through here once; the guard
        // above (closing / closeQueued / lyricsClosePending / flipBusy) keeps a second tap or gesture from firing it again.
        if haptic { OpenHaptic.fire() }
        // 395: 收藏 is already a sheet, same as the mini-bar. Never pass
        // canShrinkToOrigin, or 收起 would demote the cover and shrink it
        // back onto the tapped CD. Close is only the native cover-vertical
        // slide; the extracted case stays at its pulled size and position.
        let closeStyle = DetailCloseRouting.style(reason: reason, paged: zm.detailPaged, alreadySheet: zm.sheetEntry)
        // Home / 搜索 zoom pages can still shrink. A sheet (mini-bar or 收藏)
        // never hits this branch.
        if closeStyle == .shrink && zm.sheetEntry {
            demoteSheetForShrink()
        }
        if closeStyle == .slide && !zm.sheetEntry {
            // Reuse the mini-bar sheet dismiss (fullScreenCover cover-vertical via
            // beginCloseFlight). Do not run a separate overlay-offset animation.
            promoteToSheetThenClose()
            return
        }
        // 唱片抽出时先收回封套（不旋转、不翻面、不停止播放），收好后再开始缩回网格，
        // 保证飞行封面起点与静止封套完全重合。合盘期间详情按钮和文字保持可见；缩回开始时才淡出。
        if pull > 0.01 && flip < 90 && !reduceMotion && (!zm.sheetEntry || zm.pendingHomeHide != nil) {
            closeQueued = true
            autoplay = false
            demoToken += 1
            // 318: the lid closes (and the case untilts) first, then the shrink starts the moment it lands — chained on
            // the lid animation's own completion. 315–317 waited Motion.retract (0.44 s) while the jewel-case lid takes
            // openDuration × closeScale (1.1 s), so the zoom cut in mid-close and snapped from tilted to flat.
            animatePull(to: 0, pullAnim(false)) {
                guard presented && !closing else { closeQueued = false; return }
                beginCloseFlight()
            }
            return
        }
        beginCloseFlight()
    }

    // MARK: - t131u 封面横滑切专辑

    /// 首页网格顺序里的所有格子 key：演示 = 1…N；Apple Music = 1000 + i
    private var pageKeys: Range<Int> {
        music.collections.isEmpty ? 1..<(AlbumData.coverCount + 1) : 1000..<(1000 + music.collections.count)
    }
    private var currentPageKey: Int {
        if let targetKey { return targetKey }
        if let c = selectedCollection, let i = music.collections.firstIndex(where: { $0.id == c.id }) { return 1000 + i }
        return selectedIndex
    }
    private func pageNeighbor(_ dir: Int) -> Int? {
        let keys = pageKeys
        let key = currentPageKey
        let neighbor = key + dir
        return keys.contains(key) && keys.contains(neighbor) ? neighbor : nil
    }
    /// t341u: the playing album (home's now-playing collection) and its page offset from the page on screen
    private func playingPage() -> (collection: MusicCollection, offset: Int?)? {
        guard let c = resolvedPlayingCollection else { return nil }
        if let list = zm.extPageList {
            guard let here = list.firstIndex(where: { $0.id == selectedCollection?.id }),
                  let there = list.firstIndex(where: { $0.id == c.id }) else { return (c, nil) }
            return (c, there - here)
        }
        let keys = pageKeys
        let here = currentPageKey
        guard keys.contains(here), let i = music.collections.firstIndex(where: { $0.id == c.id }) else { return (c, nil) }
        return (c, 1000 + i - here)
    }
    /// 开始横滑：唱片先收回封套
    private func swipeBegan() {
        albumSwipeInFlight = true
        pendingSwipeAutoplayAlbumID = nil
        demoToken += 1          // 取消尚未执行的自动抽出
        flipBusy = false
        // t185u：识别到横滑时不再收回唱片（那会让封套 + 唱片抖一下）；整组跟手平移，换专辑后才应用新专辑的唱片状态
    }
    /// 换到相邻专辑：只换展示内容，不动播放
    /// t517u: neighbour in the 收藏 list (only when the detail was opened from 收藏)
    private func extNeighbor(_ dir: Int) -> MusicCollection? {
        guard let list = zm.extPageList, let i = list.firstIndex(where: { $0.id == selectedCollection?.id }) else { return nil }
        return list.indices.contains(i + dir) ? list[i + dir] : nil
    }
    private func pageAlbum(_ dir: Int) {
        let extC: MusicCollection? = zm.extPageList != nil ? extNeighbor(dir) : nil
        if extC != nil || pageNeighbor(dir) != nil { zm.detailPaged = true }
        if zm.extPageList != nil && extC == nil { return }
        guard let key = extC != nil ? 1000 : pageNeighbor(dir) else { return }
        let targetCollection = extC ?? (key >= 1000 ? music.collections[key - 1000] : nil)
        let arrivesPulled = shouldShowPulledDisc(for: targetCollection)
        detailPageLoadGeneration &+= 1
        let generation = detailPageLoadGeneration
        trackRowsSettledGeneration = -1
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) {
            albumSwipeInFlight = true
            pendingSwipeAutoplayAlbumID = nil
            zm.miniArtwork = nil
            pull = arrivesPulled ? 1 : 0
            if zm.crateDetail {
                zm.lidSettled = arrivesPulled
                zm.crateLidWanted = arrivesPulled
            }
            flip = 0
            lyricsMode = false
            lyricsParked = false
            zm.mergeHold = false   // t356u
            targetKey = extC != nil ? nil : key
            if key >= 1000 {
                let c = targetCollection!
                selectedCollection = c
                if extC != nil, let f = zm.extPushFrames[c.id] { zm.externalOrigin = f; origin = f }   // close flies back to this 收藏 tile
                // t330u: a prefetched neighbour renders its full tracklist at once (no loading state)
                let group = zm.homeSingleGroups[c.id]
                let cached = group.map { $0.cached() } ?? TrackPrefetch.shared.cached(c)
                collectionSongs = cached
                TrackPrefetch.shared.pageChanged(prefetched: cached != nil)
                Task {
                    await loadPagedCollection(c, cached: cached, generation: generation,
                                              loadVersions: group.map { group in { (try? await group.load()) ?? [] } })
                }
            } else {
                selectedIndex = key
                selectedCollection = nil
                collectionSongs = nil
            }
            if extC == nil, let f = cellFrames[key] { origin = f }
            // t222u：不再滚动首页网格去找格子；关闭时格子可见就飞回它，否则飞回 mini player
        }
        prefetchNeighbours()
    }

    private var autoplayControlsPending: Bool {
        if swipePlaybackControlsPending { return true }
        guard let pending = zm.coverPlaybackPending, pending.albumID == selectedCollection?.id,
              presented, !closing, !closeQueued else { return false }
        return music.isCurrentPlaybackRequest(pending.request)
    }

    private func finishCoverPlayback(_ request: Int) {
        if zm.coverPlaybackPending?.request == request { zm.coverPlaybackPending = nil }
    }

    private var swipePlaybackControlsPending: Bool {
        guard let pending = swipePlaybackPending else { return false }
        return pending.generation == detailPageLoadGeneration
            && music.isCurrentPlaybackRequest(pending.request)
            && music.playFirstTrackOnAlbumSwipe && presented && !closing && !closeQueued
    }

    private func loadPagedCollection(_ c: MusicCollection, cached: [Song]?, generation: Int,
                                     loadVersions: (() async -> [Song])? = nil) async {
        func isCurrentPage() -> Bool {
            !Task.isCancelled && generation == detailPageLoadGeneration
                && presented && !closing && !closeQueued && selectedCollection?.id == c.id
        }
        guard isCurrentPage() else { return }
        let request = music.playFirstTrackOnAlbumSwipe || shouldAutoplay(c, browsing: true)
            ? music.reservePlaybackRequest() : nil
        defer { if let request { music.releasePlaybackRequest(request) } }
        if let request, music.playFirstTrackOnAlbumSwipe {
            swipePlaybackPending = (generation, request)
        }
        defer {
            // An obsolete page finishing must never unlock a newer request.
            if swipePlaybackPending?.generation == generation,
               swipePlaybackPending?.request == request {
                swipePlaybackPending = nil
            }
        }
        let songs: [Song]
        if let cached { songs = cached }
        else if let loadVersions { songs = await loadVersions() }
        else { songs = await TrackPrefetch.shared.quick(c) }
        guard isCurrentPage() else { return }
        if cached == nil {
            collectionSongs = songs
            TrackPrefetch.shared.tracksShown()
            if loadVersions == nil { upgradeToCatalogTracks(c, shown: songs) }
        }
        guard let request, music.isCurrentPlaybackRequest(request),
              (music.playFirstTrackOnAlbumSwipe || shouldAutoplay(c, browsing: true)),
              let first = songs.first(where: { $0.playParameters != nil }) else { return }
        zm.playbackStarting += 1
        defer { zm.playbackStarting -= 1 }
        // Do not replace the queue until the page has settled. The player handles
        // an older preparation internally so its handoff cannot drop this request.
        while albumSwipeInFlight || trackRowsSettledGeneration != generation {
            do { try await Task.sleep(for: .milliseconds(50)) }
            catch { return }
            guard isCurrentPage() else { return }
        }
        guard isCurrentPage(),
              music.playFirstTrackOnAlbumSwipe || shouldAutoplay(c, browsing: true) else { return }
        let opensDisc = music.playFirstTrackOnAlbumSwipe
        let started = await music.playWhenReady(first, in: songs, fromCatalog: c.isCatalog, collection: c,
                                                request: request,
                                                isStillDesired: {
            isCurrentPage() && !self.albumSwipeInFlight && self.trackRowsSettledGeneration == generation
        })
        guard started, music.isCurrentPlaybackRequest(request) else { return }
        nowPlayingCollection = c
        browseAutoplayID = opensDisc ? nil : c.id
        // MusicKit acceptance can precede the published song/playing snapshot.
        // Like explicit cover play, start the full lid animation after acceptance;
        // gating it on that snapshot loses the request while the crate stays held shut.
        guard isCurrentPage(), opensDisc else { return }
        pendingSwipeAutoplayAlbumID = c.id
        finishSwipeAutoplayIfReady()
    }

    /// t283u: library tracks show immediately; the full catalog tracklist replaces them when it arrives
    /// (only if it is longer and the same album is still open). Failures keep the library tracks.
    private func upgradeToCatalogTracks(_ c: MusicCollection, shown: [Song]) {
        guard case .album(_, catalog: false) = c, !DemoLibrary.isDemo(c) else { return }
        Task {
            guard let full = await TrackPrefetch.shared.completedCatalog(c, shown: shown),
                  full.map(\.id) != shown.map(\.id),
                  selectedCollection?.id == c.id, collectionSongs?.count == shown.count else { return }
            // t353u: don't swap the rows (new IDs) while the swipe slide-in is still running
            let wait = TrackPrefetch.shared.rowsAnimatingFor()
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard selectedCollection?.id == c.id, collectionSongs?.count == shown.count else { return }
            // t374u: swap with animations disabled → rows (new IDs) just replace in place, nothing re-animates
            var quiet = Transaction(); quiet.disablesAnimations = true
            withTransaction(quiet) { collectionSongs = full }
        }
    }

    /// t214u：从「相似专辑」换到任意专辑（可以不在首页里）：与 pageAlbum 相同的换专辑 + 自动播第一首。
    /// 若该专辑在首页里 → 关闭时飞回它的格子；不在 → 关闭时飞回上一次的格子位置。
    /// 294 / 298: 自动播放下一张专辑 — playback moved into the next album: the mini player / now-playing follows, and a
    /// detail page showing the album that just ended swaps in place (CD tucks in, crossfade to the new album, CD comes
    /// out), no zoom; targetKey / origin move to the new album's tile so a later close lands there.
    /// 298 cause: the follow was skipped outright when the page was on lyrics (flip ≥ 90) or a flip was running, and
    /// never retried; the fallback end-of-queue path never bumped the token at all.
    private func followAutoAdvance(_ why: String) {
        let token = music.autoAdvanceToken
        guard token != zm.autoFollowDone, let to = music.autoAdvanceTo else { return }
        let from = music.autoAdvanceFrom
        // Keep the ended album before updating now-playing. A library page and
        // its catalog queue can identify the same album with different IDs.
        if zm.autoFollowSourceToken != token {
            let carriedSource = selectedCollection.flatMap { shown in
                zm.autoFollowSource.flatMap { AppleMusicStore.sameItem(shown, $0) ? $0 : nil }
            }
            zm.autoFollowSource = carriedSource ?? music.autoAdvanceFromCollection
                ?? nowPlayingCollection.flatMap { $0.id == from ? $0 : nil }
            zm.autoFollowSourceToken = token
            zm.autoFollowScheduledToken = nil
            zm.autoFollowTarget = to
        }
        func isEndedPage() -> Bool {
            guard let shown = selectedCollection else { return false }
            return shown.id == from
                || zm.autoFollowSource.map { AppleMusicStore.sameItem(shown, $0) } == true
                || music.autoAdvanceFromCollection.map { AppleMusicStore.sameItem(shown, $0) } == true
        }
        func finish() {
            zm.autoFollowDone = token
            zm.autoFollowScheduledToken = nil
            zm.autoFollowSource = nil
        }
        // 303: playback HAS moved to `to` — always point nowPlaying at it. It used to update only when nowPlaying was
        // exactly `from`; with the album known under another id (library / catalog copy) it stayed on the old album,
        // and the detail page's swipe (playingPage → nowPlayingCollection) slid back to the album that just ended.
        if nowPlayingCollection?.id != to.id {
            ZoomLog.log("AUTONEXT nowPlaying \(nowPlayingCollection?.title ?? "nil") [\(nowPlayingCollection?.id ?? "-")] → \(to.title) [\(to.id)] (from=\(from ?? "nil"))")
            nowPlayingCollection = to; browseAutoplayID = nil
        }
        guard presented else { finish(); return }
        if selectedCollection?.id == to.id { finish(); return }
        guard isEndedPage() else {
            ZoomLog.log("AUTONEXT detail not following (\(why)): shown=\(selectedCollection?.title ?? "nil") ≠ ended album")
            finish(); return
        }
        guard !closing, !closeQueued, landed, !flipBusy, !albumSwipeInFlight, scenePhase == .active else {
            ZoomLog.log("AUTONEXT detail follow pending (\(why)): landed=\(landed) closing=\(closing) flipBusy=\(flipBusy) phase=\(scenePhase)")
            return
        }
        let lyrics = flip >= 90
        if why == "foreground" {
            ZoomLog.log("AUTONEXT detail foreground sync → \(to.title)")
            zm.autoFollowScheduledToken = nil
            if lyrics {
                followAutoAdvanceInLyrics(to: to)
            } else {
                jumpToAlbum(to)
                ensureDiscOutIfPlaying(after: 0)
            }
            if selectedCollection?.id == to.id { finish() }
            return
        }
        guard zm.autoFollowScheduledToken != token else { return }
        zm.autoFollowScheduledToken = token
        ZoomLog.log("AUTONEXT detail follows → \(to.title) (\(why), lyrics=\(flip >= 90))")
        // 298: the page change itself is the album-swipe animation (detail returnToPlaying → commitJump: cover and
        // rows slide like a swipe to the next album); fallback = the old in-place swap
        if lyrics {
            // t627u: the player has already moved into the next album. Keep the flipped lyrics surface mounted and
            // replace its backing tracks so LyricsPanel follows the new current song instead of returning to the list.
            followAutoAdvanceInLyrics(to: to)
            if selectedCollection?.id == to.id { finish() }
            return
        }
        // The short auto-advance spring bypasses the frame-driven lid. Setting
        // pull cancels any previous ramp, so start its feedback after the write.
        let closingLid = zm.crateDetail && !reduceMotion && pull > 0.01
        withAnimation(.spring(duration: Lyrics.merge, bounce: 0)) { pull = 0 }
        if closingLid { zm.caseHaptics.play(.closing, duration: Lyrics.merge) }
        DispatchQueue.main.asyncAfter(deadline: .now() + Lyrics.merge) {
            guard music.autoAdvanceToken == token, zm.autoFollowScheduledToken == token else { return }
            guard presented else { finish(); return }
            guard !closing, !closeQueued, landed, !flipBusy,
                  !albumSwipeInFlight, scenePhase == .active else {
                zm.autoFollowScheduledToken = nil
                return
            }
            if selectedCollection?.id == to.id { finish(); return }
            guard isEndedPage() else { finish(); return }
            albumSwipeInFlight = true
            zm.autoFollowTick &+= 1
            ensureDiscOutIfPlaying(after: 0.7)
        }
    }

    private func followAutoAdvanceInLyrics(to c: MusicCollection) {
        ZoomLog.log("AUTONEXT lyrics keep open → \(c.title)")
        jumpToAlbum(c, keepingLyrics: true)
    }

    private func jumpToAlbum(_ c: MusicCollection, keepingLyrics: Bool = false) {
        let request = shouldAutoplay(c, browsing: true) ? music.reservePlaybackRequest() : nil
        detailPageLoadGeneration &+= 1
        let generation = detailPageLoadGeneration
        let group = zm.homeSingleGroups[c.id]
        let cached = group.map { $0.cached() } ?? TrackPrefetch.shared.cached(c)
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) {
            zm.miniArtwork = nil
            pull = 0
            if !keepingLyrics {
                flip = 0
                lyricsMode = false
                lyricsParked = false
                zm.mergeHold = false   // t356u
            }
            let i = music.collections.firstIndex { $0.id == c.id }
            if let i {
                targetKey = 1000 + i
                if let f = cellFrames[1000 + i] { origin = f }
            }
            selectedCollection = c
            collectionSongs = cached
        }
        TrackPrefetch.shared.pageChanged(prefetched: collectionSongs != nil)
        prefetchNeighbours()
        Task {
            defer { if let request { music.releasePlaybackRequest(request) } }
            var songs: [Song]
            if let cached { songs = cached }
            else if let group { songs = (try? await group.load()) ?? [] }
            else { songs = await TrackPrefetch.shared.quick(c) }
            // 300: a shared prefetch task that got cancelled (window moved on) hands back [] → the page showed no
            // tracklist. Fetch again directly a couple of times before giving up.
            var tries = 0
            while group == nil && songs.isEmpty && tries < 3 && selectedCollection?.id == c.id {
                tries += 1
                try? await Task.sleep(nanoseconds: 400_000_000)
                songs = (try? await c.songs()) ?? []
                if songs.isEmpty, let fuller = await c.catalogSongs(librarySongs: []) { songs = fuller }
            }
            ZoomLog.log("ROWS jumpToAlbum loaded \(c.title): \(songs.count) songs cached=\(cached != nil) retries=\(tries) current=\(selectedCollection?.id == c.id)")
            guard generation == detailPageLoadGeneration, selectedCollection?.id == c.id else { return }
            if cached == nil || collectionSongs?.isEmpty != false {
                collectionSongs = songs
                TrackPrefetch.shared.tracksShown()
                if group == nil { upgradeToCatalogTracks(c, shown: songs) }
            }
            if let request, music.isCurrentPlaybackRequest(request), shouldAutoplay(c, browsing: true),
               let first = songs.first(where: { $0.playParameters != nil }) {
                guard await music.play(first, in: songs, fromCatalog: c.isCatalog, collection: c, request: request),
                      music.isCurrentPlaybackRequest(request) else { return }
                nowPlayingCollection = c
                browseAutoplayID = c.id
            }
        }
    }
    /// Only an explicit tap on another home cover may replace a playing queue.
    /// Browsing inside detail preserves paused queues as well.
    private func shouldAutoplay(_ c: MusicCollection, browsing: Bool = false, homeCoverTap: Bool = false) -> Bool {
        if music.isPlaying && !homeCoverTap { return false }
        if browsing && music.hasCurrentTrack { return false }
        if music.hasCurrentTrack || music.isPlaying, nowPlayingCollection?.id == c.id { return false }
        return true
    }
    /// Keep the mini disc on the same source as the visible case, including
    /// when an official replacement arrives partway through a browsing session.
    private func miniHomeCoverURL(for query: OfficialCoverQuery?) -> URL? {
        guard homeCrateSnapshotReady, let query, !music.isPlaying else { return nil }
        let selected = homeTimelineMiniContent == nil ? idleHomeAlbum : homeTimelineMiniSnapshot?.collection
        guard let selected, case .album = selected, selected.id == query.id else { return nil }
        return HomeCrateCoverSession.shared.appleURL(for: selected, sessionID: homeCrateCoverSessionID)
    }

    /// t226u：mini player 封面 = 正在播放专辑在格子 / 详情里用的同一张图；歌单里的歌 → 该歌自己的专辑
    private var miniCover: (Artwork?, OfficialCoverQuery?) {
        if let content = homeTimelineMiniContent {
            return (content.artwork, content.official)
        }
        if Self.debugMiniOfficialArg {   // t364u
            return (nil, OfficialCoverQuery(id: "mini-official-fixture", title: "Fixture", artist: "Fixture"))
        }
        // The saved song owns the resume position, but its artwork can be
        // absent or belong to a different release. Show the selected CD.
        if let album = idleHomeAlbum, case .album = album {
            return (album.artwork, album.officialQuery)
        }
        guard miniUsesCurrentTrack else {
            if let bookmark = resumablePlayback {
                let collection = bookmark.context.collection
                if case .album = collection {
                    return (collection.artwork ?? bookmark.song?.artwork, collection.officialQuery)
                }
                return (bookmark.song?.artwork, nil)
            }
            // 417: the disc must follow the same focused album as the bar text (414) until play starts.
            guard let c = suggestedCollection else { return (nil, nil) }
            return (c.artwork, c.officialQuery)
        }
        let album = music.currentAlbumTitle
        if let c = resolvedPlayingCollection, case .album = c {
            return (c.artwork ?? music.currentArtwork, c.officialQuery)
        }
        guard !album.isEmpty else { return (music.currentArtwork, nil) }
        return (music.currentArtwork, OfficialCoverQuery(id: "track-album:\(album)|\(music.currentArtist)",
                                                         title: album, artist: music.currentArtist))
    }
    /// t222u：格子是否在首页可见区域内（顶栏之下、mini player 之上，至少大半可见）
    private func tileVisible(_ f: CGRect) -> Bool {
        let screen = UIScreen.main.bounds
        let top: CGFloat = 100
        let bottom: CGFloat = zm.miniDiscFrame == .zero ? screen.height - 98 : zm.miniDiscFrame.minY - 12   // t631u: fallback +8 (48pt mini)
        return f.midY > top && f.midY < bottom && f.minX >= -1 && f.maxX <= screen.width + 1
    }
    /// Follow the order used by extNeighbor/pageNeighbor, including filtered and saved albums.
    private func detailPageWindow() -> [MusicCollection] {
        guard let current = selectedCollection else { return [] }
        let items = zm.extPageList ?? music.collections
        let index = zm.extPageList == nil ? currentPageKey - 1000 : items.firstIndex { $0.id == current.id }
        guard let index, items.indices.contains(index) else { return [current] }
        return [current] + [-1, 1, -2, 2].compactMap { offset in
            let i = index + offset
            return items.indices.contains(i) ? items[i] : nil
        }
    }

    private func prefetchNeighbours() {
        detailArtworkWarmup?.cancel()
        let window = detailPageWindow()
        localDetailCovers = Array(Set(window.dropFirst().compactMap { $0.artwork }.filter {
            $0.url(width: 1, height: 1)?.scheme?.lowercased() == "musickit"
        }))
        guard !window.isEmpty else { return }
        // Keep the focused page's in-flight read, but let firstSongs/quick own a cold read.
        TrackPrefetch.shared.prefetch(window, focusedID: window.first?.id)
        let pixels = ArtworkFill.pixels(side: ArtworkFill.detailSide, scale: displayScale)
        detailArtworkWarmup = Task {
            await ArtworkCache.shared.warmDetailArtwork(window, pixelSize: pixels)
        }
    }
    /// t424u: pull the disc out only when the album on screen is the one already started (nowPlaying + a loaded queue).
    private var shouldExpandDiscAfterSwipe: Bool {
        shouldShowPulledDisc(for: selectedCollection)
    }

    /// The target page's CD state is resolved before the pager swaps, so the incoming page does not need a second move.
    private func shouldShowPulledDisc(for collection: MusicCollection?) -> Bool {
        if let collection {
            return nowPlayingCollection?.id == collection.id
                && music.hasCurrentTrack
                && music.isPlaying
                && browseAutoplayID != collection.id
        }
        return music.hasCurrentTrack || music.demoPlaying
    }

    /// Confirm pauses after 350 ms to filter buffering. At a natural end, keep the
    /// lid open until the visible disc has finished spinning down.
    private func discFollowsPlayback(_ playing: Bool, coast: TimeInterval = 0) {
        zm.discPlaybackGeneration &+= 1
        func eligible() -> Bool {
            guard presented, landed, !closing, !closeQueued, !flipBusy, flip < 90, !zm.mergeHold, !reduceMotion,
                  let c = selectedCollection, nowPlayingCollection?.id == c.id, music.hasCurrentTrack else { return false }
            return true
        }
        if playing {
            guard eligible(), pull < 1, !crateHold else { return }   // 313: crate lid only opens on request
            openLid(pullAnim(true))
        } else {
            let token = openToken, generation = zm.discPlaybackGeneration
            let albumID = selectedCollection?.id
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(max(0.35, coast)))
                @MainActor func retractIfStillPaused() {
                    guard generation == zm.discPlaybackGeneration, token == openToken, albumID == selectedCollection?.id,
                          !music.isPlaying, !music.isPreparing, zm.playbackStarting == 0,
                          eligible(), pull > 0 else { return }
                    animatePull(to: 0, pullAnim(false))
                }
                // A stopped sample during buffering must never reverse a moving
                // lid. After the last frame, reconcile a real pause on this page.
                if FrameRamp.join(.lid, target: 1, { finished in
                    if finished { FrameRamp.nextFrame { retractIfStillPaused() } }
                }) { return }
                retractIfStillPaused()
            }
        }
    }

    /// t738u: the album on screen is playing → the disc must be out (idempotent; skipped during a flip / lyrics / close)
    private func ensureDiscOutIfPlaying(after delay: Double) {
        Task { @MainActor in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard presented, landed, !closing, !flipBusy, flip < 90, !zm.mergeHold, !reduceMotion, pull < 1,
                  shouldExpandDiscAfterSwipe, !crateHold else { return }
            openLid(pullAnim(true))
        }
    }

    /// t424u: explicit play on the album currently shown → expand the disc (same pull spring as swipeSettled).
    private func expandDiscIfCurrent(_ c: MusicCollection) {
        if zm.crateDetail, selectedCollection?.id == c.id { zm.crateLidWanted = true }   // 313: play / track tap opens the lid
        guard presented, !closing, !flipBusy, selectedCollection?.id == c.id, flip < 90, pull < 1 else { return }   // 326: never mid-flip
        openLid(pullAnim(true))
    }

    private func swipeSettled() {
        albumSwipeInFlight = false
        finishSwipeAutoplayIfReady()
        keepCurrentTileOnScreen()   // t366u
        TrackPrefetch.shared.settled(hasTracks: collectionSongs != nil)
        demoToken += 1
        followAutoAdvance("swipe settled")
    }

    /// Playback and paging can finish in either order; open the opted-in album once both are ready.
    private func finishSwipeAutoplayIfReady() {
        guard !albumSwipeInFlight, presented, landed, !closing, !closeQueued, !flipBusy,
              flip < 90, let c = selectedCollection, pendingSwipeAutoplayAlbumID == c.id else { return }
        pendingSwipeAutoplayAlbumID = nil
        expandDiscIfCurrent(c)
    }

    /// t366u: after the detail lands on another album (swipe / jump / return-to-playing), scroll the home grid behind
    /// the opaque detail so that album's tile is on screen (centred) — only when its rest frame isn't visible already.
    /// The close flight then lands on it with the unchanged close animation. iOS 17: no scroll (old fallback).
    private func keepCurrentTileOnScreen() {
        guard presented, !closing, !zm.openFromMini, !zm.sheetEntry, let key = targetKey else { return }   // 343: t1211u
        let rest = (zm.pushAnchor != nil ? zm.pushFrames[key] : nil) ?? cellFrames[key]
        guard #available(iOS 18, *), !(rest.map(tileVisible) ?? false) else {
            // t375u / t379u: re-anchor after the row slide, not on the settle frame: it redraws every pushed (blurred)
            // tile, and on 207 that long frame landed exactly where the rows start their spring
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { if targetKey == key { reanchorPush() } }
            return
        }
        // t374u: scroll after the row slide (≤ ~0.9s) so the grid relayout never shares frames with it
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            guard presented, !closing, targetKey == key else { return }
            if GridScrollShift.log { print("[t366u] scroll grid to key \(key) (rest \(rest.map { "\($0.midY)" } ?? "nil"))") }
            scrollRequest = nil
            DispatchQueue.main.async { scrollRequest = key }
            // t375u: once the scrolled-in tiles are laid out (their frames reported), push them around the new tile
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { reanchorPush() }
        }
    }

    /// t375u: re-centre the push-away on the album now shown in the detail. Rest frames = the open-time snapshot
    /// (shifted with any scroll since) for tiles that were pushed, the live frame for tiles laid out later (those were
    /// never pushed → they sit at rest). The anchor becomes the current album's tile; every laid-out tile then takes
    /// the pushed state for its new direction / distance (same rules as on open) with no animation, invisibly behind
    /// the opaque detail — so on close ALL of them play the existing return, relative to the tile the cover lands on.
    /// Returns true if anything changed.
    @discardableResult
    private func reanchorPush() -> Bool {
        guard presented, !closing, !zm.openFromMini, zm.pushAnchor != nil, let key = targetKey else { return false }
        var rest = cellFrames
        for (k, f) in zm.pushFrames { rest[k] = f }
        guard let anchor = rest[key] else { return false }
        if anchor == zm.pushAnchor && rest.keys.allSatisfy({ zm.pushFrames[$0] != nil }) { return false }
        if GridScrollShift.log { print("[t375u] re-anchor push on key \(key): \(rest.count) tiles (was \(zm.pushFrames.count))") }
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) {
            zm.pushAnchor = anchor
            zm.pushFrames = rest
            zm.objectWillChange.send()   // anchor / frames aren't @Published → redraw TilePushAway once
        }
        return true
    }

    /// Install the mini-bar sheet chrome (12pt top corners, unscaled card, home
    /// tabs visible, 收藏 list at rest underneath) without starting the dismiss.
    private func attachSlideChrome() {
        // 402: never clear extTileHideArmed / extPush here. Un-hiding the in-place sleeve
        // while flyingCover is still on screen is the stacked-cover bug. The source tile
        // stays hidden until close completion.
        gridDim = 0
        zm.homeKeep = true
        zm.slideChrome = true
    }

    /// t291 (Pool): drag-down close — tiles come back in proportion (p = 1 − dy/925), opacity 1 − 0.9p
    private func dismissDrag(_ dy: CGFloat) {
        // Keep the current page layout/background/safe-area rules during the gesture.
        // The existing close route can promote to a sheet after the user releases.
        zm.slideChromeDemoteToken &+= 1
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) {
            if presented && !closing && !zm.sheetEntry {
                if gridDim != 0 { gridDim = 0 }
                if !zm.homeKeep { zm.homeKeep = true }
            }
            zm.sheetDrag = dy
            #if DEBUG
            DetailPullDiagnostics.write(dy: dy, sheet: zm.sheetEntry, chrome: zm.slideChrome)
            #endif
        }
    }
    private func dismissDragCancel(completion: @escaping () -> Void) {
        let tok = zm.slideChromeDemoteToken
        withAnimation(.spring(response: 0.35, dampingFraction: 0.86), completionCriteria: .removed) {
            zm.sheetDrag = 0
        } completion: {
            guard tok == zm.slideChromeDemoteToken, presented, !closing else { return }
            var snap = Transaction(); snap.disablesAnimations = true
            withTransaction(snap) {
                zm.slideChrome = false
                if !zm.sheetEntry { zm.homeKeep = false }
                zm.sheetDrag = 0
                completion()
            }
        }
    }

    /// Instantly leave the native sheet so a 收藏 收起 can shrink to the tile.
    /// Animations are disabled so the cover does not slide down first.
    private func demoteSheetForShrink() {
        sheetDemoting = true
        var snap = Transaction(); snap.disablesAnimations = true
        withTransaction(snap) {
            zm.sheetEntry = false
            zm.slideChrome = false
            zm.sheetDrag = 0
            zoom = 1
            landed = true
        }
        FrameRamp.nextFrame { if sheetDemoting { sheetDemoting = false } }
    }

    /// Hand a home / favorites / search slide-close to the same path as the
    /// mini-bar detail: install the existing fullScreenCover without animation,
    /// then `beginCloseFlight()` so `closing` unpresents it with the native
    /// cover-vertical dismiss. This is not a second offset animation.
    private func promoteToSheetThenClose() {
        guard presented && !closing else { return }
        var snap = Transaction(); snap.disablesAnimations = true
        withTransaction(snap) {
            attachSlideChrome()
            // Mini-bar sheet does not dim or scale the home surface underneath.
            zm.sheetEntry = true
            zm.homeKeep = true
        }
        let tok = openToken
        // Present the cover in this update (`isPresented` becomes true) with
        // animations disabled, then dismiss it on the next turn through the
        // existing sheet path. Setting `closing` in the same update would keep
        // `isPresented` false and the cover would never appear.
        DispatchQueue.main.async {
            guard tok == openToken, presented, !closing, zm.sheetEntry else { return }
            beginCloseFlight()
        }
    }

    private func homeTimelineBarArrived(token: Int?) {
        homeTimelineReturn.barArrived(token: token)
        revealHomeTimelineIfReady(token: token)
    }

    private func revealHomeTimelineIfReady(token: Int?) {
        guard !presented, !closing, zm.barOut == 0,
              homeTimelineReturn.canReveal(token: token) else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2), completionCriteria: .removed) {
            homeTimelineReturn.reveal(token: token)
        } completion: {
            homeTimelineReturn.fadeFinished(token: token)
        }
    }

    private func beginCloseFlight() {
        guard presented && !closing else { return }
        zm.caseHaptics.stop()
        // Only the home surface's downward/slide close gets this two-stage appearance.
        // A cancelled interactive pull never enters this committed-close path.
        let timelineReturnToken: Int?
        var timelineSnap = Transaction(); timelineSnap.disablesAnimations = true
        timelineReturnToken = withTransaction(timelineSnap) {
            homeTimelineReturn.begin(
                enabled: zm.tab == .library && (zm.sheetEntry || zm.pendingCloseReason == .gesture),
                barAtRest: zm.barOut == 0)
        }
        applyPendingHomeHide()
        LandingProbe.tapped()   // t293: `--log-landing` also times the close (frames after close start)
        // t290u: tiles come back first; the un-pushed frames are the close-flight targets
        FlightCounter.begin(zm.openFromMini ? "close-mini" : "close")
        ZoomLog.event("close", "CLOSE start entry=\(zm.openFromMini ? "mini" : (zm.externalOrigin != nil ? "search/收藏" : "grid")) landed=\(landed) zoom=\(String(format: "%.2f", zoom)) pushAnchor=\(zm.pushAnchor != nil)")
        if zm.pushAnchor != nil && !zm.openFromMini {
            // 311: freeze the bottom bar at its current pushed state until the card has landed (released in completion)
            var hold = Transaction(); hold.disablesAnimations = true
            withTransaction(hold) { zm.barHoldP = max(zm.pushP, 0); zm.barHoldO = zm.pushOpacity }
        }
        if zm.pushAnchor != nil {
            // t375u: a page change not yet re-anchored (closed right after a swipe) → re-anchor now and start the
            // return one frame later, exactly like the t329u snap path, so the new pushed state is committed first
            let reanchored = reanchorPush()
            if let a = zm.pushAnchor { PushLog.log("close (reanchored=\(reanchored))", anchor: a, frames: zm.pushFrames) }
            cellFrames = cellFrames.merging(zm.pushFrames) { _, unpushed in unpushed }
            if !TilePushAway.pushOut || reanchored {
                // t329u: jump to the pushed-out state with no animation (the grid is still fully covered by the
                // opaque detail backdrop at this instant, so nothing flashes), then play the return as before
                var snap = Transaction(); snap.disablesAnimations = true
                withTransaction(snap) { if !zm.pushAway { zm.pushAway = true }; if zm.pushOpacity != TilePushAway.outOpacity { zm.pushOpacity = TilePushAway.outOpacity } }
                // the pushed state must be committed (rendered once) before the return starts, else SwiftUI
                // coalesces true → false into no change and nothing animates
                DispatchQueue.main.async {
                    withAnimation(TilePushAway.close) { zm.pushAway = false }
                    withAnimation(TilePushAway.fadeBack) { zm.pushOpacity = 1 }
                }
            } else {
                withAnimation(TilePushAway.close) { zm.pushAway = false }
                withAnimation(TilePushAway.fadeBack) { zm.pushOpacity = 1 }
            }
        }
        // t131u：飞回「当前显示的那张专辑」的格子（实时 frame）
        // t222u：从 mini player 打开 → 飞回 mini 唱片；从格子打开 → 当前专辑格子在屏幕上可见就飞回它，否则飞回 mini 唱片
        // 333 (user: 收藏 close lost its shrink on 332): back to 331's exact setup. 332 had folded these instant changes
        // (origin / flyToTile / landed / closing / resets) into one no-animation transaction to save update passes at
        // the close's first frame; that also stopped them being committed before the zoom spring starts.
        let tile: CGRect? = zm.openFromMini ? nil : targetKey.flatMap { cellFrames[$0] }.flatMap { tileVisible($0) ? $0 : nil }
        if let ext = zm.externalOrigin {
            // t506u: back to the 搜索 / 收藏 tile it was opened from
            // 342: a carousel open took off from the PRESSED (94 %) case → the close lands on the case's resting size
            if zm.rowEntry, let pr = CaseRow.pressedOpen, pr.pressed == ext {
                origin = pr.rest
            } else if zm.fromFavorites, !zm.openFromMini, !zm.sheetEntry,
                      let id = zm.selectedCollection?.id,
                      let e = CascadeOccluders.frames[id], e.frame.width > 1 {
                // 354 (t53u): land the flying case on the live rest booklet, derived from
                // the unscaled case frame. The open-time tile frame can disagree with the
                // case the pile actually shows at handoff (chrome size / mid).
                origin = JewelCase.bookletRect(inCase: e.frame)
            } else {
                origin = ext
            }
            zm.flyToTile = true
            // 393: 收藏 opened as a sheet, so the pile was already at rest underneath.
            // Snapping to the cascade start pose (extPushP = 1) on 收起 pushed every case
            // down (f026: gap under the tab bar, translucent residual) and then sprang
            // back (f027). Leave extPushP / opacity at rest for both shrink and slide.
            if zm.fromFavorites {
                var snap = Transaction(); snap.disablesAnimations = true
                withTransaction(snap) {
                    zm.extPushP = 0
                    zm.extPushOpacity = 1
                }
            }
        } else if let tile {
            origin = tile
            zm.flyToTile = true
        } else if zm.openFromMini, zm.miniLabelFrame != .zero {
            origin = zm.miniLabelFrame
            zm.flyToTile = false
        } else if zm.miniDiscFrame != .zero {
            origin = zm.miniDiscFrame
            zm.flyToTile = false
        } else if let k = targetKey, let f = cellFrames[k] {
            origin = f; zm.flyToTile = true
        }
        Motion.setFlight(start: flightStart, end: flightEnd)
        landed = false
        // 关闭时封面只做缩放 / 位移回到网格，不做任何翻转：
        // 即使用户翻到了 B 面，也先无动画地把 flip 归零。
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) {
            if zm.openFromMini { zm.miniOwner = .flight }
            flip = 0
            // 网格瞬间变清晰、不再变暗：此刻被不透明的详情背景完整盖住，看不到这一跳；
            // 之后背景自上而下擦除，逐步露出清晰的网格。
            gridDim = 0
            wipe = 0
        }
        closing = true
        if !zm.sheetEntry {
            // 402: a leftover slideChrome would lock AlbumDetailView zoom at 1 during shrink,
            // stacking the unscaled sleeve under the flying cover.
            zm.slideChrome = false
            if !zm.openFromMini, (zm.externalOrigin != nil || zm.rowEntry || zm.flyToTile) {
                var hide = Transaction(); hide.disablesAnimations = true
                withTransaction(hide) { zm.extTileHideArmed = true }
            }
        }
        // Next turn: the occluder has been born at the snapped start pose (same extPushP /
        // extPushOpacity as the real front cases). Now interpolate both layers together.
        // Scale closeStartScale → 1, opacity 0 → 1, offset pushed → rest. One driver, no
        // second delayed animation. Reduce motion snaps to rest.
        if zm.externalOrigin != nil {
            let tok = openToken
            if zm.fromFavorites {
                // Already at rest; do not run a return animation that would dip the pile
                // and bounce it back up.
                var snap = Transaction(); snap.disablesAnimations = true
                withTransaction(snap) { zm.extPushP = 0; zm.extPushOpacity = 1 }
            } else if reduceMotion {
                zm.extPushP = 0
                zm.extPushOpacity = 1
            } else {
                // Search / other external entries keep the existing close spring.
                DispatchQueue.main.async {
                    guard tok == openToken, presented, closing else { return }
                    withAnimation(TilePushAway.close) { zm.extPushP = 0 }
                    withAnimation(TilePushAway.close) { zm.extPushOpacity = 1 }
                }
            }
        }
        autoplay = false
        // t187u：原片关闭 = 清晰网格先停在 0.95，封面快落位时整体放大回 1（f171→f184，≈0.43s，无过冲、无逐格错峰）
        // t210u：关闭时不再整体放大回 1、不再发涟漪
        demoToken += 1
        let closeT0 = CACurrentMediaTime()
        // 397: do not stand in a second Liquid Glass host. 340's SheetBarWindow copy
        // and the later hide() swap flashed even after the 388/392 two-frame delay.
        // The primary bar itself returns on the same delayed poolOpen (首页 and 收藏).
        // Lock the title so it cannot flash from a "- Single" label to the short one.
        if showMini {
            zm.closeBarLockedTitle = miniBarTitle
            zm.closeBarLockedArtist = miniBarArtist
            zm.barCopyHold = false
            SheetBarWindow.hide()
        }
        if showMini && !reduceMotion && zm.barOut != 0 && zm.barHoldP == nil && zm.barHoldO == nil {
            let tok = openToken
            DispatchQueue.main.asyncAfter(deadline: .now() + Motion.sheetBarReturnDelay) {
                guard tok == openToken, closing, zm.barOut != 0, zm.barHoldP == nil, zm.barHoldO == nil else { return }
                ZoomLog.log("CLOSE bar returns early (\(Int((CACurrentMediaTime() - closeT0) * 1000))ms after start)")
                withAnimation(Motion.poolOpen, completionCriteria: .removed) { zm.barOut = 0 } completion: {
                    homeTimelineBarArrived(token: timelineReturnToken)
                }
            }
        }
        withAnimation(
            reduceMotion ? .easeOut(duration: 0.15)
                : (zm.sheetEntry ? .spring(response: 0.38, dampingFraction: 1) : Motion.zoomCloseEased),   // 326
            completionCriteria: .removed
        ) {
            zoom = 0
            if zm.sheetDrag != 0 { zm.sheetDrag = 0 }   // 326: from wherever the pull-down left it
        } completion: {
            ZoomLog.log("CLOSE removed (\(Int((CACurrentMediaTime() - closeT0) * 1000))ms after start)")
            FlightCounter.end()
            // barCopyHold was armed when the window copy was shown; keep it through
            // the 388 two-frame handoff after presented=false.
            var transaction = Transaction(); transaction.disablesAnimations = true
            withTransaction(transaction) {
                if zm.openFromMini {
                    zm.miniPhase.resume(from: zm.miniAngle)
                    zm.miniOwner = .mini
                }
                if zm.rowEntry && !zm.sheetEntry && !reduceMotion { zm.rowLandTick += 1 }   // 332: same frame as the handoff (kick starts at 0)
                presented = false
                closing = false
                zm.closeBarLockedTitle = nil
                zm.closeBarLockedArtist = nil
                zm.closeQueued = false   // 321: held through the shrink after a lid-first close
                zm.slideClosing = false
                zm.detailPaged = false
                zm.pendingCloseReason = .button
                zm.sheetDrag = 0
                zm.lyricsClosePending = false
                zm.tapSnapshot = nil   // t742u
                // t480u: an album opened from search and played → first home tile
                if let id = zm.searchOpenedID {
                    zm.searchOpenedID = nil
                    if let c = nowPlayingCollection, c.id == id, music.hasCurrentTrack { music.pinToFront(c) }
                    else { PinLog.write("close: search album not playing, no pin") }
                }
                pull = 0
                flip = 0
                lyricsMode = false
                lyricsParked = false
                zm.mergeHold = false   // t356u
                zm.openFromMini = false
                zm.flyToTile = true
                if zm.externalOrigin != nil {   // 302: search / 收藏 entry closed → state the page returns to
                    ZoomLog.log("SEARCHCLOSE end inline=\(zm.inlineSearch) tab=\(zm.tab) query=\(zm.searchQuery.isEmpty ? "empty" : "set") pushAnchor=\(zm.pushAnchor != nil) pushOpacity=\(String(format: "%.2f", zm.pushOpacity)) pushP=\(String(format: "%.2f", zm.pushP))")
                    // the tile push never ran for this entry → make sure the bars are not left pushed / faded
                    if zm.pushAnchor != nil || zm.pushOpacity != 1 || zm.pushP != 0 {
                        zm.pushAnchor = nil; zm.pushOpacity = 1; zm.pushP = 0; zm.pushAway = false
                    }
                }
                zm.externalOrigin = nil   // t506u
                zm.fromFavorites = false
                zm.extTileHideArmed = false   // 330
                zm.slideChrome = false
                zm.sheetEntry = false
                zm.extPushFrames = [:]; zm.extPushAway = false; zm.extPushOpacity = 1; zm.extPageList = nil   // t513u, t517u
            }
            // 311: card has landed (zoom animation removed) → now the bottom bar slides / fades back in
            if zm.barHoldP != nil || zm.barHoldO != nil {
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { zm.barHoldP = nil; zm.barHoldO = nil }
            }
            // 314: card has landed → mini player + search slide straight back up together; top bar fades back
            if zm.barOut != 0 {
                ZoomLog.log("CLOSE landed → home chrome returns")
                withAnimation(reduceMotion ? .easeOut(duration: 0.15) : Motion.poolOpen,
                              completionCriteria: .removed) { zm.barOut = 0 } completion: {
                    homeTimelineBarArrived(token: timelineReturnToken)
                }
            }
            homeTimelineReturn.closeArrived(token: timelineReturnToken)
            revealHomeTimelineIfReady(token: timelineReturnToken)
            recordingMarker("complete")
            if let next = zm.pendingOpen {   // t638u
                zm.pendingOpen = nil
                DispatchQueue.main.async { next() }
            }
            // 落地帧仍用锁定的位图；稍后才恢复官方封面到达时的原有换图逻辑。
            if zm.miniArtwork != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    guard !presented else { return }
                    withAnimation(.easeInOut(duration: 0.25)) { zm.miniArtwork = nil }
                }
            }
        }
        // 曲目 / 波形等文字比背景擦除更早消失，避免叠在露出的网格上
        withAnimation(.easeOut(duration: 0.12)) {
            contentAlpha = 0
        }
        // t718u: no top-down wipe any more — the backdrop fades out on the cover's own close progress (zoom),
        // see AlbumDetailView (opacity = zoom while closing)
    }

    /// 用户点封套 = 翻过来看封套背面，纯视觉，不碰播放器（不暂停、不切歌）。期间点击一律忽略。
    /// 正面 → 背面：① 唱片收回封套（retract，原片 f91→97 = 0.20s）→ ② 封套绕 Y 轴翻到背面（flip，原片 f114→125 = 0.367s）。
    /// 背面 → 正面：① 封套翻回正面（0.367s）→ ② 唱片再滑出（pull，原片 f41→55 = 0.467s）。
    /// 打开详情时绝不自动翻面。
    /// 315: the case detail opens / closes on Discography's open tween (linear 1.3 s, closing × 0.85); otherwise the pull springs
    /// Lid / disc comes out. t1867u: disc spin is no longer gated on lidSettled (see AlbumDetailView.discSpinning);
    /// still track settled for hints. If already open, do not pulse lidSettled false→true.
    private func openLid(_ anim: Animation?) {
        if zm.pull > 0.99 {
            zm.lidSettled = true
            return
        }
        if zm.lidSettled { zm.lidSettled = false }   // 342: no unconditional (un-animated) model publish right before the animated write
        guard let anim else { pull = 1; zm.lidSettled = true; return }
        animatePull(to: 1, anim) {
            if zm.pull > 0.99 { zm.lidSettled = true }
        }
    }

    /// 342 (user t1205u #12: back from lyrics the CD open sometimes just flashes open): the jewel-case lid tween is
    /// `.linear(1.3 s)` (closing × 0.85) on `zm.pull` — a SwiftUI animation that the device sometimes DROPS on its first
    /// frame (zoom-log: `LYRICS CD retract complete after 22ms` / `23ms` instead of ~1150 ms; the same failure the open
    /// zoom had in t747u). A dropped open = the lid jumps fully open in one frame. The lid now runs frame-driven
    /// (`FrameRamp`, CADisplayLink, the same linear progress over the same duration — JewelCase eases face / swing per
    /// part exactly as before), which can't be dropped. Non-case pulls (springs) keep their SwiftUI animation.
    /// `completion` runs once the ramp ends or is cancelled by any other write to `pull` (like a SwiftUI completion).
    private func animatePull(to target: CGFloat, _ anim: Animation?, completion: (() -> Void)? = nil) {
        guard let anim else { pull = target; completion?(); return }
        if zm.crateDetail && !reduceMotion {
            // already ramping to this target (e.g. discFollowsPlayback re-asking mid-open) → join it, don't restart
            if FrameRamp.join(.lid, target: Double(target), { _ in FrameRamp.nextFrame { completion?() } }) { return }
            FrameRamp.cancel(.lid)
            let from = zm.pull
            guard abs(target - from) > 0.0005 else { pull = target; completion?(); return }
            let duration = JewelCase.openDuration * (target > from ? 1 : JewelCase.closeScale)
            let vibrate = scenePhase == .active
            if vibrate { zm.caseHaptics.play(target > from ? .opening : .closing, duration: duration) }
            var noAnim = Transaction(); noAnim.disablesAnimations = true
            let t0 = CACurrentMediaTime()
            FrameRamp.run(.lid, target: Double(target), duration: duration) { k in
                let v = from + (target - from) * CGFloat(k)
                withTransaction(noAnim) {
                    zm.pull = v
                    if v < 0.99, zm.lidSettled { zm.lidSettled = false }
                }
            } done: { finished, frames, worst in
                if vibrate { zm.caseHaptics.stop() }
                ZoomLog.log("LID \(target > from ? "open" : "close") \(finished ? "done" : "cancelled") after \(Int((CACurrentMediaTime() - t0) * 1000))ms, \(frames) frames, worst \(worst)ms")
                // 346 (user t1220u: 收起的 cd 动效丢失): the follow-up (the close flight, the flip to lyrics…) starts one
                // display frame later, after the ramp's last frame has been committed. Called synchronously, its withAnimation landed in the same SwiftUI update as
                // the ramp's last `pull` write, which runs in a disablesAnimations transaction — the whole update was
                // committed without animation, so the close zoom jumped (log: "CLOSE removed (21ms after start)",
                // "close JUMPED: 0 frames"). 342's lid was a SwiftUI animation whose completion came in its own update.
                FrameRamp.nextFrame { completion?() }
            }
            return
        }
        withAnimation(anim, completionCriteria: .logicallyComplete) { pull = target } completion: { completion?() }
    }

    private func pullAnim(_ out: Bool) -> Animation {
        if zm.crateDetail && !reduceMotion { return JewelCase.openAnimation(out) }
        return out ? Motion.pull : Motion.retract
    }

    private func prepareLyricsThenClose(haptic: Bool) {
        lyricsClosePending = true
        flipBusy = true
        if haptic { OpenHaptic.fire() }
        ZoomLog.log("CLOSE lyrics → unpark + straighten, then flip, then shrink")
        let token = openToken
        Task { @MainActor in
            defer { flipBusy = false }
            await returnFromLyrics()
            ZoomLog.log("CLOSE lyrics unpark/flip done")
            guard token == openToken, presented, !closing else { lyricsClosePending = false; return }
            lyricsClosePending = false
            // close() will retract the lid if needed (chrome stays up), then shrink (chrome fades).
            close(haptic: false, reason: zm.pendingCloseReason)
        }
    }

    /// Move the parked, tilted case back to centre and flatten the plane tilt, lyrics side still facing.
    /// Start the turn when the case reaches centre. Waiting for removal
    /// also waits for the invisible tail of the spring and other layout effects.
    @MainActor
    private func unparkLyricsCover() async {
        guard lyricsParked else { return }
        let reduce = reduceMotion
        let anim: Animation = reduce ? .easeOut(duration: 0.2) : LyricsCoverPark.unpark
        let expected = reduce ? 0.2 : LyricsCoverPark.unparkDuration
        let t0 = CACurrentMediaTime()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            withAnimation(anim, completionCriteria: .logicallyComplete) { lyricsParked = false } completion: { c.resume() }
        }
        // Dropped-animation safeguard (same pattern as the lyrics retract): a cancelled spring can complete at once.
        let done = CACurrentMediaTime() - t0
        let minWait = expected * 0.9
        if done < minWait { try? await Task.sleep(for: .seconds(minWait - done)) }
    }

    /// Start only on the Y rotation, after the lid or corner movement has finished.
    @MainActor
    private func turnCase(to angle: Double, animation: Animation) async {
        let token = openToken
        let vibrate = zm.crateDetail && scenePhase == .active && !reduceMotion
        if vibrate { zm.caseHaptics.play(.turning, duration: Lyrics.flip) }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            withAnimation(animation, completionCriteria: .logicallyComplete) { flip = angle } completion: {
                if vibrate && token == openToken { zm.caseHaptics.stop() }
                c.resume()
            }
        }
    }

    /// Strict order: unpark + straighten (flip stays 180) → then Y-flip back to the front.
    /// Caller holds `flipBusy`. Does not open the lid; the caller decides that after this returns.
    @MainActor
    private func returnFromLyrics() async {
        ZoomLog.log("LYRICS unpark start (back still facing)")
        let token = openToken
        await unparkLyricsCover()
        guard token == openToken, presented, !closing, !Task.isCancelled else { return }
        lyricsMode = false
        ZoomLog.log("LYRICS flip back start")
        if !reduceMotion {
            let turn = Animation.spring(duration: Lyrics.flip, bounce: 0)
            let t0 = CACurrentMediaTime()
            await turnCase(to: 0, animation: turn)
            let done = CACurrentMediaTime() - t0
            let minWait = Lyrics.flip * 0.9
            if done < minWait { try? await Task.sleep(for: .seconds(minWait - done)) }
        } else {
            flip = 0
        }
    }

    private func playOpenedCase(_ c: MusicCollection) {
        // A cover tap can lift the lid while the first track is already being requested.
        guard !autoplayControlsPending else { return }
        let request = music.reservePlaybackRequest()
        zm.coverPlaybackPending = (c.id, request)
        Task {
            defer { finishCoverPlayback(request) }
            await music.playCollection(c, shuffle: false, request: request, homeOrder: zm.homeSingleGroups[c.id] != nil)
            guard music.isCurrentPlaybackRequest(request), music.playbackRequestAccepted else { return }
            nowPlayingCollection = c
            browseAutoplayID = nil
        }
    }

    private func toggleArtwork() {
        guard presented && !closing && !flipBusy else { return }
        // 313: crate mode — tap the CLOSED case: the lid swings open (= the disc slide-out) and this album plays.
        // Tap again (lid open): the existing sequence — lid closes (retract), then the case flips to the lyrics side.
        // Tap the back: flips back to the closed front (no automatic re-open).
        if zm.crateDetail, flip < 90, pull < 0.01, let c = selectedCollection {
            zm.crateLidWanted = true
            let playing = nowPlayingCollection?.id == c.id && music.hasCurrentTrack && music.isPlaying
            ZoomLog.log("CRATE lid open (playing=\(playing))")
            openLid(pullAnim(true))
            if !playing { playOpenedCase(c) }
            return
        }
        if zm.crateDetail && flip < 90 { zm.crateLidWanted = false }
        flipBusy = true
        Task { @MainActor in
            var parkBusyReleased = false
            defer { if !parkBusyReleased { flipBusy = false } }
            let animate = !reduceMotion
            // Keep the final degrees of the turn visible right up to the corner handoff.
            let turn: Animation? = animate ? .timingCurve(0.33, 0, 0.55, 0.92, duration: Lyrics.flip) : nil
            let merge: Animation? = animate ? .spring(duration: Lyrics.merge, bounce: 0) : nil
            if flip < 90 {
                LyricsTrace.mark("lyrics toggle (fade-in delay \(Lyrics.fadeInDelay)s + \(Lyrics.fadeIn)s)")
                if pull > 0.01 {
                    var hold = Transaction(); hold.disablesAnimations = true
                    withTransaction(hold) { zm.mergeHold = true }   // t356u
                    // t618u / t675u: strictly sequential — the disc retracts fully (animation completion, not a fixed
                    // sleep that a spring's tail outlives), only then does the page switch to lyrics and the sleeve flip
                    // 294: the retract uses the pull-out timing (Motion.retract = spring 0.36 / 1.0, was Lyrics.merge 0.45s);
                    // the flip waits for its completion AND at least 90% of its duration (a dropped
                    // animation completes at once — the same failure the open zoom had).
                    let t0 = CACurrentMediaTime()
                    ZoomLog.log("LYRICS tap → CD retract start (spring 0.36 / 1.0 ≈ \(Lyrics.retractToLyrics)s)")
                    if animate {
                        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                            animatePull(to: 0, pullAnim(false)) { c.resume() }   // 342: frame-driven for the case
                        }
                        let done = CACurrentMediaTime() - t0
                        ZoomLog.log("LYRICS CD retract complete after \(Int(done * 1000))ms")
                        let minWait = Lyrics.retractToLyrics * 0.9
                        if done < minWait { try? await Task.sleep(for: .seconds(minWait - done)) }
                        if !zm.crateDetail { try? await Task.sleep(for: .seconds(0.05)) }
                    } else { pull = 0 }
                }
                guard presented && !closing else { return }
                ZoomLog.log("LYRICS flip start")
                lyricsMode = true
                if animate, let turn {
                    let t0 = CACurrentMediaTime()
                    await turnCase(to: 180, animation: turn)
                    let done = CACurrentMediaTime() - t0
                    let minWait = Lyrics.flip * 0.9
                    if done < minWait { try? await Task.sleep(for: .seconds(minWait - done)) }
                    // Commit the busy-state change separately so auto-advance
                    // cannot replace the corner animation's transaction.
                    guard presented && !closing && lyricsMode && !lyricsClosePending else { return }
                    flipBusy = false
                    parkBusyReleased = true
                    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                        FrameRamp.nextFrame { c.resume() }
                    }
                    guard presented && !closing && lyricsMode && !lyricsClosePending && !flipBusy else { return }
                    ZoomLog.log("LYRICS park start")
                    withAnimation(LyricsCoverPark.park) { lyricsParked = true }
                } else {
                    flip = 180
                    lyricsParked = true
                }
            } else {
                // Unpark + straighten first (back still facing); only then flip to the front.
                await returnFromLyrics()
                guard presented && !closing else { return }
                if lyricsClosePending {
                    lyricsClosePending = false
                    close(haptic: false, reason: zm.pendingCloseReason)
                    return
                }
                // 326 (user): playing → flip back completes FIRST, then the case opens (openLid), then the disc spins
                // (lidSettled, on the lid animation's completion) — strictly one after the other
                if zm.crateDetail, let c = selectedCollection, nowPlayingCollection?.id == c.id,
                   music.hasCurrentTrack, music.isPlaying, pull < 0.01 {
                    zm.crateLidWanted = true
                    ZoomLog.log("LYRICS back → lid open (frame-driven)")
                    openLid(pullAnim(true))
                    // 342: this early return used to leave `mergeHold` (set for the retract) on → afterwards
                    // discFollowsPlayback / ensureDiscOutIfPlaying (both require !mergeHold) ignored pause / play.
                    // Dropped once the lid is fully open (t356u: at pull = 1 both scale formulas agree → seamless).
                    let token = openToken
                    _ = FrameRamp.join(.lid, target: 1) { _ in
                        guard token == openToken, zm.pull > 0.99 else { return }
                        var t = Transaction(); t.disablesAnimations = true
                        withTransaction(t) { zm.mergeHold = false }
                    }
                    return
                }
                let expand = shouldExpandDiscAfterSwipe && !zm.crateDetail   // 313: crate → back to the closed front
                if expand {
                    openLid(merge)
                    if animate { try? await Task.sleep(for: .seconds(Lyrics.merge)) }
                }
                if expand {
                    // t356u: at pull = 1 both scale formulas give 0.85, so dropping the hold is seamless
                    var t = Transaction(); t.disablesAnimations = true
                    withTransaction(t) { zm.mergeHold = false }
                } else {
                    // disc stays in the sleeve (paused / not started) → the sleeve grows back to full size smoothly
                    withAnimation(merge) { zm.mergeHold = false }
                }
            }
        }
    }

    /// Source f5 is the opening trigger. Offsets below are relative to that trigger.
    @MainActor
    private func runDemo() async {
        // 减弱动态效果：唱片直接处于抽出 / 播放状态，不做位移动画。
        if reduceMotion && presented && !closing && autoplay && !recordingRequested { pull = 1; zm.lidSettled = true; return }
        guard presented && !closing && autoplay && !reduceMotion else { return }
        // 等封面弹簧落定（landed）后再停 0.15s，唱片才用自己的柔和弹簧滑出
        for _ in 0..<40 where !landed {
            guard await pause(50_000_000) else { return }
        }
        // 原片：点击后 1.2s（f5→f41）唱片开始抽出，封面在 f22–27 落定后约停 0.47s
        let sinceTap = Date().timeIntervalSince(motionStart)
        // t119u：点击后 0.6s（封面落定后约 0.2s）开始抽出；t135u：随打开时长同比缩放 → 0.48s / 最少 0.12s
        let k = Motion.openScale
        let wait = max(0.15 * k, 0.6 * k - sinceTap)
        guard await pause(UInt64(wait * 1_000_000_000)) else { return }
        // 用户已翻到背面 / 正在翻：不自动抽出
        guard flip < 90 && !flipBusy && !crateHold else { return }
        // 点开封面：唱片自动滑出并开始播放（唱片持续旋转）。
        openLid(pullAnim(true))
        // 正常点击打开到此为止：不自动收回、不自动翻面、不自动关闭。
        // 只有 --record-demo 录屏启动才继续复现原片的完整演示序列。
        guard recordingRequested else { return }

        guard await pause(1_666_666_667) else { return }
        animatePull(to: 0, pullAnim(false))   // 342

        guard await pause(766_666_667) else { return }
        // The source turns to side B, with readable artwork and a different label.
        withAnimation(Motion.flip) { flip = 180 }

        guard await pause(1_700_000_000) else { return }
        close()
    }

    @MainActor
    private func pause(_ nanoseconds: UInt64) async -> Bool {
        do {
            try await Task.sleep(nanoseconds: nanoseconds)
            return !Task.isCancelled && presented && !closing && autoplay
        } catch {
            return false
        }
    }

    /// Only the explicit simulator recording launch writes these completion markers.
    private func recordingMarker(_ phase: String) {
        guard recordingRequested else { return }
        guard let folder = FileManager.default.urls(for: .documentDirectory,
                                                     in: .userDomainMask).first else { return }
        try? phase.write(to: folder.appendingPathComponent("vinyl-recording-state.txt"),
                         atomically: true, encoding: .utf8)
    }
}

/// The case and mini disc share a straight path. Let position and size
/// overshoot with the spring, clamping only the styling progress.
private struct CoverFlightGeometry {
    let x, y, width, clamped: CGFloat

    init(start: CGRect, end: CGRect, progress: CGFloat) {
        x = start.midX + (end.midX - start.midX) * progress
        y = start.midY + (end.midY - start.midY) * progress
        width = start.width + (end.width - start.width) * progress
        clamped = min(1, max(0, progress))
    }
}

private struct CoverFlight: AnimatableModifier {
    var progress: CGFloat
    let start: CGRect
    let end: CGRect
    var closing: Bool = false
    var landed: Bool = false
    /// t222u：起落点圆角（格子 = DS.corner，mini 唱片 = 半径 → 圆形）
    var startCorner: CGFloat = DS.corner
    /// 311: on-screen corner at the detail end (was 0 → the cover went square while it grew)
    var endCorner: CGFloat = 0
    /// 316: the flying content is the prerendered jewel case → only scale + offset per frame
    var caseFlight: Bool = false

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let p: CGFloat = progress
        let _ = OpenLog.trace ? NSLog("%@", "[open] TMPFLIGHT p=\(String(format: "%.3f", p)) t=\(String(format: "%.3f", CACurrentMediaTime().truncatingRemainder(dividingBy: 1000)))") : ()
        let frame = CoverFlightGeometry(start: start, end: end, progress: p)
        let clamped = frame.clamped
        let visible: Double = (closing || !landed) ? 1 : 0
        // Layout once at the final size, then animate only the transform.
        let base = max(1, end.width)
        let k = frame.width / base
        if caseFlight {
            return AnyView(content
                .frame(width: base, height: base)
                .scaleEffect(k, anchor: .center)
                .offset(x: frame.x - base / 2, y: frame.y - base / 2)
                .opacity(visible))
        }
        return AnyView(content
            .frame(width: base, height: base)
            // 311: on-screen radius = endCorner + (startCorner − endCorner)·(1 − size progress) → grid / search / 收藏
            // (start = end) stays exactly the tile radius the whole way; mini (circle) eases to the cover radius
            .clipShape(RoundedRectangle(cornerRadius: (endCorner + (startCorner - endCorner) * (1 - clamped)) / k, style: .continuous))
            .compositingGroup()
            .scaleEffect(k, anchor: .center)
            .shadow(color: .black.opacity(0.18 - 0.06 * Double(clamped)), radius: 8, y: 4 + clamped)
            .offset(x: frame.x - base / 2, y: frame.y - base / 2)
            .opacity(visible))
    }
}

/// mini 标签独立用 frame + position 插值；网格保留原 CoverFlight。
private struct MiniCoverFlight: AnimatableModifier {
    var progress: CGFloat
    let start: CGRect
    let end: CGRect
    let angle: Double
    let snapshot: MiniArtworkSnapshot
    let closing: Bool

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let frame = CoverFlightGeometry(start: start, end: end, progress: progress)
        let width = max(0.1, frame.width)
        let t = frame.clamped
        // 311: circle (mini disc) → the detail cover's rounded corner, never square
        let endCorner = DS.detailCoverCorner(scale: UIScreen.main.scale)
        let radius = endCorner + (start.width / 2 - endCorner) * (1 - t)
        let rotation = angle * Double(1 - t)
        return content
            .frame(width: width, height: width)
            .mask { RoundedRectangle(cornerRadius: radius, style: .continuous) }
            .rotationEffect(.degrees(rotation))
            .shadow(color: .black.opacity(0.12 * Double(t)), radius: 8 * t, y: 5 * t)
            .position(x: frame.x, y: frame.y)
            .onChange(of: progress) { _, value in
                guard ProcessInfo.processInfo.arguments.contains("--debug-mini-cycle") else { return }
                print("[mini-frame] time=\(Date().timeIntervalSince1970) close=\(closing) p=\(value) center=(\(frame.x),\(frame.y)) side=\(width) angle=\(rotation) key=\(snapshot.cacheKey)")
            }
    }
}

/// t573u: plain ViewModifier (was AnimatableModifier → body re-run on every frame of every zoom). `progress >= 1.5`
/// is never reached by the zoom spring, so the interpolated and the final value give the same opacity.
struct ArtworkHandoff: ViewModifier {
    var progress: CGFloat
    var closing: Bool = false
    var landed: Bool = false
    var miniOwner: MiniArtworkOwner? = nil

    func body(content: Content) -> some View {
        // 飞行封面落定后才显示（几何与飞行终点完全一致），关闭时立即隐藏，由飞行封面飞回
        let shown: Double = miniOwner.map { $0 == .detail ? 1 : 0 }
            ?? ((!closing && (landed || progress >= 1.5)) ? 1 : 0)
        content
            .opacity(shown)
            // 392: hide the in-place sleeve in the same frame the flight appears. The close
            // zoom transaction used to fade this opacity, leaving two covers stacked.
            .animation(nil, value: shown)
    }
}


/// t121u：关闭时目标格子在缩小的后 35% 就显示在飞行封面下方（飞行封面四边收拢到它身上再淡出），
/// 打开 / 详情期间隐藏，保证屏幕上不会同时出现两个不同尺寸的同一封面。
/// t290u: Cove.X push-away (Cove.X Sources/CoveXKit/Views/MainWindowView.swift, read-only reference):
/// - offset = unit vector (tapped tile centre → this tile centre) × max(viewport w, h) × 0.8, no scale
///   (feedRadialScatterOffset 8226–8249; collapsedScatterScale: 1 at 5040 / 5175 / 7440)
/// - open: spring(response: 0.36, dampingFraction: 0.88) (10094 / 10117), opacity → 0 easeOut 0.38 right after (7905–7911)
/// - close: spring(response: 0.38, dampingFraction: 0.9) (12772), opacity → 1 easeOut 0.38 (12775)
/// The tapped tile is never moved (it is hidden by TileReveal while the cover flies).
struct TilePushAway: ViewModifier {
    @ObservedObject var zm: LibraryZoomModel
    let key: Int
    /// t327u: back to Cove.X's full push (0.8 × longer screen side); t322u's 0.18 short push looked buggy
    static let factor: CGFloat = 0.8
    /// t329u: single switch for the push-OUT on open. false = tiles stay put on open (grid blur / dim only);
    /// the return on close is kept either way (tiles snap invisibly to the pushed state, then spring back).
    static let pushOut = true   // t333u: re-enabled
    // t291 (Pool): the push rides the SAME spring as the cover (same frame, no stagger); close = the close spring.
    // Opacity follows the push: 1 − 0.9p (pushOpacity → 0.1 on the same spring).
    static let open = Motion.poolOpen
    static let close = Motion.poolClose
    static let fade = Motion.poolOpen
    static let fadeBack = Motion.poolClose
    /// pushed-out opacity (1 − 0.9 · 1)
    static let outOpacity: Double = 0.1
    /// Pool push length: max(0, 600 − 0.5·d) pt along the radial direction (near tiles travel further → they bunch up)
    /// 294: floor 150pt — far tiles (lower rows when the top row is tapped, d ≈ 700–900pt) only got 150–250pt and the
    /// last rows read as "not moving" on close; every on-screen tile now travels at least 150pt and returns with the rest
    static func magnitude(_ d: CGFloat) -> CGFloat { max(150, 600 - 0.5 * d) }

    /// t327u: 0.92 → 1 (Cove.X collapsedScatterScale = 1); the shrink made tiles shift inward against the push
    static let scale: CGFloat = 1
    /// t323u: blur is per tile again (it must follow each tile's own displacement); no grid-layer push blur
    static let layerBlur = false


    // Use frames captured on open. Live frames include the offset and would feed it back.
    static func geometry(from anchor: CGRect?, to tile: CGRect?) -> (dir: CGSize, dist: CGFloat)? {
        guard let anchor, let tile else { return nil }
        let dx = tile.midX - anchor.midX, dy = tile.midY - anchor.midY
        if abs(dx) < 0.5 && abs(dy) < 0.5 { return nil }
        let d = max(sqrt(dx * dx + dy * dy), 1)
        return (CGSize(width: dx / d, height: dy / d), d)
    }

    func body(content: Content) -> some View {
        let g = Self.geometry(from: zm.pushAnchor, to: zm.pushFrames[key])
        let vector = g.map { value in
            let distance = Self.magnitude(value.dist)
            return CGSize(width: value.dir.width * distance, height: value.dir.height * distance)
        } ?? .zero
        content
            .modifier(PushDisplacement(progress: g != nil ? zm.pushP : 0, vector: vector, minScale: Self.scale))
            // t327u: fade restored; the tapped tile (and opens from the mini player) stay at full opacity
            .opacity(zm.pushAnchor == nil || (g == nil && zm.pushFrames[key] != nil) ? 1 : zm.pushOpacity)
    }
}

/// Shared bottom edge: the original material fade that already reads cleanly
/// over the coloured home backdrop.
struct BottomGradientBlur: View {
    static let fadeAbove: CGFloat = 44
    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.75), location: 0.35),
                                             .init(color: .black, location: 0.6)], startPoint: .top, endPoint: .bottom))
            Rectangle().fill(.thinMaterial)
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0.4), .init(color: .black, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
        }
        .padding(.top, -Self.fadeAbove)
        .ignoresSafeArea(.container, edges: .bottom)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Completion-driven visibility of the home timeline above the mini-player.
/// Tokens belong to one committed close; old animation completions cannot reveal a new detail.
struct HomeTimelineReturnState {
    private enum Phase { case idle, waiting, fading }
    private var phase = Phase.idle
    private var generation = 0
    private var closeAtRest = false
    private var barAtRest = false
    private(set) var hidden = false

    mutating func begin(enabled: Bool, barAtRest: Bool) -> Int? {
        generation &+= 1
        phase = enabled ? .waiting : .idle
        hidden = enabled
        closeAtRest = false
        self.barAtRest = barAtRest
        return enabled ? generation : nil
    }
    mutating func interruptForOpen() {
        generation &+= 1
        // Stop an in-flight fade immediately rather than letting it finish over the next detail.
        if phase != .idle { hidden = true }
        phase = .idle
    }
    mutating func barArrived(token: Int?) {
        guard token == generation, phase == .waiting else { return }
        barAtRest = true
    }
    mutating func closeArrived(token: Int?) {
        guard token == generation, phase == .waiting else { return }
        closeAtRest = true
    }
    func canReveal(token: Int?) -> Bool {
        token == generation && phase == .waiting && closeAtRest && barAtRest
    }
    mutating func reveal(token: Int?) {
        guard canReveal(token: token) else { return }
        phase = .fading
        hidden = false
    }
    mutating func fadeFinished(token: Int?) {
        guard token == generation, phase == .fading else { return }
        phase = .idle
    }
}

struct BarPushAway: ViewModifier {
    @ObservedObject var zm: LibraryZoomModel
    func body(content: Content) -> some View {
        content
            .modifier(BarSlideDown(progress: zm.barOut))
            .allowsHitTesting(zm.barOut == 0)
    }
}
/// 314: vertical-only slide of the bottom bar (mini player + search, together); distance = from the bar's own top to
/// below the screen bottom (+8pt), measured from layout (not from the moved frame)
struct BarSlideDown: ViewModifier, Animatable {
    var progress: Double
    /// When set (收藏 close overlay copy), use the real bar's resting minY so the slide distance matches.
    var restMinY: CGFloat? = nil
    var animatableData: Double { get { progress } set { progress = newValue } }
    @State private var top: CGFloat = 0
    func body(content: Content) -> some View {
        // 321: + 120 pt of slack — `top` is only measured at rest, so a bar that grew while out (the mini player
        // appearing after play in the detail) was pushed down by the old, shorter distance and peeked over the detail
        let resolvedTop = (restMinY ?? 0) > 0 ? restMinY! : top
        let dist = max(0, UIScreen.main.bounds.maxY - resolvedTop + 8) + 120
        return content
            // 317: measured only at rest — the reading includes this offset, so measuring while out fed back every frame
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { [p = progress] y in if p == 0, top != y { top = y } }
            // 334 (user 18:48: on the phone — iOS 27.2 — the bar no longer slid out although barOut animates 0 → 1 on
            // every open, per the device zoom log): a plain offset instead of the visualEffect offset. The measured `top`
            // above is still read only at rest (p == 0), so the offset can't feed back into it.
            .offset(y: dist * CGFloat(progress))
    }
}
enum BarProbe { nonisolated(unsafe) static var on = false }
/// 314: home top bar (首页 / 收藏) hidden while a detail is open from any entry; back after the close lands
struct HomeTopChromeHide: ViewModifier {
    let out: Double   // 316: a plain value (was an @EnvironmentObject model → re-evaluated on every model publish)
    func body(content: Content) -> some View {
        content
            .opacity(1 - out)
            .allowsHitTesting(out == 0)
    }
}

/// SwiftUI interpolates both transforms on the same spring.
struct PushDisplacement: ViewModifier {
    let progress: Double
    let vector: CGSize
    let minScale: CGFloat

    func body(content: Content) -> some View {
        let p = CGFloat(progress)
        if minScale == 1 {
            content.offset(x: vector.width * p, y: vector.height * p)
        } else {
            content
                .scaleEffect(1 - (1 - minScale) * min(max(p, 0), 1))
                .offset(x: vector.width * p, y: vector.height * p)
        }
    }
}


/// t316u: `--log-push-fps` — counts frames during the 0.6s after a push starts / ends (CADisplayLink at 120Hz)
enum PushFPS { static let on = ProcessInfo.processInfo.arguments.contains("--log-push-fps") }
struct PushFPSProbe: View {
    let active: Bool
    var body: some View {
        Color.clear.onChange(of: active) { _, on in PushFPSCounter.shared.start(label: on ? "push open" : "push close") }
    }
}
final class PushFPSCounter: NSObject {
    static let shared = PushFPSCounter()
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0, started: CFTimeInterval = 0, frames = 0, long = 0, worst: CFTimeInterval = 0
    private var label = ""
    func start(label: String) {
        link?.invalidate()
        self.label = label; frames = 0; long = 0; worst = 0; last = 0; started = CACurrentMediaTime()
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }
    @objc private func tick(_ l: CADisplayLink) {
        if last > 0 {
            let dt = l.timestamp - last
            frames += 1; worst = max(worst, dt)
            if dt > 1.5 / 120 { long += 1 }
        }
        last = l.timestamp
        if l.timestamp - started >= 0.6 {
            l.invalidate(); link = nil
            let fps = Double(frames) / max(0.001, l.timestamp - started)
            print("[t316u] \(label)\(TilePushAway.layerBlur ? " (layer blur)" : " (per-tile blur)"): \(frames) frames, \(String(format: "%.0f", fps)) fps, \(long) long frames, worst \(String(format: "%.1f", worst * 1000))ms")
        }
    }
}

/// t524u: not Animatable any more — progress is never read, but as an AnimatableModifier every home tile's body
/// was re-evaluated on every frame of the open / close flight.
struct TileReveal: ViewModifier {
    var progress: CGFloat
    let isTarget: Bool
    let closing: Bool
    func body(content: Content) -> some View {
        // 实测：提前显示格子会和尚未完全落定的飞行封面错位叠成双图 → 目标格子在落定交接前保持隐藏
        let shown: Double = isTarget ? 0 : 1
        content.opacity(shown)
    }
}


/// t573u: reports a home tile's global frame into LibraryGridGeometry (not published) with onGeometryChange instead
/// of a GeometryReader + CoverFrameKey preference per tile. The preference version re-reduced every tile's dictionary
/// and called the grid's onPreferenceChange on every scroll frame and every frame of the push springs (the push
/// offset moves every tile). The close-flight live origin tracking moved here unchanged.
struct GridTileFrame: ViewModifier {
    let zm: LibraryZoomModel
    let key: Int
    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { f in
                zm.gridGeometry.cellFrames[key] = f
                // 关闭飞行期间用户滚动首页：目标格子的实时 frame 更新到 origin（t365u: pushed → its rest frame）
                if zm.closing, !zm.openFromMini, zm.targetKey == key {
                    let live = (zm.pushAnchor != nil ? zm.pushFrames[key] : nil) ?? f
                    if zm.origin != live { zm.origin = live }
                }
            }
            // a tile that leaves the lazy grid drops out, as it did from the preference dictionary
            .onDisappear { zm.gridGeometry.cellFrames[key] = nil }
    }
}

/// t616u: ONE album menu for the home long-press and the detail page 更多 (same items, order, icons, labels):
/// like / share bar → 播放 (暂停 / 继续播放 when this album is playing) → 随机播放 → 置顶 / 取消置顶 → 关注歌手 / 取消关注
/// → 前往艺人 → 睡眠定时 → 从首页隐藏. Callers only supply what differs per place (play, "is playing", hide).
struct AlbumMenuContent: View {
    @EnvironmentObject private var music: AppleMusicStore
    @Environment(\.openURL) private var openURL
    let c: MusicCollection
    /// this album is the one loaded in the player (→ 暂停 / 继续播放 instead of 播放)
    let isPlayingAlbum: Bool
    /// t619u: detail passes its loaded track count; home relies on Album.trackCount
    var loadedTrackCount: Int? = nil
    /// t661u: 从首页隐藏 only for an album that is on the home grid
    var showHide: Bool = true
    var hideTitle: String = L("从首页隐藏")
    /// t693u: 播放 / 随机播放 only in the home long-press menu (the detail page has its own controls)
    /// 299: 播放 (暂停 / 继续播放 for the playing album) restored in the home / 收藏 menus after 置顶 (as in 296);
    /// the detail 更多 menu still passes false
    var showPlay: Bool = true
    /// 327: 置顶 / 取消置顶 — home / 收藏 long-press only, not the detail 更多 menu
    var showPin: Bool = true
    /// 333: 收藏 long-press — 置顶 / 取消置顶 targets the 收藏 pinned stack (max 3, a 4th replaces the oldest; never disabled)
    var favoritesPin: Bool = false
    /// Detail can refresh its paging source immediately while it remains open.
    var forceHomeRefreshOnUnfollow = false
    var favoriteTitle: String = L("收藏")
    var unfavoriteTitle: String = L("取消收藏")
    /// start this album from the first track
    let play: () -> Void
    /// 从首页隐藏 (home: hide in place; detail: close, then hide)
    let hide: () -> Void
    private var singleTrack: Bool { c.isSingleTrack || loadedTrackCount == 1 }
    var body: some View {
        // t719u / t722u / t723u: ONE structure for the home long-press menu and the detail 更多 menu —
        // (1) native horizontal row: 关注 / 取消关注 (no name), 收藏, 分享 — filled icons; (2) 置顶; (3) the rest.
        // 播放 / 随机播放 are gone from both (tapping a tile plays it; the detail bar has its own controls).
        ControlGroup {
            if case .album = c, music.authorized {
                if music.isFollowing(c) {
                    Button {
                        Task {
                            await music.toggleFollow(
                                c,
                                forceVisibleUpdate: forceHomeRefreshOnUnfollow)
                        }
                    } label: {
                        Label(L("取消关注"), systemImage: "checkmark")   // 334 (user): same glyphs as the detail row
                    }
                } else {
                    Button { Task { await music.toggleFollow(c) } } label: {
                        Label(L("关注"), systemImage: "plus")
                    }
                }
            }
            let liked = music.isLoved(c)
            Button { Task { await music.toggleLove(c) } } label: {
                Label(liked ? unfavoriteTitle : favoriteTitle, systemImage: liked ? "star.slash.fill" : "star.fill")
            }
            Button { AlbumShareCard.share(c) } label: { Label(L("分享"), systemImage: "square.and.arrow.up.fill") }
        }
        // t600u / t605u: 置顶 / 取消置顶 (max AppleMusicStore.maxTopPins; full → disabled with a note)
        if showPin && favoritesPin && PinFeature.enabled { Section {
            if music.isFavPinned(c) {
                Button(L("取消置顶"), systemImage: "pin.slash") { FavPinMove.run { music.toggleFavPin(c) } }
            } else {
                Button(L("置顶"), systemImage: "pin") { FavPinMove.run { music.toggleFavPin(c) } }
            }
        } }
        if showPin && !favoritesPin { Section {
            if music.isTopPinned(c) {
                Button(L("取消置顶"), systemImage: "pin.slash") {
                    withAnimation(.spring(duration: 0.4, bounce: 0)) { music.toggleTopPin(c) }
                }
            } else {
                Button {
                    withAnimation(.spring(duration: 0.4, bounce: 0)) { music.toggleTopPin(c) }
                } label: {
                    Label {
                        Text(L("置顶"))
                        if !music.canTopPin { Text(String(format: L("最多置顶 %lld 个"), Int64(AppleMusicStore.maxTopPins))) }
                    } icon: { Image(systemName: "pin") }
                }
                .disabled(!music.canTopPin)
            }
        } }
        // t728u: 播放 directly below 置顶 — home long-press menu only (the detail page has its own controls)
        if showPlay {
            Section {
                if isPlayingAlbum {
                    Button(music.isPlaying ? L("暂停") : L("继续播放"), systemImage: music.isPlaying ? "pause.fill" : "play.fill") {
                        Task { await music.togglePlayback() }
                    }
                } else {
                    Button(L("播放"), systemImage: "play.fill") { play() }
                }
            }
        }
        if let url = c.artistURL {
            Section {
                Button { openURL(url) } label: {
                    Label { Text(L("前往艺人")); Text(c.artist) } icon: { Image(systemName: "music.microphone") }
                }
            }
        }
        Section { SleepTimerMenu(sleep: music.sleep) }
        if showHide {
            Section {
                Button(hideTitle, systemImage: "eye.slash", role: .destructive) { hide() }
            }
        }
    }
}

/// t616u: 睡眠定时, shared by Settings and the album menus.
struct SleepTimerMenu: View {
    @ObservedObject var sleep: SleepTimer
    var inSettings = false
    private static let presets = [10, 20, 30, 60, 90]

    var body: some View {
        Menu {
            if !inSettings { option(L("播完这张专辑"), .album) }
            ForEach(Self.presets, id: \.self) { n in
                option("\(n) " + L("分钟"), .minutes(n))
            }
            if sleep.isActive {
                Section { Button(L("取消定时"), systemImage: "xmark") { sleep.cancel() } }
            }
        } label: {
            if inSettings {
                HStack(spacing: 5) {
                    if let deadline = sleep.deadline {
                        TimelineView(.periodic(from: .now, by: 1)) { tick in
                            Text(verbatim: SleepTimer.remainingText(deadline.timeIntervalSince(tick.date)))
                                .monospacedDigit()
                        }
                    } else {
                        Text(sleep.mode == .album ? L("播完这张专辑") : L("未开启"))
                    }
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote.weight(.medium))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(.secondary)
                .frame(minWidth: 88, minHeight: 48, alignment: .trailing)
                .contentShape(Rectangle())
            } else {
                Label(L("睡眠定时"), systemImage: "moon.zzz")
            }
        }
        .menuOrder(.fixed)
    }
    @ViewBuilder
    private func option(_ title: String, _ mode: SleepTimer.Mode) -> some View {
        Button { sleep.set(mode) } label: {
            if sleep.mode == mode { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }
}

/// t125u：首页与详情层（叠在 TabView 之上）共享的转场状态
enum MiniArtworkOwner { case mini, flight, detail }

// BEGIN DETAIL CLOSE ROUTING
enum DetailCloseReason: Equatable { case button, gesture }
enum DetailCloseStyle: Equatable { case shrink, slide }
enum DetailCloseRouting {
    /// A downward gesture continues the slide. 收起 shrinks for a zoom page (home / 搜索),
    /// including after paging left/right — same shrink as a close without paging.
    /// A sheet — mini-bar or 收藏 — always slides with the native cover-vertical
    /// dismiss and never shrinks back onto a CD. `paged` / `canShrinkToOrigin`
    /// are ignored and kept only so older call sites still compile.
    static func style(reason: DetailCloseReason, paged: Bool, alreadySheet: Bool, canShrinkToOrigin: Bool = false) -> DetailCloseStyle {
        _ = paged
        _ = canShrinkToOrigin
        if alreadySheet || reason == .gesture { return .slide }
        return .shrink
    }
    /// 关注 crate opens through the same `openAt` + `externalOrigin` path as 搜索 / 收藏 tiles.
    /// Requiring `externalOrigin == nil` made every real 关注 CD open look like "not home".
    static func isHomeSurface(fromFavorites: Bool, openFromMini: Bool, sheetEntry: Bool, hasExternalOrigin: Bool, homeCrateEntry: Bool) -> Bool {
        !fromFavorites && !openFromMini && !sheetEntry && (!hasExternalOrigin || homeCrateEntry)
    }
}
// END DETAIL CLOSE ROUTING

@MainActor
final class LibraryZoomModel: ObservableObject {
    let caseHaptics = CaseMotionHaptics()
    // Frames are an imperative lookup for the flight origin, not a rendering input.
    // Only the selected live origin is published during closing, exactly as before.
    let gridGeometry = LibraryGridGeometry()
    @Published var homeStartupReady = false
    @Published var selectedCollection: MusicCollection?
    /// Present Settings from the shared root, even when search replaces the tabs.
    @Published var showSettings = false
    /// t638u: a tile tapped while the previous close was still finishing → opened right after it completes
    var pendingOpen: (() -> Void)?
    @Published var pendingHomeHide: MusicCollection?
    var openToken = 0
    /// t490u: open / play requests coming from the 收藏 and 搜索 tabs, handled by the home tab
    @Published var homeRequest: HomeRequest?
    /// t222u：本次详情从哪里打开（网格格子 / 底部 mini player），关闭时回到同一处
    @Published var openFromMini = false
    var miniEntryAlbumID: String?
    /// t222u：本次飞行的另一端是格子（隐藏该格子）还是 mini player 唱片（隐藏 mini 唱片、格子保持可见）
    @Published var flyToTile = true
    /// 兼容原网格回退路径的旧标签包围盒；mini 飞行不再采用这一旋转后的矩形。
    /// 317: plain lookups read at open / close time — NOT @Published: while the bar slides they changed every frame and
    /// each write re-rendered the whole LibraryView (grid + detail) → the zoom jank in 312–316
    var miniDiscFrame: CGRect = .zero
    /// 未旋转容器内的标签正圆（8.3077pt），与飞行层同为 global 坐标。
    var miniLabelFrame: CGRect = .zero
    @Published var miniOwner: MiniArtworkOwner = .mini
    @Published var miniArtwork: MiniArtworkSnapshot?
    var miniRenderedArtwork: MiniArtworkSnapshot?
    let miniPhase = MiniDiscPhase()
    var miniAngle = 0.0
    // Snapshot the groups with the page order. Search and favorites keep the individual releases.
    var homeSingleGroups = [String: HomeSingleGroup]()
    @Published var collectionSongs: [Song]?
    @Published var presented: Bool = false
    @Published var flipBusy: Bool = false
    @Published var closing: Bool = false
    @Published var autoplay: Bool = false
    @Published var zoom: CGFloat = 0
    @Published var contentAlpha: Double = 0
    @Published var gridDim: CGFloat = 0
    @Published var wipe: CGFloat = 0
    @Published var origin: CGRect = .zero
    @Published var sleeveFrame: CGRect = .zero
    @Published var selectedIndex: Int = AlbumData.featuredIndex
    /// t290u: push-away state (TilePushAway); anchor = the tapped tile's global frame (nil = opened from mini)
    /// t291: push progress 0…1 (continuous, so the drag-down close can drive it); pushAway = the old Bool view of it
    @Published var pushP: Double = 0
    var pushAway: Bool {
        get { pushP > 0.5 }
        set { pushP = newValue ? 1 : 0 }
    }
    @Published var pushOpacity: Double = 1
    /// 311: during a close the bottom bar (mini player + search) stays where it was pushed — it must not come back over
    /// the returning card. Released (animated, same TilePushAway.close / fadeBack curves) in the close completion.
    @Published var barHoldP: Double? = nil
    /// 313: detail opened from the crate; lid requested open (tap / play)
    @Published var crateDetail = false
    /// 316: opened from the horizontal case row → the whole-case flight (read when the flight renders)
    var rowEntry = false
    /// 332: the row's gyro turn (degrees) at the tap — the flight starts from it (not published)
    var rowGyro: CGSize = .zero
    /// 343: this open was launched by releasing a pressed home case (Motion.zoomEaseFromPress); not @Published
    var openFromPress = false
    /// 332: bumped when a carousel-entry close lands → the front case's springy settle
    @Published var rowLandTick = 0
    /// 319: opened from a flat jewel-case tile outside home (the 收藏 grid) → whole-case flight, posed with the zoom
    var caseEntry = false
    @Published var crateLidWanted = false
    /// A later pause on the same album owns its own coast and lid deadline.
    var discPlaybackGeneration = 0
    @Published var barHoldO: Double? = nil
    /// 314: home chrome out while a detail is open from ANY entry (grid / crate / mini / search / 收藏): 0 = shown,
    /// 1 = bottom bar slid straight down off the screen + top bar hidden. Set to 1 when the open zoom starts, back to 0
    /// only in the close completion (after the card has landed).
    @Published var barOut: Double = 0
    /// Holds the 收藏 close bar copy for two frames after `closing` is cleared, so the
    /// primary bar's glass can commit at rest before the copy is removed.
    @Published var barCopyHold = false
    /// 397: freeze the primary mini-bar title for the close slide so it cannot
    /// flash from a "- Single" long title to the short one mid-return.
    @Published var closeBarLockedTitle: String? = nil
    @Published var closeBarLockedArtist: String? = nil
    /// Resting global minY of the shared mini + search bar, captured only while barOut == 0.
    /// The 收藏 close overlay copy uses this so BarSlideDown travels the same distance as the real bar.
    var barRestMinY: CGFloat = 0
    /// 337 (user t1132u): the open in progress is the mini-bar sheet → home top bar / carousel text / dim stay as they
    /// are (set at every open start, so it only changes while barOut is 0)
    @Published var homeKeep = false
    /// 402: must live on the shared model. 390 stored this as @State on each LibraryView,
    /// so the home tab and the overlay detail instance could disagree; leftover chrome
    /// on the overlay then treated the next home zoom as a sheet (zoom locked at 1)
    /// while flyingCover still flew.
    @Published var slideChrome = false
    var slideChromeDemoteToken = 0
    /// Shared between the home opener and overlay host, scoped to this scene.
    weak var detailWindow: UIWindow?
    @Published var sheetViewport: DetailSheetViewport?
    func captureSheetViewport() {
        guard let window = detailWindow, window.bounds.width > 0, window.bounds.height > 0 else { return }
        let viewport = DetailSheetViewport(window)
        guard sheetViewport != viewport else { return }
        withoutAnimation { sheetViewport = viewport }
    }
    var pushAnchor: CGRect?
    var pushFrames: [Int: CGRect] = [:]
    /// 343 perf (user: the whole phone gets laggy after a while): the lid / disc progress is NOT a model publish any more.
    /// The case lid ramps it every display frame for 1.3 s (FrameRamp) and every write re-evaluated EVERY view observing
    /// this model (LibraryView's whole body, the detail page, the bars…). It lives in `lid`, observed only by the views
    /// that draw it (AlbumDetailView's sleeve / case and its button anchor). Logic reads / writes unchanged.
    let lid = LidProgress()
    var pull: CGFloat {
        get { lid.value }
        set { if lid.value != newValue { lid.value = newValue } }
    }
    @Published var flip: Double = 0
    /// t160u：封面翻到背面 = 歌词模式
    @Published var lyricsMode: Bool = false
    /// Corner-parked after the lyrics flip; LibraryView waits for unpark to finish before flipping back.
    @Published var lyricsParked: Bool = false
    /// t356u: sleeve keeps its pulled-out scale through the lyrics merge → flip → back
    @Published var mergeHold = false
    @Published var demoToken: Int = 0
    @Published var motionStart: Date = .distantPast
    @Published var recordingStarted: Bool = false
    @Published var nowPlayingCollection: MusicCollection? = nil
    var browseAutoplayID: MusicCollection.ID? = nil
    /// t480u: album opened from search; if it is the one playing when the detail closes, it goes first on home
    var searchOpenedID: MusicCollection.ID? = nil   // t463u
    /// 421: set only when opening from a search-result pile, so that path can slide up without changing 关注 / 收藏 CD opens.
    var searchResultOpen = false
    /// 447: this open is a search-result sheet. Kept through present so the first
    /// cover-vertical can be deferred one turn without affecting 关注 / 收藏.
    var searchSheetPresent = false
    /// The CD crate is now the sole home presentation.
    let homeCratePreview = true
    /// t506u: detail opened from a 搜索 / 收藏 tile: that tile's global frame (open origin + close target)
    @Published var externalOrigin: CGRect? = nil
    /// t85u: this detail was opened from the 收藏 cascade / grid / crate. Search can stay
    /// on the 收藏 tab (it does not switch), so `tab == .favorites` is not enough to
    /// drive the cascade close / occluder.
    var fromFavorites = false
    /// 393: the cascade's pulled-out case id, stored off @State so a parent
    /// rebuild (ContentView republishing the zoom model) does not snap the pile
    /// back to rest under a floating sheet.
    var favoritesPulledID: String? = nil
    /// 330: the 收藏 / search source tile hides only once the flight layer has drawn (armed at the open gate, after
    /// the frames that build the page) — never a frame with neither the tile nor the flying case on screen
    @Published var extTileHideArmed = false
    /// t742u: render-server snapshot of the tapped tile, taken at tap time, shown as the flight cover when the album's
    /// artwork can't be drawn synchronously (library musicKit:// artwork without a cached official cover)
    var tapSnapshot: (view: UIView, rect: CGRect)? = nil
    /// 335: the exact bitmap the tapped cell showed (ShownCover) — the open flight's cover until it lands
    var handoffImage: UIImage? = nil
    /// 335: the tapped case's DRAWN row offset (index − animated position) — non-zero when tapped while a snap was easing in
    var rowOffset: CGFloat = 0
    /// 335: the flight has its own image from frame 1 → the hand-off bitmap only until the zoom moves
    var handoffTakeoffOnly = false
    /// t738u: > 0 while openCollection is starting this album's queue (blocks the pause → retract follow-up)
    var playbackStarting = 0
    /// Home and the detail overlay are separate LibraryView instances.
    @Published var coverPlaybackPending: (albumID: MusicCollection.ID, request: Int)?
    /// t513u: 收藏 tile frames snapshotted at open + their own push state (same springs as the home push)
    var extPushFrames: [String: CGRect] = [:]
    /// t517u: opened from 收藏 → swipes page only through the 收藏 list (nil = home order)
    var extPageList: [MusicCollection]? = nil
    /// Continuous 0…1 push of 收藏 / search tiles (and their close occluders). `extPushAway` is the Bool view.
    /// A Bool-only write was enough to start implicit animation on views that already existed, but a newly
    /// inserted occluder was born at the target (rest) and never interpolated.
    @Published var extPushP: Double = 0
    var extPushAway: Bool {
        get { extPushP > 0.5 }
        set { extPushP = newValue ? 1 : 0 }
    }
    @Published var inlineSearch = false   // t533u
    var lastSearchTap: CFTimeInterval = 0   // 296
    var autoFollowDone = 0   // 298: last autoAdvanceToken the detail page handled
    var autoFollowSourceToken = 0
    var autoFollowSource: MusicCollection?
    var autoFollowScheduledToken: Int?
    @Published var autoFollowTick = 0   // 298: → AlbumDetailView pages to the playing album with the swipe animation
    var autoFollowTarget: MusicCollection?
    /// t543u: 首页 / 收藏 switch lives in the top bar; `--tab N` still picks the start page
    @Published var tab: AppTab = {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "--tab"), i + 1 < a.count, let n = Int(a[i + 1]), let t = AppTab(rawValue: n), t == .favorites { return t }
        return .library
    }()
    @Published var searchQuery = ""       // t539u: typed in the header bar
    @Published var searchSubmitted = ""   // t539u: set by the keyboard 搜索 key
    @Published var searchSubmissionRevision = 0
    func submitSearch(_ raw: String) {
        searchSubmitted = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        searchSubmissionRevision &+= 1
    }
    /// Stays true after a submitted search until search is closed, so the
    /// result-page blur remains when the field is cleared.
    @Published var searchBackdrop = false
    @Published var extPushOpacity: Double = 1
    @Published var closeQueued: Bool = false
    /// Lyrics close: unpark + flip-back in progress; the shrink / sheet close has not started
    @Published var lyricsClosePending: Bool = false
    /// 326: opened from the mini player bar → Apple Music-style sheet (the page slides up / down), no zoom flight
    @Published var sheetEntry = false
    /// 326: the sheet's interactive pull-down offset
    @Published var sheetDrag: CGFloat = 0
    /// User changed albums with a horizontal swipe while this detail was open.
    @Published var detailPaged = false
    /// Whole-page slide close (same curve as the mini-bar sheet), not a shrink flight.
    @Published var slideClosing = false
    var pendingCloseReason: DetailCloseReason = .button
    /// 324: the lid finished opening (pull animation completed at 1); cleared as soon as pull leaves 1
    @Published var lidSettled = false
    @Published var curveLabel: String? = nil
    @Published var landed: Bool = false
    @Published var targetKey: Int? = nil
    @Published var scrollRequest: Int? = nil
    @Published var gridFrame: CGRect = .zero
}

final class LibraryGridGeometry {
    var cellFrames: [Int: CGRect] = [:]
}

/// t158u：演示数据只在模拟器录屏 / 调试参数下使用；正常启动永远不显示假数据
/// t216u：功能开关（关掉的功能代码保留，只是不出现在界面上）
enum Features {
    /// 首页右上角搜索按钮 + 搜索面板
    static let searchEnabled = true   // t474u: search back on
}

enum DemoMode {
    static let enabled: Bool = {
        let a = ProcessInfo.processInfo.arguments
        return a.contains("--record-demo") || a.contains("--open-featured") || a.contains("--debug-mini-cycle")
            || a.contains("--stress-open") || a.contains("--stress-mini")   // t729u / t742u
            || DiscProfile.enabled   // t397u: simulator disc profiling
    }()
}

// MARK: - t196u：搜索

/// Shared artist-name and follow-action typography above each album grid.
private enum SearchArtistTypography {
    static let size: CGFloat = 22
    static let weight: Font.Weight = .semibold
}

private struct SearchArtistGroup: View {
    let artist: String
    let albums: [MusicCollection]
    let catalogArtistID: String?
    let tileFrames: TileFrameStore
    var onOpen: (MusicCollection) -> Void

    @EnvironmentObject private var music: AppleMusicStore
    private var count: Int { albums.count }
    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 4, alignment: .top), count: 3)

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(artist)
                        .font(.system(size: SearchArtistTypography.size, weight: SearchArtistTypography.weight))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    // Shared interpunct so switching follow state does not shift the name.
                    Text(" · ")
                        .font(.system(size: SearchArtistTypography.size, weight: .regular))
                        .foregroundStyle(.secondary)
                    followStatusCaption
                }
                Text(ArtistGrouping.countText(count))
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 4) {
                ForEach(albums) { album in
                    Button { onOpen(album) } label: {
                        ArtworkFill(artwork: album.artwork,
                                    official: album.officialQuery,
                                    useDisplaySize: true)
                            .background(album.artwork?.backgroundColor.map { Color(cgColor: $0) } ?? DS.paper)
                            .clipped()
                            .reportTileFrame(album.id, into: tileFrames)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(album.title)，\(album.artist)")
                }
            }
        }
        .padding(.horizontal, DS.contentInset)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(followAccessLabel)
    }

    /// 「＋关注」and「已关注」share the artist-name metrics and a reserved width
    /// so tapping follow does not move the label.
    private var followStatusCaption: some View {
        let followLabel = "＋" + L("关注")
        let followedLabel = L("已关注")
        let following = music.isFollowing(artist, catalogArtistID: catalogArtistID)
        return ZStack(alignment: .leading) {
            Text(followLabel)
                .font(.system(size: SearchArtistTypography.size, weight: SearchArtistTypography.weight))
                .hidden()
                .accessibilityHidden(true)
            Text(followedLabel)
                .font(.system(size: SearchArtistTypography.size, weight: SearchArtistTypography.weight))
                .hidden()
                .accessibilityHidden(true)
            if following {
                Text(followedLabel)
                    .font(.system(size: SearchArtistTypography.size, weight: SearchArtistTypography.weight))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text(followLabel)
                    .font(.system(size: SearchArtistTypography.size, weight: SearchArtistTypography.weight))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    // Expand the tap target without changing the text's layout box.
                    .padding(.vertical, 4)
                    .padding(.trailing, 8)
                    .contentShape(Rectangle())
                    .padding(.vertical, -4)
                    .padding(.trailing, -8)
                    .onTapGesture {
                        Task {
                            await music.toggleFollow(artistName: artist, catalogArtistID: catalogArtistID,
                                                     followOnly: true)
                        }
                    }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(L("关注") + " " + artist)
            }
        }
        .animation(nil, value: following)
    }

    private var followAccessLabel: String {
        if music.isFollowing(artist, catalogArtistID: catalogArtistID) {
            return artist + "，" + L("已关注") + "，" + ArtistGrouping.countText(count)
        }
        return artist + "，" + L("关注") + "，" + ArtistGrouping.countText(count)
    }

}

/// 449: search-result albums only. Collaborations / mixtapes are dropped, except
/// when the query itself is exactly that credit. Solo names that merely contain
/// 和 (e.g. 和田光司) are kept. 关注 / 收藏 lists do not use this.
enum SearchSoloAlbums {
    static func normalize(_ raw: String) -> String {
        let simplified = raw.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? raw
        return simplified
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func matching(_ albums: [MusicCollection], query: String) -> [MusicCollection] {
        let q = normalize(query)
        // A solo artist's saved records may use a different language from the
        // catalog. An exact name hit must never hide the other fetched releases.
        if isCollaboration(q) {
            let exact = albums.filter { normalize($0.artist) == q }
            if !exact.isEmpty { return exact }
        }
        // A punctuation mark is not evidence of separate artist entities:
        // Earth, Wind & Fire and Belle & Sebastian are single bands.
        return albums.filter { !$0.searchHasMultipleArtists && !hasFeaturedGuest($0.artist) }
    }

    /// Infer aliases only from shared releases, never from partial name matches.
    /// Run before deduplication so a removed catalog copy can still link its
    /// English artist credit to the user's localized library credit.
    static func artistAliases(in albums: [MusicCollection], query: String,
                              preferredChinese: Bool? = nil,
                              followedArtistNames: [String: String] = [:],
                              artistIDsByCollection: [String: Set<String>] = [:]) -> [String: String] {
        var parent: [String: String] = [:]
        var names: [String: String] = [:]
        var order: [String] = []
        var releaseArtists: [String: String] = [:]
        // A discography repeats the same credits on many releases. Scope memoization
        // to this pass, including credits excluded from alias inference.
        var credits: [String: String?] = [:]
        func root(_ name: String) -> String {
            var current = name
            while let next = parent[current], next != current { current = next }
            return current
        }
        func register(_ value: String) -> String? {
            if let cached = credits[value] { return cached }
            let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = normalize(raw)
            guard !name.isEmpty, !isCollaboration(name) else {
                credits[value] = .some(nil)
                return nil
            }
            credits[value] = name
            if parent[name] == nil {
                parent[name] = name
                names[name] = raw
                order.append(name)
            }
            return name
        }
        func connect(_ left: String, _ right: String) {
            let leftRoot = root(left), rightRoot = root(right)
            if leftRoot != rightRoot { parent[rightRoot] = leftRoot }
        }
        for album in albums {
            guard let name = register(album.artist) else { continue }
            var keys = album.searchReleaseIdentityKeys
            let artistIDs = artistIDsByCollection[album.id] ?? []
            if artistIDs.count == 1, let artistID = artistIDs.first,
               !album.artist.contains(where: { ",，、;；".contains($0) }) {
                keys.append("followed-artist-\(artistID)")
                if let followedName = followedArtistNames[artistID], let alias = register(followedName) {
                    connect(name, alias)
                }
            }
            for key in keys {
                if let previous = releaseArtists[key] {
                    connect(previous, name)
                } else {
                    releaseArtists[key] = name
                }
            }
        }
        let q = normalize(query)
        var displayNames: [String: String] = [:]
        let queryGroup = parent[q].map { _ in root(q) }
        if let queryGroup { displayNames[queryGroup] = query.trimmingCharacters(in: .whitespacesAndNewlines) }
        func preferred(_ value: String) -> Bool {
            guard let preferredChinese else { return false }
            return value.unicodeScalars.contains {
                preferredChinese ? (0x3400...0x9FFF).contains($0.value)
                    : (65...90).contains($0.value) || (97...122).contains($0.value)
            }
        }
        for name in order {
            let group = root(name)
            if displayNames[group] == nil {
                displayNames[group] = names[name]
            } else if group != queryGroup, let candidate = names[name],
                      preferred(candidate), !preferred(displayNames[group] ?? "") {
                displayNames[group] = names[name]
            }
        }
        return Dictionary(uniqueKeysWithValues: order.map {
            ($0, displayNames[root($0)] ?? names[$0] ?? $0)
        })
    }

    /// Resolve strong identities first. A title is only a fallback for an
    /// unlinked library copy with exactly one compatible catalog release.
    static func merged(_ albums: [MusicCollection], aliases: [String: String],
                       representativeIDs: inout [String: String]) -> [MusicCollection] {
        var parent = Array(albums.indices)
        func root(_ index: Int) -> Int {
            var current = index
            while parent[current] != current { current = parent[current] }
            return current
        }
        func connect(_ left: Int, _ right: Int) {
            let a = root(left), b = root(right)
            if a != b { parent[max(a, b)] = min(a, b) }
        }
        var releases: [String: Int] = [:]
        var titles: [String: [Int]] = [:]
        for (index, album) in albums.enumerated() {
            for key in album.searchIdentityKeys {
                if let previous = releases[key] { connect(previous, index) }
                else { releases[key] = index }
            }
            let artist = normalize(aliases[normalize(album.artist)] ?? album.artist)
            let title = HomeFeed.albumTitleArtistKey(title: normalize(album.title), artist: artist)
            titles[title, default: []].append(index)
        }
        var known: [Int: Bool] = [:]
        var catalog: [Int: Bool] = [:]
        for (index, album) in albums.enumerated() {
            let group = root(index)
            known[group] = (known[group] ?? false) || album.searchHasCatalogIdentity
            if case .album(_, let fromCatalog) = album {
                catalog[group] = (catalog[group] ?? false) || fromCatalog
            }
        }
        for indices in titles.values {
            let groups = Set(indices.map(root))
            guard groups.count == 2 else { continue }
            let pair = Array(groups)
            let a = pair[0], b = pair[1]
            guard (known[a] ?? false) != (known[b] ?? false),
                  (catalog[a] ?? false) != (catalog[b] ?? false) else { continue }
            let hasKnownIdentity = (known[a] ?? false) || (known[b] ?? false)
            let hasCatalog = (catalog[a] ?? false) || (catalog[b] ?? false)
            connect(a, b)
            known[root(a)] = hasKnownIdentity
            catalog[root(a)] = hasCatalog
        }
        var seen = Set<Int>()
        return albums.enumerated().compactMap { index, album in
            let group = root(index)
            representativeIDs[album.id] = albums[group].id
            return seen.insert(group).inserted ? album : nil
        }
    }

    static func relevance(_ album: MusicCollection, query: String, aliases: [String: String],
                          topArtist: String?, releaseRanks: [String: Int]) -> Int {
        let q = normalize(query)
        guard !q.isEmpty else { return 6 }
        let artist = normalize(aliases[normalize(album.artist)] ?? album.artist)
        if artist == q { return 0 }
        if let topArtist, artist == normalize(aliases[normalize(topArtist)] ?? topArtist) { return 1 }
        let songRank = album.searchIdentityKeys.compactMap { releaseRanks[$0] }.min() ?? 6
        let title = normalize(album.title)
        if title == q { return min(2, songRank) }
        if songRank < 6 { return songRank }
        if artist.contains(q) { return 4 }
        return title.contains(q) ? 5 : 6
    }

    /// Multi-artist credits: 「和」/「&」/「feat」 between two names.
    static func isCollaboration(_ raw: String) -> Bool {
        let name = normalize(raw)
        guard !name.isEmpty else { return false }
        if isSplit(name, separator: "&") { return true }
        if isSplit(name, separator: "＆") { return true }
        if hasFeaturedGuest(name) { return true }
        // 和 as a conjunction only when both sides look like their own name
        // (≥ 2 characters). This heuristic only protects alias inference.
        if let range = name.range(of: "和") {
            let left = name[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let right = name[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if left.count >= 2 && right.count >= 2 { return true }
        }
        return false
    }

    private static func hasFeaturedGuest(_ raw: String) -> Bool {
        let lower = normalize(raw)
        let featMarks = [
            " feat.", " feat ", "(feat.", "(feat ",
            " ft.", " ft ", "(ft.", "(ft ",
            " featuring ", "(featuring "
        ]
        return featMarks.contains(where: { lower.contains($0) })
    }

    private static func isSplit(_ name: String, separator: String) -> Bool {
        guard let r = name.range(of: separator, options: .caseInsensitive) else { return false }
        let left = name[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
        let right = name[r.upperBound...].trimmingCharacters(in: .whitespaces)
        return !left.isEmpty && !right.isEmpty
    }
}

private enum SearchSongAlbums {
    /// Both the alternate-query check and the final filter share this request's aliases.
    /// Skip indexing entirely when the search returns no candidate songs.
    final class Matcher {
        let normalizedQuery: String
        private let aliases: [String: String]
        private lazy var tokens = normalizedQuery.split(whereSeparator: \.isWhitespace).map(String.init)
        private lazy var namesByArtist: [String: [String]] = {
            var names: [String: [String]] = [:]
            for (alias, displayName) in aliases {
                names[SearchSoloAlbums.normalize(displayName), default: []].append(alias)
            }
            return names
        }()

        init(normalizedQuery: String, aliases: [String: String]) {
            self.normalizedQuery = normalizedQuery
            self.aliases = aliases
        }

        func matches(_ song: Song) -> Bool {
            let q = normalizedQuery
            let title = SearchSoloAlbums.normalize(song.title)
            let artist = SearchSoloAlbums.normalize(song.artistName)
            let canonical = aliases[artist].map(SearchSoloAlbums.normalize) ?? artist
            let equivalentNames = namesByArtist[canonical] ?? []
            let names = Set(equivalentNames + [artist, canonical]).filter { !$0.isEmpty }
            // An artist search already loads its complete album catalog.
            guard !q.isEmpty, !names.contains(q) else { return false }
            if title.contains(q) { return true }
            for name in names where q.hasPrefix(name) {
                var suffix = String(q.dropFirst(name.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if suffix.hasPrefix("的") { suffix.removeFirst() }
                suffix = suffix.trimmingCharacters(in: .whitespacesAndNewlines)
                if !suffix.isEmpty, title.contains(suffix) { return true }
            }
            return tokens.count > 1 && tokens.contains(where: { title.contains($0) })
                && tokens.allSatisfy { token in title.contains(token) || names.contains { $0.contains(token) } }
        }
    }

    /// Try a natural artist「的」song phrase only after the original query failed
    /// to match songs. Titles such as「可爱的女人」keep their original query.
    static func alternateTerm(_ query: String) -> String? {
        let q = SearchSoloAlbums.normalize(query)
        guard let linker = q.range(of: "的") else { return nil }
        let artist = q[..<linker.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        let title = q[linker.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard artist.count >= 2, title.count >= 2 else { return nil }
        return "\(artist) \(title)"
    }

    static func artistQuery(_ query: String, aliases: [String: String]) -> String {
        let raw = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let q = SearchSoloAlbums.normalize(raw)
        let names = Set(Array(aliases.keys) + Array(aliases.values)).sorted { $0.count > $1.count }
        for name in names {
            let normalized = SearchSoloAlbums.normalize(name)
            guard !normalized.isEmpty, q.hasPrefix(normalized) else { continue }
            let prefix = String(raw.prefix(name.count))
            if SearchSoloAlbums.normalize(prefix) == normalized { return prefix }
        }
        return raw
    }
}

private struct SearchExecutionKey: Hashable {
    let term: String
    let revision: Int
    let demoMode: Bool
}

struct LibrarySearchSheet: View {
    @EnvironmentObject private var music: AppleMusicStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    /// t520u: the term actually searched — set only when the keyboard 搜索 key is pressed
    @State private var submitted = ""
    @State private var submissionRevision = 0
    @State private var searching = false
    @State private var searchFailed = false
    @State private var searchRequestID = UUID()
    @State private var albums: [MusicCollection] = []
    @State private var searchArtistAliases: [String: String] = [:]
    @State private var searchTopArtistName: String?
    @State private var searchTopArtistID: String?
    @State private var searchReleaseRanks: [String: Int] = [:]
    @State private var searchCatalogArtistIDs: [String: Set<String>] = [:]
    @State private var songs: [(Song, Bool)] = []   // (song, fromCatalog)
    // t489u: recent searches are the tapped results themselves (cover, kind, artist), like Apple Music
    @State private var recents: [RecentHit] = RecentHit.load()
    // t486u: album / song segments under the field
    enum Scope: Hashable { case albums, songs }
    @State private var scope: Scope = .albums
    @FocusState private var fieldFocused: Bool
    /// t490u: false when shown as a tab
    var showsClose = true
    /// t533u: slim bar over home; results appear on a blurred layer only while there is text
    var inline = false
    private var searchTaskKey: SearchExecutionKey {
        SearchExecutionKey(term: submitted,
                           revision: inline ? zmInline.searchSubmissionRevision : submissionRevision,
                           demoMode: music.demoLibraryEnabled)
    }
    private func submitSearch() {
        submitted = query.trimmingCharacters(in: .whitespacesAndNewlines)
        submissionRevision &+= 1
    }
    private var shownAlbums: [MusicCollection] {
        let _ = music.emptyAlbumRevision
        let list = scope == .albums ? albums : []
        let kept = list.filter { !ConfirmedEmptyAlbums.contains($0) }
        return SearchSoloAlbums.matching(kept, query: submitted)
    }
    private var shownSongs: [(Song, Bool)] { scope == .songs ? songs : [] }
    /// Prefer the catalog's artist hit; otherwise use an unambiguous album
    /// artist relationship. A localized display label is never an ID guess.
    private func catalogArtistID(for name: String, albums: [MusicCollection]) -> String? {
        let normalized = SearchSoloAlbums.normalize(name)
        if let top = searchTopArtistName,
           SearchSoloAlbums.normalize(searchArtistAliases[SearchSoloAlbums.normalize(top)] ?? top) == normalized {
            return searchTopArtistID
        }
        let ids = Set(albums.flatMap { searchCatalogArtistIDs[$0.id] ?? [] })
        return ids.count == 1 ? ids.first : nil
    }
    /// Preserve source order within each relevance tier, including localized aliases.
    private var artistPiles: [(name: String, albums: [MusicCollection])] {
        var order: [String] = []
        var map: [String: [MusicCollection]] = [:]
        for c in shownAlbums {
            let raw = c.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = raw.isEmpty ? L("未知艺人") : (searchArtistAliases[SearchSoloAlbums.normalize(raw)] ?? raw)
            if map[name] == nil { order.append(name) }
            map[name, default: []].append(c)
        }
        var ranks: [String: Int] = [:]
        var contentRanks: [String: Int] = [:]
        for album in shownAlbums {
            ranks[album.id] = SearchSoloAlbums.relevance(
                album, query: submitted, aliases: searchArtistAliases,
                topArtist: searchTopArtistName, releaseRanks: searchReleaseRanks
            )
            contentRanks[album.id] = SearchSoloAlbums.relevance(
                album, query: submitted, aliases: searchArtistAliases,
                topArtist: nil, releaseRanks: searchReleaseRanks
            )
        }
        for name in order {
            map[name] = map[name]?.enumerated().sorted {
                let left = ranks[$0.element.id] ?? 6, right = ranks[$1.element.id] ?? 6
                if left != right { return left < right }
                let leftContent = contentRanks[$0.element.id] ?? 6
                let rightContent = contentRanks[$1.element.id] ?? 6
                return leftContent == rightContent ? $0.offset < $1.offset : leftContent < rightContent
            }.map(\.element)
        }
        order = order.enumerated().sorted {
            let left = map[$0.element]?.compactMap { ranks[$0.id] }.min() ?? 6
            let right = map[$1.element]?.compactMap { ranks[$0.id] }.min() ?? 6
            return left == right ? $0.offset < $1.offset : left < right
        }.map(\.element)
        return order.compactMap { name in
            guard let group = map[name], !group.isEmpty else { return nil }
            return (name: name, albums: group)
        }
    }
    var onOpen: (MusicCollection) -> Void
    var onPlay: (Song, [Song], Bool) -> Void
    /// t506u: open in place from the tapped tile (tabs); nil = old path
    var onOpenAt: ((MusicCollection, CGRect) -> Void)? = nil
    var onCancel: () -> Void = {}
    @EnvironmentObject private var zmInline: LibraryZoomModel
    @State private var tileFrames = TileFrameStore()
    private func go(_ c: MusicCollection, _ key: String) {
        // t604u: an album opened from the results pages through the album results (in result order) on the detail page
        let orderedAlbums = artistPiles.flatMap(\.albums)
        zmInline.extPageList = orderedAlbums.contains(where: { $0.id == c.id }) ? orderedAlbums : nil
        // t85u: never inherit a previous 收藏 close (push frames / occluder set) when opening from search
        zmInline.fromFavorites = false
        zmInline.extPushFrames = [:]
        zmInline.extPushAway = false
        zmInline.extPushOpacity = 1
        // Search results are square artwork; the opening starts from that cover.
        zmInline.caseEntry = false
        if let onOpenAt, let r = tileFrames.frames[key], r.width > 0 { onOpenAt(c, r) } else { onOpen(c) }
    }

    struct RecentHit: Codable, Hashable, Identifiable {
        enum Kind: String, Codable { case album, playlist, song }
        var kind: Kind
        var rawID: String
        var title: String
        var artist: String
        var art: String?
        var catalog: Bool
        var id: String { kind.rawValue + "-" + rawID }
        var kindText: String { switch kind { case .album: L("专辑"); case .playlist: L("歌单"); case .song: L("歌曲") } }

        static let key = "vinyl.recentHits"
        static func load() -> [RecentHit] {
            guard let d = UserDefaults.standard.data(forKey: key) else { return [] }
            return (try? JSONDecoder().decode([RecentHit].self, from: d)) ?? []
        }
        static func save(_ r: [RecentHit]) {
            UserDefaults.standard.set(try? JSONEncoder().encode(r), forKey: key)
        }
        static func artURL(_ a: Artwork?) -> String? {
            guard let u = a?.url(width: 120, height: 120), u.scheme?.hasPrefix("http") == true else { return nil }
            return u.absoluteString
        }
    }

    var body: some View {
        // t500u: as a tab, a system large title "搜索" top-left, same as 收藏
        if inline { inlinePage } else { page }
    }


    /// t539u: results only (the field lives in the home header); query comes from the zoom model
    private var inlinePage: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // t587u: blur the grid once a search has been submitted.
            // 441: clearing the field drops results but keeps this blur while search stays open.
            .background {
                Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
                    .opacity((!submitted.isEmpty || zmInline.searchBackdrop) ? 1 : 0)
                    .animation(.easeOut(duration: 0.2), value: submitted.isEmpty || zmInline.searchBackdrop)
            }
            .scrollDismissesKeyboard(.immediately)
            .task(id: searchTaskKey) { await runSearch() }
            .onAppear {
                query = zmInline.searchQuery
                submitted = zmInline.searchSubmitted
            }
            .onChange(of: zmInline.searchQuery) { _, q in query = q }
            .onChange(of: zmInline.searchSubmitted) { _, q in submitted = q }
            .tint(.primary)
    }

    private var page: some View {
        // t514u: title + field + segments ride in a top safe-area bar → same soft edge blur as home when scrolled
        content
        .pageTopBar {
            VStack(spacing: 0) {
                if !showsClose { TabPageTitle(L("搜索")) }
                header
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .task(id: searchTaskKey) { await runSearch() }
        .onChange(of: query) { _, q in if q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { submitted = "" } }
        // t508u: no keyboard by default; it comes up when the field is tapped
        // Isolate from root .tint(DS.ink), same as SettingsSheet (t394u)
        .tint(.primary)
    }

    // MARK: header — field + close on one row (t489u), segments below

    private var header: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField(L("搜索音乐"), text: $query)
                        .focused($fieldFocused)
                        .submitLabel(.search)
                        .onSubmit { submitSearch() }
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("清除文字"))
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .modifier(SearchFieldBackground())
                if showsClose {
                    GlassCircleButton(systemImage: "xmark", accessibilityText: L("关闭"), ink: .primary) { dismiss() }
                }
            }
            Picker(L("范围"), selection: $scope) {
                Text(L("专辑")).tag(Scope.albums)
                Text(L("歌曲")).tag(Scope.songs)
            }
            .pickerStyle(.segmented)
        }
        .padding(.horizontal, DS.contentInset)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private struct SearchFieldBackground: ViewModifier {
        func body(content: Content) -> some View {
            if #available(iOS 26.0, *) {
                content.glassEffect(.regular.interactive(), in: Capsule())
            } else {
                content.background(Color(.secondarySystemFill), in: Capsule())
            }
        }
    }

    // MARK: content

    @ViewBuilder
    private var content: some View {
        if submitted.isEmpty && inline {
            // t585u: no keyboard hint, just empty space until a search is submitted
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if submitted.isEmpty {
            if music.demoLibraryEnabled || recents.isEmpty {
                EmptyNotice(text: L("搜索音乐") + "\n" + L("搜索专辑、歌单或歌曲。"))   // 310: was ContentUnavailableView
            } else {
                List {
                    Section {
                        ForEach(recents) { hit in
                            Button { openRecent(hit) } label: { recentRow(hit) }
                                .buttonStyle(.plain)
                                .listRowInsets(EdgeInsets(top: 8, leading: DS.contentInset, bottom: 8, trailing: DS.contentInset))
                        }
                        .onDelete { idx in recents.remove(atOffsets: idx); RecentHit.save(recents) }
                    } header: {
                        HStack {
                            Text(L("最近搜索")).sideATextStyle(.title3, weight: .bold).foregroundStyle(.primary)
                            Spacer()
                            Button(L("清除")) { recents = []; RecentHit.save([]) }
                                .sideATextStyle(.body).foregroundStyle(.red)
                        }
                        .textCase(nil)
                        .listRowInsets(EdgeInsets(top: 4, leading: DS.contentInset, bottom: 8, trailing: DS.contentInset))
                    }
                }
                .listStyle(.plain)
            }
        } else if searching && shownAlbums.isEmpty && shownSongs.isEmpty {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)   // t587u: spinner only
        } else if searchFailed && shownAlbums.isEmpty && shownSongs.isEmpty {
            EmptyNotice(text: L("加载失败") + "\n" + L("请检查网络连接后重试。"))
        } else if shownAlbums.isEmpty && shownSongs.isEmpty {
            EmptyNotice(text: String(format: L("没有找到「%@」相关结果"), submitted) + "\n" + L("请检查关键词是否正确，或尝试其他关键词。"))   // 310: was ContentUnavailableView
        } else if scope == .albums {
            ScrollView {
                LazyVStack(spacing: 40) {
                    ForEach(artistPiles, id: \.name) { pile in
                        SearchArtistGroup(artist: pile.name, albums: pile.albums,
                                          catalogArtistID: catalogArtistID(for: pile.name, albums: pile.albums),
                                          tileFrames: tileFrames) { c in
                            guard !zmInline.presented else { return }
                            remember(c)
                            go(c, c.id)
                        }
                    }
                }
                .id(submitted)
                .padding(.top, inline ? 48 : 12)
                .padding(.bottom, 24)
            }
        } else {
            // t489u: plain list with separators, "…" menu on the right
            List {
                ForEach(Array(shownSongs.enumerated()), id: \.offset) { _, item in
                    let (song, catalog) = item
                    HStack(spacing: 12) {
                        Button {
                            OpenHaptic.fire()
                            remember(song, catalog: catalog)
                            onPlay(song, shownSongs.map(\.0), catalog)
                        } label: {
                            HStack(spacing: 12) {
                                ArtworkFill(artwork: song.artwork, render: 96)
                                    .frame(width: 48, height: 48)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(song.title).sideATextStyle(.body).lineLimit(1)
                                    Text(song.artistName).sideATextStyle(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Menu {
                            Button {
                                OpenHaptic.fire()
                                remember(song, catalog: catalog)
                                onPlay(song, [song], catalog)
                            } label: {
                                Label(L("播放"), systemImage: "play")
                            }
                            Button { openAlbum(of: song, catalog: catalog) } label: {
                                Label(L("前往专辑"), systemImage: "square.stack")
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.body.weight(.semibold))
                                .frame(width: 32, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(L("更多"))
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: DS.contentInset, bottom: 8, trailing: DS.contentInset - 6))
                }
            }
            .listStyle(.plain)
        }
    }

    private func recentRow(_ hit: RecentHit) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: hit.art.flatMap(URL.init(string:))) { img in
                img.resizable().scaledToFill()
            } placeholder: {
                ZStack { Color(.secondarySystemFill); Image(systemName: "music.note").foregroundStyle(.secondary) }
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .reportTileFrame(hit.id, into: tileFrames)
            VStack(alignment: .leading, spacing: 2) {
                Text(hit.title).sideATextStyle(.body).lineLimit(1)
                Text("\(hit.kindText) · \(hit.artist)").sideATextStyle(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: hit.kind == .song ? "ellipsis" : "chevron.right")
                .font(hit.kind == .song ? .body.weight(.semibold) : .footnote.weight(.semibold))
                .foregroundStyle(hit.kind == .song ? .primary : .tertiary)
        }
        .contentShape(Rectangle())
    }

    // MARK: recents

    private func push(_ hit: RecentHit) {
        guard !music.demoLibraryEnabled else { return }
        var r = recents.filter { $0.id != hit.id }
        r.insert(hit, at: 0)
        recents = Array(r.prefix(12))
        RecentHit.save(recents)
    }

    private func remember(_ c: MusicCollection) {
        switch c {
        case .album(let a, let catalog):
            push(.init(kind: .album, rawID: a.id.rawValue, title: a.title, artist: a.artistName,
                       art: RecentHit.artURL(a.artwork), catalog: catalog))
        case .playlist(let p):
            push(.init(kind: .playlist, rawID: p.id.rawValue, title: p.name, artist: p.curatorName ?? "Apple Music",
                       art: RecentHit.artURL(p.artwork), catalog: false))
        case .librarySongs: break
        }
    }

    private func remember(_ s: Song, catalog: Bool) {
        push(.init(kind: .song, rawID: s.id.rawValue, title: s.title, artist: s.artistName,
                   art: RecentHit.artURL(s.artwork), catalog: catalog))
    }

    private func openRecent(_ hit: RecentHit) {
        if hit.kind == .song { OpenHaptic.fire() }
        push(hit)
        let mid = MusicItemID(hit.rawID)
        Task { @MainActor in
            switch hit.kind {
            case .album:
                if let c = music.collections.first(where: { $0.id == "album-\(hit.rawID)" }) { go(c, hit.id); return }
                if hit.catalog {
                    if let a = try? await MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: mid).response().items.first {
                        go(.album(a, catalog: true), hit.id)
                    }
                } else {
                    var r = MusicLibraryRequest<Album>(); r.filter(matching: \.id, equalTo: mid)
                    if let a = try? await r.response().items.first { go(.album(a, catalog: false), hit.id) }
                }
            case .playlist:
                if let c = music.collections.first(where: { $0.id == "playlist-\(hit.rawID)" }) { go(c, hit.id); return }
                var r = MusicLibraryRequest<Playlist>(); r.filter(matching: \.id, equalTo: mid)
                if let p = try? await r.response().items.first { go(.playlist(p), hit.id); return }
                if let p = try? await MusicCatalogResourceRequest<Playlist>(matching: \.id, equalTo: mid).response().items.first {
                    go(.playlist(p), hit.id)
                }
            case .song:
                if hit.catalog {
                    if let s = try? await MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: mid).response().items.first {
                        onPlay(s, [s], true)
                    }
                } else {
                    var r = MusicLibraryRequest<Song>(); r.filter(matching: \.id, equalTo: mid)
                    if let s = try? await r.response().items.first { onPlay(s, [s], false) }
                }
            }
        }
    }

    private func openAlbum(of song: Song, catalog: Bool) {
        Task { @MainActor in
            guard let full = try? await song.with([.albums]), let a = full.albums?.first else { return }
            let c = MusicCollection.album(a, catalog: catalog)
            remember(c)
            onOpen(c)
        }
    }

    @MainActor
    private func runSearch() async {
        guard !Task.isCancelled else { return }
        let requestID = UUID()
        searchRequestID = requestID
        let term = submitted
        let demoMode = music.demoLibraryEnabled
        func isCurrent() -> Bool {
            !Task.isCancelled && searchRequestID == requestID
                && term == submitted && demoMode == music.demoLibraryEnabled
        }
        albums = []
        searchArtistAliases = [:]
        searchTopArtistName = nil
        searchTopArtistID = nil
        searchReleaseRanks = [:]
        searchCatalogArtistIDs = [:]
        songs = []
        searchFailed = false
        searching = !term.isEmpty
        defer { if searchRequestID == requestID { searching = false } }
        guard !term.isEmpty else { return }
        var hasPartialResults = false
        // ① 本地首页筛选
        let q = SearchSoloAlbums.normalize(term)
        // The gallery still contains albums; song matches resolve to their albums.
        var local = music.collections.filter {
            if case .album = $0 {
                return SearchSoloAlbums.normalize($0.title).contains(q)
                    || SearchSoloAlbums.normalize($0.artist).contains(q)
            }
            return false
        }
        var candidates: [(Song, Bool)] = []
        var topArtistName: String?
        var topArtistID: String?
        var preferredSongIDs = Set<String>()
        var releaseRanks: [String: Int] = [:]
        // Demo mode: only the bundled albums already in `collections`. Do not query or append the real library / catalog.
        if !demoMode {
            let libraryRequest = {
                var request = MusicLibrarySearchRequest(term: term, types: [Album.self, Song.self])
                request.limit = 25
                return request
            }()
            let catalogRequest = {
                var request = MusicCatalogSearchRequest(term: term, types: [Album.self, Song.self, Artist.self])
                request.limit = 25
                request.includeTopResults = true
                return request
            }()
            // Start independent sources together; consume them in stable source
            // order so timing cannot change album precedence or aliases.
            async let libraryResponse = libraryRequest.response()
            async let catalogResponse = catalogRequest.response()
            // ② 资料库搜索：25 is a page size, not the result count.
            do {
                let r = try await libraryResponse
                guard isCurrent() else { return }
                candidates += r.songs.prefix(25).map { ($0, false) }
                try await appendSearchPages(r.albums, catalog: false, requestID: requestID, into: &local)
            } catch {
                guard isCurrent() else { return }
                hasPartialResults = true
                print("[t196u] library search: \(error)")
            }
            guard isCurrent() else { return }
            // ③ 曲库搜索
            do {
                let r = try await catalogResponse
                guard isCurrent() else { return }
                // Apple Music resolves localized artist queries even when album
                // credits use another language. Song/album hits cannot identify
                // the whole query as an artist, so only an artist top hit is used.
                if case .artist(let artist) = r.topResults.first {
                    topArtistName = artist.name
                    topArtistID = artist.id.rawValue
                } else if case .song(let song) = r.topResults.first {
                    preferredSongIDs.insert(song.id.rawValue)
                    candidates.insert((song, true), at: 0)
                } else if case .album(let album) = r.topResults.first {
                    let collection = MusicCollection.album(album, catalog: true)
                    local.append(collection)
                    for key in collection.searchIdentityKeys { releaseRanks[key] = 2 }
                }
                candidates += r.songs.prefix(25).map { ($0, true) }
                try await appendSearchPages(r.albums, catalog: true, requestID: requestID, into: &local)
            } catch {
                guard isCurrent() else { return }
                hasPartialResults = true
                print("[t196u] catalog search: \(error)")
            }
        }
        guard isCurrent() else { return }
        let followedNames = Dictionary(music.followedArtists.map { ($0.id, $0.name) },
                                       uniquingKeysWith: { first, _ in first })
        let preferredChinese = AppLanguage.resolved.hasPrefix("zh")
        let contextAliases = SearchSoloAlbums.artistAliases(
            in: local + music.collections, query: term, preferredChinese: preferredChinese,
            followedArtistNames: followedNames, artistIDsByCollection: music.homeArtistOwnership
        )
        if !demoMode {
            let matcher = SearchSongAlbums.Matcher(normalizedQuery: q, aliases: contextAliases)
            if preferredSongIDs.isEmpty,
               !candidates.contains(where: { matcher.matches($0.0) }),
               let alternate = SearchSongAlbums.alternateTerm(term) {
                do {
                    var req = MusicLibrarySearchRequest(term: alternate, types: [Song.self])
                    req.limit = 25
                    let r = try await req.response()
                    guard isCurrent() else { return }
                    candidates += r.songs.prefix(25).map { ($0, false) }
                } catch {
                    guard isCurrent() else { return }
                    hasPartialResults = true
                }
                guard isCurrent() else { return }
                do {
                    var req = MusicCatalogSearchRequest(term: alternate, types: [Song.self, Artist.self])
                    req.limit = 25
                    req.includeTopResults = true
                    let r = try await req.response()
                    guard isCurrent() else { return }
                    if case .song(let song) = r.topResults.first {
                        preferredSongIDs.insert(song.id.rawValue)
                        candidates.insert((song, true), at: 0)
                    }
                    candidates += r.songs.prefix(25).map { ($0, true) }
                } catch {
                    guard isCurrent() else { return }
                    hasPartialResults = true
                }
            }
            guard isCurrent() else { return }
            do {
                let partial = try await appendSongAlbums(candidates, matcher: matcher,
                                                         preferredSongIDs: preferredSongIDs,
                                                         requestID: requestID, into: &local,
                                                         releaseRanks: &releaseRanks)
                hasPartialResults = hasPartialResults || partial
            } catch {
                guard isCurrent() else { return }
                hasPartialResults = true
            }
        }
        guard isCurrent() else { return }
        let aliases = SearchSoloAlbums.artistAliases(
            in: local + music.collections,
            query: SearchSongAlbums.artistQuery(term, aliases: contextAliases),
            preferredChinese: preferredChinese, followedArtistNames: followedNames,
            artistIDsByCollection: music.homeArtistOwnership
        )
        searchArtistAliases = aliases
        searchTopArtistName = topArtistName
        searchTopArtistID = topArtistID
        searchFailed = hasPartialResults
        var representativeIDs: [String: String] = [:]
        let merged = SearchSoloAlbums.merged(local, aliases: aliases, representativeIDs: &representativeIDs)
        var catalogArtistIDs: [String: Set<String>] = [:]
        // Library opening precedence must not discard catalog-only evidence.
        // Transfer it to the retained representative of every merged release.
        for collection in local {
            guard let representativeID = representativeIDs[collection.id] else { continue }
            if let rank = collection.searchIdentityKeys.compactMap({ releaseRanks[$0] }).min() {
                releaseRanks[representativeID] = min(releaseRanks[representativeID] ?? 6, rank)
            }
            if case .album(let album, let catalog) = collection, catalog,
               let artists = album.artists, artists.count == 1, let artist = artists.first {
                catalogArtistIDs[representativeID, default: []].insert(artist.id.rawValue)
            }
        }
        searchReleaseRanks = releaseRanks
        searchCatalogArtistIDs = catalogArtistIDs
        albums = merged
            .filter { !ConfirmedEmptyAlbums.contains($0) }
        music.scheduleEmptyAlbumVerification(extra: albums)
    }

    @MainActor
    private func appendSongAlbums(_ candidates: [(Song, Bool)], matcher: SearchSongAlbums.Matcher,
                                  preferredSongIDs: Set<String>, requestID: UUID,
                                  into results: inout [MusicCollection],
                                  releaseRanks: inout [String: Int]) async throws -> Bool {
        var seen: Set<String> = []
        let matched = candidates.filter { song, catalog in
            guard (catalog && preferredSongIDs.contains(song.id.rawValue))
                    || matcher.matches(song) else { return false }
            return seen.insert("\(catalog)|\(song.id.rawValue)").inserted
        }
        var partial = false
        // Only the first song page is used. Resolve at most four distinct releases
        // at a time, preserving search rank when concurrent requests finish.
        for start in stride(from: 0, to: matched.count, by: 4) {
            try Task.checkCancellation()
            guard searchRequestID == requestID else { throw CancellationError() }
            let batch: [(Int, Album?, Bool)] = await withTaskGroup(
                of: (Int, Album?, Bool).self, returning: [(Int, Album?, Bool)].self
            ) { group in
                for index in start..<min(start + 4, matched.count) {
                    let song = matched[index].0
                    group.addTask { () async -> (Int, Album?, Bool) in
                        do {
                            try Task.checkCancellation()
                            let full = try await song.with([.albums])
                            try Task.checkCancellation()
                            return (index, full.albums?.first, false)
                        } catch {
                            return (index, nil, true)
                        }
                    }
                }
                var resolved: [(Int, Album?, Bool)] = []
                for await result in group { resolved.append(result) }
                return resolved.sorted { $0.0 < $1.0 }
            }
            try Task.checkCancellation()
            guard searchRequestID == requestID else { throw CancellationError() }
            for (index, album, failed) in batch {
                partial = partial || failed
                if let album {
                    let collection = MusicCollection.album(album, catalog: matched[index].1)
                    results.append(collection)
                    let song = matched[index].0
                    let rank = preferredSongIDs.contains(song.id.rawValue)
                        || SearchSoloAlbums.normalize(song.title) == matcher.normalizedQuery ? 2 : 3
                    for key in collection.searchIdentityKeys {
                        releaseRanks[key] = min(releaseRanks[key] ?? 6, rank)
                    }
                }
            }
        }
        return partial
    }

    @MainActor
    private func appendSearchPages(_ first: MusicItemCollection<Album>, catalog: Bool,
                                   requestID: UUID, into results: inout [MusicCollection]) async throws {
        var page = first
        while true {
            try Task.checkCancellation()
            guard searchRequestID == requestID else { throw CancellationError() }
            results += page.map { .album($0, catalog: catalog) }
            guard page.hasNextBatch, let next = try await page.nextBatch(limit: 25) else { return }
            page = next
        }
    }
}


@MainActor enum DebugOnce { static var opened = false; static var hitrate = false; static var settings = false }

// MARK: - t292u 设置

/// 首页右上角齿轮打开的设置页。
struct SettingsSheet: View {
    @EnvironmentObject private var music: AppleMusicStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.requestReview) private var requestReview
    @AppStorage(SleeveHalftone.key) private var sleeveHalftone = false
    @AppStorage(SleeveTrackStyle.key) private var sleeveTrackStyle = SleeveTrackStyle.black
    @State private var versionTaps = 0          // 302
    @State private var lastVersionTap: Double = 0
    /// t490u: false when shown as a tab
    var showsClose = true
    private static let contactEmail = "bytaosu@gmail.com"
    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            ScrollView {
                // t592u: Readmate-style plain list — full-width 66pt rows, outline symbol + title, secondary value,
                // chevron / arrow.up.right; small gray section headers. Colours stay system black / white.
                LazyVStack(alignment: .leading, spacing: 0) {
                    SettingsHeader(L("音乐"))
                    SettingsRow(icon: "MusicAppIcon", isAppIcon: true, title: "Apple Music", divider: false) {
                        HStack(spacing: 6) {
                            Text(authText).foregroundStyle(.secondary)
                            SettingsChevron()   // t732u: every state is tappable now
                        }
                    } action: { authAction }
                    .accessibilityIdentifier("settings.appleMusic")
                    SettingsRow(icon: "SpotifyAppIcon", isAppIcon: true, title: "Spotify") {
                        HStack(spacing: 6) {
                            Text(L("请连接")).foregroundStyle(.secondary)
                            SettingsChevron()
                        }
                    } action: { openSpotify }
                    .accessibilityIdentifier("settings.spotify")
                    SettingsHeader(L("偏好设置"))
                    SettingsRow(icon: "square.stack", title: L("专辑播完后接着播放下一张"), divider: false) {
                        Toggle("", isOn: Binding(
                            get: { music.autoNextAlbum },
                            set: { music.setAutoNextAlbum($0) }
                        )).labelsHidden().tint(Self.switchTint)
                    }
                    SettingsRow(icon: "arrow.left.arrow.right.square", title: L("横滑专辑时播放第一首")) {
                        Toggle("", isOn: Binding(
                            get: { music.playFirstTrackOnAlbumSwipe },
                            set: { music.setPlayFirstTrackOnAlbumSwipe($0) }
                        )).labelsHidden().tint(Self.switchTint)
                    }
                    SettingsHeader(L("个性化设置"))
                    SettingsRow(icon: "text.alignleft", title: L("单张曲目文字"), divider: false) {
                        Picker(L("单张曲目文字"), selection: $sleeveTrackStyle) {
                            Text(L("黑色文字")).tag(SleeveTrackStyle.black)
                            Text(L("黑底点阵")).tag(SleeveTrackStyle.dots)
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .tint(.secondary)
                        .padding(.trailing, -10)
                        .accessibilityIdentifier("settings.sleeveTrackStyle")
                    }
                    SettingsRow(icon: "circle.grid.3x3.fill", title: L("彩色网点背景")) {
                        Toggle(L("彩色网点背景"), isOn: $sleeveHalftone)
                            .labelsHidden()
                            .tint(Self.switchTint)
                            .accessibilityIdentifier("settings.sleeveHalftone")
                    }

                    // t741u: the app language uses iOS's per-app Language picker (Settings ▸ Side.A ▸ 语言), shown there
                    // because the bundle has 2+ localizations (en, zh-Hans, zh-Hant).
                    SettingsHeader(L("通用"))
                    // 297: in-app language picker (跟随系统 + 8 languages, live switch, UserDefaults "vinyl.appLanguage")
                    SettingsRow(icon: "globe", title: L("语言"), divider: false) {
                        Picker(L("语言"), selection: Binding(
                            get: { AppLanguage.current },
                            set: { AppLanguage.set($0) }
                        )) {
                            ForEach(AppLanguage.options, id: \.id) { o in
                                Text(o.id.isEmpty ? L("跟随系统") : o.name).tag(o.id)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .tint(.secondary)
                        .padding(.trailing, -10)
                    }
                    SettingsRow(icon: "moon.zzz", title: L("睡眠定时")) {
                        SleepTimerMenu(sleep: music.sleep, inSettings: true)
                            .accessibilityIdentifier("settings.sleepTimer")
                    }

                    SettingsHeader(L("支持"))
                    SettingsRow(icon: "hand.thumbsup", title: L("写评价"), divider: false) { SettingsOutArrow() } action: { { requestReview() } }
                    // t755u: feedback = the developer's X profile (X app if installed, else x.com); no mail compose
                    SettingsRow(icon: "exclamationmark.bubble", title: L("问题反馈")) { SettingsOutArrow() } action: {
                        { openXProfile() }
                    }
                    SettingsRow(icon: "at", title: "X / Twitter") { SettingsOutArrow() } action: {
                        { openXProfile() }
                    }
                    SettingsRow(icon: "envelope", title: L("联系我们")) { SettingsOutArrow() } action: {
                        {
                            var components = URLComponents()
                            components.scheme = "mailto"
                            components.path = Self.contactEmail
                            if let u = components.url { openURL(u) }
                        }
                    }

                    SettingsRow(icon: "hand.raised", title: L("隐私政策")) { SettingsOutArrow() } action: {
                        { if let url = URL(string: "https://sidea-support.pages.dev/privacy/") { openURL(url) } }
                    }

                    VStack(spacing: 0) {
                        Image(decorative: "SideAWordmark")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 96)
                            .opacity(0.4)
                        Text(verbatim: Self.version)
                            .sideATextStyle(.footnote)
                            .foregroundStyle(.secondary)
                            // 302: hidden test — 5 quick taps on the version line play the confetti once
                            // 306: full-width 44pt target; simultaneous so the scroll view never swallows it; window-level burst
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                            .simultaneousGesture(TapGesture().onEnded {
                                let now = CACurrentMediaTime()
                                versionTaps = now - lastVersionTap < 0.6 ? versionTaps + 1 : 1
                                lastVersionTap = now
                                ZoomLog.log("CONFETTI version tap \(versionTaps)/5")
                                if versionTaps >= 5 { versionTaps = 0; ZoomLog.log("CONFETTI test trigger"); ConfettiCenter.fire() }
                            })
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 64)
                    .padding(.bottom, DS.contentInset)
                    .id("vfooter")
                }
            }
            .ignoresSafeArea(.container, edges: .bottom)
            .task {
                #if targetEnvironment(simulator)
                guard ProcessInfo.processInfo.arguments.contains("--debug-settings-bottom") else { return }
                try? await Task.sleep(for: .seconds(1.5))
                withAnimation { proxy.scrollTo("vfooter", anchor: .bottom) }
                #endif
            }
            }
            .background(Color(.systemBackground))
            // t514u: title in a top safe-area bar over the list → soft edge blur when scrolled (tab mode)
            .pageTopBar(!showsClose) { TabPageTitle(L("设置")) }
            .navigationTitle(L("设置"))
            // t592u: sheet → native inline bar: small centered bold 「设置」, glass close on the RIGHT; content scrolling
            // under it fades out through the system's soft (progressive blur) scroll edge effect. Tab → no bar.
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(showsClose ? .visible : .hidden, for: .navigationBar)
            .toolbar {
                if showsClose {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { dismiss() } label: { Image(systemName: "xmark") }
                            .accessibilityLabel(L("关闭"))
                    }
                }
            }
            .modifier(SoftTopEdge())
        }
        .tint(.primary)
        .presentationBackground(Color(.systemBackground))
    }

    static let switchTint = Color(uiColor: .systemGreen)

    private func openSpotify() {
        let app = URL(string: "spotify:")!
        let login = URL(string: "https://accounts.spotify.com/login")!
        openURL(UIApplication.shared.canOpenURL(app) ? app : login)
    }

    private var needsMusicConnection: Bool {
        !music.authorized || (music.subscriptionKnown && !music.canPlayCatalog && music.albums.isEmpty)
    }

    private var authAction: (() -> Void)? {
        switch music.authorization {
        case .authorized where needsMusicConnection:
            return { openURL(URL(string: "https://music.apple.com/")!) }
        case .denied, .restricted, .authorized:   // t732u: 已连接 → iOS Settings, where access can be turned off
            return { if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) } }
        case .notDetermined:
            return { Task { await music.connect() } }
        default:
            return nil
        }
    }

    private var authText: String {
        needsMusicConnection ? L("请连接") : L("已连接")
    }
    static var shortVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }
    static var buildNumber: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?" }
    static var version: String {
        "Side.A \(shortVersion)(\(buildNumber))"
    }
    private func openXProfile() {
        if let app = URL(string: "twitter://user?screen_name=changtuixiansen"),
           UIApplication.shared.canOpenURL(app) {
            openURL(app)
        } else if let web = URL(string: "https://x.com/changtuixiansen") {
            openURL(web)
        }
    }
}

private struct SettingsHeader: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, DS.contentInset)   // t634u: settings 20 → page margin
            .padding(.top, 22)   // t602u: 28 → 22
            .padding(.bottom, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}
private struct SettingsChevron: View {
    var body: some View {
        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
    }
}
private struct SettingsOutArrow: View {
    var body: some View {
        Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
    }
}
private struct SettingsRow<Trailing: View>: View {
    let icon: String
    var isAppIcon = false
    let title: String
    var divider = true
    @ViewBuilder let trailing: () -> Trailing
    var action: () -> (() -> Void)? = { nil }
    var body: some View {
        let row = VStack(spacing: 0) {
            if divider { Divider().padding(.horizontal, DS.contentInset) }   // t634u
            // t602u: more compact — icon 15pt in a 24pt column, 12pt gap, 15pt title / value text, 52pt rows
            HStack(spacing: 12) {
                if isAppIcon {
                    Image(icon).renderingMode(.original).resizable()
                        .frame(width: 24, height: 24)
                        .clipShape(RoundedRectangle(cornerRadius: 5.4, style: .continuous))
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(.primary)
                        .opacity(0.8)
                        .frame(width: 24)
                }
                Text(LocalizedStringKey(title)).foregroundStyle(.primary)   // t741u: looked up in Localizable (falls back to the key)
                Spacer(minLength: 12)
                trailing()
            }
            .font(.system(size: 16))   // t637u: title / value 15 → 16pt (icon stays 15pt)
            .padding(.horizontal, DS.contentInset)   // t634u: settings 20 → page margin
            .frame(minHeight: 52)
        }
        .contentShape(Rectangle())
        if let run = action() {
            Button(action: run) { row }.buttonStyle(SettingsRowPress())
        } else {
            row
        }
    }
}
private struct SettingsRowPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        // t637u: no gray pressed background any more; only a light dim of the row content while pressed
        configuration.label.opacity(configuration.isPressed ? 0.55 : 1)
    }
}
/// t592u: native soft (progressive blur) top scroll edge on iOS 26+
private struct SoftTopEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) { content.scrollEdgeEffectStyle(.soft, for: .top) } else { content }
    }
}

// MARK: - t293u 首页 Apple Music 卡片

private struct AppleMusicMark: View {
    var size: CGFloat = 36
    var body: some View {
        Image("AppleMusicIcon")
            .resizable()
            .interpolation(.high)
            .scaledToFill()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.223, style: .continuous))
            .accessibilityHidden(true)
    }
}


/// Show only denied access or a confirmed, eligible non-subscriber. Debug builds can force a screenshot state.
struct AppleMusicCard: View {
    @EnvironmentObject private var music: AppleMusicStore
    @Environment(\.openURL) private var openURL
    @State private var showOffer = false
    /// When false, a confirmed no-subscription card stays out of the tree until
    /// the home has finished loading, so it can appear with the page.
    var revealsNoSubscription = true
    typealias Kind = MusicAccessPromptPolicy.Kind

    static let forced: Kind? = {
#if DEBUG
        guard let a = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--debug-music-card=") }) else { return nil }
        switch a.dropFirst("--debug-music-card=".count) {
        case "unauthorized": return .unauthorized
        case "nosubscription": return .noSubscription
        default: return nil
        }
#else
        return nil
#endif
    }()
    private var kind: Kind? {
        if let f = Self.forced { return f }
        let resolved = music.accessPrompt
        // t1844u: hold the subscribe bar until the home reveal is allowed.
        if resolved == .noSubscription, !revealsNoSubscription { return nil }
        return resolved
    }

    var body: some View {
        if let kind {
            HStack(spacing: 12) {
                AppleMusicMark(size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind == .unauthorized ? L("连接苹果音乐") : L("订阅 Apple Music"))
                        .sideATextStyle(.headline)
                    Text(kind == .unauthorized ? L("授权后可播放你的资料库") : L("订阅后可播放完整曲库"))
                        .sideATextStyle(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                button(kind)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .modifier(CardGlass())
            .transition(kind == .noSubscription
                        ? .opacity   // t1844u: appear with the loaded home, no bottom slide
                        : .move(edge: .bottom).combined(with: .opacity))   // t642u
            .musicSubscriptionOffer(isPresented: $showOffer, options: .init(messageIdentifier: .playMusic))
            .onChange(of: showOffer) { _, open in if !open { Task { await music.refreshAccess() } } }
        }
    }

    @ViewBuilder
    private func button(_ kind: Kind) -> some View {
        let b = Button(kind == .unauthorized ? L("授权") : L("订阅")) {
            switch kind {
            case .unauthorized:
                switch music.authorization {
                case .denied, .restricted:
                    music.markConnectionRequested()
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                default:
                    Task { await music.connect() }
                }
            case .noSubscription:
                showOffer = true
            }
        }
        // t641u: blue prominent (white label), same capsule size; denied → the system prompt can't come back, so 授权
        // opens this app's page in Settings
        if #available(iOS 26.0, *) {
            b.buttonStyle(.glassProminent).tint(.blue).foregroundStyle(.white)
        } else {
            b.buttonStyle(.borderedProminent).tint(.blue).foregroundStyle(.white)
        }
    }
}

private struct CardGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        } else {
            content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }
}


/// Full tracklists for detail swiping and playback. Complete catalog albums also survive launches on disk;
/// library albums remain in memory until their catalog completion has been checked.
/// `--log-prefetch` prints settle → tracks-shown timings.
@MainActor
final class TrackPrefetch {
    static let shared = TrackPrefetch()
    static let log = ProcessInfo.processInfo.arguments.contains("--log-prefetch")
    private var cache: [String: [Song]] = [:]
    private var fingerprints: [String: String] = [:]
    private var tasks: [String: Task<[Song], Never>] = [:]
    // A library warm has two stages. Detail and mini-player can use the saved
    // songs as soon as stage one finishes, while paging awaits the full list.
    private var libraryReads: [String: (fingerprint: String, task: Task<[Song], Error>)] = [:]
    private var taskTokens: [String: UUID] = [:]
    private var boundedTasks = Set<String>()
    private var generation = 0
    private var activeReaders: [String: Int] = [:]
    private var playbackNextID: String?
    private var playbackNextContext: String?
    private var pressureBlockedContext: String?
    private var windowIDs = Set<String>()
    private var memoryWarningObserver: NSObjectProtocol?

    init() {
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.releasePlaybackNextForMemoryPressure() }
        }
    }

    /// One speculative album, sharing exactly the tasks/cache used by detail paging.
    /// A repeated clock update never retries a failed request in the same context.
    func setPlaybackNext(_ c: MusicCollection?, context: String?) {
        let key = c.flatMap { collection in context.map { $0 + "|" + collection.id + "|" + fingerprint(collection) } }
        guard playbackNextID != c?.id || playbackNextContext != key else { return }
        let previous = playbackNextID
        playbackNextID = c?.id
        playbackNextContext = key
        if let previous, previous != c?.id || key == nil { cancelUnusedPlaybackTask(previous) }
        guard let c, let key, key != pressureBlockedContext,
              cached(c) == nil, tasks[c.id] == nil, activeReaders[c.id] == nil else { return }
        _ = start(c, priority: .utility, maximumSongs: 100)
    }

    private func cancelUnusedPlaybackTask(_ id: String) {
        guard !windowIDs.contains(id), id != pinned, activeReaders[id] == nil else { return }
        libraryReads.removeValue(forKey: id)?.task.cancel()
        tasks[id]?.cancel(); tasks[id] = nil; taskTokens[id] = nil; boundedTasks.remove(id)
    }

    private func releasePlaybackNextForMemoryPressure() {
        pressureBlockedContext = playbackNextContext
        let previous = playbackNextID
        playbackNextID = nil; playbackNextContext = nil
        guard let previous else { return }
        cancelUnusedPlaybackTask(previous)
        if previous != pinned, activeReaders[previous] == nil {
            cache[previous] = nil; fingerprints[previous] = nil
            order.removeAll { $0 == previous }
        }
    }

    /// Playback callers join prewarming instead of launching a duplicate songs request.
    func inFlight(_ c: MusicCollection) async -> [Song]? {
        guard tasks[c.id] != nil else { return nil }
        let songs = await quick(c)
        return songs.isEmpty ? nil : songs
    }
    private var settleAt: Date?
    private var pendingPrefetched: Bool?

    private func fingerprint(_ c: MusicCollection) -> String {
        let count: Int
        if case .album(let album, _) = c { count = album.trackCount } else { count = 0 }
        return "\(c.isCatalog)|\(c.title)|\(c.artist)|\(c.releaseDate?.timeIntervalSince1970 ?? 0)|\(count)|\(languageKey)"
    }
    private var languageKey: String {
        "metadata-v2|\(AppLanguage.catalogLanguage)"
    }
    private func diskDescriptor(_ c: MusicCollection) -> TracklistCacheDescriptor? {
        guard case .album(let album, catalog: true) = c, album.trackCount > 0,
              !DemoLibrary.isDemo(c) else { return nil }
        return TracklistCacheDescriptor(albumID: album.id.rawValue, title: album.title,
            artist: album.artistName, releaseDate: album.releaseDate, trackCount: album.trackCount,
            language: languageKey)
    }
    func cached(_ c: MusicCollection) -> [Song]? {
        guard DemoLibrary.isDemo(c) || MusicAuthorization.currentStatus == .authorized,
              fingerprints[c.id] == fingerprint(c), let songs = cache[c.id] else { return nil }
        order.removeAll { $0 == c.id }
        order.append(c.id)
        return songs
    }
    func restored(_ c: MusicCollection, maximumSongs: Int? = nil) async -> [Song]? {
        if let hit = cached(c) {
            if let maximumSongs, hit.count > maximumSongs { return nil }
            return hit
        }
        guard MusicAuthorization.currentStatus == .authorized, let descriptor = diskDescriptor(c) else { return nil }
        let generation = self.generation
        let songs = await TracklistDiskCache.shared.load(for: descriptor, generation: generation)
        guard generation == self.generation, !Task.isCancelled,
              MusicAuthorization.currentStatus == .authorized,
              descriptor == diskDescriptor(c), let songs else { return nil }
        if let maximumSongs, songs.count > maximumSongs { return nil }
        storeMemory(c, songs)
        return songs
    }
    func store(_ c: MusicCollection, _ songs: [Song]) {
        guard !songs.isEmpty, DemoLibrary.isDemo(c) || MusicAuthorization.currentStatus == .authorized else { return }
        storeMemory(c, songs)
        if let descriptor = diskDescriptor(c), songs.count >= descriptor.trackCount {
            let generation = self.generation
            Task(priority: .utility) {
                await TracklistDiskCache.shared.save(songs, for: descriptor, generation: generation)
            }
        }
    }
    private func storeMemory(_ c: MusicCollection, _ songs: [Song]) {
        order.removeAll { $0 == c.id }
        order.append(c.id)
        cache[c.id] = songs
        fingerprints[c.id] = fingerprint(c)
        // 343 perf: bounded (was every album ever swiped past, for the whole session)
        while order.count > Self.limit {
            let old = order.removeFirst()
            if old != pinned { cache[old] = nil; fingerprints[old] = nil } else { order.append(old) }
        }
    }
    func reset() async {
        generation &+= 1
        libraryReads.values.forEach { $0.task.cancel() }
        libraryReads.removeAll()
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        taskTokens.removeAll()
        boundedTasks.removeAll()
        activeReaders.removeAll()
        playbackNextID = nil; playbackNextContext = nil; pressureBlockedContext = nil
        windowIDs.removeAll()
        cache.removeAll()
        fingerprints.removeAll()
        order.removeAll()
        pinned = nil
        await TracklistDiskCache.shared.reset(to: generation)
    }

    func languageDidChange() {
        libraryReads.values.forEach { $0.task.cancel() }
        libraryReads.removeAll()
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        taskTokens.removeAll()
        boundedTasks.removeAll()
        cache.removeAll()
        fingerprints.removeAll()
        order.removeAll()
        playbackNextID = nil
        playbackNextContext = nil
        pressureBlockedContext = nil
    }
    private var order: [String] = []
    private static let limit = 60

    func firstSongs(_ c: MusicCollection) async throws -> [Song] {
        try Task.checkCancellation()
        if let hit = cached(c) { return hit }
        let generation = self.generation, signature = fingerprint(c)
        let id = c.id
        activeReaders[id, default: 0] += 1
        defer {
            if generation == self.generation {
                let remaining = (activeReaders[id] ?? 1) - 1
                activeReaders[id] = remaining > 0 ? remaining : nil
            }
        }
        if case .album(_, catalog: false) = c, !DemoLibrary.isDemo(c) {
            if tasks[id] == nil { _ = start(c) }
            if let read = libraryReads[id], read.fingerprint == signature {
                let songs = try await read.task.value
                guard generation == self.generation, signature == fingerprint(c),
                      !Task.isCancelled else { throw CancellationError() }
                return songs
            }
        } else if let task = tasks[id] {
            let songs = await task.value
            guard generation == self.generation, signature == fingerprint(c),
                  !Task.isCancelled else { throw CancellationError() }
            if !songs.isEmpty { return songs }
        } else if let hit = await restored(c) {
            return hit
        }
        guard generation == self.generation, signature == fingerprint(c),
              !Task.isCancelled else { throw CancellationError() }
        let songs = try await c.songs()
        guard generation == self.generation, signature == fingerprint(c),
              !Task.isCancelled else { throw CancellationError() }
        if c.isCatalog || DemoLibrary.isDemo(c) { store(c, songs) }
        return songs
    }

    func completedCatalog(_ c: MusicCollection, shown: [Song]) async -> [Song]? {
        if let full = cached(c), full.count >= shown.count { return full }
        let generation = self.generation, signature = fingerprint(c)
        if let task = tasks[c.id] {
            _ = await task.value
            guard generation == self.generation, signature == fingerprint(c), !Task.isCancelled else { return nil }
            if let full = cached(c), full.count >= shown.count { return full }
        }
        guard let full = await c.catalogSongs(librarySongs: shown), full.count >= shown.count,
              generation == self.generation, signature == fingerprint(c), !Task.isCancelled else { return nil }
        store(c, full)
        return full
    }

    /// Not cached: join an in-flight prefetch if there is one, else read the library tracks directly
    /// (shown at once; the caller then upgrades to the catalog completion, which also fills the cache).
    func quick(_ c: MusicCollection) async -> [Song] {
        let generation = self.generation
        let fingerprint = fingerprint(c)
        activeReaders[c.id, default: 0] += 1
        defer {
            if generation == self.generation {
                let remaining = (activeReaders[c.id] ?? 1) - 1
                activeReaders[c.id] = remaining > 0 ? remaining : nil
            }
        }
        if let hit = await restored(c), fingerprint == self.fingerprint(c) { return hit }
        guard generation == self.generation, fingerprint == self.fingerprint(c), !Task.isCancelled else { return [] }
        if let task = tasks[c.id] {
            let bounded = boundedTasks.contains(c.id)
            let songs = await task.value
            guard generation == self.generation, fingerprint == self.fingerprint(c), !Task.isCancelled else { return [] }
            if !songs.isEmpty || !bounded { return songs }
            // Oversized/incomplete speculative data is not an empty album. A real reader loads normally.
        }
        let songs: [Song]
        do { songs = try await c.songs() }
        catch let partial as IncompleteTracklist {
            guard generation == self.generation, fingerprint == self.fingerprint(c), !Task.isCancelled else { return [] }
            return partial.songs
        }
        catch { return [] }
        guard generation == self.generation, fingerprint == self.fingerprint(c), !Task.isCancelled else { return [] }
        if case .album(_, catalog: false) = c, !DemoLibrary.isDemo(c) { return songs }
        store(c, songs)
        return songs
    }

    /// 342 (user t1159u): warm one album (the mini bar's now-playing) without touching the swipe window's tasks
    func warm(_ c: MusicCollection) {
        pinned = c.id   // the swipe window's prefetch must not cancel this one
        if cached(c) == nil && tasks[c.id] == nil { _ = start(c) }
    }
    /// 342: the mini bar's album — never cancelled by `prefetch(_:)` when it falls outside the swipe window
    private var pinned: String?

    /// 342: at tap time — the cached list, or wait (bounded) for the in-flight warm so the page never shows empty-then-fill
    func ready(_ c: MusicCollection, timeout: Double) async -> [Song]? {
        if let hit = cached(c) { return hit }
        guard !Task.isCancelled else { return nil }
        warm(c)
        if DemoLibrary.isDemo(c) {
            _ = await tasks[c.id]?.value
            return Task.isCancelled ? nil : cached(c)
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let hit = cached(c) { return hit }
            if tasks[c.id] == nil { break }
            do { try await Task.sleep(for: .milliseconds(15)) } catch { return nil }
        }
        return cached(c)
    }

    func prefetch(_ window: [MusicCollection], focusedID: String? = nil) {
        let keep = Set(window.map(\.id))
        windowIDs = keep
        for (id, task) in tasks where !keep.contains(id) && id != pinned && id != playbackNextID && activeReaders[id] == nil {
            libraryReads.removeValue(forKey: id)?.task.cancel()
            task.cancel(); tasks[id] = nil; taskTokens[id] = nil; boundedTasks.remove(id)
        }
        for c in window where c.id != focusedID && cached(c) == nil && tasks[c.id] == nil { _ = start(c) }
    }

    private func start(_ c: MusicCollection, priority: TaskPriority? = nil,
                       maximumSongs: Int? = nil) -> Task<[Song], Never> {
        let id = c.id
        let t0 = Date()
        let generation = self.generation
        let fingerprint = fingerprint(c)
        let token = UUID()
        taskTokens[id] = token
        if maximumSongs != nil { boundedTasks.insert(id) }
        let demo = DemoLibrary.isDemo(c)
        let initial: Task<[Song], Error>?
        if maximumSongs == nil, !demo, case .album(_, catalog: false) = c {
            let read = Task(priority: priority) {
                try Task.checkCancellation()
                return try await c.songs()
            }
            libraryReads[id] = (fingerprint, read)
            initial = read
        } else { initial = nil }
        let task = Task<[Song], Never>(priority: priority) { @MainActor in
            defer {
                if self.taskTokens[id] == token {
                    self.libraryReads[id] = nil
                    self.tasks[id] = nil; self.taskTokens[id] = nil; self.boundedTasks.remove(id)
                }
            }
            if let hit = await self.restored(c, maximumSongs: maximumSongs),
               fingerprint == self.fingerprint(c) { return hit }
            guard !Task.isCancelled, generation == self.generation,
                  fingerprint == self.fingerprint(c) else { return [] }
            if let maximumSongs {
                guard let songs = await c.prewarmSongs(maximumSongs: maximumSongs),
                      !songs.isEmpty, songs.count <= maximumSongs,
                      !Task.isCancelled, generation == self.generation,
                      fingerprint == self.fingerprint(c) else { return [] }
                self.store(c, songs)
                return songs
            }
            let library: [Song]
            var complete = false
            do {
                if let initial { library = try await initial.value }
                else { library = try await c.songs() }
                complete = c.isCatalog || demo
            }
            catch let partial as IncompleteTracklist { library = partial.songs }
            catch { library = [] }
            guard !Task.isCancelled, generation == self.generation,
                  fingerprint == self.fingerprint(c) else { return [] }
            var songs = library
            if !demo, let fuller = await c.catalogSongs(librarySongs: library), fuller.count >= library.count {
                songs = fuller
                complete = true
            }
            guard !Task.isCancelled, generation == self.generation,
                  fingerprint == self.fingerprint(c) else { return [] }
            if complete { self.store(c, songs) }
            if Self.log { print("[t330u] prefetched \(c.title): \(songs.count) tracks in \(Int(Date().timeIntervalSince(t0) * 1000))ms") }
            return songs
        }
        tasks[id] = task
        return task
    }

    // timing probe
    func pageChanged(prefetched: Bool) { settleAt = nil; pendingPrefetched = prefetched }
    /// t353u: time left in the row slide-in that starts at the last settle (stagger 0.24s + spring ≈ 0.55s)
    private var lastSettle: Date?
    func rowsAnimatingFor() -> Double {
        guard let lastSettle else { return 0 }
        return max(0, 0.8 - Date().timeIntervalSince(lastSettle))
    }
    func settled(hasTracks: Bool) {
        lastSettle = Date()
        guard let pre = pendingPrefetched else { return }
        if hasTracks {
            if Self.log { print("[t330u] settle → tracks 0ms (\(pre ? "prefetched" : "loaded before settle"))") }
            pendingPrefetched = nil
        } else { settleAt = Date() }
    }
    func tracksShown() {
        guard let at = settleAt else { return }   // arrived before the settle: reported by settled()
        if Self.log { print("[t330u] settle → tracks \(Int(Date().timeIntervalSince(at) * 1000))ms (not prefetched)") }
        settleAt = nil; pendingPrefetched = nil
    }
}

/// t366u: reports vertical scroll deltas of the home grid as a frame shift (content moved by -Δoffset). iOS 18+.
struct GridScrollShift: ViewModifier {
    static let log = ProcessInfo.processInfo.arguments.contains("--log-prefetch")
    let shift: (CGFloat) -> Void
    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { old, new in
                shift(old - new)
            }
        } else {
            content
        }
    }
}


/// t490u: request from the 收藏 / 搜索 tabs to the home tab
struct HomeRequest {
    enum Kind { case open(MusicCollection), widgetOpen(MusicCollection), openAt(MusicCollection, CGRect), play(Song, [Song], Bool), nowPlaying }
    let id = UUID()
    let kind: Kind
}

/// t490u: 收藏 tab — t283: the user's starred (☆) albums, newest star first; same 3-column grid / open zoom /
/// long-press menu as home
/// 343 (user): Apple Music not authorized → home shows the bundled demo albums; one light line under the top bar says so
/// and asks for access (not a banner over the covers, not at the bottom). Not determined → the system prompt; declined →
/// this app's page in Settings (the prompt can't come back). Gone as soon as the real library replaces the demo.
/// Demo-mode strip above the shared mini player, same layout / glass / blue prominent button as `AppleMusicCard`
/// (the first-open unauthorized / no-subscription bar). Hidden in real-library mode so the two never stack.
/// Button: the previous top hint's action (connect, or Settings when access was denied) — never auto-prompted;
/// An authorized connection is refreshed without dropping preview before live content becomes available.
struct DemoModeBanner: View {
    @EnvironmentObject private var music: AppleMusicStore
    @Environment(\.openURL) private var openURL
    @ScaledMetric(relativeTo: .headline) private var titleSize: CGFloat = 14
    @ScaledMetric(relativeTo: .subheadline) private var descriptionSize: CGFloat = 12

    var body: some View {
        if music.showingDemo && music.demoBannerVisible {
            HStack(spacing: 12) {
                AppleMusicMark(size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(music.demoUnavailable ? L("演示专辑需要联网播放") : L("连接苹果音乐"))
                        .font(.system(size: titleSize, weight: .semibold))
                        .contentTransition(.opacity)
                    Text(L("开启你的音乐之旅"))
                        .font(.system(size: descriptionSize))
                        .foregroundStyle(.secondary)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
                button
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .modifier(CardGlass())
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityLabel(accessibility)
            .animation(.easeOut(duration: 0.25), value: music.demoUnavailable)
            .onAppear { music.beginDemoBannerIfNeeded() }
        }
    }

    private var accessibility: String {
        let title = music.demoUnavailable ? L("演示专辑需要联网播放") : L("连接苹果音乐")
        return title + "，" + L("开启你的音乐之旅") + "，" + L("去联接")
    }

    @ViewBuilder
    private var button: some View {
        // notDetermined → system Music authorization prompt.
        // denied/restricted → this app's page in iOS Settings (the system prompt cannot be shown again).
        if #available(iOS 26.0, *) {
            Button(L("去联接")) { tap() }
                .sideATextStyle(.headline)
                .foregroundStyle(.white)
                .buttonStyle(.glassProminent)
                .tint(.blue)
        } else {
            Button(L("去联接")) { tap() }
                .sideATextStyle(.headline)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.blue, in: Capsule())
        }
    }

    private func tap() {
        switch music.authorization {
        case .denied, .restricted:
            music.markConnectionRequested()
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        default:
            Task { await music.connect() }
        }
    }
}

struct FavoritesView: View {
    @EnvironmentObject private var music: AppleMusicStore
    // Observe only the now-playing ID so the full page stays out of each zoom frame.
    let zm: LibraryZoomModel
    var onOpen: (MusicCollection) -> Void
    var onOpenAt: ((MusicCollection, CGRect, [String: CGRect], [MusicCollection]) -> Void)? = nil   // t506u / t513u (frames for push) / t517u (paging list)
    @State private var tileFrames = TileFrameStore()
    @State private var nowPlayingID: String? = nil   // 334: zm.nowPlayingCollection?.id mirrored (zm isn't observed here)

    private var items: [MusicCollection] {
        let _ = music.emptyAlbumRevision   // t77u: refresh when confirmed-empty set changes
        let pins = music.favPins
        let loved = music.displayedLovedItems
        guard PinFeature.enabled, !pins.isEmpty else { return loved }   // 335: pins off → every album in the grid
        return loved.filter { c in !pins.contains { AppleMusicStore.sameItem($0, c) } }
    }
    /// 333: pinned + starred, in pin order (newest pin first); an unstarred pin is not shown
    private var pinnedItems: [MusicCollection] {
        let _ = music.emptyAlbumRevision
        guard PinFeature.enabled else { return [] }   // 335 (t1119u): no stack
        let loved = music.displayedLovedItems
        return music.favPins.compactMap { p in loved.first { AppleMusicStore.sameItem(p, $0) } }
    }
    /// the detail page's paging list = stack (front first) then grid
    private var pagingItems: [MusicCollection] { pinnedItems + items }

    /// 393: 收藏 tile / pin — always the bottom sheet, never a zoom or a jump to 首页.
    private func openTile(_ c: MusicCollection) {
        guard !zm.presented else { return }
        zm.caseEntry = true
        zm.fromFavorites = true
        let r = tileFrames.frames[c.id].flatMap { $0.width > 0 ? $0 : nil }
            ?? CGRect(x: UIScreen.main.bounds.midX - 40, y: UIScreen.main.bounds.midY - 40, width: 80, height: 80)
        if let onOpenAt {
            onOpenAt(c, r, tileFrames.frames, pagingItems)
        } else { onOpen(c) }
    }
    /// 393: cascade case → always the 收藏 bottom sheet, never a zoom or a jump to 首页.
    /// The close can still shrink to this case when it is the original album.
    private func openCascade(_ c: MusicCollection) {
        guard !zm.presented else { return }
        CascadeOccluders.setPulled(c.id, in: pagingItems)
        zm.caseEntry = true
        zm.fromFavorites = true
        let r = tileFrames.frames[c.id].flatMap { $0.width > 0 ? $0 : nil }
            ?? CGRect(x: UIScreen.main.bounds.midX - 40, y: UIScreen.main.bounds.midY - 40, width: 80, height: 80)
        if let onOpenAt {
            onOpenAt(c, r, tileFrames.frames, pagingItems)
        } else { onOpen(c) }
    }
    private func menu(_ c: MusicCollection) -> some View {
        AlbumMenuContent(c: c,
                         isPlayingAlbum: music.hasCurrentTrack && (nowPlayingID == c.id ||
                             music.currentAlbumTitle.caseInsensitiveCompare(c.title) == .orderedSame),   // 294 #12: id match too
                         showHide: false,      // 333 (user): no 从首页隐藏 in the 收藏 menu
                         favoritesPin: true,   // 333: 置顶 / 取消置顶 → the pinned stack
                         play: {
                             let request = music.reservePlaybackRequest()
                             Task {
                                 await music.playCollection(c, shuffle: false, request: request)
                                 guard music.isCurrentPlaybackRequest(request), music.playbackRequestAccepted else { return }
                                 zm.nowPlayingCollection = c
                                 zm.browseAutoplayID = nil
                             }
                         },
                         hide: {})
            .menuItemDefaults()
    }

    var body: some View {
        NavigationStack {
            Group {
                if !music.authorized && !music.demoLibraryEnabled && music.displayedLovedItems.isEmpty && music.lovedItems.isEmpty {
                    EmptyNotice(text: L("连接 Apple Music") + "\n" + L("连接后，你在 Side.A 上收藏的专辑将显示在这里。"),
                                globalCenterY: zm.gridFrame.midY)   // 310: was ContentUnavailableView
                } else if music.displayedLovedItems.isEmpty && music.lovedItems.isEmpty {
                    EmptyNotice(text: L("还没有收藏专辑\n点击专辑详情页上的 ☆，即可添加收藏。"),
                                globalCenterY: zm.gridFrame.midY)
                        .transition(.opacity)
                } else {
                    CascadeView(items: pagingItems, frames: tileFrames, zm: zm, onOpen: openCascade, onReorder: { music.reorderLoved($0) }, menu: { c in menu(c) })
                        .transition(.opacity)
                }
            }
            .pageTopBar {
                FavTopBarRow()
            }
            // NavigationStack has its own content hosting boundary. Ignoring
            // keyboard only OUTSIDE it does not protect this GeometryReader /
            // ScrollView content from navigation's keyboard safe-area proposal.
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                ZoomLog.log("SEARCH382 favorites-page frame=\(rect)")
            }
            .navigationTitle(L("收藏"))
            .onAppear { if PerfRun.enabled { PerfRun.favOpen = { n in if items.indices.contains(n) { openTile(items[n]) } } } }
            .onReceive(zm.$nowPlayingCollection.map { $0?.id }.removeDuplicates()) { nowPlayingID = $0 }
            .toolbar(.hidden, for: .navigationBar)
        }
        .tint(.primary)
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }
}

/// 334 (perf): the 收藏 page's reactive zm reads, split out so FavoritesView itself doesn't observe zm
private struct FavTopBarRow: View {
    static let height = DS.barButtonSize + DS.homeTabTopInset
    var body: some View {
        // Keep the original 收藏 top reservation, but draw ONE shared native
        // chrome above both pages. Two independently animated tab hosts caused
        // ambiguous visibility; do not remount either page to change search.
        Color.clear.frame(height: Self.height)
            .allowsHitTesting(false)
    }
}

enum FavPinStackStyle {
    static let move = Animation.spring(response: 0.5, dampingFraction: 0.82)
}
/// 333: the pin / unpin change runs after the context menu has dismissed (the menu's own preview animation would
/// otherwise swallow the matched-geometry move), under the move spring
@MainActor enum FavPinMove {
    static func run(_ change: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            withAnimation(FavPinStackStyle.move) { change() }
        }
    }
}

/// t501u: tab page title in the Apple Music position (glyph top ≈ 70pt on iPhone 16 Pro, right under the status bar):
/// system large-title font, leading content inset, no navigation bar above it.
struct TabPageTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.largeTitle.bold())
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, DS.contentInset)
            .padding(.top, 2)
            .padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }
}

/// t506u: global frames of 搜索 / 收藏 tiles, kept outside SwiftUI state so scrolling never re-renders the page
final class TileFrameStore { var frames: [String: CGRect] = [:] }
extension View {
    func reportTileFrame(_ key: String, into store: TileFrameStore) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { store.frames[key] = $0 }   // t516u: no GeometryReader per tile
    }
}
/// t506u: the 搜索 / 收藏 tile a detail was opened from is hidden while its cover is out (flight + detail)
struct ExternalTileHide: ViewModifier {
    @EnvironmentObject var zm: LibraryZoomModel
    let id: String
    func body(content: Content) -> some View {
        content.opacity(zm.externalOrigin != nil && zm.presented && zm.extTileHideArmed && zm.selectedCollection?.id == id ? 0 : 1)
            .animation(nil, value: zm.extTileHideArmed)   // 330: a hard swap, never a fade
    }
}

/// t513u: home TilePushAway for 收藏 tiles — anchor = tapped tile, frames snapshotted at open, same factor / blur / fade
struct ExternalPushAway: ViewModifier {
    @EnvironmentObject var zm: LibraryZoomModel
    let id: String
    var fade: Bool = true
    /// Scale at push progress 1. 1 = no scale (home / 收藏 grid). Cascade uses
    /// `CascadeTuning.closeStartScale` (> 1) so close shrinks to rest (1). Do not pass a
    /// value < 1 — that enlarges on return (the 0.92 → 1 mistake).
    var minScale: CGFloat = TilePushAway.scale
    func body(content: Content) -> some View {
        let g = TilePushAway.geometry(from: zm.externalOrigin, to: zm.extPushFrames[id])
        let vector = g.map { value in
            let bounds = UIScreen.main.bounds
            let longer = max(bounds.width, bounds.height)
            return CGSize(width: value.dir.width * longer * TilePushAway.factor,
                          height: value.dir.height * longer * TilePushAway.factor)
        } ?? .zero
        // Shared driver with the occluder: the same extPushP / extPushOpacity, not a Bool 0/1
        // that a newly inserted layer would only see at the destination.
        content
            .modifier(PushDisplacement(progress: g != nil ? zm.extPushP : 0,
                                       vector: vector,
                                       minScale: minScale))
            .opacity((g == nil || !fade) ? 1 : zm.extPushOpacity)
    }
}

/// t666u: same glass circle and glyph as GlassCircleButton, but not a button (purely decorative)
/// 306: home grouping by artist
/// 310: the one empty-state style (= home notice): 14pt regular, secondary, centred, lineSpacing 3
struct EmptyNotice: View {
    let text: String
    /// When another host renders the empty notice, keep it on the follows
    /// content centre rather than centring inside that host's unreserved frame.
    var globalCenterY: CGFloat? = nil

    private var message: Text {
        guard let star = text.firstIndex(of: "☆") else { return Text(text) }
        return Text("\(text[..<star])\(Image(systemName: "star"))\(text[text.index(after: star)...])")
    }

    var body: some View {
        GeometryReader { geometry in
            let frame = geometry.frame(in: .global)
            let requestedY = globalCenterY ?? frame.midY
            let candidate = requestedY - frame.minY
            let localCenterY = (0...geometry.size.height).contains(candidate)
                ? candidate : geometry.size.height / 2
            message
                .sideATextStyle(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.horizontal, 40)
                .frame(maxWidth: .infinity)
                .position(x: geometry.size.width / 2, y: localCenterY)
        }
    }
}

/// One continuous envelope per case movement. Engine startup and player calls
/// are serialized off the main thread, including when a track tap opens the lid.
final class CaseMotionHaptics: @unchecked Sendable {
    enum Motion { case opening, closing, turning }
    private let queue = DispatchQueue(label: "SideA.caseHaptics", qos: .userInitiated)
    // Only accessed on queue. Create a fresh player after interruptions or engine resets.
    private var engine: CHHapticEngine?
    private var player: CHHapticPatternPlayer?
    private var recovery: (motion: Motion, deadline: TimeInterval)?

    func play(_ motion: Motion, duration: TimeInterval) {
        let deadline = CACurrentMediaTime() + duration
        queue.async { [self] in
            stopPlayer()
            guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
            recovery = (motion, deadline)
            start(motion, until: deadline)
        }
    }

    private func start(_ motion: Motion, until deadline: TimeInterval) {
        guard deadline - CACurrentMediaTime() > 0.04 else { return }
        do {
            if engine == nil {
                let motor = try CHHapticEngine()
                motor.playsHapticsOnly = true
                motor.isAutoShutdownEnabled = true
                motor.resetHandler = { [weak self, weak motor] in
                    self?.interrupted(motor, reason: nil)
                }
                motor.stoppedHandler = { [weak self, weak motor] reason in
                    guard reason == .systemError || reason == .audioSessionInterrupt else { return }
                    self?.interrupted(motor, reason: reason.rawValue)
                }
                engine = motor
            }
            guard let engine else { return }
            try engine.start()
            let remaining = deadline - CACurrentMediaTime()
            guard remaining > 0.04 else { return }
            let lid = motion != .turning
            let event = CHHapticEvent(eventType: .hapticContinuous, parameters: [
                .init(parameterID: .hapticIntensity, value: lid ? 0.60 : 0.52),
                .init(parameterID: .hapticSharpness, value: lid ? 0.32 : 0.30)
            ], relativeTime: 0, duration: remaining)
            // Maintain contact through the hinge travel, with a firmer finish
            // as the lid closes. The turn retains its shorter rise and fall.
            let curve = CHHapticParameterCurve(parameterID: .hapticIntensityControl, controlPoints: [
                .init(relativeTime: 0, value: lid ? 0.78 : 0.45),
                .init(relativeTime: remaining * 0.45, value: 1),
                .init(relativeTime: remaining * 0.85, value: motion == .closing ? 1 : (lid ? 0.82 : 0.65)),
                .init(relativeTime: remaining, value: 0)
            ], relativeTime: 0)
            let pattern = try CHHapticPattern(events: [event], parameterCurves: [curve])
            let next = try engine.makePlayer(with: pattern)
            try next.start(atTime: CHHapticTimeImmediate)
            player = next
        } catch {
            ZoomLog.logger.error("Case haptic \(String(describing: motion), privacy: .public) failed: \((error as NSError).code)")
            recover()
        }
    }

    private func interrupted(_ motor: CHHapticEngine?, reason: Int?) {
        queue.async { [weak self, weak motor] in
            guard let self, let motor, engine === motor else { return }
            ZoomLog.logger.error("Case haptic engine interrupted (0 = reset): \(reason ?? 0)")
            recover()
        }
    }

    // One retry per movement, bounded by the original animation deadline.
    // Backgrounding, reversal and cancellation all clear the pending retry.
    private func recover() {
        player = nil
        engine = nil
        guard let recovery else { return }
        self.recovery = nil
        start(recovery.motion, until: recovery.deadline)
    }

    func stop() {
        queue.async { [self] in stopPlayer() }
    }

    private func stopPlayer() {
        recovery = nil
        try? player?.stop(atTime: CHHapticTimeImmediate)
        player = nil
    }
}

/// 308: one medium impact the moment an album open starts; generator kept prepared so it lands on the tap.
@MainActor enum OpenHaptic {
    private static let gen: UIImpactFeedbackGenerator = { let g = UIImpactFeedbackGenerator(style: .medium); g.prepare(); return g }()
    static func prepare() { gen.prepare() }
    static func fire() { gen.impactOccurred(); gen.prepare() }
}

enum ArtistGrouping {
    static func countText(_ n: Int) -> String {
        n == 1 ? L("1 张专辑") : String(format: L("%lld 张专辑"), n)
    }
}

/// t551u: a standalone UITabBar with title-only items, placed in the top bar. Apple's own look and selection.
/// t564u: the platter height differs by iOS version (≈67pt on 26.5, different on 27.x), so the host lays the bar
/// out at its natural size, finds the glass platter, and scales it uniformly so the platter is exactly as tall as
/// the host (44pt), centered. Titles are re-centered in the platter by measurement too.
final class TopTabHost: UIView {
    static let titleFont = UIFont.systemFont(ofSize: 22, weight: .semibold)
    let bar = UITabBar()
    private let natural: CGSize
    private var titleDY: CGFloat = 0
    /// 298: 247pt fits the two 2-character Chinese labels; each slot grows by the widest label's extra width (+4pt
    /// margin) so English / Japanese / European labels never truncate. Both slots stay equal (UITabBar distributes).
    /// Share the title measurements between the Home and Favorites headers.
    @MainActor private static var widthMemo: [[String]: CGFloat] = [:]
    @MainActor static func naturalWidth(for titles: [String]) -> CGFloat {
        if let w = widthMemo[titles] { return w }
        let v = measureWidth(titles); widthMemo[titles] = v; return v
    }
    private static func measureWidth(_ titles: [String]) -> CGFloat {
        func w(_ t: String) -> CGFloat { ceil((t as NSString).size(withAttributes: [.font: titleFont]).width) }
        let base = max(w("首页"), w("收藏"))
        let mx = titles.map(w).max() ?? base
        return mx > base ? 247 + 2 * (mx - base + 4) : 247
    }
    init(naturalWidth: CGFloat = 247) {
        natural = CGSize(width: naturalWidth, height: 90)
        super.init(frame: .zero)
        clipsToBounds = false
        bar.frame = CGRect(origin: .zero, size: natural)
        addSubview(bar)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func all(_ v: UIView) -> [UIView] { v.subviews.flatMap { [$0] + all($0) } }

    /// smallest subview that encloses every tab button (the glass platter)
    private func platterRect() -> CGRect? {
        let views = all(bar)
        // the system's own platter view (iOS 26/27: _UITabBarItemPlatterView)
        if let pl = views.first(where: { String(describing: type(of: $0)).contains("Platter") }) {
            return pl.convert(pl.bounds, to: bar)
        }
        let buttons = views.filter { let n = String(describing: type(of: $0)); return n.contains("TabButton") || n.contains("TabBarButton") }
        guard !buttons.isEmpty else { return nil }
        let union = buttons.map { $0.convert($0.bounds, to: bar) }.reduce(CGRect.null) { $0.union($1) }
        let cands = views.filter { v in
            guard !buttons.contains(v), !(v is UILabel), !(v is UIImageView) else { return false }
            let r = v.convert(v.bounds, to: bar)
            return r.height > 20 && r.width < natural.width - 1 && r.insetBy(dx: -1, dy: -1).contains(union)
        }
        let best = cands.min { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
        return best.map { $0.convert($0.bounds, to: bar) } ?? union
    }

    private var fittedSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        // t568u: fit once per size — re-laying out the tab bar on every pass stole frames from the open animation
        guard bounds.size != fittedSize else { return }
        bar.transform = .identity
        bar.frame = CGRect(origin: .zero, size: natural)
        bar.layoutIfNeeded()
        guard bounds.height > 0, let p = platterRect(), p.height > 0 else { return }
        // re-center titles vertically in the platter
        if let label = all(bar).compactMap({ $0 as? UILabel }).first(where: { !($0.text ?? "").isEmpty }) {
            let lr = label.convert(label.bounds, to: bar)
            let dy = (p.midY - lr.midY).rounded()
            if abs(dy) >= 1 {
                titleDY += dy
                bar.items?.forEach { $0.titlePositionAdjustment = UIOffset(horizontal: 0, vertical: titleDY) }
                bar.setNeedsLayout(); bar.layoutIfNeeded()
            }
        }
        let s = bounds.height / p.height
        // scale around the bar's center, then move the platter's center onto the host's center
        fittedSize = bounds.size
        bar.transform = CGAffineTransform(scaleX: s, y: s)
        bar.center = CGPoint(x: bounds.midX - (p.midX - natural.width / 2) * s,
                             y: bounds.midY - (p.midY - natural.height / 2) * s)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { bounds.contains(point) }
}

extension View {
    /// t514u: page header pinned in a top safe-area bar; on iOS 26 the scroll content blurs softly under it (same as home)
    @ViewBuilder
    func pageTopBar<V: View>(_ enabled: Bool = true, @ViewBuilder _ bar: () -> V) -> some View {
        if !enabled {
            self
        } else if #available(iOS 26.0, *) {
            self.safeAreaBar(edge: .top, spacing: 0, content: bar)
                .scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self.safeAreaInset(edge: .top, spacing: 0, content: bar)
        }
    }
}



/// t729u: fires once two consecutive display frames arrive on time (≤ 1.5 × the nominal frame), or at the timeout
@MainActor final class FrameGate: NSObject {
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var good = 0
    private var start: CFTimeInterval = 0
    private var timeout: Double = 0.35
    private var done: ((Double, String) -> Void)?
    private static var live: Set<FrameGate> = []
    static func whenSmooth(timeout: Double, _ action: @escaping (Double, String) -> Void) {
        let g = FrameGate()
        g.timeout = timeout; g.done = action; g.start = CACurrentMediaTime()
        let l = CADisplayLink(target: g, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)   // 294
        l.add(to: .main, forMode: .common)
        g.link = l
        live.insert(g)
    }
    @objc private func tick(_ l: CADisplayLink) {
        let now = l.timestamp
        let nominal = max(1.0 / 120, l.targetTimestamp - l.timestamp)
        if last > 0 { good = (now - last) <= nominal * 1.5 + 0.002 ? good + 1 : 0 }
        last = now
        let waited = CACurrentMediaTime() - start
        if good >= 2 { finish(waited, "smooth") } else if waited >= timeout { finish(waited, "timeout") }
    }
    private func finish(_ waited: Double, _ reason: String) {
        link?.invalidate(); link = nil
        let d = done; done = nil
        Self.live.remove(self)
        // t747u root cause: springs started from inside the CADisplayLink callback were dropped by SwiftUI (completion
        // after 1 frame, 0 frames drawn → the page just appeared; 20/20 opens in one simulator run). Started on the next
        // main-queue turn they always run (the guard in runZoom stays as a safety net).
        DispatchQueue.main.async { d?(waited, reason) }
    }
}

/// t729u: open-path branch log (`--log-open`; silent otherwise)
enum OpenLog {
    static let on = ProcessInfo.processInfo.arguments.contains("--log-open")
    static let trace = ProcessInfo.processInfo.arguments.contains("--trace-flight")
    static func log(_ s: @autoclosure () -> String) {
        guard on || ZoomLog.enabled else { return }
        let m = s()
        ZoomLog.log(m)
        if on { NSLog("%@", "[open] " + m) }
    }
}


/// t729u: counts the frames drawn between the zoom start and landing (`--log-open`)
@MainActor final class FlightCounter: NSObject {
    static let shared = FlightCounter()
    private var link: CADisplayLink?
    private var frames = 0, last: CFTimeInterval = 0, worst: CFTimeInterval = 0, t0: CFTimeInterval = 0
    private var label = "zoom"
    private var deltas: [Int] = []
    static func begin(_ label: String = "zoom") {
        guard OpenLog.on || ZoomLog.enabled else { return }
        let c = shared
        if c.link != nil {   // previous flight retargeted mid-way (rapid tap) — it was drawing, report how far it got
            OpenLog.log("\(c.label) RETARGETED after \(c.frames) frames, worst \(Int(c.worst * 1000))ms deltas=\(c.deltas)")
        }
        c.deltas = []
        c.label = label
        c.link?.invalidate()
        c.frames = 0; c.last = 0; c.worst = 0; c.t0 = CACurrentMediaTime()
        let l = CADisplayLink(target: c, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)   // 294
        l.add(to: .main, forMode: .common)
        c.link = l
    }
    static func end() {
        guard let l = shared.link else { return }
        l.invalidate(); shared.link = nil
        let c = shared
        let ms = Int((CACurrentMediaTime() - c.t0) * 1000)
        let ok = c.frames >= 8 && c.worst < 0.05
        let hitches = c.deltas.filter { $0 > 25 }.count
        OpenLog.log("\(c.label) \(ok ? "ANIMATED" : "JUMPED"): \(c.frames) frames in \(ms)ms, worst \(Int(c.worst * 1000))ms, main hitches>25ms=\(hitches) deltas=\(c.deltas)")
    }
    @objc private func tick(_ l: CADisplayLink) {
        if last > 0 { worst = max(worst, l.timestamp - last); if deltas.count < 120 { deltas.append(Int(((l.timestamp - last) * 1000).rounded())) } }
        last = l.timestamp; frames += 1
    }
}


/// t742u: can the flight cover draw this album's artwork in its first frame (same lookup order as CachedArtwork)?
@MainActor enum FlightArtwork {
    static let forceSnapshot = ProcessInfo.processInfo.arguments.contains("--force-tap-snapshot")
    static func drawsSynchronously(_ c: MusicCollection) -> Bool {
        if OfficialCoverStore.shared.cachedImage(for: c.officialQuery.id) != nil { return true }
        guard let a = c.artwork else { return false }
        if let u = a.url(width: 960, height: 960), u.scheme == "http" || u.scheme == "https" {
            return ArtworkCache.shared.cached(for: u, pixelSize: 960) != nil || ArtworkCache.shared.preview(for: a) != nil
        }
        return ArtworkCache.shared.preview(for: a) != nil
    }
}

/// t742u: a render-server snapshot of the key window (cheap, no CPU redraw), cropped to the tapped tile
@MainActor enum TapSnapshot {
    static func capture(_ rect: CGRect) -> (view: UIView, rect: CGRect)? {
        guard rect.width > 4, rect.height > 4,
              let w = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first,
              let v = w.snapshotView(afterScreenUpdates: false) else { return nil }
        return (v, rect)
    }
}

struct TapSnapshotView: UIViewRepresentable {
    let snap: UIView
    let rect: CGRect
    func makeUIView(context: Context) -> TapSnapshotContainer {
        let c = TapSnapshotContainer()
        c.clipsToBounds = true
        c.isUserInteractionEnabled = false
        return c
    }
    func updateUIView(_ c: TapSnapshotContainer, context: Context) {
        if c.snap !== snap { c.snap?.removeFromSuperview(); c.snap = snap; c.addSubview(snap) }
        c.rect = rect
        c.setNeedsLayout()
    }
}

final class TapSnapshotContainer: UIView {
    var snap: UIView?
    var rect: CGRect = .zero
    // 294: never takes touches (the pull-down / cover taps underneath must win)
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let snap, rect.width > 0, bounds.width > 0 else { return }
        let k = bounds.width / rect.width
        snap.layer.anchorPoint = .zero
        snap.transform = .identity
        snap.bounds = CGRect(origin: .zero, size: snap.bounds.size)
        snap.layer.position = .zero
        snap.transform = CGAffineTransform(scaleX: k, y: k).translatedBy(x: -rect.minX, y: -rect.minY)
    }
}


/// t747u: frame-driven fallback for the open zoom — the analytic damped spring (response / dampingFraction, same as
/// SwiftUI's spring) sampled once per display frame
/// 342: a frame-driven linear 0 → 1 ramp (CADisplayLink 80–120 Hz, real elapsed time) for animations that must not be
/// dropped (the jewel-case lid). One per channel; starting a channel stops the previous ramp on it (its `done` runs
/// with finished = false), so it never fights the zoom's ZoomDriver.
/// 346: one-shot display-link callback for FrameRamp.nextFrame
final class NextFrameTicker: NSObject {
    private var body: (() -> Void)?
    init(_ body: @escaping () -> Void) { self.body = body }
    @objc func tick(_ l: CADisplayLink) {
        l.invalidate()
        let b = body; body = nil
        b?()
    }
}

@MainActor final class FrameRamp: NSObject {
    @MainActor static func afterFrames(_ count: Int, _ body: @escaping @MainActor () -> Void) {
        guard count > 0 else { body(); return }
        nextFrame { afterFrames(count - 1, body) }
    }
    enum Channel: Hashable { case lid }
    private static var running: [Channel: FrameRamp] = [:]
    private var link: CADisplayLink?
    private var t0: CFTimeInterval = 0, duration = 0.0, last: CFTimeInterval = 0
    private var frames = 0, worst = 0
    private var step: ((Double) -> Void)?
    private var done: ((Bool, Int, Int) -> Void)?
    private var target = 0.0
    private var joined: [(Bool) -> Void] = []
    static func run(_ ch: Channel, target: Double, duration: Double, step: @escaping (Double) -> Void,
                    done: @escaping (_ finished: Bool, _ frames: Int, _ worstMs: Int) -> Void) {
        cancel(ch)
        let r = FrameRamp()
        r.target = target
        r.duration = max(0.001, duration); r.step = step; r.done = done; r.t0 = CACurrentMediaTime()
        let l = CADisplayLink(target: r, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        r.link = l
        running[ch] = r
    }
    static func cancel(_ ch: Channel) {
        guard let r = running[ch] else { return }
        running[ch] = nil
        r.finish(false)
    }
    static func isRunning(_ ch: Channel) -> Bool { running[ch] != nil }
    /// a ramp to the same target is running → `completion` is called when it ends (true) or is cancelled (false)
    /// 346: run `body` after the current frame is committed (one display-link tick later, ≈ 8–16 ms)
    static func nextFrame(_ body: @escaping () -> Void) {
        let t = NextFrameTicker(body)
        let link = CADisplayLink(target: t, selector: #selector(NextFrameTicker.tick(_:)))
        link.add(to: .main, forMode: .common)
    }
    static func join(_ ch: Channel, target: Double, _ completion: @escaping (Bool) -> Void) -> Bool {
        guard let r = running[ch], abs(r.target - target) < 0.0005 else { return false }
        r.joined.append(completion)
        return true
    }
    @objc private func tick(_ l: CADisplayLink) {
        if last > 0 { frames += 1; worst = max(worst, Int(((l.timestamp - last) * 1000).rounded())) }
        last = l.timestamp
        let k = (l.targetTimestamp - t0) / duration
        if k >= 1 {
            step?(1)
            for (ch, r) in Self.running where r === self { Self.running[ch] = nil }
            finish(true)
        } else {
            step?(max(0, k))
        }
    }
    private func finish(_ finished: Bool) {
        link?.invalidate(); link = nil
        let d = done, j = joined; step = nil; done = nil; joined = []
        d?(finished, frames, worst)
        for c in j { c(finished) }
    }
}

/// 343 perf: the lid / disc progress (0 = in the case / sleeve, 1 = open / out), observed only where it is drawn
@MainActor final class LidProgress: ObservableObject {
    @Published var value: CGFloat = 0
}

@MainActor final class ZoomDriver: NSObject {
    private static var current: ZoomDriver?
    private var link: CADisplayLink?
    private var t0: CFTimeInterval = 0
    private var w0 = 0.0, zeta = 0.0, settle = 0.0
    /// 342: an eased (bezier) timeline over `settle` instead of the spring
    private var curve: UnitCurve?
    private var step: ((CGFloat) -> Bool)?
    private var done: (() -> Void)?
    static func run(response: Double, damping: Double, settle: Double, step: @escaping (CGFloat) -> Bool, done: @escaping () -> Void) {
        current?.stop()
        let d = ZoomDriver()
        d.w0 = 2 * .pi / response; d.zeta = damping; d.settle = settle
        d.step = step; d.done = done; d.t0 = CACurrentMediaTime()
        d.begin()
    }
    /// 342 (user: open / close felt 太直太愣): the zoom open on an ease curve (`Motion.zoomEase`) over the same
    /// settle time — a soft start instead of the spring's 10 % in the first 25 ms, then the same long deceleration
    static func run(curve: UnitCurve, duration: Double, step: @escaping (CGFloat) -> Bool, done: @escaping () -> Void) {
        current?.stop()
        let d = ZoomDriver()
        d.curve = curve; d.settle = duration
        d.step = step; d.done = done; d.t0 = CACurrentMediaTime()
        d.begin()
    }
    private func begin() {
        let d = self
        let l = CADisplayLink(target: d, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)   // 294: ProMotion
        l.add(to: .main, forMode: .common)
        d.link = l
        ZoomDriver.current = d
        OpenLog.log("ZoomDriver start: preferred 80/120/120, screen max \(UIScreen.main.maximumFramesPerSecond)fps")
    }
    private var stamps: [Int] = []
    private var lastTS: CFTimeInterval = 0
    private func value(_ t: Double) -> Double {
        if let curve { return curve.value(at: min(1, max(0, t / settle))) }
        // 333 (crash): the mini-bar sheet (326) runs this with damping 1.0 → wd = 0 and (ζω₀ / wd)·sin(0) = ∞·0 = NaN,
        // so `zoom` became NaN, the sheet's offset NaN, and SwiftUI aborted ("view origin is invalid: (0.0, nan)").
        // Critically damped / overdamped springs get their own closed forms; the underdamped 0.97 zoom is unchanged.
        if abs(1 - zeta) < 1e-6 {
            return 1 - exp(-w0 * t) * (1 + w0 * t)
        }
        if zeta > 1 {
            let s = w0 * (zeta * zeta - 1).squareRoot()
            return 1 - exp(-zeta * w0 * t) * (cosh(s * t) + (zeta * w0 / s) * sinh(s * t))
        }
        let wd = w0 * (1 - zeta * zeta).squareRoot()
        return 1 - exp(-zeta * w0 * t) * (cos(wd * t) + (zeta * w0 / wd) * sin(wd * t))
    }
    @objc private func tick(_ l: CADisplayLink) {
        if lastTS > 0, stamps.count < 120 { stamps.append(Int(((l.timestamp - lastTS) * 1000).rounded())) }
        lastTS = l.timestamp
        let t = l.targetTimestamp - t0   // real elapsed time → same curve at 60 / 120 Hz and through dropped frames
        if t >= settle { summary("landed"); let d = done; stop(); d?(); return }
        if step?(CGFloat(value(t))) == false { summary("stopped (closed / retargeted)"); stop() }
    }
    private func summary(_ how: String) {
        let total = Int((CACurrentMediaTime() - t0) * 1000)
        let worst = stamps.max() ?? 0
        let fps = stamps.isEmpty ? 0 : Int(1000.0 / (Double(stamps.reduce(0, +)) / Double(stamps.count)))
        OpenLog.log("ZoomDriver \(how): \(stamps.count + 1) frames, \(total)ms, worst \(worst)ms, ~\(fps)fps, link range \(link.map { "\($0.preferredFrameRateRange.minimum)/\($0.preferredFrameRateRange.maximum)/\($0.preferredFrameRateRange.preferred ?? 0)" } ?? "-") deltas=\(stamps)")
    }
    private func stop() {
        link?.invalidate(); link = nil; step = nil; done = nil
        if ZoomDriver.current === self { ZoomDriver.current = nil }
    }
}


/// Detailed interaction diagnostics: Debug by default, Release with --log-interactions.
/// Disabled calls do not build payloads or enqueue file writes. Lines go to Documents/zoom-log.txt
/// (appended on a utility queue, capped at 512 KB — the older half is dropped) and to the unified log
/// (subsystem com.zhaolegs.Vinyl, category zoom) with signposts for open / close.
enum ZoomLog {
    static let enabled: Bool = {
        #if DEBUG
        return true
        #else
        return ProcessInfo.processInfo.arguments.contains("--log-interactions")
        #endif
    }()
    static let logger = Logger(subsystem: "com.zhaolegs.Vinyl", category: "zoom")
    static let signposter = OSSignposter(subsystem: "com.zhaolegs.Vinyl", category: "zoom")
    private static let queue = DispatchQueue(label: "com.zhaolegs.Vinyl.zoomlog", qos: .utility)
    private static let cap = 512 * 1024
    private static let url: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("zoom-log.txt")
    private static let fmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm:ss.SSS"; f.timeZone = .current; return f
    }()
    static func log(_ payload: @autoclosure () -> String) {
        guard enabled else { return }
        let s = payload()
        logger.log("\(s, privacy: .public)")
        let now = Date()
        queue.async { append("\(fmt.string(from: now)) \(s)\n") }   // 343: formatting off the main thread too
    }
    static func event(_ name: StaticString, _ payload: @autoclosure () -> String) {
        guard enabled else { return }
        let s = payload()
        signposter.emitEvent(name, "\(s, privacy: .public)")
        log(s)
    }
    private static func append(_ line: String) {
        let data = Data(line.utf8)
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            let header = "Side.A zoom log — build \(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"), iOS \(UIDevice.current.systemVersion)\n"
            try? Data(header.utf8).write(to: url)
        }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        let size = (try? h.seekToEnd()) ?? 0
        if size > UInt64(cap) {
            try? h.close()
            if let all = try? Data(contentsOf: url) {
                let keep = all.suffix(cap / 2)
                try? (Data("…(trimmed)\n".utf8) + keep + data).write(to: url)
            }
            return
        }
        try? h.write(contentsOf: data)
        try? h.close()
    }
}


/// 294: when the flight cover's own artwork image resolves, relative to the open (once per open)
@MainActor enum FlightArtLog {
    private static var t0: CFTimeInterval = 0
    private static var reported = true
    static func begin() { t0 = CACurrentMediaTime(); reported = false }
    static func resolved(_ img: UIImage?) {
        guard !reported, img != nil else { return }
        reported = true
        ZoomLog.log("flight artwork image ready +\(Int((CACurrentMediaTime() - t0) * 1000))ms")
    }
}

/// 294: per-tile push vectors (open / close) — key:distance→magnitude, plus how many laid-out tiles are on screen
@MainActor enum PushLog {
    static func log(_ phase: String, anchor: CGRect, frames: [Int: CGRect]) {
        guard ZoomLog.enabled else { return }
        let screen = UIScreen.main.bounds
        var parts: [String] = []
        var onScreen = 0, zero = 0
        for (k, f) in frames.sorted(by: { $0.key < $1.key }) {
            let dx = f.midX - anchor.midX, dy = f.midY - anchor.midY
            let d = (dx * dx + dy * dy).squareRoot()
            let m = d < 0.5 ? 0 : TilePushAway.magnitude(d)
            if f.intersects(screen) { onScreen += 1 }
            if d >= 0.5 && m == 0 { zero += 1 }
            parts.append("\(k):\(Int(f.midY))y d\(Int(d))→\(Int(m))")
        }
        ZoomLog.log("PUSH \(phase) anchor=\(Int(anchor.midX)),\(Int(anchor.midY)) tiles=\(frames.count) onScreen=\(onScreen) zeroPush=\(zero) [\(parts.joined(separator: " "))]")
    }
}


/// Keep every case mounted in its original row until the drop. Only the rows
/// crossed by the finger switch slots. Depth changes while the slot is open.
private struct CascadeReorder {
    enum Phase { case opening, moving, settling }
    let id: String
    let source: Int
    var destination: Int
    var phase = Phase.opening
    var releasedEarly = false

    func slot(for index: Int) -> Int {
        if index == source { return destination }
        if source < index && index <= destination { return index - 1 }
        if destination <= index && index < source { return index + 1 }
        return index
    }

    func offset(for index: Int, step: CGFloat, clearance: CGFloat, translation: CGFloat = 0) -> CGFloat {
        let slot = slot(for: index)
        let shift = CGFloat(slot - index) * step
        guard slot > destination else { return shift }
        // Let the lower pile follow an upward pull between slots, without
        // opening a white strip under the floating sleeve.
        let remainder = translation - CGFloat(destination - source) * step
        return shift + (phase == .moving ? max(0, clearance + min(0, remainder)) : clearance)
    }

    func target(translation: CGFloat, step: CGFloat, count: Int) -> Int {
        min(count - 1, max(0, source + Int((translation / max(1, step)).rounded())))
    }
}

/// 346 (user t1213u screenshot) / 347 (t1224u 盒子随机放着 · t1226u 点中的往上抽出来 · t1227u 角度更随意 + reference video):
/// 收藏 as a loose pile of the app's jewel cases — each case a per-album
/// `stepMin…stepMax` of the page height lower than the one above and drawn IN FRONT of it, so the top strip of every case
/// shows; flat (no lean, no scaling), a fixed per-album tilt (±tiltMax, random side) with a sideways offset leaning the
/// same way, a soft dark shadow. Vertical paging, one case per flick.
/// 394: first tap only pulls the case out (slides up, straightens, neighbours
/// make room). A second tap on that already-pulled case opens the detail as the
/// same mini-bar bottom sheet. While the sheet is up or closing, the pile stays
/// in that pulled pose (no fly-away / fly-back). Scrolling or tapping empty space
/// can still put a pull back, but not while a detail is open. All numbers: CascadeTuning.
struct CascadeView<Menu: View>: View {
    let items: [MusicCollection]
    let frames: TileFrameStore
    /// NOT observed (perf, as FavoritesView 334) — only read at tap time
    let zm: LibraryZoomModel
    let onOpen: (MusicCollection) -> Void
    /// Long-press drag reorders the cascade in place and is persisted by the caller (loved list).
    var onReorder: ([MusicCollection]) -> Void = { _ in }
    @ViewBuilder let menu: (MusicCollection) -> Menu
    @State private var pulled: String? = nil     // id of the pulled-out case
    /// Prefer the in-view state; fall back to the model so a remount keeps the pre-open pose.
    private var displayedPulled: String? { pulled ?? zm.favoritesPulledID }
    private func assignPulled(_ id: String?, animated: Bool) {
        zm.favoritesPulledID = id
        if animated {
            withAnimation(CascadeTuning.pullAnim) { pulled = id }
        } else {
            pulled = id
        }
    }
    @State private var pullScrollY: CGFloat? = nil
    @State private var orderIDs: [String]? = nil
    @State private var reorder: CascadeReorder?
    @GestureState private var reordering = false
    private var draggingID: String? { reorder?.id }
    @State private var dragY: CGFloat = 0
    @State private var hapticTick = 0
    @State private var scrollFeedback = AlbumScrollFeedback()
    @State private var scrolling = false
    @State private var enterNudge: CGFloat = 0   // 1 = start slightly above rest; 0 = parked rest pose (no bounce-back)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.homeToolsEdge) private var toolsEdge

    /// stable per album (String.hashValue is seeded per launch)
    static func seed(_ id: String) -> UInt64 {
        var h: UInt64 = 5381
        for b in id.utf8 { h = (h &* 33) &+ UInt64(b) }
        return h &* 0x9E3779B97F4A7C15   // spread the bits (djb2 alone is weak in the high bits)
    }

    private var orderedItems: [MusicCollection] {
        guard let orderIDs else { return items }
        let byID = Dictionary(items.lazy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return orderIDs.compactMap { byID[$0] }
    }

    var body: some View {
        GeometryReader { g in
            // Center the pile on the player. Limit both the case and its sideways drift on the inner display.
            let bars = PlayerBarPlacement.resolve(in: g, toolsEdge: toolsEdge)
            let (columnWidth, w) = CascadeTuning.stackWidths(in: g.size, limitToPlayer: bars.width != nil)
            let h = (w * JewelCase.caseHeight / JewelCase.caseWidth).rounded()
            let rowItems = reorder?.phase == .settling ? orderedItems : items
            let selectedID = displayedPulled
            let tapped = selectedID.flatMap { id in rowItems.firstIndex { $0.id == id } }
            // 348: the pull (none for the first case — nothing above it, no room under the top bar) and the push below
            let pull: CGFloat = tapped.map { $0 == 0 ? 0 : (g.size.height * CascadeTuning.pullUp).rounded() } ?? 0
            // 349 (t1237u 最后一张距离底部间距太大): every row now has the SAME layout height (h + 2J) and the stack the same
            // spacing (S − h − 2J), so the lazy stack's size estimate for rows it has not built yet is exact; the per-album
            // step variety comes from a bounded y jitter d inside the row instead (case top = i·S + d_i, |d| ≤ J, so the
            // step S + d_i − d_(i−1) still spans stepMin…stepMax). 348's rows were h + (step − stepMin) — varying heights
            // with a large negative spacing — and the estimate swung by a whole case (content 2603 … 2925 pt measured),
            // so a fling / snap to the end could settle past the real end: blank under the last case.
            let S = (g.size.height * (CascadeTuning.stepMin + CascadeTuning.stepMax) / 2).rounded()
            let J = (g.size.height * (CascadeTuning.stepMax - CascadeTuning.stepMin) / 4).rounded()
            let rowH = h + 2 * J
            // Leave room for the tilted corner of the next sleeve and the lifted rim.
            let clearance = max(0, rowH - S + w * sin(CascadeTuning.tiltMax * .pi / 180) / 2 + h * 0.02)
            // Pull geometry only needs the selected case, its neighbours and the last case.
            let dys = rowItems.lazy.map { (J * CascadeTuning.jitterY(Self.seed($0.id))).rounded() }
            // 349: the strip of the case above = its step S + d_t − d_(t−1); the next case starts S + d_(t+1) − d_t below
            let lift: CGFloat = tapped.map { t in
                t == 0 ? 0 : CascadeTuning.aboveLift(pull: pull, step: S + dys[t] - dys[t - 1])
            } ?? 0
            let push: CGFloat = tapped.map { t in
                t + 1 < rowItems.count ? CascadeTuning.pushDown(caseHeight: h, pull: pull, nextStep: S + dys[t + 1] - dys[t]) : 0
            } ?? 0
            // 348 (t1231u 滑动的时候 cd 还是消失): every row's LAYOUT frame covers its whole case (a row that was only a
            // `step` tall strip was dropped by the lazy stack while most of its case was still on screen)
            let trailing = J - (dys.last ?? 0)   // row space under the last case
            let topPadding = CascadeTuning.topInset - (bars.portraitTools ? FavTopBarRow.height : 0)
            let bottomPadding = CascadeTuning.bottomGap - CascadeTuning.barInsetSlack - trailing
            let firstY = g.safeAreaInsets.top + topPadding
            let lastY = g.size.height - g.safeAreaInsets.bottom - bottomPadding
            ScrollViewReader { reader in
            ScrollView(.vertical) {
                caseStack(eager: CascadeMaterializationPolicy.rendersAllInitially(itemCount: rowItems.count),
                          spacing: S - rowH) {
                    ForEach(rowItems.indices.lazy.map { (offset: $0, element: rowItems[$0]) }, id: \.element.id) { i, c in
                        let sd = Self.seed(c.id)
                        let dy: CGFloat = tapped.map { t in
                            i == t ? -pull : (i > t ? push : -lift)
                        } ?? 0
                        let lifting = draggingID == c.id
                        let shift = reorder?.offset(for: i, step: S, clearance: clearance, translation: dragY) ?? 0
                        CascadeCase(c: c, width: w, pageWidth: columnWidth, seed: sd, straight: tapped == i || lifting, frames: frames)
                            .modifier(CascadeEnterNudgeEffect(progress: enterNudge, seed: sd))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                guard draggingID == nil, !zm.presented else { return }
                                // Reveal just the clipped part of a low case above the inner display's player.
                                if bars.width != nil, displayedPulled != c.id {
                                    withAnimation(CascadeTuning.pullAnim) { reader.scrollTo(c.id) }
                                }
                                tap(c)
                            }
                            .accessibilityElement()
                            .accessibilityLabel("\(c.title)，\(c.artist)")
                            .accessibilityAddTraits(.isButton)
                            .modifier(CascadeLift(active: lifting))
                            // A tap can finish in the scroll gesture's transaction. Drive the
                            // pull from the selection, leaving drag and pickup in their own timing.
                            .offset(y: dy)
                            .animation(reduceMotion ? nil : CascadeTuning.pullAnim, value: selectedID)
                            .offset(y: J + (J * CascadeTuning.jitterY(sd)).rounded() + shift)
                            .animation(nil) { $0.opacity(lifting && reorder?.phase != .opening ? 0 : 1) }
                            .padding(bars.insets)
                            .frame(width: g.size.width, height: rowH, alignment: .top)   // the whole case (348), one height (349)
                            .modifier(CascadeScrollEntrance(step: S, rowHeight: rowH,
                                                            enabled: !reduceMotion && !lifting && tapped != i))
                            .modifier(CascadeProbe.Row(i: i, n: rowItems.count))
                    }
                }
                .scrollTargetLayout()
                // A single floating sleeve stays above the scroll transitions even
                // when rows cross. Mount it during pickup to warm the same artwork.
                .overlay(alignment: .top) {
                    if let reorder, rowItems.indices.contains(reorder.source) {
                        let c = rowItems[reorder.source]
                        let y = CGFloat(reorder.source) * S + J + dys[reorder.source]
                        CascadeCase(c: c, width: w, pageWidth: columnWidth, seed: Self.seed(c.id),
                                    straight: true, frames: nil)
                            .modifier(CascadeLift(active: true))
                            .padding(bars.insets)
                            .offset(y: y + (reorder.phase == .moving ? dragY : 0))
                            .animation(nil) { $0.opacity(reorder.phase == .opening ? 0 : 1) }
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                            .transition(.identity)
                    }
                }
                .onGeometryChange(for: ClosedRange<Int>.self) { proxy in
                    let offset = firstY - proxy.frame(in: .scrollView).minY
                    let travel = proxy.size.height - (lastY - firstY)
                    return AlbumScrollFeedback.favoriteSlots(offset: offset, travel: travel,
                                                             step: S, count: rowItems.count)
                } action: { slots in
                    let browsing = scrolling && draggingID == nil && displayedPulled == nil
                        && zm.tab == .favorites && !zm.presented && !zm.inlineSearch && !zm.showSettings
                    scrollFeedback.observeFavorite(slots, scrolling: browsing)
                }
                .modifier(CascadeProbe.Size(expected: CGFloat(max(0, items.count - 1)) * S + rowH, n: items.count))
                // 349 (t1237u 最后一张距离底部间距太大): was h × 0.6 + 118, ON TOP of the scroll view's own bottom safe area
                // (152 pt: the mini bar's safeAreaBar + home indicator, already ending ≈ 60 pt above the bar's visible pill).
                // So at the scroll end ≈ 180 (push room for a last case that has nothing in front) + 118 (bar, counted twice)
                // + 60 pt stood between the last case and the bar. Now only the gap to the pill.
                .padding(.bottom, bottomPadding)
                .background {
                    // 348: the scroll offset is only read while a case is pulled out (no per-frame work otherwise);
                    // 349: iOS 17 only — iOS 18+ puts back on a real scroll gesture (`CascadeScrollPutBack`)
                    if displayedPulled != nil, CascadeScrollPutBack.legacy {
                        GeometryReader { cg in
                            Color.clear.preference(key: CascadeScrollKey.self, value: cg.frame(in: .named("cascade")).minY)
                        }
                    }
                }
                .background(Color.clear.contentShape(Rectangle()).onTapGesture { putBack() })   // empty space → put back
                .background { if ZoomLog.enabled { CascadeTouchProbe(zm: zm) } }
            }
            // In portrait the tabs already fit in the status area. Don't reserve the header twice.
            .safeAreaPadding(.top, topPadding)
            .modifier(CascadeProbe.Anchor())
            .coordinateSpace(name: "cascade")
            .scrollIndicators(.hidden)
            // 378: put sorting on the SAME host as the scroll pan. On iOS 26+
            // child simultaneousGesture is not simultaneous with ancestor gestures.
            .simultaneousGesture(reorderGesture(step: S, count: rowItems.count))
            .scrollDisabled(draggingID != nil)
            .onChange(of: reordering) { _, active in
                // System interruption: GestureState resets even when onEnded is skipped.
                if !active, let reorder, !reorder.releasedEarly, reorder.phase != .settling {
                    settle(reorder, save: false)
                }
            }
            .onChange(of: draggingID, initial: true) { _, id in
                ZoomLog.log("SCROLL377 reorder=\(id == nil ? "idle" : "active") count=\(items.count)")
            }
            .background {
                CascadeEnterNudgeTrigger(zm: zm, reduceMotion: reduceMotion,
                                         dragging: draggingID != nil, pulled: displayedPulled != nil,
                                         nudge: $enterNudge)
            }
            .sensoryFeedback(.impact(weight: .medium), trigger: hapticTick)
            .modifier(CascadePaging())
            .modifier(AlbumScrollMotion(moving: $scrolling, onInteraction: {
                if !CascadeScrollPutBack.legacy, displayedPulled != nil, draggingID == nil, !zm.presented {
                    putBack()
                }
            }))
            // 350 (t1244u/t1245u): the cases in front of the pulled one (below on screen, drawn over it)
            .onAppear {
                // 393: restore the pre-open pull after a parent rebuild, with no animation.
                if pulled == nil, let id = zm.favoritesPulledID { pulled = id }
            }
            .onChange(of: pulled, initial: true) { _, p in
                // Keep the captured front set while the detail is open — a remount resets @State pulled
                // to nil and would otherwise drop the close-flight occluders.
                if p == nil, zm.presented { return }
                if p != nil { zm.favoritesPulledID = p }
                CascadeOccluders.setPulled(p ?? zm.favoritesPulledID, in: items)
            }
            .onDisappear {
                if zm.presented { return }
                CascadeOccluders.clear()
            }
            .onAppear {
                if CascadeProbe.close, items.count > 3 {
                    let c = items[2]
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { zm.tab = .favorites }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { withAnimation(CascadeTuning.pullAnim) { pulled = c.id } }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { NSLog("%@", "[casc350] open"); onOpen(c) }
                }
                guard CascadeProbe.on, let last = items.last else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { zm.tab = .favorites }
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { withAnimation(CascadeTuning.pullAnim) { pulled = last.id } }
            }
            .onPreferenceChange(CascadeScrollKey.self) { y in
                guard pulled != nil else { return }
                guard let y0 = pullScrollY else { pullScrollY = y; return }
                if abs(y - y0) > CascadeTuning.scrollPutBack { putBack() }   // scrolling puts it back
            }
            }
        }
    }

    @ViewBuilder
    private func caseStack<Content: View>(eager: Bool, spacing: CGFloat,
                                          @ViewBuilder content: () -> Content) -> some View {
        if eager {
            VStack(spacing: spacing, content: content)
        } else {
            LazyVStack(spacing: spacing, content: content)
        }
    }

    private func reorderGesture(step: CGFloat, count: Int) -> some Gesture {
        LongPressGesture(minimumDuration: 0.4)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
            .updating($reordering) { _, active, _ in active = true }
            .onChanged { value in
                guard !zm.presented, count > 1, case .second(true, let drag?) = value else { return }
                if reorder == nil {
                    let ids = items.map(\.id)
                    guard let source = ids.indices.reversed().first(where: {
                        frames.frames[ids[$0]]?.contains(drag.startLocation) == true
                    }) else { return }
                    let id = ids[source]
                    putBack()
                    orderIDs = ids
                    hapticTick += 1
                    withAnimation(reduceMotion ? nil : Motion.poolClose) {
                        reorder = CascadeReorder(id: id, source: source, destination: source)
                    } completion: {
                        guard let current = reorder, current.id == id, current.phase == .opening else { return }
                        // Preserve any movement that began before the slot had opened.
                        withAnimation(reduceMotion ? nil : Motion.poolClose) {
                            reorder?.phase = .moving
                            move(current, translation: dragY, step: step, count: count)
                        }
                        if current.releasedEarly, let reorder { settle(reorder, save: true) }
                    }
                }
                guard let current = reorder, !current.releasedEarly, current.phase != .settling else { return }
                dragY = drag.translation.height
                if current.phase == .moving {
                    move(current, translation: dragY, step: step, count: count)
                }
            }
            .onEnded { value in
                guard let current = reorder, !current.releasedEarly, current.phase != .settling else { return }
                if case .second(true, let drag?) = value {
                    if current.phase == .opening {
                        dragY = drag.translation.height
                        reorder?.releasedEarly = true
                        return
                    }
                    move(current, translation: drag.translation.height, step: step, count: count)
                }
                if let reorder { settle(reorder, save: true) }
            }
    }

    private func move(_ current: CascadeReorder, translation: CGFloat, step: CGFloat, count: Int) {
        let target = current.target(translation: translation, step: step, count: count)
        guard target != current.destination else { return }
        withAnimation(reduceMotion ? nil : Motion.poolClose) { reorder?.destination = target }
        hapticTick += 1
    }

    private func settle(_ current: CascadeReorder, save: Bool) {
        guard var ids = orderIDs else { return }
        if !save, current.phase == .opening {
            withAnimation(reduceMotion ? nil : CascadeTuning.pullAnim) {
                reorder = nil
                orderIDs = nil
                dragY = 0
            }
            return
        }
        let destination = save && ids.indices.contains(current.destination) ? current.destination : current.source
        ids.remove(at: current.source)
        ids.insert(current.id, at: destination)
        // Transfer the temporary offsets into real row positions before the
        // slot closes. All the neighbours retain their current screen position.
        withAnimation(reduceMotion ? nil : Motion.poolClose) {
            orderIDs = ids
            reorder = CascadeReorder(id: current.id, source: destination, destination: destination, phase: .settling)
        } completion: {
            guard reorder?.id == current.id, reorder?.phase == .settling else { return }
            let next = save ? orderedItems : items
            withAnimation(reduceMotion ? nil : CascadeTuning.pullAnim) {
                dragY = 0
                reorder = nil
                orderIDs = nil
                // A refresh can add favorites during a drag. Never save a partial list.
                if next.count == items.count, !next.elementsEqual(items, by: { $0.id == $1.id }) {
                    onReorder(next)
                }
            }
        }
    }

    private func tap(_ c: MusicCollection) {
        guard !zm.presented else { return }
        // 394: two taps. First pull only; second (already pulled) opens the sheet.
        if displayedPulled == c.id {
            onOpen(c)
            return
        }
        pullScrollY = nil
        OpenHaptic.fire()
        assignPulled(c.id, animated: true)
        // Warm the album so the second tap can present a complete sheet, like the mini-bar.
        TrackPrefetch.shared.warm(c)
        AlbumColorBackdrop.prefetch(c, seed: nil)
    }
    private func putBack() {
        guard displayedPulled != nil, !zm.presented else { return }
        if CascadeProbe.on { print("CASCADE-PROBE putBack") }
        pullScrollY = nil
        assignPulled(nil, animated: true)
    }
}

/// 349 (t1238u 最后一张点击没有抽出来): 348 put the case back as soon as the content's top moved > 12 pt — but near the end
/// of the pile the lazy stack is still sizing the rows it just realised (content height seen 2616 → 3008 → 2725 pt), and
/// the clamped end offset moves with it, so a tap on one of the last cases was undone within a frame or two (looked
/// like nothing happened). iOS 18+: only a finger drag on the scroll view (phase .interacting) puts it back.
enum CascadeScrollPutBack {
    static var legacy: Bool {
        if CascadeProbe.forceLegacy { return true }
        if #available(iOS 18.0, *) { return false } else { return true }
    }
}

/// 349: simulator measuring only (`--cascade-probe-last`): open scrolled to the end, pull the last case out after 4 s
enum CascadeProbe {
    static let on = ProcessInfo.processInfo.arguments.contains("--cascade-probe-last")
    static let forceLegacy = ProcessInfo.processInfo.arguments.contains("--cascade-probe-legacy")
    static let close = ProcessInfo.processInfo.arguments.contains("--cascade-close-probe")
    static let noOccluder = ProcessInfo.processInfo.arguments.contains("--no-occluder")   // before / after check
    struct Anchor: ViewModifier {
        func body(content: Content) -> some View {
            if CascadeProbe.on {
                if #available(iOS 18.0, *) {
                    ProbeEnd(content: content)
                } else { content.defaultScrollAnchor(.bottom) }
            } else { content }
        }
    }
    struct Row: ViewModifier {
        let i: Int; let n: Int
        func body(content: Content) -> some View {
            if CascadeProbe.on, i >= n - 3 || i < 2 {
                content.onGeometryChange(for: CGRect.self) { $0.frame(in: .named("cascade")) } action: { print("CASCADE-PROBE row", i, $0) }
            } else { content }
        }
    }
    struct Size: ViewModifier {
        let expected: CGFloat; let n: Int
        func body(content: Content) -> some View {
            if CascadeProbe.on {
                content.onGeometryChange(for: CGRect.self) { $0.frame(in: .named("cascade")) } action: { print("CASCADE-PROBE stack", $0, "expected ≈", expected, "n", n) }
            } else { content }
        }
    }
    @available(iOS 18.0, *)
    struct ProbeEnd<C: View>: View {
        let content: C
        @State private var pos = ScrollPosition(edge: .top)
        var body: some View {
                    content.scrollPosition($pos)
                        .onAppear {
                            for t in [2.5, 3.5, 4.5] { DispatchQueue.main.asyncAfter(deadline: .now() + t) { pos.scrollTo(edge: .bottom) } }
                        }
                        .onScrollGeometryChange(for: String.self) { g in
                            "size \(g.contentSize) off \(g.contentOffset.y) cont \(g.containerSize) insets \(g.contentInsets)"
                        } action: { _, v in print("CASCADE-PROBE", v) }
        }
    }
}

private struct CascadeScrollKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// Small collections should arrive as one stable pile. Larger libraries keep
/// the lazy stack so artwork and case construction remain bounded while scrolling.
private enum CascadeMaterializationPolicy {
    static let eagerItemLimit = 20

    static func rendersAllInitially(itemCount: Int) -> Bool {
        itemCount <= eagerItemLimit
    }
}

/// 347 (t1224u / t1226u / t1227u + the user's reference video): every tunable number of the 收藏 cascade in one place
enum CascadeTuning {
    // layout
    static let widthRatio: CGFloat = 0.85   // case width / page width
    static func stackWidths(in size: CGSize, limitToPlayer: Bool) -> (column: CGFloat, sleeve: CGFloat) {
        let column = limitToPlayer ? min(size.width, size.height, DS.innerPlayerWidth / widthRatio) : size.width
        return (column, (column * widthRatio).rounded())
    }

    static let stepMin: CGFloat = 0.09      // resting step between case tops, of the page height, per album in min…max
    static let stepMax: CGFloat = 0.12      // 408 (t1465u 头部稍微多漏一点): 349 0.08…0.11, 348 0.06…0.09, 347 0.10…0.15
    /// 349 (t1234u 默认位置太高了在 tab 下面): the first case rests this far below the top bar — the same 19 + … as
    /// home's first row would sit under the soft scroll-edge blur, so 30 (≈ home's first row y). It is a safe-area
    /// padding of the scroll view, so the paging also snaps every case to this line (not to the bar's edge).
    /// 348 was 12 pt of content padding (snapped cases went under the bar); 347 19 + pullUp × page height.
    static let topInset: CGFloat = 30
    static let bottomGap: CGFloat = 20      // 349: the last case's bottom this far above the mini bar's pill at the scroll end
    static let barInsetSlack: CGFloat = 48  // bottom safe-area line → pill top ≈ 60 pt, less ≈ 12 pt the tilted corners + edge blur take (measured, 349)
    // placement: fixed per album (seeded), so the pile looks the same on every visit
    static let tiltMax: Double = 4.5        // degrees, random side (not alternating)
    static let tiltMin: Double = 0.6        // |tilt| floor, so no case sits dead straight
    static let jitterMax: CGFloat = 0.035   // sideways offset, of the page width, leaning the same way as the tilt
    static let shadowOpacity: Double = 0.14   // 348 (t1233u 收藏阴影淡一点): was 0.28
    static let shadowRadius: CGFloat = 14   // baked into CaseShadowArt (348)
    static let shadowY: CGFloat = 8
    // pull-out
    static let pullUp: CGFloat = 0.08       // the tapped case slides up this much of the page height (347: 0.10)
    /// 348 (t1230u 抽出来的和上面一张顶部多留一点，要不上面一张不好点击): the case above keeps at least this strip
    /// showing above the pulled case; when the pull would cover more, the cases above slide up by the difference
    static let aboveStrip: CGFloat = 56
    static func aboveLift(pull: CGFloat, step: CGFloat) -> CGFloat { max(0, pull + aboveStrip - step) }
    /// 348 (t1229u 下面不要有白色区域被整个推开): the cases in front no longer slide a fixed 75 % of a case height —
    /// only as far as needed for the next case's top to meet the pulled case's bottom, `touchOverlap` pt up under it
    static let touchOverlap: CGFloat = 20   // 349 (t1236u 下面的再多压一点): was 4
    /// how far the cases in front slide down: the pulled case's bottom (case height − pull) minus the next case's step
    static func pushDown(caseHeight h: CGFloat, pull: CGFloat, nextStep: CGFloat) -> CGFloat {
        max(0, h - pull - nextStep - touchOverlap)
    }
    static let pullAnim = Animation.spring(duration: 0.35, bounce: 0.08)   // same spring out and back
    static let scrollPutBack: CGFloat = 12  // pt of scrolling that puts a pulled-out case back

    /// 0…1 from 10 bits of the seed
    private static func unit(_ seed: UInt64, _ shift: UInt64) -> Double { Double((seed >> shift) & 1023) / 1023 }
    /// 349: −1…1, the case's y jitter inside its (uniform) row
    static func jitterY(_ seed: UInt64) -> CGFloat { CGFloat(unit(seed, 50)) * 2 - 1 }
    /// random side, magnitude tiltMin…tiltMax, a little weighted toward the middle
    static func tilt(_ seed: UInt64) -> Double {
        let side: Double = (seed >> 63) & 1 == 0 ? -1 : 1
        let m = (unit(seed, 20) + unit(seed, 30)) / 2
        return side * (tiltMin + (tiltMax - tiltMin) * m)
    }
    /// tilted left → shifted left (70 % follows the tilt, 30 % free)
    /// Scale of front cases (and occluder copies) at extPushP = 1. Rest (extPushP = 0) is 1.
    /// Close therefore shrinks toward the original layout. 1.08 in the brief was only an example
    /// and is not used; 1.05 is a restrained chosen overshoot, not measured from a recording
    /// (the recording showed a constant size). 0.92 is not used — that enlarged on return.
    static let closeStartScale: CGFloat = 1.05
    /// Opacity at close start (and after the open fade). Close interpolates this → 1.
    static let closeStartOpacity: Double = 0
    /// 首页 → 收藏: progress 1 is a start pose slightly ABOVE rest (negative Y); 0 is the
    /// original parked layout (same geometry as live cases, flight landings, occluder snapshots).
    /// Cards ease down and stop — no spring, no overshoot, no return bounce. Y is always upward
    /// at the start so the motion is a one-way drop, never a jiggle back from below.
    /// 356 (t55u): per-album start delay, duration, drop, slight X and tilt — seeded from the
    /// album id (+ a process salt) so values stay fixed for this launch and do not drift when
    /// the body re-renders. End pose is always identity, so 354 close handoff rest frames are unchanged.
    static let enterNudgeMinY: CGFloat = 8
    static let enterNudgeMaxY: CGFloat = 28
    static let enterNudgeMaxX: CGFloat = 8
    static let enterNudgeMinTilt: Double = 0.6
    static let enterNudgeMaxTilt: Double = 2.8
    static let enterNudgeMinDelay: Double = 0
    static let enterNudgeMaxDelay: Double = 0.22
    static let enterNudgeMinDuration: Double = 0.38
    static let enterNudgeMaxDuration: Double = 0.68
    static func enterNudgeX(_ seed: UInt64) -> CGFloat { CGFloat(unit(seed, 8) * 2 - 1) * enterNudgeMaxX }
    static func enterNudgeY(_ seed: UInt64) -> CGFloat {
        // SwiftUI +Y is down. Negative start → the pile slides down onto rest.
        let u = unit(seed, 16)
        return -CGFloat(enterNudgeMinY + (enterNudgeMaxY - enterNudgeMinY) * u)
    }
    static func enterNudgeTilt(_ seed: UInt64) -> Double {
        let side = (seed >> 7) & 1 == 0 ? -1.0 : 1.0
        let u = unit(seed, 24)
        return side * (enterNudgeMinTilt + (enterNudgeMaxTilt - enterNudgeMinTilt) * u)
    }
    static func enterNudgeDelay(_ seed: UInt64) -> Double {
        enterNudgeMinDelay + (enterNudgeMaxDelay - enterNudgeMinDelay) * unit(seed, 4)
    }
    static func enterNudgeDuration(_ seed: UInt64) -> Double {
        enterNudgeMinDuration + (enterNudgeMaxDuration - enterNudgeMinDuration) * unit(seed, 12)
    }
    static func enterNudgeAnim(_ seed: UInt64) -> Animation {
        Animation.timingCurve(0.25, 0.08, 0.15, 1, duration: enterNudgeDuration(seed))
            .delay(enterNudgeDelay(seed))
    }
    static func jitter(_ seed: UInt64, pageWidth: CGFloat) -> CGFloat {
        let t = tilt(seed) / tiltMax
        let free = unit(seed, 40) * 2 - 1
        return CGFloat(0.7 * t + 0.3 * free) * jitterMax * pageWidth
    }
}

/// Follow the bottom edge, including on reversal. The layout and snap targets
/// stay put, and already-visible cases never animate again when recycled.
private struct CascadeScrollEntrance: ViewModifier {
    let step: CGFloat
    let rowHeight: CGFloat
    let enabled: Bool

    func body(content: Content) -> some View {
        let distance = min(48, step * 0.58)
        let fraction = min(1, 1.6 * step / max(1, rowHeight))
        content.scrollTransition(topLeading: .identity,
                                 bottomTrailing: enabled ? .interactive(timingCurve: .easeInOut)
                                    .threshold(.visible(fraction)) : .identity,
                                 axis: .vertical) { effect, phase in
            effect.offset(y: phase == .bottomTrailing ? distance : 0)
        }
    }
}

private struct CascadePaging: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18, *) { content.scrollTargetBehavior(CascadeSnap(base: .viewAligned(limitBehavior: .alwaysByOne))) }
        else { content.scrollTargetBehavior(CascadeSnap(base: .viewAligned)) }
    }
}

/// 349 (t1237u): the system view-aligned paging, but never past the end of the content
private struct CascadeSnap: ScrollTargetBehavior {
    let base: ViewAlignedScrollTargetBehavior
    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        let before = target.rect
        base.updateTarget(&target, context: context)
        // the rect is in content coordinates without the insets (top = 0, end = content − container; measured)
        let end = max(0, context.contentSize.height - context.containerSize.height)
        if target.rect.minY > end { target.rect.origin.y = end }
        ZoomLog.log("SCROLL377 snap original=\(context.originalTarget.rect) proposed=\(before) final=\(target.rect) content=\(context.contentSize) container=\(context.containerSize) velocity=\(context.velocity)")
        if CascadeProbe.on {
            print("CASCADE-PROBE snap orig \(context.originalTarget.rect) in \(before) out \(target.rect) content \(context.contentSize) container \(context.containerSize) v \(context.velocity)")
        }
    }
}

/// 347: one case of the cascade — the same prerendered jewel case as the 收藏 grid / home (JewelCaseCell), cover as the
/// booklet; its booklet frame is reported (the whole-case zoom starts / lands on it, as from a grid tile)
/// 350 (user t1244u / t1245u: 收藏页 cd 从详情页收起的时候下面的 cd 应该是在展开 cd 的上一层的 · 回弹的动画过程中就应该在上一层):
/// the detail + its flight live in ContentView's overlay, ABOVE the whole 收藏 page, so a cascade close used to fly the
/// case OVER the cases in front of its slot and only dropped under them at the handoff (a pop). Their rest frames
/// (global, before push / tilt / jitter) are recorded here; not observed (read when the flight renders).
@MainActor
enum CascadeOccluders {
    struct Entry { var frame: CGRect; var tilt: Double; var dx: CGFloat }
    static let maxFront = 8
    static var frames: [String: Entry] = [:]
    static var pulledID: String?
    static var front: [String] = []
    static var allItems: [MusicCollection] = []
    static var frontCollections: [String: MusicCollection] = [:]

    static func setPulled(_ id: String?, in items: [MusicCollection]) {
        pulledID = id
        allItems = items
        if let id, let i = items.firstIndex(where: { $0.id == id }) {
            let slice = Array(items[(i + 1)..<min(items.count, i + 1 + maxFront)])
            front = slice.map(\.id)
            frontCollections = Dictionary(uniqueKeysWithValues: slice.map { ($0.id, $0) })
        } else {
            front = []
            frontCollections = [:]
        }
        // Keep artwork for every item so a later detail page-swipe can recompute "front of the landing album".
        for c in items where frontCollections[c.id] == nil {
            frontCollections[c.id] = c
        }
    }

    static func frontIDs(for selected: String?) -> [String] {
        if let selected, let i = allItems.firstIndex(where: { $0.id == selected }) {
            return Array(allItems[(i + 1)..<min(allItems.count, i + 1 + maxFront)].map(\.id))
        }
        return front
    }

    static func clear() {
        pulledID = nil
        front = []
        allItems = []
        frontCollections = [:]
    }
}

/// Real front-of-stack jewel cases composited above the shrinking flight. They share the same
/// extPushP / extPushOpacity driver as the live CascadeCase (close: opacity closeStartOpacity → 1,
/// scale closeStartScale → 1). Inserted only after that start pose is committed, then animated;
/// removed in the close completion when the real cases already sit at rest (1 / 1).
/// 354 (t53u): each copy is posed like CascadeCase — rest mid (no baked jitter), then
/// ExternalPushAway, then the same tilt and dx. Re-applying dx on a mid that already
/// included it made the front pile sit too wide; at zoom-complete the live cards snapped
/// inward (one frame at 5.750→5.767s).
private struct CascadeOccluderLayer: View {
    @EnvironmentObject private var zm: LibraryZoomModel
    var body: some View {
        let ids = CascadeOccluders.frontIDs(for: zm.selectedCollection?.id)
        GeometryReader { g in
            let o = g.frame(in: .global).origin
            ForEach(ids, id: \.self) { id in
                if let e = CascadeOccluders.frames[id], let c = CascadeOccluders.frontCollections[id] {
                    JewelCaseCell(cover: ArtworkFill(artwork: c.artwork, official: c.officialQuery, useDisplaySize: true)
                                    .clipped(),
                                  large: true)
                        .frame(width: e.frame.width, height: e.frame.height)
                        .background { CaseShadowArt.view(width: e.frame.width, opacity: CascadeTuning.shadowOpacity, y: CascadeTuning.shadowY) }
                        .modifier(ExternalPushAway(id: id, minScale: CascadeTuning.closeStartScale))
                        .rotationEffect(.degrees(e.tilt))
                        .offset(x: e.dx)
                        .position(x: e.frame.midX - o.x, y: e.frame.midY - o.y)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
    }
}


/// 356 (t55u): process-session gate and per-launch salt for the 首页 → 收藏 drop.
/// `consumed` is set on the first armed 首页→收藏 of this process and is not cleared
/// by leaving the tab or a CascadeView remount. It is not written to disk, so the
/// next cold start can play the drop once again. The salt keeps this launch's
/// offsets/timings from repeating the last run, while a given album id stays fixed
/// until the process exits (body refreshes do not reroll).
private enum CascadeEnterNudge {
    static var consumed = false
    static let sessionSalt: UInt64 = UInt64.random(in: .min ... .max)
    static func paramsSeed(_ albumSeed: UInt64) -> UInt64 {
        albumSeed &+ sessionSalt &* 0x9E3779B97F4A7C15
    }
}

/// Isolated observer: CascadeView itself must not observe zm (every zoom frame would rebuild the pile).
private struct CascadeEnterNudgeTrigger: View {
    @ObservedObject var zm: LibraryZoomModel
    let reduceMotion: Bool
    let dragging: Bool
    let pulled: Bool
    @Binding var nudge: CGFloat
    @State private var token = 0
    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: zm.tab) { old, new in
                // Leaving 收藏 cancels a pending drop and snaps to the parked rest pose
                // (no leftover offset). Does not reset CascadeEnterNudge.consumed.
                if new != .favorites {
                    token += 1
                    var t = Transaction(); t.disablesAnimations = true
                    withTransaction(t) { nudge = 0 }
                    return
                }
                guard old == .library, new == .favorites else { return }
                guard !CascadeEnterNudge.consumed else { return }
                guard !reduceMotion, !zm.presented, !zm.closing, !zm.closeQueued, !dragging, !pulled else { return }
                // First successful 首页→收藏 of this process: arm once, even if the
                // user leaves during the 0.22 s wait (the delayed block will no-op).
                CascadeEnterNudge.consumed = true
                token += 1
                let tok = token
                // Wait until ContentView's 0.2s fade has shown the pile (LazyVStack may
                // not have mounted cases while opacity was 0). Then pose the start
                // (slightly above rest) for one frame and ease down to rest — not a
                // same-turn 1→0 coalesce, and not a spring-back from a peak.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                    guard tok == token, zm.tab == .favorites, !reduceMotion,
                          !zm.presented, !zm.closing, !zm.closeQueued else { return }
                    var t = Transaction(); t.disablesAnimations = true
                    withTransaction(t) { nudge = 1 }
                    DispatchQueue.main.async {
                        guard tok == token, zm.tab == .favorites, nudge == 1 else { return }
                        nudge = 0
                    }
                }
            }
    }
}

/// Entrance drop on top of the rest pose: progress 1 starts slightly above, 0 is identity.
/// Hit targets, flight landings, and close occluder frames stay the rest geometry once parked.
/// Delay / duration / X / Y / tilt come from the album seed + session salt (356).
private struct CascadeEnterNudgeEffect: ViewModifier {
    var progress: CGFloat
    var seed: UInt64
    func body(content: Content) -> some View {
        let s = CascadeEnterNudge.paramsSeed(seed)
        content
            .offset(x: progress * CascadeTuning.enterNudgeX(s),
                    y: progress * CascadeTuning.enterNudgeY(s))
            .rotationEffect(.degrees(Double(progress) * CascadeTuning.enterNudgeTilt(s)))
            .animation(CascadeTuning.enterNudgeAnim(s), value: progress)
    }
}

private struct CascadeLift: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        content
            .scaleEffect(active ? 1.04 : 1)
            .shadow(color: .black.opacity(active ? 0.28 : 0), radius: active ? 18 : 0, y: active ? 10 : 0)
    }
}

private struct CascadeCase: View {
    let c: MusicCollection
    let width: CGFloat
    let pageWidth: CGFloat
    let seed: UInt64
    let straight: Bool
    let frames: TileFrameStore?
    var body: some View {
        let tilt = straight ? 0 : CascadeTuning.tilt(seed)
        let dx = straight ? 0 : CascadeTuning.jitter(seed, pageWidth: pageWidth)
        JewelCaseCell(cover: ArtworkFill(artwork: c.artwork, official: c.officialQuery, useDisplaySize: true)
                        .clipped()
                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) {
                            frames?.frames[c.id] = $0
                        },
                      large: true)
            .frame(width: width)
            // 350 (t1244u/t1245u): the case's rest frame (before push / tilt / jitter) → the close flight's occluder mask
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { f in
                guard frames != nil else { return }
                // Rest layout size, not the global rect's size. ExternalPushAway's scaleEffect
                // sits above this reporter; on device the global width was ~closeStartScale
                // (1.05×) after the open push, and that oversized rect became the occluder's
                // rest size. Front cases therefore stayed 5% large after the close spring
                // and snapped down at handoff, for every card below the landing album.
                // 354 (t53u): store the untransformed rest case (layout size, mid before
                // jitter). The global AABB still includes ExternalPushAway's scale and the
                // case tilt — do not use that width as rest (352). The mid already includes
                // the offset(dx) applied above this reporter, so subtract it; the occluder
                // applies the same tilt + dx from that rest mid. Using AABB height / width
                // as a scale factor also warped height on tilted cards.
                let restH = width * JewelCase.caseHeight / JewelCase.caseWidth
                let rest = CGRect(x: f.midX - dx - width / 2, y: f.midY - restH / 2,
                                  width: width, height: restH)
                CascadeOccluders.frames[c.id] = .init(frame: rest, tilt: tilt, dx: dx)
            }
            // 348 (t1231u 很不丝滑): the soft shadow is one prerendered bitmap (CaseShadowArt) under the case, not a live
            // `.shadow` — that was an offscreen blur pass per visible case per frame (≈ 14 rotated cases on screen)
            .background { CaseShadowArt.view(width: width, opacity: CascadeTuning.shadowOpacity, y: CascadeTuning.shadowY) }
            .modifier(ExternalTileHide(id: c.id))
            .modifier(ExternalPushAway(id: c.id, minScale: CascadeTuning.closeStartScale))
            .rotationEffect(.degrees(tilt))
            .offset(x: dx)
    }
}

/// 348 (t1231u perf, t1232u 首页 cd 也给一些阴影): a soft case shadow drawn ONCE into a bitmap — a case-shaped rounded
/// rect blurred by `CascadeTuning.shadowRadius` (at a 300 pt reference width, scaled with the case) — and shown as an
/// image behind a case. One texture, no per-frame blur / offscreen pass; opacity is a plain layer alpha.
@MainActor
enum CaseShadowArt {
    static let refWidth: CGFloat = 300
    static var pad: CGFloat { CascadeTuning.shadowRadius * 2.2 }   // canvas margin round the case for the blur
    static let image: UIImage = {
        let w = refWidth, h = refWidth * JewelCase.caseHeight / JewelCase.caseWidth, p = pad
        let format = UIGraphicsImageRendererFormat(); format.scale = 2; format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: w + 2 * p, height: h + 2 * p), format: format).image { r in
            let c = r.cgContext
            let far: CGFloat = 10_000   // the shape far off-canvas, only its shadow lands on the canvas
            c.setShadow(offset: CGSize(width: far, height: 0), blur: CascadeTuning.shadowRadius * 2,
                        color: UIColor.black.cgColor)
            UIColor.black.setFill()
            UIBezierPath(roundedRect: CGRect(x: p - far, y: p, width: w, height: h), cornerRadius: w * 0.012).fill()
        }
    }()
    /// the shadow for a case `width` pt wide, laid out centred on it (outside its layout bounds), `y` pt down
    static func view(width: CGFloat, opacity: Double, y: CGFloat) -> some View {
        let k = width / refWidth
        return Image(uiImage: image).resizable()
            .frame(width: (refWidth + 2 * pad) * k, height: (refWidth * JewelCase.caseHeight / JewelCase.caseWidth + 2 * pad) * k)
            .offset(y: y)
            .opacity(opacity)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

// MARK: - 315 jewel-case home grid (Discography port — see Licenses/ThirdPartyNotices.md)

extension EnvironmentValues {
    @Entry var discBackStyle: DiscBackStyle = .silver
    @Entry var jewelCaseColor: JewelCaseColor = .clear
}

/// Port of the Discography jewel case (https://github.com/dmtrbrl/discography, src/scene.ts `C` / `CASE` /
/// `ease`; PolyForm Noncommercial 1.0.0, Copyright (c) 2026 Dmytro Barylo): the case in millimetres, its
/// colours, and the open motion (linear open tween → face / swing eases, the phone's 110° "book" V).
enum JewelCase {
    // Slim shell, in mm. The cover and the open tray keep the same footprint.
    static let caseWidth: CGFloat = 142, caseHeight: CGFloat = 125, caseDepth: CGFloat = 6
    static let discDiameter: CGFloat = 118, discThickness: CGFloat = 1.2
    // 318: back to the site's own booklet (120 mm, 5 mm in from the free edge) — the cover sits inside, under the lid
    static let hingeInset: CGFloat = 1, bookletSize: CGFloat = 120, bookletInset: CGFloat = 5
    static let basePlate: CGFloat = 1, caseWall: CGFloat = 1
    // The data surface sits above the rear sheet and clear tray floor.
    static var dataDepth: CGFloat { caseDepth - basePlate - caseWall }
    static let lidStopY: (CGFloat, CGFloat) = (16, 40)
    // makeCasePlastic: plasticTint #b9bcc0, plasticEdge (fresnel) 0.45, caseScratches 0.32, caseSmudges 0.8, caseSheenWidth 0.1
    static let plasticEdge: CGFloat = 0.45, caseScratches: CGFloat = 0.32, caseSmudges: CGFloat = 0.8
    static var plasticTintUI: UIColor { UIColor(red: 0xb9 / 255, green: 0xbc / 255, blue: 0xc0 / 255, alpha: 1) }
    /// 318: the detail case's scale — the whole case (142 mm) as wide as DS.sleeve, centred on it
    /// 319 (3:28): the detail case is detailScale of the sleeve frame wide (0.85 → 260 pt on a 402 pt page; was 306)
    static let detailScale: CGFloat = 0.85
    static var detailK: CGFloat { DS.sleeve * detailScale / caseWidth }
    /// The closed jewel case inside the 306 pt sleeve slot (centred, detailScale).
    static var detailCaseRect: CGRect {
        let k = detailK
        return CGRect(x: (DS.sleeve - caseWidth * k) / 2, y: (DS.sleeve - caseHeight * k) / 2,
                      width: caseWidth * k, height: caseHeight * k)
    }
    static var detailCaseCorner: CGFloat { detailCaseRect.width * 0.012 }
    /// 325: the detail case (and the button row / song list under it) sits this much higher than the old sleeve slot
    static let detailLift: CGFloat = 24
    /// 318: where the booklet sits inside a case laid in `r` (case width = r.width, vertically centred in it)
    /// Booklet inside an already-sized on-screen case `r` (cascade rest frame, not a sleeve slot).
    static func bookletRect(inCase r: CGRect) -> CGRect {
        let k = r.width / caseWidth
        return CGRect(x: r.minX + bookletLeft * k,
                      y: r.minY + (caseHeight - bookletSize) / 2 * k,
                      width: bookletSize * k, height: bookletSize * k)
    }
    static func bookletRect(inCaseSlot r: CGRect) -> CGRect {
        let k = r.width * detailScale / caseWidth   // 319: the case is detailScale of the slot, centred in it
        let left = r.midX - caseWidth * k / 2, top = r.midY - caseHeight * k / 2
        return CGRect(x: left + bookletLeft * k, y: top + (caseHeight - bookletSize) / 2 * k, width: bookletSize * k, height: bookletSize * k)
    }
    static let trayWidth: CGFloat = 136, trayHeight: CGFloat = 121, discOffsetX: CGFloat = 6
    static let spineInset: CGFloat = 1.5, hingeStrip: CGFloat = 14, hingeRibs = 18
    static let spineRect = CGRect(x: spineInset, y: (caseHeight - trayHeight) / 2,
                                  width: hingeStrip, height: trayHeight)
    static let lidTabInset: CGFloat = 16, lidTabRadius: CGFloat = 5
    static let trayClipSpread: CGFloat = 37, trayClipRadius: CGFloat = 4.5
    /// 319: the row's camera for a case `caseWidth` pt wide on screen (front case: cameraDistance / (caseUnits · caseScale) widths)
    static func detailCamera(caseWidth: CGFloat) -> CGFloat { CaseRow.cameraDistance / (CaseRow.caseUnits * CaseRow.caseScale) * caseWidth }
    static let casePlasticOpacity: Double = 0.04, caseEdgeAlpha: Double = 0.15, caseSheen: Double = 0.12, discSheen: Double = 0.18
    static let discClosedShade: Double = 0.1
    static let shadowPad: CGFloat = 6   // 315: mm of canvas round the grid case for its baked shadow
    // C.openDuration (closing × 0.85, animateOpen), C.lidOpenAngleNarrow, C.openTilt, C.openFitPadding
    static let openDuration: Double = 1.3, closeScale: Double = 0.85
    static let lidOpenAngleNarrow: Double = 110, openTilt: Double = 24, openFitPadding: CGFloat = 32
    static let trayRGB: (CGFloat, CGFloat, CGFloat) = (0x15 / 255, 0x15 / 255, 0x18 / 255)   // C.trayColor #151518
    static var trayColor: Color { Color(red: trayRGB.0, green: trayRGB.1, blue: trayRGB.2) }
    static let paper = Color(red: 0xeb / 255, green: 0xe3 / 255, blue: 0xd4 / 255)          // the site's paper #ebe3d4
    /// CASE.bookletX: the booklet's left edge from the case's left edge (142 − 5 − 120 = 17 mm)
    static var bookletLeft: CGFloat { caseWidth - bookletInset - bookletSize }
    /// Tilt and hinge start together. The tilt settles slightly before the
    /// hinge so the center of the turn never has two separate easing peaks.
    static func openProgress(_ t: Double) -> (face: Double, swing: Double) {
        func smoothstep(_ x: Double) -> Double { x * x * (3 - 2 * x) }
        let progress = clamp01(t)
        return (smoothstep(min(1, progress / 0.78)), smoothstep(progress))
    }
    static func clamp01(_ x: Double) -> Double { min(max(x, 0), 1) }
    /// animateOpen: ease.linear over openDuration (closing × 0.85); face / swing ease it per part
    static func openAnimation(_ opening: Bool) -> Animation { .linear(duration: openDuration * (opening ? 1 : closeScale)) }
}

/// 315: the grid's closed case chrome, drawn ONCE into two bitmaps at the cell size (shadow + base + tray + ribbed
/// hinge under the booklet; clear lid, sheen band, edges and tabs over it). A cell is then 2 images + its cover:
/// no per-cell shadow / blur / offscreen pass, nothing per frame.
@MainActor
enum JewelCaseArt {
    /// Neutral reflections keep the colour of the paper behind the acrylic.
    /// Stops are (position, white level, opacity), in the caller's clip.
    nonisolated static func shade(_ c: CGContext, _ stops: [(CGFloat, CGFloat, CGFloat)],
                                  from start: CGPoint, to end: CGPoint) {
        let colors = stops.map { UIColor(white: $0.1, alpha: $0.2).cgColor } as CFArray
        guard let ramp = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors,
                                    locations: stops.map(\.0)) else { return }
        c.drawLinearGradient(ramp, start: start, end: end, options: [])
    }

    static var shadowPad: CGFloat { JewelCase.shadowPad }
    static var cellWidth: CGFloat {
        let w = UIScreen.main.bounds.width
        return max(60, (w - 2 * DS.contentInset - CGFloat(DS.gridColumns - 1) * DS.coverGap) / CGFloat(DS.gridColumns))
    }
    static let under: UIImage = render([.shadow, .body, .tabs], width: cellWidth, pad: JewelCase.shadowPad)
    static let over: UIImage = render([.lid], width: cellWidth, pad: JewelCase.shadowPad)
    /// 316: the flight's case, drawn at the detail size (the booklet = DS.sleeve) so it never upscales
    static var largeWidth: CGFloat { DS.sleeve }   // 318: the detail case is DS.sleeve wide
    static let underLarge: UIImage = render([.shadow, .body, .tabs], width: largeWidth, pad: JewelCase.shadowPad)
    static let overLarge: UIImage = render([.lid], width: largeWidth, pad: JewelCase.shadowPad)
    /// 318: the detail case's parts (JewelCaseOpen): the body, and the lid's tabs / plate — no shadow margin
    /// 319: a transparent border (mm) round the detail layers so their edges stay smooth under the posed projection
    static let detailPad: CGFloat = 0.8
    static let detailBody: UIImage = render([.tray], width: largeWidth, pad: detailPad)
    static let detailTabs: UIImage = render([.tabs], width: largeWidth, pad: detailPad)
    static let detailLid: UIImage = render([.lid], width: largeWidth, pad: detailPad)

    static let rearPlate = render([.plate], width: largeWidth, pad: 0)
    static let rearCarrier = render([.tray], width: largeWidth, pad: 0)
    // The shelf carries one physical, double-sided hinge between its clear faces.
    static let crateHinge: UIImage = {
        let k = largeWidth / JewelCase.caseWidth
        let rect = JewelCase.spineRect.applying(CGAffineTransform(scaleX: k, y: k))
        return UIGraphicsImageRenderer(size: rect.size).image { renderer in
            let c = renderer.cgContext
            c.translateBy(x: -rect.minX, y: -rect.minY)
            drawSpine(c, scale: k)
        }
    }()
    // Keep just the current tray composite. All visible crate rows share it.
    private static var loaded: (style: DiscBackStyle, image: Image)?
    static func loadedTray(for style: DiscBackStyle) -> Image {
        if let loaded, loaded.style == style { return loaded.image }
        let image = Image(uiImage: render([.tray], width: largeWidth, pad: 0, disc: style)).resizable()
        loaded = (style, image)
        return image
    }
    static let frontTabs = render([.tabs], width: largeWidth, pad: JewelCase.shadowPad)

    struct Parts: OptionSet {
        let rawValue: Int
        static let shadow = Parts(rawValue: 1), plate = Parts(rawValue: 2)
        static let tabs = Parts(rawValue: 4), lid = Parts(rawValue: 8)
        static let tray = Parts(rawValue: 16)
        static let spine = Parts(rawValue: 64)
        static let body: Parts = [.plate, .tray, .spine]
    }

    /// The same ribbed hinge is visible through either face of the clear case.
    private static func drawSpine(_ c: CGContext, scale k: CGFloat) {
        typealias J = JewelCase
        let rect = J.spineRect
        c.saveGState()
        defer { c.restoreGState() }
        c.scaleBy(x: k, y: k)
        c.clip(to: rect)
        let (r, g, b) = J.trayRGB
        c.setFillColor(UIColor(red: r, green: g, blue: b, alpha: 1).cgColor)
        c.fill(rect)
        let pitch = rect.width / CGFloat(J.hingeRibs + 1)
        for i in 1...J.hingeRibs {
            let x = rect.minX + pitch * CGFloat(i)
            c.setFillColor(UIColor(white: 0, alpha: 0.38).cgColor)
            c.fill(CGRect(x: x, y: rect.minY, width: pitch * 0.38, height: rect.height))
            c.setFillColor(UIColor(white: 1, alpha: 0.065).cgColor)
            c.fill(CGRect(x: x - pitch * 0.24, y: rect.minY, width: pitch * 0.24, height: rect.height))
        }
        shade(c, [(0, 1, 0.24), (0.034, 0, 0.24), (0.17, 1, 0.035), (0.88, 0, 0.06),
                  (0.96, 0, 0.44), (1, 1, 0.09)],
              from: CGPoint(x: rect.minX, y: 0), to: CGPoint(x: rect.maxX, y: 0))
        shade(c, [(0, 0, 0.65), (0.016, 0, 0.06), (0.34, 1, 0.04), (0.77, 0, 0.13), (1, 0, 0.48)],
              from: CGPoint(x: 0, y: rect.minY), to: CGPoint(x: 0, y: rect.maxY))
    }

    /// The clear carrier sits inside the shell. Draw paired shadow/highlight
    /// edges in millimetres so its rim, clips and hub line up at every size.
    private static func drawTray(_ c: CGContext, scale k: CGFloat, disc: DiscBackStyle?) {
        typealias J = JewelCase
        let center = CGPoint(x: J.caseWidth / 2 + J.discOffsetX, y: J.caseHeight / 2)
        let tray = CGRect(x: (J.caseWidth - J.trayWidth) / 2, y: (J.caseHeight - J.trayHeight) / 2,
                          width: J.trayWidth, height: J.trayHeight)
        func circle(_ radius: CGFloat) -> CGRect {
            CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        }
        c.saveGState()
        c.scaleBy(x: k, y: k)
        let dark = UIColor(white: 0.04, alpha: 0.52).cgColor
        let light = UIColor(white: 1, alpha: 0.80).cgColor
        func bevel(_ path: CGPath, width: CGFloat = 0.36) {
            c.saveGState()
            c.setLineWidth(width)
            c.setStrokeColor(dark); c.addPath(path); c.strokePath()
            c.translateBy(x: -width, y: -width)
            c.setStrokeColor(light); c.addPath(path); c.strokePath()
            c.restoreGState()
        }
        let outline = CGPath(roundedRect: tray, cornerWidth: 1.2, cornerHeight: 1.2, transform: nil)
        // Clear carrier. Its moulded edges catch light, the flat window transmits it.
        bevel(outline, width: 0.24)
        c.saveGState()
        c.addPath(outline); c.clip()
        // The circular well just intersects the straight top and bottom rails.
        let radius = J.discDiameter / 2
        if let recess = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(),
                                   colors: [UIColor(white: 0, alpha: 0.46).cgColor,
                                            UIColor(white: 0, alpha: 0).cgColor] as CFArray,
                                   locations: [0, 1]) {
            c.drawRadialGradient(recess, startCenter: center, startRadius: radius - 0.2,
                                 endCenter: center, endRadius: radius + 2.3, options: [])
        }
        c.saveGState()
        c.setAlpha(0.44)
        for gap in [CGFloat(1.6), 2.65] {
            bevel(CGPath(ellipseIn: circle(radius + gap), transform: nil), width: 0.24)
        }
        for x in [center.x - J.trayClipSpread, center.x + J.trayClipSpread] {
            for y in [tray.minY, tray.maxY] {
                let r = J.trayClipRadius
                bevel(CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: 2*r, height: 2*r), transform: nil),
                      width: 0.31)
            }
        }
        c.restoreGState()
        let spineEdge = J.spineInset + J.hingeStrip
        shade(c, [(0, 0, 0.44), (0.3, 0, 0.13), (1, 0, 0)],
              from: CGPoint(x: spineEdge, y: 0), to: CGPoint(x: spineEdge + 3.5, y: 0))
        c.restoreGState()

        disc?.image.draw(in: circle(radius))
        // The centre bore stays clear. The spring fingers belong to the tray,
        // so they stay still under the rotating print on the other side.
        // A shallow seat under the fingers, without a bright circular outline.
        c.setFillColor(UIColor(white: 0, alpha: 0.065).cgColor)
        c.fillEllipse(in: circle(15.3))
        c.translateBy(x: center.x, y: center.y)
        let tooth = CGPath(roundedRect: CGRect(x: -1.10, y: -11.4, width: 2.2, height: 5.8),
                           cornerWidth: 1, cornerHeight: 1, transform: nil)
        c.setAlpha(0.42)
        for _ in 0..<12 {
            c.setFillColor(J.plasticTintUI.withAlphaComponent(0.12).cgColor)
            c.addPath(tooth); c.fillPath()
            bevel(tooth, width: 0.22)
            c.setFillColor(light); c.fill(CGRect(x: -0.88, y: -7.9, width: 1.76, height: 0.5))
            c.setFillColor(dark); c.fill(CGRect(x: -0.88, y: -7.4, width: 1.76, height: 0.45))
            c.rotate(by: .pi / 6)
        }
        c.restoreGState()
    }

    /// The closed jewel case seen square-on, part by part from scene.ts (makeBaseShellGeometry, makeInsertGeometry,
    /// makeTrayGeometry, makeLidShellGeometry, makeCasePlastic, makeCaseWearCanvas) in its millimetres, back to front.
    /// Clear plastic = plasticTint at casePlasticOpacity; faces `sheet()` flags as cut edges get + caseEdgeAlpha; the
    /// grazing rims the fresnel term (plasticEdge) lights are drawn as hairlines at that alpha.
    static func render(_ parts: Parts, width cellWidth: CGFloat, pad padMM: CGFloat, disc: DiscBackStyle? = nil) -> UIImage {
        typealias J = JewelCase
        let k = cellWidth / J.caseWidth   // pt per mm
        let pad = padMM * k
        let size = CGSize(width: cellWidth + 2 * pad, height: J.caseHeight * k + 2 * pad)
        let format = UIGraphicsImageRendererFormat(); format.scale = UIScreen.main.scale; format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { r in
            let c = r.cgContext
            c.translateBy(x: pad, y: pad)
            func mm(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x * k, y: y * k, width: w * k, height: h * k) }
            let tint = J.plasticTintUI
            let face = tint.withAlphaComponent(J.casePlasticOpacity)                       // a flat clear face
            let edge = tint.withAlphaComponent(J.casePlasticOpacity + J.caseEdgeAlpha)     // a face sheet() flags as an edge
            let rim = UIColor.white.withAlphaComponent(J.plasticEdge)                      // fresnel at a grazing rim
            let hair = max(0.5 / UIScreen.main.scale, 0.25 * k)
            let W = J.caseWidth, H = J.caseHeight, cy = H / 2
            let caseRect = mm(0, 0, W, H)
            let hingeX = J.hingeInset                                                       // CASE.hingeX from the left
            let trayTop = (H - J.trayHeight) / 2                                            // 2 mm
            if parts.contains(.shadow) {
                c.saveGState()
                c.setShadow(offset: CGSize(width: 0, height: 2.4 * k), blur: 5 * k, color: UIColor.black.withAlphaComponent(0.30).cgColor)
                c.setFillColor(UIColor.black.cgColor); c.fill(caseRect)
                c.restoreGState()
                c.setBlendMode(.clear); c.fill(caseRect); c.setBlendMode(.normal)
            }
            if parts.contains(.plate) {
                // makeBaseShellGeometry: back plate (caseWidth − 2) × (caseHeight − 2), its rim
                let plate = mm(1, 1, W - 2, H - 2)
                // The rear window is above both the disc and the printed track list.
                // Only its moving specular reflection belongs over that print.
                c.setStrokeColor(edge.cgColor); c.setLineWidth(hair); c.stroke(plate)
                c.setStrokeColor(rim.cgColor); c.stroke(caseRect.insetBy(dx: hair / 2, dy: hair / 2))
                for y in [CGFloat.zero, H - J.caseWall] {
                    c.setFillColor(edge.cgColor); c.fill(mm(0, y, W, J.caseWall))
                }
                for x in [1 - J.caseWall / 2, W - 1 - J.caseWall / 2] {
                    c.setFillColor(edge.cgColor); c.fill(mm(x, trayTop, J.caseWall, J.trayHeight))
                }
                // knuckles at the hinge's top and bottom: a 4 mm block and the pin (r 1.6) the lid's flanges turn on
                let knuckleH = H / 2 - J.trayHeight / 2 - J.caseWall
                for top in [J.caseWall, H - J.caseWall - knuckleH] {
                    c.setFillColor(edge.cgColor); c.fill(mm(hingeX, top, 4, knuckleH))
                }
                for top in [CGFloat(0), H - knuckleH - J.caseWall] {
                    let pin = mm(hingeX - 1.6, top, 3.2, knuckleH + J.caseWall)
                    let cols = [rim.cgColor, face.cgColor, rim.cgColor] as CFArray
                    if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: cols, locations: [0, 0.5, 1]) {
                        c.saveGState(); c.clip(to: pin)
                        c.drawLinearGradient(g, start: CGPoint(x: pin.minX, y: 0), end: CGPoint(x: pin.maxX, y: 0), options: [])
                        c.restoreGState()
                    }
                }
            }
            if parts.contains(.tray) {
                drawTray(c, scale: k, disc: disc)
            }
            if parts.contains(.spine) {
                drawSpine(c, scale: k)
            }
            if parts.contains(.tabs) {
                // makeLidShellGeometry: half-round tabs (lidTabRadius) on the flanges' inner faces, lidTabInset in from
                // each side of the booklet, just behind it (the booklet covers all but their rims)
                let flangeInner = J.caseWall
                for x in [J.bookletLeft + J.lidTabInset, J.bookletLeft + J.bookletSize - J.lidTabInset] {
                    for (y, a0, a1) in [(flangeInner, CGFloat(0), CGFloat.pi), (H - flangeInner, CGFloat.pi, 2 * CGFloat.pi)] {
                        c.move(to: CGPoint(x: x * k, y: y * k))
                        c.addArc(center: CGPoint(x: x * k, y: y * k), radius: J.lidTabRadius * k, startAngle: a0, endAngle: a1, clockwise: false)
                        c.closePath()
                        c.setFillColor(face.cgColor); c.setStrokeColor(rim.cgColor); c.setLineWidth(hair)
                        c.drawPath(using: .fillStroke)
                    }
                }
            }
            if parts.contains(.lid) {
                // Clear front plate.
                c.setFillColor(face.cgColor); c.fill(caseRect)
                // Cut edges on the top and bottom flanges.
                c.setFillColor(edge.cgColor)
                c.fill(mm(0, 0, W, J.caseWall)); c.fill(mm(0, H - J.caseWall, W, J.caseWall))
                // 319: the booklet's cut edge (paper seen edge-on against the dark tray) as a soft hairline in this
                // filtered layer — it covers the artwork layer's hard edge, which steps when the case is posed
                c.setStrokeColor(UIColor(white: 0.08, alpha: 0.45).cgColor); c.setLineWidth(max(0.5, 0.3 * k))
                c.stroke(mm(J.bookletLeft, (H - J.bookletSize) / 2, J.bookletSize, J.bookletSize))
                // the two stop ribs inside the free edge, lidStopY from the centre, halfway between booklet and edge
                let stopX = (J.bookletLeft + J.bookletSize + W) / 2
                for (near, far) in [(J.lidStopY.0, J.lidStopY.1)] {
                    c.fill(mm(stopX - 0.4, cy - far, 0.8, far - near))
                    c.fill(mm(stopX - 0.4, cy + near, 0.8, far - near))
                }
                // 319: the strip light's soft band is no longer baked at a fixed height — SheenBand draws it live from the
                // case's actual pose (softReflection), so a face-on grid case shows none and tilted views show it where the
                // source puts it. The wear's scratches stay, at the faint level they have away from the band.
                c.saveGState(); c.clip(to: caseRect)
                var rng = SplitMix(seed: 11)
                func band(_ y: CGFloat) -> CGFloat { 0.12 }
                // scratches: 70 short + 4 long strokes and 4 swirl clusters (red channel) · caseScratches · (0.01 + band)
                c.setLineCap(.round)
                func scratch(_ x: CGFloat, _ y: CGFloat, _ ang: CGFloat, _ len: CGFloat, _ alpha: CGFloat, _ w: CGFloat) {
                    c.setStrokeColor(UIColor(white: 1, alpha: alpha * J.caseScratches * (0.01 + band(y))).cgColor)
                    c.setLineWidth(w * k * 0.1)
                    c.move(to: CGPoint(x: x * k, y: y * k)); c.addLine(to: CGPoint(x: (x + cos(ang) * len) * k, y: (y + sin(ang) * len) * k)); c.strokePath()
                }
                for _ in 0..<70 { scratch(CGFloat(rng.unit()) * W, CGFloat(rng.unit()) * H, CGFloat(rng.unit()) * .pi, W * (0.008 + 0.035 * CGFloat(rng.unit())), 0.2 + 0.4 * CGFloat(rng.unit()), 0.5 + 0.4 * CGFloat(rng.unit())) }
                for _ in 0..<4 { scratch(CGFloat(rng.unit()) * W, CGFloat(rng.unit()) * H, CGFloat(rng.unit()) * .pi, W * (0.15 + 0.25 * CGFloat(rng.unit())), 0.15 + 0.2 * CGFloat(rng.unit()), 0.7) }
                for _ in 0..<4 {
                    let x = CGFloat(rng.unit()) * W, y = CGFloat(rng.unit()) * H
                    for _ in 0..<14 {
                        let rad = W * (0.05 + 0.12 * CGFloat(rng.unit())), st = CGFloat(rng.unit()) * 2 * .pi
                        c.setStrokeColor(UIColor(white: 1, alpha: (0.1 + 0.15 * CGFloat(rng.unit())) * J.caseScratches * (0.01 + band(y))).cgColor)
                        c.setLineWidth(0.06 * k)
                        c.addArc(center: CGPoint(x: x * k, y: y * k), radius: rad * k, startAngle: st, endAngle: st + 0.3 + 0.6 * CGFloat(rng.unit()), clockwise: false)
                        c.strokePath()
                    }
                }
                c.restoreGState()
                // The plate's cut edges catch grazing light.
                c.saveGState()
                c.addRect(caseRect)
                c.addRect(caseRect.insetBy(dx: k, dy: k))
                c.clip(using: .evenOdd)
                shade(c, [(0, 1, 0.50), (0.21, 1, 0.14), (0.42, 1, 0.40),
                          (0.64, 0, 0.16), (0.86, 1, 0.06), (1, 1, 0.43)],
                      from: .zero, to: CGPoint(x: caseRect.maxX, y: caseRect.maxY))
                c.restoreGState()
                c.setStrokeColor(rim.cgColor); c.setLineWidth(hair)
                c.stroke(caseRect.insetBy(dx: hair / 2, dy: hair / 2))
            }
        }
    }
}

/// deterministic RNG for the baked stipple / wear (the site uses Math.random once per texture)
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

/// 315: case proportions from the proposed width; the cover (booklet) at its place in the case, the chrome bitmaps
/// round it (with the shadow margin). A Layout, not a GeometryReader — no extra view updates while scrolling.
struct JewelCaseCellLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 120
        return CGSize(width: w, height: w * JewelCase.caseHeight / JewelCase.caseWidth)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let k = b.width / JewelCase.caseWidth
        let pad = JewelCase.shadowPad * k
        let art = ProposedViewSize(width: b.width + 2 * pad, height: b.height + 2 * pad)
        let artOrigin = CGPoint(x: b.minX - pad, y: b.minY - pad)
        let side = JewelCase.bookletSize * k
        subviews[0].place(at: artOrigin, proposal: art)
        subviews[1].place(at: CGPoint(x: b.minX + JewelCase.bookletLeft * k, y: b.minY + (JewelCase.caseHeight - JewelCase.bookletSize) / 2 * k),
                          proposal: ProposedViewSize(width: side, height: side))
        subviews[2].place(at: artOrigin, proposal: art)
    }
}

/// 316: the flying jewel case — laid out once at the flight's base size (the booklet = base), chrome round it
struct JewelCaseFlightBody<Cover: View>: View {
    let base: CGFloat
    let cover: Cover
    var body: some View {
        let k = base / JewelCase.bookletSize
        Color.clear.frame(width: base, height: base)
            .overlay(alignment: .topLeading) {
                JewelCaseCellLayout {
                    Image(uiImage: JewelCaseArt.underLarge).resizable()
                    cover.mask(FeatherMask.view)   // 320: filtered edge under the row pose (also over a UIKit tap snapshot)
                    Image(uiImage: JewelCaseArt.overLarge).resizable()
                }
                .frame(width: JewelCase.caseWidth * k, height: JewelCase.caseHeight * k)
                .offset(x: -JewelCase.bookletLeft * k, y: -(JewelCase.caseHeight - JewelCase.bookletSize) / 2 * k)
            }
            .allowsHitTesting(false)
    }
}

struct JewelCaseCell<Cover: View>: View {
    let cover: Cover
    var large = false
    /// The crate projects the back plate and loaded carrier at their own depths.
    var lidOnly = false
    @Environment(\.jewelCaseColor) private var caseColor
    var body: some View {
        JewelCaseCellLayout {
            Image(uiImage: lidOnly ? JewelCaseArt.frontTabs : (large ? JewelCaseArt.underLarge : JewelCaseArt.under))
                .resizable()
                .jewelCaseShellTint(caseColor)
                .allowsHitTesting(false).accessibilityHidden(true)
            cover
            Image(uiImage: large ? JewelCaseArt.overLarge : JewelCaseArt.over).resizable()
                .jewelCaseShellTint(caseColor)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

// MARK: - detail jewel-case environment (all entries since 315; was the 313 crate-entry flag)

private struct CrateCaseKey: EnvironmentKey { static let defaultValue = false }
private struct DetailLiveKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    /// 343 perf: the detail page is on screen (false while the always-mounted page is closed) → pause its clocks
    var detailLive: Bool { get { self[DetailLiveKey.self] } set { self[DetailLiveKey.self] = newValue } }
}
extension EnvironmentValues {
    /// the detail sleeve is drawn as a CD jewel case whose lid opens with `pull` (JewelCaseOpen)
    var crateCase: Bool { get { self[CrateCaseKey.self] } set { self[CrateCaseKey.self] = newValue } }
}


// MARK: - 316 horizontal case row (Discography's gallery, ported — see Licenses/ThirdPartyNotices.md)

/// Home carousel's static 3D pose only. The matching takeoff/landing geometry reads
/// the same pose; animation curves, durations, gyro and landing-kick amplitude stay independent.
enum HomeCaseRestPose {
    static let pitch: Double = -18, yaw: Double = -18
}

/// Port of Discography's row (scene.ts `layout` / `advance` / touch release, `C`): cases on a shallow arc —
/// angle = offset · 0.35, x = sin(angle) · rowGap · 2.4, z = depth − cos(angle) · depth, rotY = −angle, neighbours
/// scaled to max(inactiveScale, 1 − d · (1 − inactiveScale) · 0.6) — the whole row turned by HomeCaseRestPose (−18° / −18°)
/// (three.js; right and bottom edges toward the viewer, so the case thickness shows) under a 40° camera at 4.4 units.
enum CaseRow {
    /// 335: what each case was last DRAWN with (the animated position, not the model value; gyro incl. the landing kick)
    struct Drawn { var position: CGFloat; var gyro: CGSize; var unit: CGFloat; var center: CGPoint; var t: CFTimeInterval }
    @MainActor static var drawn: [Int: Drawn] = [:]
    @MainActor static var rowOrigin: CGPoint = .zero
    @MainActor static var pendingOffset: CGFloat = 0   // 335: set by the tap, taken by LibraryView.open
    /// 343: set by a press-release launch, taken once by LibraryView.open → the open uses Motion.zoomEaseFromPress
    @MainActor static var pressLaunch = false
    @MainActor static func takePressLaunch() -> Bool { defer { pressLaunch = false }; return pressLaunch }
    /// 342: the pressed take-off rect and the case's resting cover rect (the close flies back to the resting one)
    @MainActor static var pressedOpen: (pressed: CGRect, rest: CGRect)? = nil
    /// 335: screen corners of case `index`'s face as the row draws it (global points)
    @MainActor static func rowCorners(index: Int) -> [CGPoint]? {
        guard let d = drawn[index] else { return nil }
        let w = caseUnits * d.unit, h = w * JewelCase.caseHeight / JewelCase.caseWidth
        let m = transform(offset: CGFloat(index) - d.position, unit: d.unit, layer: CATransform3DIdentity, w: w, h: h, gyro: d.gyro)
        return [CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: 0, y: h), CGPoint(x: w, y: h)].map {
            let q = HandoffProbe.apply(m, $0); return CGPoint(x: q.x + d.center.x + rowOrigin.x, y: q.y + d.center.y + rowOrigin.y)
        }
    }
    static let hGap: CGFloat = 2.8, hGapNarrow: CGFloat = 0.9, caseScale: CGFloat = 0.78, inactiveScale: CGFloat = 0.8
    static let depthGap: CGFloat = 1
    static let galleryRotX = HomeCaseRestPose.pitch, galleryRotY = HomeCaseRestPose.yaw
    static let cameraDistance: CGFloat = 4.4
    static var rowGap: CGFloat { hGap * hGapNarrow }
    static var depth: CGFloat { max(0.12, depthGap) * 2.4 }
    /// case width in units (one unit = 60 mm, the disc's radius)
    static var caseUnits: CGFloat { JewelCase.caseWidth / 60 }

    static func transform(offset: CGFloat, unit: CGFloat, layer: CATransform3D, w: CGFloat, h: CGFloat, gyro: CGSize = .zero) -> CATransform3D {
        let angle = Double(offset) * 0.35
        let d = abs(offset)
        let rest = (d < 0.5 ? 1 : max(inactiveScale, 1 - d * (1 - inactiveScale) * 0.6)) * caseScale
        let faceW = caseUnits * unit   // the layer sizes are given at scale 1 (face width = caseUnits units)
        _ = faceW
        var m = CATransform3DMakeTranslation(-w / 2, -h / 2, 0)
        m = CATransform3DConcat(m, layer)
        m = CATransform3DConcat(m, CATransform3DMakeScale(rest, rest, rest))
        m = CATransform3DConcat(m, CATransform3DMakeRotation(CGFloat(-angle), 0, 1, 0))          // rotY = −angle
        let x = CGFloat(sin(angle)) * rowGap * 2.4 * unit
        let z = (depth - CGFloat(cos(angle)) * depth) * unit
        m = CATransform3DConcat(m, CATransform3DMakeTranslation(x, 0, z))
        // gallery Euler XYZ (three.js, y up) → y-down: rotY unchanged, rotX sign flips; Y first, then X
        m = CATransform3DConcat(m, CATransform3DMakeRotation(CGFloat(galleryRotY * .pi / 180), 0, 1, 0))
        m = CATransform3DConcat(m, CATransform3DMakeRotation(CGFloat(-galleryRotX * .pi / 180), 1, 0, 0))
        // 319: the phone's tilt (a few degrees) turns the whole gallery a little more
        if gyro != .zero {
            m = CATransform3DConcat(m, CATransform3DMakeRotation(gyro.height * .pi / 180, 0, 1, 0))
            m = CATransform3DConcat(m, CATransform3DMakeRotation(-gyro.width * .pi / 180, 1, 0, 0))
        }
        var p = CATransform3DIdentity; p.m34 = -1 / (cameraDistance * unit)
        return CATransform3DConcat(m, p)
    }
}

/// Keep stored favorites pins untouched while their menu is hidden. Home pins remain independent.
enum PinFeature { static let enabled = false }

/// 332: `--perf-332` (simulator only, with `--profile-grid` fixtures): drives carousel snaps, carousel zoom open / close,
/// detail rest, 首页 → 收藏 reveal and a 收藏 scroll, logging per-frame display-link deltas for each phase.
@MainActor enum PerfRun {
    static let enabled: Bool = {
        #if targetEnvironment(simulator)
        return ProcessInfo.processInfo.arguments.contains("--perf-332")
        #else
        return false
        #endif
    }()
    static var rowCover: CGRect = .zero
    static var rowStep: ((Int) -> Void)? = nil
    static var favOpen: ((Int) -> Void)? = nil   // 334: open the n-th 收藏 grid tile (its real tap path minus the tuck)
    static var rowTap: (() -> Void)? = nil      // 335: the carousel's real tap handler at the front case's centre
    /// 334: window snapshot (simulator check that a close actually shrinks)
    static let shots = ProcessInfo.processInfo.arguments.contains("--shots")   // 334: snapshots perturb the timing
    static func shot(_ name: String) {
        guard enabled, let w = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
        let img = UIGraphicsImageRenderer(bounds: w.bounds).image { _ in w.drawHierarchy(in: w.bounds, afterScreenUpdates: false) }
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? img.jpegData(compressionQuality: 0.6)?.write(to: dir.appendingPathComponent("shot_\(name).jpg"))
    }
}
/// 335: the take-off fixes can be switched off for a before / after measurement (`--handoff-legacy`, simulator)
enum HandoffFix {
    static let on: Bool = {
        #if targetEnvironment(simulator)
        return !ProcessInfo.processInfo.arguments.contains("--handoff-legacy")
        #else
        return true
        #endif
    }()
}

/// 335: the tapped cover as the cell drew it (aspect-fill, centred crop — same as CachedArtwork)
struct HandoffCoverImage: View {
    let image: UIImage
    var body: some View {
        Color.clear.overlay { Image(uiImage: image).resizable().interpolation(.high).scaledToFill() }.clipped()
    }
}

/// 335: `--handoff-probe` (simulator only) — measures every carousel / 收藏 take-off: the source case's DRAWN pose
/// (animated position + gyro) against the flight's first pose (CaseFlightTilt) as projected screen corners, for every
/// display frame in which both are on screen (tap → the tile is hidden), plus whether both draw the same bitmap.
@MainActor final class HandoffProbe: NSObject {
    static let on: Bool = {
        #if targetEnvironment(simulator)
        return ProcessInfo.processInfo.arguments.contains("--handoff-probe")
        #else
        return false
        #endif
    }()
    static var forceNoSync = false
    static var flightImage: UIImage?
    static weak var zm: LibraryZoomModel?
    static var scenario = ""
    static var lines: [String] = []
    private static let shared = HandoffProbe()
    private static var flight: (progress: CGFloat, gyro: CGSize, fromRow: Bool, offset: CGFloat, t: CFTimeInterval)?
    private var link: CADisplayLink?
    private var index = 0, t0: CFTimeInterval = 0, maxPt: CGFloat = 0, maxDeg: Double = 0, bothFrames = 0, badFrames = 0
    private var rowImage: UIImage?, sawFlight = false
    private var tapCorners: [CGPoint]?, tapDrawn: CaseRow.Drawn?
    private var takeoffDone = false, takeoffPt: CGFloat = 0, takeoffDeg: Double = 0

    static func log(_ s: String) { guard on else { return }; NSLog("%@", "[handoff335] \(s)") }
    static func apply(_ m: CATransform3D, _ p: CGPoint) -> CGPoint {
        let x = p.x * m.m11 + p.y * m.m21 + m.m41, y = p.x * m.m12 + p.y * m.m22 + m.m42, w = p.x * m.m14 + p.y * m.m24 + m.m44
        return CGPoint(x: x / w, y: y / w)
    }
    /// flat entries (收藏 / search / pinned): does the flight start on the cell's own bitmap, and is a window snapshot laid over it?
    static func opened(rowEntry: Bool, cell: UIImage?) {
        guard on, !rowEntry else { return }
        flightImage = nil
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.05))
            guard let zm else { return }
            let shown = zm.handoffImage ?? flightImage
            func px(_ i: UIImage?) -> String { i.map { "\(Int($0.size.width * $0.scale))x\(Int($0.size.height * $0.scale))" } ?? "none" }
            let line = "\(scenario) windowSnapshot=\(zm.tapSnapshot != nil) sameBitmap=\(cell != nil && shown === cell) cell=\(px(cell)) flightFirst=\(px(shown)) handoffImage=\(zm.handoffImage != nil)"
            lines.append(line); log(line)
        }
    }
    static func noteFlight(progress: CGFloat, gyro: CGSize, fromRow: Bool, offset: CGFloat) {
        guard on else { return }
        flight = (progress, gyro, fromRow, offset, CACurrentMediaTime())
    }
    /// carousel tap (the real handler) → watch the hand-off frame by frame
    static func tapped(index: Int, origin o: CGRect, image: UIImage?) {
        guard on else { return }
        let me = shared
        me.link?.invalidate()
        flight = nil; flightImage = nil
        origin = o; me.rowImage = image
        me.index = index; me.t0 = CACurrentMediaTime(); me.maxPt = 0; me.maxDeg = 0; me.bothFrames = 0; me.badFrames = 0; me.sawFlight = false
        me.tapCorners = CaseRow.rowCorners(index: index); me.tapDrawn = CaseRow.drawn[index]
        me.takeoffDone = false; me.takeoffPt = 0; me.takeoffDeg = 0
        let l = CADisplayLink(target: me, selector: #selector(tick)); l.add(to: .main, forMode: .common); me.link = l
    }
    @objc private func tick() {
        guard let zm = Self.zm else { return }
        let rowVisible = !(zm.presented && zm.extTileHideArmed)
        if let f = Self.flight, zm.presented, f.fromRow, f.t > t0 {
            sawFlight = true
            if f.progress < 0.001, let o = Self.origin {
                func err(_ rc: [CGPoint], _ dr: CaseRow.Drawn?) -> (CGFloat, Double) {
                    let k = o.width / JewelCase.bookletSize
                    let X = o.minX - JewelCase.bookletLeft * k, Y = o.minY - (JewelCase.caseHeight - JewelCase.bookletSize) / 2 * k
                    let W = JewelCase.caseWidth * k, H = JewelCase.caseHeight * k
                    let a = CaseFlightTilt.amount(progress: f.progress, fromRow: true)
                    let T = CaseFlightTilt.tilt(a, center: CGPoint(x: X + W / 2, y: Y + H / 2), camera: JewelCase.detailCamera(caseWidth: W), gyro: f.gyro, offset: f.offset)
                    let fc = [CGPoint(x: X, y: Y), CGPoint(x: X + W, y: Y), CGPoint(x: X, y: Y + H), CGPoint(x: X + W, y: Y + H)].map { Self.apply(T, $0) }
                    let d = zip(rc, fc).map { hypot($0.x - $1.x, $0.y - $1.y) }.max() ?? 0
                    let off = Double((CGFloat(index) - (dr?.position ?? CGFloat(index))) - f.offset * a) * 0.35 * 180 / .pi
                    let g = dr?.gyro ?? .zero
                    return (d, max(abs(off), abs(Double(g.width - f.gyro.width * a)), abs(Double(g.height - f.gyro.height * a))))
                }
                // take-off: the flight's first frame against the case as it was ON SCREEN at the tap
                if !takeoffDone, let rc = tapCorners { takeoffDone = true; (takeoffPt, takeoffDeg) = err(rc, tapDrawn) }
                // every later frame in which the row case is still visible under the flight
                if rowVisible, let rc = CaseRow.rowCorners(index: index) {
                    let (d, deg) = err(rc, CaseRow.drawn[index])
                    bothFrames += 1
                    maxPt = max(maxPt, d); maxDeg = max(maxDeg, deg)
                    if d > 0.5 || deg > 0.2 { badFrames += 1 }
                }
            }
        }
        if CACurrentMediaTime() - t0 > 0.8 { finish(zm) }
    }
    static var origin: CGRect?
    private func finish(_ zm: LibraryZoomModel) {
        link?.invalidate(); link = nil
        let snap = zm.tapSnapshot != nil
        let flightImg = zm.handoffImage ?? Self.flightImage
        let sameImage = rowImage != nil && flightImg === rowImage
        let line = "\(Self.scenario) idx=\(index) takeoff=\(String(format: "%.2f", takeoffPt))pt/\(String(format: "%.3f", takeoffDeg))° bothVisibleFrames=\(bothFrames) mismatchFrames=\(badFrames) maxCorner=\(String(format: "%.2f", maxPt))pt maxAngle=\(String(format: "%.3f", maxDeg))° windowSnapshot=\(snap) sameBitmap=\(sameImage) handoffImage=\(zm.handoffImage != nil) flightSeen=\(sawFlight)"
        Self.lines.append(line); Self.log(line)
    }
    static func write() {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("handoff335.txt")
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        log("DONE")
    }
}

@MainActor final class PerfMeter: NSObject {
    static let shared = PerfMeter()
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var deltas: [Double] = []
    private var label = ""
    static var report: [String] = []
    private let log = OSLog(subsystem: "com.zhaolegs.Vinyl", category: .pointsOfInterest)
    private var spid = OSSignpostID(0)
    func start(_ l: String) {
        stop(); label = l; deltas = []; last = 0
        spid = OSSignpostID(log: log); os_signpost(.begin, log: log, name: "perf332", signpostID: spid, "%{public}s", l)
        let k = CADisplayLink(target: self, selector: #selector(tick(_:)))
        k.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        k.add(to: .main, forMode: .common); link = k
    }
    func stop() {
        guard let k = link else { return }
        k.invalidate(); link = nil
        os_signpost(.end, log: log, name: "perf332", signpostID: spid)
        let s = deltas.sorted()
        let worst = s.last ?? 0, p95 = s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * 0.95))]
        let first = deltas.prefix(3).map { String(format: "%.0f", $0) }.joined(separator: ",")
        let line = String(format: "[perf332] %@ frames=%d worst=%.1fms p95=%.1fms >25ms=%d >34ms=%d first=[%@]",
                          label, deltas.count, worst, p95, deltas.filter { $0 > 25 }.count, deltas.filter { $0 > 34 }.count, first)
        NSLog("%@", line); PerfMeter.report.append(line)
    }
    @objc private func tick(_ k: CADisplayLink) {
        if last > 0 { deltas.append((k.timestamp - last) * 1000) }
        last = k.timestamp
    }
    static func write() {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("perf332.txt")
        try? report.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        NSLog("%@", "[perf332] DONE → \(url.path)")
    }
}

/// Reusable clear shell sections, in the same millimetres as the booklet.
/// Local depth runs from front to back on both faces, so the seam turns the
/// corner at exactly half the actual case thickness.
enum CaseEdgeStyle {
    static let horizontal = Image(uiImage: rail(horizontal: true)).resizable()
    static let side = Image(uiImage: rail(horizontal: false)).resizable()

    private static func rail(horizontal: Bool) -> UIImage {
        let depth = JewelCase.caseDepth
        let length = horizontal ? JewelCase.caseWidth : JewelCase.caseHeight
        let size = horizontal ? CGSize(width: length, height: depth) : CGSize(width: depth, height: length)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 5
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let c = renderer.cgContext
            if horizontal { c.concatenate(CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)) }
            // The wall only carries reflections. The plate, tray and CD behind
            // it move independently when the case turns towards the viewer.
            c.setFillColor(JewelCase.plasticTintUI.withAlphaComponent(0.10).cgColor)
            c.fill(CGRect(x: 0, y: 0, width: depth, height: length))
            JewelCaseArt.shade(c, [(0, 1, 0.90), (0.065, 1, 0.29), (0.15, 0, 0.32),
                                   (0.24, 1, 0.04), (0.46, 0, 0.16), (0.50, 1, 0.46),
                                   (0.56, 0, 0.29), (0.78, 1, 0.04), (0.88, 0.10, 0.34),
                                   (0.95, 1, 0.75), (1, 0, 0.47)],
                               from: .zero, to: CGPoint(x: depth, y: 0))
            JewelCaseArt.shade(c, [(0, 1, 0.54), (0.028, 0, 0.11), (0.21, 1, horizontal ? 0.26 : 0.12),
                                   (0.61, 1, 0.02), (0.96, 0, 0.20), (1, 1, 0.48)],
                               from: .zero, to: CGPoint(x: 0, y: length))
            // Moulded catches are recessed into the lid half, short of the seam.
            for y in [length * 0.17, length * 0.83] {
                let slot = CGRect(x: depth * 0.1, y: y - 2.5, width: depth * 0.35, height: 5)
                c.saveGState()
                UIBezierPath(roundedRect: slot, cornerRadius: 0.65).addClip()
                JewelCaseArt.shade(c, [(0, 0, 0.60), (0.17, 0.1, 0.20), (0.43, 1, 0.10),
                                       (0.72, 0.7, 0.22), (1, 1, 0.86)],
                                   from: CGPoint(x: 0, y: slot.minY), to: CGPoint(x: 0, y: slot.maxY))
                c.restoreGState()
            }
        }
    }
}

/// 319: a flight from the horizontal row keeps the row's pose at take-off and eases flat as it grows (the reverse on
/// close): the home resting pose (HomeCaseRestPose, three.js axes) times (1 − zoom progress), under the
/// row's camera (4.4 units away = 2.383 case widths for a front case at caseScale), applied to the flying case in its
/// own (unscaled) layout space, plus its two edges, so its thickness shrinks away with the turn. Driven by the same
/// animated zoom value as CoverFlight (Animatable) → same curve / timing; transforms only.
struct CaseFlightTilt: ViewModifier, Animatable {
    var progress: CGFloat
    /// 319 (3:25): the detail case rests in the row's pose too → from the row the pose is kept the whole flight (a = 1);
    /// from anywhere else (flat tiles, mini) it eases in with the zoom progress (a = p); closing runs p back
    let fromRow: Bool
    let base: CGFloat          // the flight body's booklet side (end width)
    /// 335: the row offset the tapped case was drawn at (mid-snap), eased out with the pose
    var offset: CGFloat = 0
    /// 332: 「放大时跳一下」 — the row case carries the phone-tilt parallax (up to ≈ 3.9°) when tapped; the
    /// flight started from the plain row pose, so on a device the case snapped by that much at take-off. Now the
    /// flight starts from the exact tapped pose (gyro captured at the tap) and eases it out with the tilt.
    var gyro: CGSize = .zero
    var animatableData: CGFloat { get { progress } set { progress = newValue } }

    static func tilt(_ a: CGFloat, center: CGPoint, camera: CGFloat, gyro: CGSize = .zero, offset: CGFloat = 0) -> CATransform3D {
        var m = CATransform3DMakeTranslation(-center.x, -center.y, 0)
        // 335: CaseRow.transform's per-case part (scale, turn, slide, depth) at offset · a, in this flight's units
        // (the camera is the row's 4.4 units → one row unit = camera / 4.4 here; the front case's scale is the flight's 1)
        let o = offset * a
        if o != 0 {
            let angle = Double(o) * 0.35, d = abs(o), u = camera / CaseRow.cameraDistance
            let s = d < 0.5 ? 1 : max(CaseRow.inactiveScale, 1 - d * (1 - CaseRow.inactiveScale) * 0.6)
            m = CATransform3DConcat(m, CATransform3DMakeScale(s, s, s))
            m = CATransform3DConcat(m, CATransform3DMakeRotation(CGFloat(-angle), 0, 1, 0))
            m = CATransform3DConcat(m, CATransform3DMakeTranslation(CGFloat(sin(angle)) * CaseRow.rowGap * 2.4 * u, 0,
                                                                    (CaseRow.depth - CGFloat(cos(angle)) * CaseRow.depth) * u))
        }
        m = CATransform3DConcat(m, CATransform3DMakeRotation(CGFloat(CaseRow.galleryRotY * .pi / 180) * a, 0, 1, 0))
        m = CATransform3DConcat(m, CATransform3DMakeRotation(CGFloat(-CaseRow.galleryRotX * .pi / 180) * a, 1, 0, 0))
        // 332: the row's gyro turn at the tap (same order as CaseRow.transform), eased out with the pose
        if gyro != .zero {
            m = CATransform3DConcat(m, CATransform3DMakeRotation(gyro.height * .pi / 180 * a, 0, 1, 0))
            m = CATransform3DConcat(m, CATransform3DMakeRotation(-gyro.width * .pi / 180 * a, 1, 0, 0))
        }
        var p = CATransform3DIdentity; p.m34 = -1 / camera
        m = CATransform3DConcat(m, p)
        return CATransform3DConcat(m, CATransform3DMakeTranslation(center.x, center.y, 0))
    }

    /// 320: the detail case is flat again → from the row the pose eases out with the zoom (1 → 0), elsewhere none
    static func amount(progress: CGFloat, fromRow: Bool) -> CGFloat { fromRow ? 1 - min(1, max(0, progress)) : 0 }

    func body(content: Content) -> some View {
        let _ = HandoffProbe.noteFlight(progress: progress, gyro: gyro, fromRow: fromRow, offset: offset)   // 335 (probe only)
        return tilted(content, a: Self.amount(progress: progress, fromRow: fromRow))
    }

    /// 320: one structure for every amount (no if/else → the flying case is never rebuilt at take-off / landing), and
    /// the face (chrome + cover + band) is flattened into ONE layer (compositingGroup) that gets the pose once, so
    /// nothing inside can drift from anything else. The edge strips sit beside it (not inside it) with the same pose
    /// times their own placement — 319 put them inside the posed view, so they got the pose twice and came apart
    /// ('碎一下'). At amount 0 the pose is the identity and the strips are edge-on (invisible).
    private func tilted(_ content: Content, a: CGFloat) -> some View {
        let k = base / JewelCase.bookletSize
        let W = JewelCase.caseWidth * k, H = JewelCase.caseHeight * k, depth = JewelCase.caseDepth * k
        let x0 = -JewelCase.bookletLeft * k, y0 = -(JewelCase.caseHeight - JewelCase.bookletSize) / 2 * k
        let center = CGPoint(x: x0 + W / 2, y: y0 + H / 2)
        let camera = JewelCase.detailCamera(caseWidth: W)
        let T = Self.tilt(a, center: center, camera: camera, gyro: gyro, offset: offset)
        let right = CATransform3DConcat(CATransform3DMakeRotation(.pi / 2, 0, 1, 0), CATransform3DMakeTranslation(x0 + W, y0, 0))
        let bottom = CATransform3DConcat(CATransform3DMakeRotation(-.pi / 2, 1, 0, 0), CATransform3DMakeTranslation(x0, y0 + H, 0))
        let band = SheenBand.strengths(rotation: SheenBand.rotation([
            (CGFloat(-Double(offset * a) * 0.35), 0, 1, 0),   // 335: the row's own turn (0 unless tapped mid-snap)
            (CGFloat(CaseRow.galleryRotY * .pi / 180) * a, 0, 1, 0), (CGFloat(-CaseRow.galleryRotX * .pi / 180) * a, 1, 0, 0),
            (gyro.height * .pi / 180 * a, 0, 1, 0), (-gyro.width * .pi / 180 * a, 1, 0, 0)]),
            camera: Double(camera), halfHeight: Double(H / 2))
        let g = SheenBand.gradient(band, peak: JewelCase.caseSheen)
        return ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                CaseEdgeStyle.side.frame(width: depth, height: H).padding(1).drawingGroup().padding(-1)
                    .projectionEffect(ProjectionTransform(CATransform3DConcat(right, T)))
                CaseEdgeStyle.horizontal.frame(width: W, height: depth).padding(1).drawingGroup().padding(-1)
                    .projectionEffect(ProjectionTransform(CATransform3DConcat(bottom, T)))
            }
            .frame(width: 0, height: 0, alignment: .topLeading)
            // 326: 「黑边」 — under the camera's perspective a side strip is still a few pt wide when the case is flat
            // (it reaches towards the viewer), so it stayed visible as a dark sliver right / bottom until the hard cut at
            // a ≈ 0 / the hand-off to the flat detail. It now fades with the pose over the flight's last third.
            .opacity(Double(min(1, max(0, a / 0.35))))
            content
                .overlay(alignment: .topLeading) {
                    Rectangle().fill(g ?? LinearGradient(colors: [.clear], startPoint: .top, endPoint: .bottom))
                        .frame(width: W, height: H).padding(1).drawingGroup().padding(-1)   // 334: filtered posed edge
                        .offset(x: x0, y: y0).allowsHitTesting(false)
                }
                .compositingGroup()
                .projectionEffect(ProjectionTransform(T))
        }
    }
}

/// 320: a 1024 px white square with a 3 px transparent border, used as the booklet cover's mask — a mask is an image
/// layer, so under a 3D pose its edge is filtered (≈ 1–2 device px of feather) instead of stair-stepping like the
/// artwork layer's own hard edge. Built once.
enum FeatherMask {
    static let image: UIImage = {
        let n: CGFloat = 1024, b: CGFloat = 3
        let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: n, height: n), format: f).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(x: b, y: b, width: n - 2 * b, height: n - 2 * b))
        }
    }()
    static var view: some View { Image(uiImage: image).resizable().interpolation(.high) }
}


// MARK: - 340: mini-bar sheet close — bar copy above the native sheet

/// Passthrough window above the app window (a native sheet is above every view inside the app window).
@MainActor
enum SheetBarWindow {
    private static var window: UIWindow?

    static func show<V: View>(_ content: V) {
        hide()
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        let w = UIWindow(windowScene: scene)
        w.windowLevel = .normal + 1
        let host = UIHostingController(rootView: content)
        host.view.backgroundColor = .clear
        w.rootViewController = host
        w.backgroundColor = .clear
        w.isUserInteractionEnabled = false   // touches go to the app window underneath
        w.isHidden = false
        window = w
    }

    static func hide() {
        window?.isHidden = true
        window = nil
    }
}

/// 377 diagnostic build: observes existing views/recognizers. Never installs a recognizer,
/// changes a delegate, dispatches touches, scrolls programmatically, or changes hit testing.
private struct CascadeTouchProbe: UIViewRepresentable {
    let zm: LibraryZoomModel
    func makeCoordinator() -> Coordinator { Coordinator(zm: zm) }
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        context.coordinator.start(view)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) { coordinator.stop() }

    @MainActor final class Coordinator: NSObject {
        let zm: LibraryZoomModel
        weak var marker: UIView?
        weak var scroll: UIScrollView?
        var timer: Timer?
        var last = ""
        var lastTime = 0.0
        var announced = false
        init(zm: LibraryZoomModel) { self.zm = zm }
        func start(_ view: UIView) {
            guard ZoomLog.enabled else { return }
            marker = view
            let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.sample() }
            }
            self.timer = timer
            // Keep observing while UIKit runs its touch-tracking run-loop mode.
            RunLoop.main.add(timer, forMode: .common)
        }
        func stop() {
            timer?.invalidate(); timer = nil
            scroll?.panGestureRecognizer.removeTarget(self, action: #selector(panChanged(_:)))
        }
        func chain(_ view: UIView?) -> String {
            var names: [String] = []
            var v = view
            while let current = v, names.count < 14 {
                names.append(String(describing: type(of: current)))
                v = current.superview
            }
            return names.joined(separator: ">")
        }
        func allViews(_ root: UIView) -> [UIView] {
            [root] + root.subviews.flatMap { allViews($0) }
        }
        func describe(_ s: UIScrollView) -> String {
            let p = s.panGestureRecognizer
            let inset = s.adjustedContentInset
            let range = max(0, s.contentSize.height - s.bounds.height + inset.top + inset.bottom)
            return "\(type(of: s)) enabled=\(s.isScrollEnabled) panEnabled=\(p.isEnabled) pan=\(p.state.rawValue) touches=\(p.numberOfTouches) offset=\(s.contentOffset) content=\(s.contentSize) bounds=\(s.bounds.size) insets=\(inset) range=\(range) tracking=\(s.isTracking) dragging=\(s.isDragging)"
        }
        @objc func panChanged(_ pan: UIPanGestureRecognizer) {
            guard zm.tab == .favorites, !zm.inlineSearch, !zm.presented, let s = scroll else { return }
            if pan.state == .changed, CACurrentMediaTime() - lastTime < 0.15 { return }
            lastTime = CACurrentMediaTime()
            ZoomLog.log("SCROLL377 pan-event \(describe(s)) translation=\(pan.translation(in: s)) velocity=\(pan.velocity(in: s))")
        }
        func sample() {
            guard zm.tab == .favorites, !zm.inlineSearch, !zm.presented,
                  let marker, let window = marker.window else { announced = false; return }
            var ancestor: UIView? = marker
            while let v = ancestor, !(v is UIScrollView) { ancestor = v.superview }
            let found = ancestor as? UIScrollView
            if scroll !== found {
                scroll?.panGestureRecognizer.removeTarget(self, action: #selector(panChanged(_:)))
                scroll = found
                scroll?.panGestureRecognizer.addTarget(self, action: #selector(panChanged(_:)))
                announced = false
            }
            let views = allViews(window)
            if !announced {
                announced = true
                ZoomLog.log("SCROLL377 mounted build=377 markerChain=\(chain(marker))")
                for s in views.compactMap({ $0 as? UIScrollView }) {
                    ZoomLog.log("SCROLL377 scroll-tree own=\(s === scroll) frame=\(s.convert(s.bounds, to: window)) \(describe(s)) chain=\(chain(s))")
                }
                let rect = scroll.map { $0.convert($0.bounds, to: window) } ?? window.bounds
                for fraction: CGFloat in [0.25, 0.5, 0.75] {
                    let point = CGPoint(x: rect.midX, y: rect.minY + rect.height * fraction)
                    ZoomLog.log("SCROLL377 hit point=\(point) chain=\(chain(window.hitTest(point, with: nil)))")
                }
            }
            let active = views.flatMap { v in
                (v.gestureRecognizers ?? []).filter { $0.state == .began || $0.state == .changed || $0.numberOfTouches > 0 }.map {
                    "\(type(of: $0)) state=\($0.state.rawValue) touches=\($0.numberOfTouches) host=\(type(of: v)) frame=\(v.convert(v.bounds, to: window))"
                }
            }.joined(separator: " | ")
            let snapshot = "own={\(scroll.map(describe) ?? "not-found")} active={\(active)}"
            if snapshot != last {
                last = snapshot
                ZoomLog.log("SCROLL377 sample \(snapshot)")
            }
        }
    }
}


/// One fixed header for both pages. UISearchBar owns actual text input and
/// keyboard behavior; the explicitly requested centered expansion and tab blur
/// are application-managed transitions, not a claimed native navigation morph.
private struct NativeSearchChrome: UIViewControllerRepresentable {
    @ObservedObject var zm: LibraryZoomModel
    let sideTools: Bool
    @Environment(\.alignsSearchWithStatus) private var alignsSearchWithStatus
    func makeUIViewController(context: Context) -> NativeSearchHeaderController {
        NativeSearchHeaderController(zm: zm)
    }
    func updateUIViewController(_ vc: NativeSearchHeaderController, context: Context) {
        vc.usesSideTools = sideTools
        vc.alignsSearchWithStatus = alignsSearchWithStatus
        vc.sync()
    }
}

/// Keep the explicit keyboard request until the mounted input is visible and
/// ready. Layout/opening callbacks resume it without creating a new request.
@MainActor
private final class HeaderSearchBar: UISearchBar {
    private var keyboardRequested = false
    private var focusing = false
    func requestKeyboard() {
        keyboardRequested = true
        focusInputIfAttached()
    }
    func resumeKeyboardRequest() {
        focusInputIfAttached()
    }
    func cancelKeyboardRequest() {
        keyboardRequested = false
        searchTextField.resignFirstResponder()
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        focusInputIfAttached()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        // UISearchBar normally adds toolbar/search-row insets. This is an
        // explicitly sized 44pt header slot, not a second navigation row.
        let field = searchTextField
        if let container = field.superview {
            container.clipsToBounds = false
            let rect = container.convert(bounds, from: self)
            if field.frame != rect { field.frame = rect }
        }
        focusInputIfAttached()
    }
    private func focusInputIfAttached() {
        guard keyboardRequested, !focusing else { return }
        let field = searchTextField
        guard window != nil, field.window != nil else {
            ZoomLog.log("SEARCH381 focus-await-attachment bar=\(window != nil) input=\(field.window != nil)")
            return
        }
        guard window?.isKeyWindow == true, field.bounds.width > 0, field.bounds.height > 0 else { return }
        var ancestor: UIView? = field
        while let view = ancestor {
            guard !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { return }
            ancestor = view.superview
        }
        focusing = true
        let accepted = field.isFirstResponder || field.becomeFirstResponder()
        focusing = false
        if field.isFirstResponder { keyboardRequested = false }
        ZoomLog.log("SEARCH381 input-focus accepted=\(accepted) firstResponder=\(field.isFirstResponder) keyWindow=\(window?.isKeyWindow == true)")
    }
}

/// Blur the original tab pixels and fade the SAME composited surface. A
/// material backdrop adds its own tint and is not a Gaussian blur of this view.
@MainActor
private final class HeaderTabVisualState: ObservableObject {
    @Published var radius: CGFloat = 0
    @Published var opacity: Double = 1
}

private struct HeaderNativeTabs: UIViewRepresentable {
    let tabs: TopTabHost
    func makeUIView(context: Context) -> TopTabHost { tabs }
    func updateUIView(_ uiView: TopTabHost, context: Context) {}
}

private struct HeaderTabSurface: View {
    let tabs: TopTabHost
    @ObservedObject var visual: HeaderTabVisualState
    var body: some View {
        HeaderNativeTabs(tabs: tabs)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .compositingGroup()
            .blur(radius: visual.radius, opaque: false)
            .opacity(visual.opacity)
    }
}

// BEGIN HEADER SEARCH TRANSITION STATE (also exercised by the macOS callback-sequence test)
/// Desired state and generation, independent of UIKit/SwiftUI completion timing.
struct HeaderSearchTransition {
    enum Phase { case closed, blurring, expanding, expanded, collapsing, restoring, covered }
    enum Action: Equatable { case none, blurTabs, expand, collapse, restoreTabs, settleOpen, settleClosed, cover }
    private(set) var desired = false
    private(set) var covered = false
    private(set) var generation = 0
    private(set) var phase: Phase = .closed
    private var tabsReady = false

    mutating func request(open: Bool, covered: Bool) -> Action {
        guard open != desired || covered != self.covered else { return .none }
        let wasCovered = self.covered
        desired = open
        self.covered = covered
        generation += 1
        tabsReady = false
        if covered { phase = .covered; return .cover }
        // 420: uncovering a still-open search (user closed a detail they opened
        // from results) must restore the search UI, not go through blurTabs,
        // which would request the keyboard again.
        if wasCovered, open {
            phase = .expanded
            return .settleOpen
        }
        if open { phase = .blurring; return .blurTabs }
        if wasCovered { phase = .restoring; return .restoreTabs }
        phase = .collapsing
        return .collapse
    }
    private func accepts(_ token: Int, openNow: Bool, coveredNow: Bool) -> Bool {
        token == generation && desired == openNow && covered == coveredNow
    }
    mutating func tabsHidden(_ token: Int, openNow: Bool, coveredNow: Bool) -> Action {
        guard accepts(token, openNow: openNow, coveredNow: coveredNow), phase == .blurring else { return .none }
        phase = .expanding
        return .expand
    }
    mutating func motionEnded(_ token: Int, opening: Bool, completed: Bool, openNow: Bool, coveredNow: Bool) -> Action {
        guard accepts(token, openNow: openNow, coveredNow: coveredNow) else { return .none }
        if opening && phase == .expanding {
            // An interrupted current-generation motion must converge, not silently abandon its terminal state.
            guard completed else { return .expand }
            phase = .expanded
            return .settleOpen
        }
        if !opening && phase == .collapsing {
            guard completed else { return .collapse }
            if tabsReady { phase = .closed; return .settleClosed }
            phase = .restoring
            return .restoreTabs
        }
        return .none
    }
    mutating func tabsRestored(_ token: Int, openNow: Bool, coveredNow: Bool) -> Action {
        guard accepts(token, openNow: openNow, coveredNow: coveredNow) else { return .none }
        if phase == .collapsing { tabsReady = true; return .none }
        guard phase == .restoring else { return .none }
        phase = .closed
        return .settleClosed
    }
}
// END HEADER SEARCH TRANSITION STATE

@MainActor
private final class HeaderChromeHitView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let target = super.hitTest(point, with: event)
        // The full-width transparent host must pass through the uncovered sort
        // button. Its tabs, settings and expanded search field keep native input.
        return target === self ? nil : target
    }
}

@MainActor
private final class NativeSearchHeaderController: UIViewController, UISearchBarDelegate, UITabBarDelegate {
    let zm: LibraryZoomModel
    var usesSideTools = false
    var alignsSearchWithStatus = false {
        didSet {
            if oldValue != alignsSearchWithStatus { viewIfLoaded?.setNeedsLayout() }
        }
    }
    private let searchHost = UIView()
    private let searchGlass = UIVisualEffectView(effect: nil)
    private let searchBar = HeaderSearchBar()
    /// Own clear control, laid out against the visible capsule (searchHost / searchGlass),
    /// not the system search field's inset clear button.
    private let fieldClear = UIButton(type: .custom)
    private let fieldClearGlyph = UIImageView()
    private let fieldClearSpacer = UIView()
    private let settings = UIButton(type: .system)
    private let tabs = TopTabHost(naturalWidth: TopTabHost.naturalWidth(for: [L("首页"), L("收藏")]))
    private let tabVisual = HeaderTabVisualState()
    private lazy var tabSurface = UIHostingController(rootView: HeaderTabSurface(tabs: tabs, visual: tabVisual))
    private var presentation = HeaderSearchTransition()
    private var searchAnimator: UIViewPropertyAnimator?
    private var searchContentAnimator: UIViewPropertyAnimator?
    /// 454: pop-in of the 关注/收藏 capsule when search closes.
    private var tabPopAnimator: UIViewPropertyAnimator?
    private var scheduled = false
    private var lastBounds: CGRect = .zero
    private var tabMotionToken = 0
    /// Invalidates an in-flight settings↔close glyph fade if the target flips mid-way.
    private var symbolFadeGeneration = 0
    /// Each leg of the sequential fade (out, then in). Same duration both directions.
    /// 411: 407 used 0.2s + 0.2s (~0.4s until close appeared). 411 shortened to
    /// 0.1s + 0.1s; still felt slow (t1475). 415: 0.05s + 0.05s, still no overlap.
    private static let symbolFadeDuration: TimeInterval = 0.05
    /// 422: X-out then gear-in when closing search, started with the collapse, not after the 0.32s spring.
    private static let symbolCloseSwapDuration: TimeInterval = 0.08
    /// Tab blur/fade still runs, but expand and the keyboard start on the tap
    /// turn so the keyboard rises immediately with the search bar.
    private static let tabBlurDuration: TimeInterval = 0.24
    /// Restore finishes with tab deblur before the search capsule has fully cleared.
    private static let tabPopDuration: TimeInterval = 0.12
    private static let tabPopDamping: CGFloat = 0.82
    private var tabsAreSolid: Bool { tabVisual.opacity > 0.2 }
    private var compactSearch: CGAffineTransform {
        // TopTabHost explicitly centers the entire fitted native platter in its bounds.
        // Convert that measured center to the host's parent, excluding the separate X.
        let target = tabs.convert(CGPoint(x: tabs.bounds.midX, y: tabs.bounds.midY), to: view)
        return CGAffineTransform(a: 0.18, b: 0, c: 0, d: 0.4,
                                 tx: target.x - searchHost.center.x, ty: target.y - searchHost.center.y)
    }
    init(zm: LibraryZoomModel) {
        self.zm = zm
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() { view = HeaderChromeHitView() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.clipsToBounds = false
        tabs.bar.items = [L("首页"), L("收藏")].enumerated().map {
            let item = UITabBarItem(title: $0.element, image: nil, tag: $0.offset)
            item.setTitleTextAttributes([.font: TopTabHost.titleFont], for: .normal)
            item.setTitleTextAttributes([.font: TopTabHost.titleFont], for: .selected)
            return item
        }
        tabs.bar.tintColor = .label
        tabs.bar.delegate = self
        tabs.backgroundColor = .clear
        tabs.isOpaque = false
        addChild(tabSurface)
        tabSurface.view.backgroundColor = .clear
        tabSurface.view.isOpaque = false
        tabSurface.view.clipsToBounds = false
        if #available(iOS 16.4, *) { tabSurface.safeAreaRegions = [] }
        view.addSubview(tabSurface.view)
        tabSurface.didMove(toParent: self)

        // Search is a sibling ABOVE the original tabs, never another safe-area row.
        // Keep the real system input attached even while its visual host is faded.
        searchHost.backgroundColor = .clear
        searchHost.isOpaque = false
        searchHost.clipsToBounds = false
        searchHost.alpha = 0
        searchHost.isUserInteractionEnabled = false
        view.addSubview(searchHost)
        if #available(iOS 26.0, *) {
            let glass = UIGlassEffect(style: .regular)
            glass.isInteractive = true
            searchGlass.effect = glass
        } else { searchGlass.effect = UIBlurEffect(style: .systemUltraThinMaterial) }
        searchGlass.isUserInteractionEnabled = false
        searchGlass.backgroundColor = .clear
        searchGlass.isOpaque = false
        searchGlass.clipsToBounds = true
        if #available(iOS 26.0, *) {
            // Tell the glass renderer its actual shape; a CALayer crop alone
            // does not configure Liquid Glass's backdrop corner geometry.
            searchGlass.cornerConfiguration = .capsule()
        } else { searchGlass.layer.cornerRadius = DS.barButtonSize / 2 }
        searchHost.addSubview(searchGlass)
        searchBar.delegate = self
        searchBar.placeholder = L("搜索音乐")
        searchBar.searchBarStyle = .minimal
        searchBar.backgroundColor = .clear
        searchBar.isOpaque = false
        searchBar.backgroundImage = UIImage()
        // The single glass view behind the real system field owns its fill.
        // Do not let an editing-state search background introduce a second cap.
        for state: UIControl.State in [.normal, .highlighted, .selected, .focused] {
            searchBar.setSearchFieldBackgroundImage(UIImage(), for: state)
        }
        searchBar.searchTextField.backgroundColor = .clear
        searchBar.searchTextField.tintColor = .label
        searchBar.autocorrectionType = .no
        searchBar.autocapitalizationType = .none
        searchBar.returnKeyType = .search
        searchBar.showsCancelButton = false
        searchBar.clipsToBounds = false
        // 436: 4pt left; 441: another 2pt, 6pt from the original inset.
        searchBar.setPositionAdjustment(UIOffset(horizontal: -6, vertical: 0), for: .search)
        searchBar.searchTextField.clearButtonMode = .never
        searchHost.addSubview(searchBar)
        let clearSymbol = UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)
        fieldClearGlyph.image = UIImage(systemName: "xmark.circle.fill", withConfiguration: clearSymbol)
        fieldClearGlyph.tintColor = .label
        fieldClearGlyph.contentMode = .scaleAspectFit
        fieldClearGlyph.isUserInteractionEnabled = false
        fieldClear.accessibilityLabel = L("清除文字")
        fieldClear.addTarget(self, action: #selector(clearFieldText), for: .touchUpInside)
        fieldClear.addSubview(fieldClearGlyph)
        fieldClear.isHidden = true
        searchHost.addSubview(fieldClear)
        fieldClearSpacer.isUserInteractionEnabled = false
        searchBar.searchTextField.rightView = fieldClearSpacer
        searchBar.searchTextField.rightViewMode = .never

        if #available(iOS 26.0, *) { settings.configuration = .glass() }
        settings.tintColor = .label
        settings.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: DS.barButtonGlyph, weight: .medium, scale: .large), forImageIn: .normal)
        settings.addTarget(self, action: #selector(settingsTapped), for: .touchUpInside)
        view.addSubview(settings)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillShow(_:)), name: UIResponder.keyboardWillShowNotification, object: nil)
        sync()
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        sync()
        searchBar.resumeKeyboardRequest()
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let h = DS.barButtonSize
        let w = 150 * TopTabHost.naturalWidth(for: [L("首页"), L("收藏")]) / 247
        tabSurface.view.frame = CGRect(x: (view.bounds.width - w) / 2, y: DS.homeTabTopInset, width: w, height: h)
        // Keep the tabs stationary. The field and X expand into the space beside the status bubble.
        let gap = alignsSearchWithStatus ? DS.innerSearchGap : 10
        let inset = alignsSearchWithStatus ? DS.innerStatusWidth + gap : DS.contentInset
        let shift = alignsSearchWithStatus ? DS.innerStatusCenterY - DS.innerStatusTopInset - h / 2 : 0
        settings.frame = CGRect(x: view.bounds.width - inset - h, y: DS.homeTabTopInset + shift, width: h, height: h)
        let field = CGRect(x: inset, y: settings.frame.minY,
                           width: max(0, settings.frame.minX - gap - inset), height: h)
        // Bounds + center remain valid while the application scale animation runs.
        if searchHost.bounds.size != field.size { searchHost.bounds = CGRect(origin: .zero, size: field.size) }
        searchHost.center = CGPoint(x: field.midX, y: field.midY)
        searchGlass.frame = searchHost.bounds
        searchBar.frame = searchHost.bounds
        layoutFieldClear()
        if lastBounds != view.bounds { lastBounds = view.bounds; log("layout") }
    }
    func sync() {
        guard isViewLoaded else { return }
        // Keep the field's close button beside the input, even on a vertical edge.
        settings.isHidden = usesSideTools && !zm.inlineSearch
        let selected = zm.tab == .favorites ? 1 : 0
        if tabs.bar.selectedItem?.tag != selected { tabs.bar.selectedItem = tabs.bar.items?[selected] }
        if searchBar.text != zm.searchQuery { searchBar.text = zm.searchQuery }
        updateFieldClear()
        // 418: do not force the X during collapse/restore — its fade runs with the search bar.
        if presentation.phase != .collapsing && presentation.phase != .restoring {
            let showClose = zm.inlineSearch
                || presentation.phase == .blurring
                || presentation.phase == .expanding
                || presentation.phase == .expanded
            setCloseSymbol(showClose)
        }
        // 426: the search-result sheet covers the still-visible chrome; only drop the keyboard.
        if zm.inlineSearch && zm.sheetEntry && (zm.presented || zm.closing) {
            searchBar.cancelKeyboardRequest()
        }
        guard !scheduled else { return }
        scheduled = true
        // Leave SwiftUI's update pass; no timed focus retry or animation wait.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.applyPresentation()
        }
    }
    private func setCloseSymbol(_ close: Bool) {
        let image = close ? "xmark" : "gearshape"
        guard settings.accessibilityIdentifier != image else { return }
        let replacing = settings.accessibilityIdentifier != nil && view.window != nil
        settings.accessibilityIdentifier = image
        settings.accessibilityLabel = close ? L("关闭搜索") : L("设置")
        let newImage = UIImage(systemName: image)
        // 407: fade the outgoing glyph fully to 0, then fade the incoming glyph in.
        // The previous implicit layer fade was a cross-dissolve and the two icons overlapped.
        // Glyph only; glass chrome, bounce, and other control icons stay as they are.
        symbolFadeGeneration += 1
        let token = symbolFadeGeneration
        let fade = close ? Self.symbolFadeDuration : Self.symbolCloseSwapDuration
        if replacing, !UIAccessibility.isReduceMotionEnabled, let glyph = settingsGlyphView() {
            glyph.layer.removeAnimation(forKey: "settingsCloseFade")
            // 418: if the X already faded with the collapsing search bar, only fade the gear in.
            if !close, glyph.alpha < 0.02 {
                applySettingsSymbol(newImage, visible: false)
                let incoming = settingsGlyphView()
                UIView.animate(withDuration: fade, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]) {
                    incoming?.alpha = 1
                }
                return
            }
            UIView.animate(withDuration: fade, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]) {
                glyph.alpha = 0
            } completion: { [weak self] finished in
                guard let self, self.symbolFadeGeneration == token else { return }
                self.applySettingsSymbol(newImage, visible: false)
                guard finished, !UIAccessibility.isReduceMotionEnabled else {
                    self.settingsGlyphView()?.alpha = 1
                    return
                }
                let incoming = self.settingsGlyphView()
                UIView.animate(withDuration: fade, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]) {
                    incoming?.alpha = 1
                }
            }
        } else {
            applySettingsSymbol(newImage, visible: true)
        }
    }
    private func applySettingsSymbol(_ image: UIImage?, visible: Bool) {
        UIView.performWithoutAnimation {
            settings.setImage(image, for: .normal)
            settingsGlyphView()?.alpha = visible ? 1 : 0
        }
    }
    /// The visible symbol layer on the glass settings button (not the chrome).
    private func settingsGlyphView() -> UIView? {
        if let imageView = settings.imageView { return imageView }
        func firstImage(_ view: UIView) -> UIImageView? {
            if let imageView = view as? UIImageView { return imageView }
            return view.subviews.lazy.compactMap(firstImage).first
        }
        return firstImage(settings)
    }
    private var detailCoversSearch: Bool {
        // 426: a search-result bottom sheet slides over a still-visible search
        // bar and piles. Do not hide or shrink the chrome underneath.
        if zm.inlineSearch && zm.sheetEntry { return false }
        return zm.presented || zm.closing
    }

    private func applyPresentation() {
        guard view.window != nil else { return }
        let action = presentation.request(open: zm.inlineSearch, covered: detailCoversSearch)
        guard action != .none else {
            // Idempotent settled-state repair, never a shortcut around an in-flight fade.
            if presentation.phase == .closed { settleClosed() }
            return
        }
        interruptSearchMotion()
        view.layoutIfNeeded()
        perform(action, token: presentation.generation)
        log("requested=\(presentation.desired) generation=\(presentation.generation) phase=\(presentation.phase)")
    }

    /// One owned animator. Freeze its actually displayed pose before a new request,
    /// then stop without firing its obsolete completion. Native input/glass children stay intact.
    private func interruptSearchMotion() {
        if let animator = searchAnimator {
            let layer = searchHost.layer.presentation()
            let transform = layer?.affineTransform() ?? searchHost.transform
            let alpha = layer.map { CGFloat($0.opacity) } ?? searchHost.alpha
            let closeTransform = settings.layer.presentation()?.affineTransform() ?? settings.transform
            searchAnimator = nil
            animator.stopAnimation(true)
            UIView.performWithoutAnimation {
                searchHost.transform = transform
                searchHost.alpha = alpha
                settings.transform = closeTransform
            }
        }
        if let animator = tabPopAnimator {
            let transform = tabSurface.view.layer.presentation()?.affineTransform() ?? tabSurface.view.transform
            let alpha = tabSurface.view.layer.presentation().map { CGFloat($0.opacity) } ?? tabSurface.view.alpha
            tabPopAnimator = nil
            animator.stopAnimation(true)
            UIView.performWithoutAnimation {
                tabSurface.view.transform = transform
                tabSurface.view.alpha = alpha
            }
        }
        if let animator = searchContentAnimator {
            let alpha = searchBar.layer.presentation().map { CGFloat($0.opacity) } ?? searchBar.alpha
            searchContentAnimator = nil
            animator.stopAnimation(true)
            UIView.performWithoutAnimation { searchBar.alpha = alpha }
        }
    }

    private func restoreTabs(token: Int) {
        // Keep the returning capsule above the shrinking search shell.
        view.bringSubviewToFront(tabSurface.view)
        view.bringSubviewToFront(settings)
        animateTabVisual(hidden: false) { [weak self] in
            guard let self else { return }
            let next = self.presentation.tabsRestored(token, openNow: self.zm.inlineSearch, coveredNow: self.detailCoversSearch)
            self.perform(next, token: token)
        }
    }

    /// Drive tab blur/fade with a cancellable token so a newer open/close does
    /// not leave an older SwiftUI completion mutating the current generation.
    /// The hosting view is faded with UIKit (reliable from this controller) and
    /// then fully hidden so translucent search glass cannot sample leftover tab
    /// glyphs. SwiftUI `withAnimation` on `tabVisual` alone can drop the terminal
    /// opacity=0 when expand starts on the same turn.
    private func animateTabVisual(hidden: Bool, completion: @escaping () -> Void) {
        tabMotionToken += 1
        let motion = tabMotionToken
        if let pop = tabPopAnimator {
            tabPopAnimator = nil
            pop.stopAnimation(true)
        }
        if hidden {
            tabSurface.view.isHidden = false
        } else {
            tabSurface.view.isHidden = false
            let appearing = tabSurface.view.alpha < 0.05 || tabVisual.opacity < 0.05
            tabSurface.view.alpha = tabSurface.view.alpha == 0 ? 0 : tabSurface.view.alpha
            // The capsule finishes its quick pop while the search shell is still shrinking.
            if appearing, !UIAccessibility.isReduceMotionEnabled {
                UIView.performWithoutAnimation {
                    self.tabSurface.view.transform = CGAffineTransform(scaleX: 0.68, y: 0.68)
                }
            }
        }
        withAnimation(.easeInOut(duration: Self.tabBlurDuration), completionCriteria: .logicallyComplete) {
            tabVisual.radius = hidden ? 10 : 0
            tabVisual.opacity = hidden ? 0 : 1
        } completion: { }
        let finish: (Bool) -> Void = { [weak self] _ in
            guard let self, self.tabMotionToken == motion else { return }
            self.tabPopAnimator = nil
            if hidden {
                self.finishHidingTabs()
            } else {
                self.tabSurface.view.isHidden = false
                self.tabSurface.view.alpha = 1
                self.tabSurface.view.transform = .identity
                self.tabVisual.opacity = 1
                self.tabVisual.radius = 0
            }
            completion()
        }
        if hidden || UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: Self.tabBlurDuration, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState], animations: { [weak self] in
                self?.tabSurface.view.alpha = hidden ? 0 : 1
                if hidden { self?.tabSurface.view.transform = .identity }
            }, completion: finish)
        } else {
            let animator = UIViewPropertyAnimator(duration: Self.tabPopDuration, dampingRatio: Self.tabPopDamping)
            animator.addAnimations { [weak self] in
                self?.tabSurface.view.alpha = 1
                self?.tabSurface.view.transform = .identity
            }
            animator.addCompletion { position in
                finish(position == .end)
            }
            tabPopAnimator = animator
            animator.startAnimation()
        }
    }

    /// Terminal hide: opacity, blur, and the hosting view must all be fully gone
    /// so 「关注 / 收藏」 cannot show through the search capsule glass.
    private func finishHidingTabs() {
        tabVisual.opacity = 0
        tabVisual.radius = 10
        tabSurface.view.alpha = 0
        tabSurface.view.transform = .identity
        tabSurface.view.isHidden = true
    }

    /// Interrupted reverse can leave a mid-size, mid-alpha search over still-solid
    /// tabs. Hide that leftover until expand is allowed; do not snap tabs.
    private func hideSearchIfTabsStillSolid() {
        if tabsAreSolid && searchHost.alpha > 0.05 {
            UIView.performWithoutAnimation {
                searchHost.alpha = 0
                searchHost.transform = compactSearch
                searchBar.alpha = 0
            }
        } else if searchHost.alpha == 0 {
            searchHost.transform = compactSearch
        }
    }

    private func perform(_ action: HeaderSearchTransition.Action, token: Int) {
        switch action {
        case .none: break
        case .blurTabs:
            setCloseSymbol(true)
            // Opening again: the search shell must cover the tabs restored after the last close.
            view.bringSubviewToFront(searchHost)
            view.bringSubviewToFront(settings)
            tabs.isUserInteractionEnabled = false
            searchHost.isUserInteractionEnabled = true
            searchBar.layoutIfNeeded()
            hideSearchIfTabsStillSolid()
            // Request the keyboard and start the search expand on this turn, together
            // with the tab blur. Waiting for the 0.24s tab fade before becomeFirstResponder
            // made the keyboard sit still after the tap and only then start rising.
            searchBar.requestKeyboard()
            let expand = presentation.tabsHidden(token, openNow: zm.inlineSearch, coveredNow: detailCoversSearch)
            perform(expand, token: token)
            animateTabVisual(hidden: true) { }
        case .expand: animateSearch(opening: true, token: token)
        case .collapse:
            searchBar.cancelKeyboardRequest()
            searchHost.isUserInteractionEnabled = false
            // 422: start X-out then gear-in with the collapse, not after the 0.32s spring ends.
            setCloseSymbol(false)
            animateSearch(opening: false, token: token)
            // Start after animateSearch's interruption pass so both motions can finish.
            restoreTabs(token: token)
        case .restoreTabs:
            searchHost.isUserInteractionEnabled = false
            restoreTabs(token: token)
        case .settleOpen:
            view.bringSubviewToFront(searchHost)
            view.bringSubviewToFront(settings)
            UIView.performWithoutAnimation {
                searchHost.transform = .identity
                searchHost.alpha = 1
                searchBar.alpha = 1
                settings.transform = .identity
            }
            searchHost.isUserInteractionEnabled = true
            // Finish an opening request rejected while the shell was hidden.
            // Detail handoff cancels it, so returning from detail stays unfocused.
            searchBar.resumeKeyboardRequest()
            // Expand can finish while the 0.24s tab fade is still in flight, or
            // after a dropped SwiftUI opacity update. Force the terminal hide
            // so leftover tab glyphs cannot remain under the glass.
            finishHidingTabs()
            log("expanded generation=\(token)")
        case .settleClosed: settleClosed(); log("closed generation=\(token)")
        case .cover:
            // A detail handoff cancels chrome only; existing query/results remain alive.
            searchBar.cancelKeyboardRequest()
            searchHost.isUserInteractionEnabled = false
            UIView.performWithoutAnimation {
                searchHost.alpha = 0
                searchHost.transform = compactSearch
                settings.transform = .identity
            }
            log("detail-handoff generation=\(token)")
        }
    }

    private func animateSearch(opening: Bool, token: Int) {
        interruptSearchMotion()
        if opening { searchBar.requestKeyboard() }
        // 398: the close button springs with the search shell on the same
        // animator (same duration and damping). Open bounce is slightly
        // smaller than 393's 0.62. Keyboard is still requested on this turn.
        if opening, settings.transform == .identity {
            UIView.performWithoutAnimation {
                settings.transform = CGAffineTransform(scaleX: 0.55, y: 0.55)
            }
        }
        let animator = UIViewPropertyAnimator(duration: opening ? 0.36 : 0.32, dampingRatio: opening ? 0.68 : 0.86)
        animator.addAnimations { [weak self] in
            guard let self else { return }
            self.searchHost.transform = opening ? .identity : self.compactSearch
            self.searchHost.alpha = opening ? 1 : 0 // Shell fades throughout shrink, not at its endpoint.
            self.settings.transform = .identity
        }
        // Native text and magnifier disappear first; this child alpha does not alter focus/seek/layout.
        let contentAnimator = UIViewPropertyAnimator(duration: opening ? 0.12 : 0.08, curve: .easeOut) { [weak self] in
            self?.searchBar.alpha = opening ? 1 : 0
        }
        contentAnimator.addCompletion { [weak self, weak contentAnimator] _ in
            guard let self, let contentAnimator, self.searchContentAnimator === contentAnimator else { return }
            self.searchContentAnimator = nil
        }
        searchContentAnimator = contentAnimator
        contentAnimator.startAnimation()
        animator.addCompletion { [weak self, weak animator] position in
            guard let self, let animator, self.searchAnimator === animator else { return }
            self.searchAnimator = nil
            let next = self.presentation.motionEnded(token, opening: opening, completed: position == .end,
                                                       openNow: self.zm.inlineSearch, coveredNow: self.detailCoversSearch)
            self.log("motion-ended opening=\(opening) completed=\(position == .end) generation=\(token) next=\(next)")
            self.perform(next, token: token)
        }
        searchAnimator = animator
        animator.startAnimation()
        // The animation's model values now expose the input. Try immediately;
        // settleOpen retries only if UIKit could not accept focus on this turn.
        if opening { searchBar.resumeKeyboardRequest() }
    }

    private func settleClosed() {
        searchBar.cancelKeyboardRequest()
        UIView.performWithoutAnimation {
            searchHost.alpha = 0
            searchHost.transform = compactSearch
            settings.transform = .identity
            tabSurface.view.isHidden = false
            tabSurface.view.alpha = 1
            tabSurface.view.transform = .identity
            tabVisual.opacity = 1
            tabVisual.radius = 0
        }
        searchHost.isUserInteractionEnabled = false
        tabs.isUserInteractionEnabled = true
        setCloseSymbol(false)
    }
    @objc private func settingsTapped() {
        if zm.inlineSearch || presentation.phase != .closed {
            zm.searchQuery = ""; zm.searchSubmitted = ""; zm.searchBackdrop = false; zm.inlineSearch = false
        } else { zm.showSettings = true }
    }
    func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) {
        guard !zm.inlineSearch else { return }
        zm.tab = item.tag == 1 ? .favorites : .library
    }
    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        if zm.searchQuery != searchText { zm.searchQuery = searchText }
        if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { zm.searchSubmitted = "" }
        updateFieldClear()
    }
    @objc private func clearFieldText() {
        searchBar.text = ""
        if zm.searchQuery != "" { zm.searchQuery = "" }
        zm.searchSubmitted = ""
        // Keep searchBackdrop so the result-page blur stays while search is still open.
        updateFieldClear()
        searchBar.requestKeyboard()
    }
    /// Pin the visible xmark.circle.fill so its right inset from the capsule
    /// equals its top inset. Hit area can be larger; the glyph itself is equal-inset.
    private func updateFieldClear() {
        let show = !(searchBar.text ?? "").isEmpty
        fieldClear.isHidden = !show
        searchBar.searchTextField.rightViewMode = show ? .always : .never
        layoutFieldClear()
    }
    private func layoutFieldClear() {
        let capsule = searchHost.bounds
        guard capsule.height > 0, capsule.width > 0 else { return }
        fieldClearGlyph.sizeToFit()
        var glyph = fieldClearGlyph.bounds.size
        if glyph.width < 8 || glyph.height < 8 { glyph = CGSize(width: 18, height: 18) }
        let inset = ((capsule.height - glyph.height) / 2).rounded()
        let icon = CGRect(
            x: (capsule.width - inset - glyph.width).rounded(),
            y: inset,
            width: glyph.width,
            height: glyph.height
        )
        let hit = CGRect(x: icon.minX - 10, y: 0, width: icon.width + 10 + inset, height: capsule.height)
            .intersection(capsule)
        fieldClear.frame = hit
        fieldClearGlyph.frame = fieldClear.convert(icon, from: searchHost)
        let spacerW = max(8, (capsule.maxX - icon.minX + 4).rounded())
        if abs(fieldClearSpacer.bounds.width - spacerW) >= 0.5 {
            fieldClearSpacer.bounds = CGRect(origin: .zero, size: CGSize(width: spacerW, height: 1))
            searchBar.searchTextField.rightView = fieldClearSpacer
        }
    }
    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        let term = (searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        zm.submitSearch(term)
        if !term.isEmpty { zm.searchBackdrop = true }
        self.searchBar.cancelKeyboardRequest()
    }
    func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) { log("editing-began") }
    func searchBarTextDidEndEditing(_ searchBar: UISearchBar) { log("editing-ended") }
    @objc private func keyboardWillShow(_ notification: Notification) {
        guard presentation.desired, !presentation.covered, searchBar.searchTextField.isFirstResponder else { return }
        let frame = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue ?? .zero
        log("keyboard-will-show frame=\(frame)")
    }
    private func log(_ event: @autoclosure () -> String) {
        guard ZoomLog.enabled else { return }
        let input = searchBar.searchTextField
        let field = input.window == nil ? CGRect.zero : input.convert(input.bounds, to: view)
        ZoomLog.log("SEARCH384 \(event()) inline=\(zm.inlineSearch) tab=\(zm.tab) header=\(view.convert(view.bounds, to: nil)) search=\(field) settings=\(settings.frame) tabs=\(tabSurface.view.frame) tabBlurRadius=\(tabVisual.radius) tabOpacity=\(tabVisual.opacity) attached=\(input.window != nil) firstResponder=\(input.isFirstResponder) alpha=\(searchHost.alpha)")
    }
}
