import SwiftUI
import UIKit
import os
import CoreImage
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

/// One window-sized layout for the full duration of a native detail presentation.
struct DetailSheetViewport: Equatable {
    let size: CGSize
    let topInset: CGFloat
    let bottomInset: CGFloat
}

/// Keep the safe-area expansion stationary; only its child follows the finger.
struct DetailSheetContainer<Content: View>: View {
    let viewport: DetailSheetViewport?
    let offset: CGFloat
    @ViewBuilder var content: () -> Content

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
            content()
                .frame(width: viewport?.size.width, height: viewport?.size.height, alignment: .top)
                .offset(y: offset)
        }
        .frame(width: viewport?.size.width, height: viewport?.size.height, alignment: .top)
        .ignoresSafeArea()
    }
}

/// 上报被点击封面在 "library" 坐标空间中的 frame，作为 zoom 转场起点。
struct CoverFrameKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue()) { $1 }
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

private struct HomeLibraryConnectingLabel: View {
    let count: Int
    @State private var shown = 0
    @State private var climbTask: Task<Void, Never>?

    var body: some View {
        Text(copy)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .onAppear { climb(to: count) }
            .onChange(of: count) { _, n in climb(to: n) }
            .onDisappear { climbTask?.cancel() }
    }

    private var copy: String {
        if shown <= 0 { return L("正在连接你的专辑") }
        if shown == 1 { return L("已连接 1 张专辑") }
        return String(format: L("已连接 %lld 张专辑"), Int64(shown))
    }

    private func climb(to target: Int) {
        climbTask?.cancel()
        if target <= shown {
            shown = max(0, target)
            return
        }
        climbTask = Task { @MainActor in
            while !Task.isCancelled, shown < target {
                let remaining = target - shown
                let step = max(1, remaining / 10)
                shown = min(target, shown + step)
                try? await Task.sleep(nanoseconds: 28_000_000)
            }
            if !Task.isCancelled { shown = target }
        }
    }
}

struct LibraryView: View {

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase   // 298
    @EnvironmentObject private var music: AppleMusicStore
    @AppStorage("vinyl.homeAlbumSort") private var homeAlbumSortRaw = HomeAlbumSort.addedDate.rawValue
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
        var items: [MusicCollection]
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
            let sort: HomeAlbumSort
            let revision: Int
            let language: String
            let followedArtistNames: [String: String]
            let onlyFollowed: Bool
        }

        private var key: Key?
        private var cachedItems = [MusicCollection]()
        private var artistNamesByCollection = [String: String]()

        func items(source: [MusicCollection], sort: HomeAlbumSort,
                   revision: Int, language: String = AppLanguage.resolved,
                   followedArtistNames: [String: String] = [:],
                   artistOwnership: [String: Set<String>] = [:],
                   onlyFollowed: Bool = false) -> [MusicCollection] {
            let nextKey = Key(sort: sort, revision: revision, language: language,
                              followedArtistNames: followedArtistNames, onlyFollowed: onlyFollowed)
            guard key != nextKey else { return cachedItems }
            let aliases = SearchSoloAlbums.artistAliases(in: source, query: "",
                preferredChinese: language.hasPrefix("zh"), followedArtistNames: followedArtistNames,
                artistIDsByCollection: artistOwnership)
            artistNamesByCollection = [:]
            let scoped = HomeFollowFilter.scoped(source, onlyFollowed: onlyFollowed,
                followedArtistNames: followedArtistNames, artistOwnership: artistOwnership)
            cachedItems = ordered(scoped, by: sort, aliases: aliases)
            key = nextKey
            return cachedItems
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

        private func ordered(_ source: [MusicCollection], by sort: HomeAlbumSort,
                             aliases: [String: String]) -> [MusicCollection] {
            // Transliteration runs once per item/revision, not once per sort comparison.
            let entries = source.map { item in
                let artist = localizedArtist(item.artist, aliases: aliases)
                artistNamesByCollection[item.id] = artist
                return (item: item, title: HomeAlphabeticalKey(item.title), artist: HomeAlphabeticalKey(artist))
            }
            return entries.sorted { left, right in
                switch sort {
                case .addedDate:
                    let added = newestDateOrder(left.item.libraryAddedDate ?? LibraryView.currentConnectionMonth,
                                                right.item.libraryAddedDate ?? LibraryView.currentConnectionMonth)
                    if added != .orderedSame { return added == .orderedAscending }
                    let release = newestDateOrder(left.item.releaseDate, right.item.releaseDate)
                    if release != .orderedSame { return release == .orderedAscending }
                case .year:
                    let release = newestDateOrder(left.item.releaseDate, right.item.releaseDate)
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
    /// 306: home grid grouped by artist (top-left button); false = the mixed grid
    // 310: home is always the mixed grid (release date, newest first, pins on top) — the saved grouped flag is ignored
    private let groupByArtist = false
    /// 313: home presentation — 315: the 3-per-row jewel-case grid (default) or the crate (top-left button, persisted)
    /// 319: home is always the horizontal case row (the grid ⇄ row toggle and its stored key are gone)
    /// 313 → 315 (every entry): the detail's jewel case keeps its lid closed until the user taps it (or presses play / a track)
    private var crateHold: Bool { zm.crateDetail && !zm.crateLidWanted }
    @State private var showingSearch = false
    @State private var showingSettings = false
    @State private var homeSortMenuScale: CGFloat = 1
    private static let searchCloseButtonStartScale: CGFloat = 0.55
    private static let searchCloseButtonPop = Animation.spring(response: 0.32, dampingFraction: 0.86)
    /// t125u：转场状态放在共享模型里 —— Tab 里的实例画首页，ContentView 叠在 TabView 之上的实例画详情层
    @EnvironmentObject private var zm: LibraryZoomModel
    var overlayMode = false
    /// After the first frame: CaseRow is the home surface, but building it during scene-create trips the 10s watchdog (0x8BADF00D) and leaves a blank launch screen.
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
    private var blurRadius: CGFloat { get { zm.blurRadius } nonmutating set { zm.blurRadius = newValue } }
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
    private static let recordingRequestedArg = ProcessInfo.processInfo.arguments.contains("--record-demo")
    private static let debugMiniOfficialArg = ProcessInfo.processInfo.arguments.contains("--debug-mini-cycle")
        && ProcessInfo.processInfo.arguments.contains("--debug-mini-official")
    private var recordingRequested: Bool { Self.recordingRequestedArg }

    // 网格几何：4 列、列间距 / 行间距 16pt、左右 DS.contentInset（21pt）
    private let columns = Array(repeating: GridItem(.flexible(), spacing: DS.coverGap), count: DS.gridColumns)
    @State private var artworkPrefetcher = GridArtworkPrefetcher()
    /// 首页长按「播放」：先让该格封面消失，完成后再把封面换回去并开始播放
    @State private var menuCoverSwapID: String? = nil
    @State private var menuCoverHidden = false
    @State private var menuCoverSwapToken = 0
    /// t1122u (337): the overlay's top safe-area inset (measured by a background reader, see detailLayer's host)
    @State private var pageTopInset: CGFloat = 0
    /// 339 (t1143u): the overlay's bottom inset (home indicator), fixed padding for the mini-bar sheet
    @State private var pageBottomInset: CGFloat = 0
    /// 342: a mini-bar open is waiting (≤ 0.5s) for the preloaded tracks / backdrop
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
                        .modifier(DetailPullGeometryProbe(label: "nativeHost"))
                        .presentationBackground(.clear)
                        .interactiveDismissDisabled(true)
                }
                .background(GeometryReader { g in
                    Color.clear
                        .onAppear { pageTopInset = g.safeAreaInsets.top; pageBottomInset = g.safeAreaInsets.bottom }
                        .onChange(of: g.safeAreaInsets.top) { _, t in pageTopInset = t }
                        .onChange(of: g.safeAreaInsets.bottom) { _, b in pageBottomInset = b }
                })
                .onPreferenceChange(SleeveFrameKey.self) { sleeveFrame = $0 }
                // 342 (user t1159u): keep the mini bar's album detail data warm (launch + every now-playing change)
                .task(id: "\(miniAlbum?.id ?? "-")|\(music.collections.count)") { preloadMiniAlbum() }
                // t612u: the album shown is the one playing → pause tucks the disc into the sleeve (existing retract
                // spring), resume slides it out again (existing pull spring). Not during open / close, a flip or lyrics.
                .onChange(of: music.isPlaying) { _, playing in discFollowsPlayback(playing) }
                .onChange(of: presented) { _, open in
                    if !open {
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
                    guard ph == .active else { return }
                    music.refreshPlaybackState()
                    followAutoAdvance("foreground")
                }
                // t223u：在详情里点了某首歌 / 播放键 → 这张专辑才成为「正在播放」的专辑（mini player 打开 / 封面来源随之更新）
                .onChange(of: music.currentSongID) { _, _ in
                    guard presented, let c = selectedCollection, let songs = collectionSongs,
                          songs.contains(where: { music.isCurrent($0) }) else { return }
                    nowPlayingCollection = c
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
                                await music.play(song, in: list, fromCatalog: fromCatalog)
                                PinLog.write("play returned \(song.title)")
                                // t477u: its album becomes the first home tile and the now-playing album
                                if let c = await music.pinAlbumToFront(of: song, fromCatalog: fromCatalog) {
                                    nowPlayingCollection = c
                                }
                            }
                        }
                    )
                    .environmentObject(music)
                }
                // t502u: freeze home order while a detail is open / closing (released after the close lands)
                .onChange(of: presented) { _, open in
                    if !open {
                        zm.crateDetail = false; zm.rowEntry = false; zm.caseEntry = false; zm.crateLidWanted = false; zm.sheetEntry = false; zm.searchSheetPresent = false; zm.sheetDrag = 0; zm.slideChrome = false; zm.cratePreviewEntry = false; zm.crateOpenQuad = nil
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
                            await music.play(song, in: list, fromCatalog: fromCatalog)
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
                          let c = suggestedCollection, c.id == requestID else { return }
                    let songs = (try? await c.songs()) ?? []
                    guard !Task.isCancelled, miniSuggestionRequestID == requestID else { return }
                    suggestID = c.id; suggestSongs = songs
                }
                // t729u: `--stress-open` (simulator diagnostics): open / close many demo tiles, some rapid, and log per open
                // how many frames the zoom actually drew (FlightCounter)
                .task {
                    OpenHaptic.prepare()   // 308
                    _ = JewelCaseArt.underLarge; _ = JewelCaseArt.overLarge   // 317: the flight's case chrome drawn at launch, never on the first tap
                    // 319: the detail case's layers and the CD's chrome too (they were drawn on the first landing), and the
                    // booklet grain (built off the main thread)
                    PaperGrain.prewarm()
                    await Task.yield()
                    _ = JewelCaseArt.detailBody; await Task.yield()
                    _ = JewelCaseArt.detailTabs; await Task.yield()
                    _ = JewelCaseArt.detailLid; await Task.yield()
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
                                                                            album: s.albumTitle, duration: s.duration)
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
                        let q = LyricsQuery(title: s.title, artist: s.artistName, album: s.albumTitle, duration: s.duration)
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
                }
        }
    }

    private var homeBody: some View {
        GeometryReader { _ in
            ZStack(alignment: .topLeading) {
                Group {
                    if homeItems.isEmpty && !homeHoldsDemoWhileLoading {
                        Color.white
                    } else {
                        HomeCrateAurora()
                    }
                }
                    .ignoresSafeArea()
                    .opacity(zm.tab == .library ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: zm.tab)
                if zm.homeCratePreview {
                    HomeCrateAlbumBackdrop(collection: suggestedCollection, paused: homeBackdropPaused)
                        .opacity(zm.tab == .library ? 1 : 0)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: zm.tab)
                }
                homeContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // t85u: while searching, keep the results sheet opaque. Dimming this
                    // whole layer (0.28) punched through to 收藏 sitting under LibraryView.
                    .opacity(zm.inlineSearch ? 1 : Double(1 - 0.72 * gridDim))

            }
            // Keep the home palette local; no window-level colour-scheme override.
            .task {
                // Yield so scene-create can commit (launch screen dismisses) before the case row is built.
                // Stay well inside CaseRow.introWindow (3s) so the existing launch intro still runs.
                await Task.yield()
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { caseRowReady = true }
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
            .onChange(of: music.authorization) { _, _ in resetHomeCratePresentation() }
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

    private var homeContent: some View {
        libraryScroller
    }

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
                LinearGradient(colors: [Color(hex: 0xFAF8F6), Color(hex: 0xF1EEEB), Color(hex: 0xF7F3F0)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                GeometryReader { geometry in
                    ForEach(Array(lights.enumerated()), id: \.offset) { _, light in
                        RadialGradient(colors: [light.color.opacity(light.opacity), .clear],
                                       center: .center, startRadius: 0, endRadius: light.radius)
                            .frame(width: light.radius * 2, height: light.radius * 2)
                            .position(x: geometry.size.width * light.x, y: geometry.size.height * light.y)
                            .blur(radius: 34)
                    }
                }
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
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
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


    /// 左右上角：一个圆形玻璃底 + 一个 SF Symbol，全部由系统按钮样式绘制
    /// t539u: search swaps into the header slot in place (same row, same height); the grid stays visible and tappable
    private var header: some View {
        // UIKit owns search expansion, keyboard focus, and presentation. This
        // fixed-height host never changes the page's safe-area reservation.
        ZStack(alignment: .leading) {
            if zm.tab == .library {
                homeAlbumSortMenu
                    .scaleEffect(homeSortMenuScale)
                    .padding(.leading, DS.contentInset)
                    .opacity(zm.inlineSearch ? 0 : 1)
                    .allowsHitTesting(!zm.inlineSearch && !presented)
            }
            NativeSearchChrome(zm: zm)
                .modifier(HomeTopChromeHide(out: zm.homeKeep ? 0 : zm.barOut))
                .zIndex(1)
        }
            .frame(height: DS.barButtonSize + 6)
            .onChange(of: zm.inlineSearch) { _, active in
                guard zm.tab == .library, !presented else {
                    homeSortMenuScale = 1
                    return
                }
                if active {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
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
        GlassCircleMenu(systemImage: "line.3.horizontal.decrease",
                        accessibilityText: L("排序")) {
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
        }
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

    /// t543u: shared top bar (left logo, center 首页 / 收藏 switch, search + settings on the right)
    /// 343: + the light 「当前是演示专辑」 line under it on 首页 while the demo albums are shown
    private var standardHeader: some View {
        AppTopBar()
    }

    private static let appName: String = {
        let n = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        return (n?.isEmpty == false) ? n! : "Vinyl"
    }()

    /// Both bars belong to the scroll view, so the system can soften both edges.
    @ViewBuilder
    private var libraryScroller: some View {
        if #available(iOS 26.0, *) {
            crateOrGrid   // 315: grid by default, the crate via the top-left button
                // The larger bar owns the whole press area; retain the CD viewport.
                .padding(.bottom, (zm.tab == .library && !music.demoLibraryEnabled && !homeHoldsDemoWhileLoading) ? -2 * HomeTimelineLayout.contentOffset : 0)
                // 原生 scroll edge effect：.soft = 渐进模糊，随内容接近边缘逐渐增强
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
                .safeAreaBar(edge: .top, spacing: 0) {
                    // Keep the exact 50pt content reservation. Render chrome in
                    // the sibling overlay below, outside the bar's edge-effect
                    // mask, so full-width native glass keeps its upper corners.
                    Color.clear.frame(height: DS.barButtonSize + 6)
                        .allowsHitTesting(false)
                }
                // safeAreaBar 会把 mini player 贴到底部安全区，并**自动把滚动边缘效果延伸到它**，
                // 所以不需要再手写 LinearGradient mask。
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    VStack(spacing: 10) {
                    // t293u：未授权 / 无订阅时的 Apple Music 卡片（t642u: 仅拒绝授权后出现）
                    AppleMusicCard()
                        .padding(.horizontal, DS.tabBarSideInset)
                        .opacity(zm.inlineSearch ? 0 : 1)
                        .allowsHitTesting(!zm.inlineSearch)
                    // t158u：没有真实正在播放的曲目时不显示假的 mini player
                    // 294 (t750u): one bottom row — mini player + a native glass search button at the bottom-right
                    VStack(spacing: 0) {
                    if zm.tab == .library, !music.demoLibraryEnabled, !homeHoldsDemoWhileLoading {
                        homeSortTimeline
                    }
                    demoBannerAboveMiniPlayer
                    HStack(alignment: .center, spacing: 10) {
                        if showMini {
                            MiniPlayer(open: openNowPlaying, suggestion: miniSuggestion,
                                       hideDisc: presented && !zm.sheetEntry && !zm.flyToTile,
                                       onDiscFrame: { if !zm.presented, zm.barOut == 0 { zm.miniDiscFrame = $0 } },   // 317: resting frame only
                                       onLabelFrame: { if !zm.presented, zm.barOut == 0 { zm.miniLabelFrame = $0 } },
                                       coverArtwork: miniCover.0, coverOfficial: miniCover.1,
                                       lockedTitle: zm.closeBarLockedTitle, lockedArtist: zm.closeBarLockedArtist,
                                       frozenContent: homeTimelineMiniContent,
                                       onNext: releaseHomeMiniPlaybackLocks)
                                // 299: no fade while searching (was t567u's opacity 0 on inlineSearch) — stays as is
                                .transition(.opacity)
                        } else {
                            Spacer(minLength: 0)
                        }
                        // 296: the search button is always in the row on 首页 and 收藏 (one shared bar) — never inserted /
                        // removed, so the mini player keeps its width (no stretch animation) when search opens or the tab
                        // changes. On 收藏 it switches to 首页 and opens the same inline search.
                        // 302: back to pre-296 — the button leaves while searching and the mini player stretches to the
                        // full width (InlineSearchBar.motion, below); reverses on close. Mini player itself never dims (299).
                        if music.authorized && !zm.inlineSearch {
                            GlassCircleButton(systemImage: "magnifyingglass", accessibilityText: L("搜索")) {
                                // 332 (user): on 收藏 search opens in place — the tab stays 收藏 (no switch to 首页)
                                // 296: ignore a rapid double tap (open → close toggling) within 0.45s
                                let now = CACurrentMediaTime()
                                guard now - zm.lastSearchTap > 0.45 else { return }
                                zm.lastSearchTap = now
                                ZoomLog.log("SEARCH tap (inline=\(zm.inlineSearch), tab=\(zm.tab))")
                                if zm.inlineSearch { closeInlineSearchFromBackground() }   // stays visible: tap again = close
                                else { zm.searchFocusTick &+= 1; zm.inlineSearch = true }
                            }
                            .transition(.opacity)
                        }
                    }
                    .padding(.horizontal, DS.tabBarSideInset)
                    .padding(.bottom, DS.miniPlayerBottomPadding)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { y in
                        if zm.barOut == 0, abs(zm.barRestMinY - y) > 0.5 { zm.barRestMinY = y }
                    }
                    // 393: hide the primary only while a stand-in covers a not-yet-resting bar,
                    // so 首页 and 收藏 收起 appear the same way as the 388 mini-bar close.
                    .opacity(shouldHidePrimaryMiniBar ? 0 : 1)
                    }
                    }
                    .animation(.spring(duration: 0.4, bounce: 0), value: music.authorization)   // t642u: card slides in on 不允许
                    .animation(.spring(duration: 0.4, bounce: 0), value: music.showingDemo)
                    .animation(.easeOut(duration: 0.35), value: music.demoBannerVisible)
                    // Isolate this implicit animation to the bar *content* (card fade,
                    // search-button removal, mini-player width). It must not retarget the
                    // favorites bottom material, which otherwise flickers or drops out.
                    .animation(InlineSearchBar.motion, value: zm.inlineSearch)   // t571u: same curve as the search field
                    .background {
                        // 531: the new crate home shows its album backdrop directly beneath the bar.
                        // Keep the material mounted across tabs so UIKit never
                        // creates an outgoing glass snapshot for its removal.
                        BottomGradientBlur()
                            .opacity((zm.tab != .library || !zm.homeCratePreview)
                                     && (zm.tab == .library || zm.tab == .favorites)
                                     && (showMini || music.authorized) ? 1 : 0)
                            .transaction { $0.animation = nil }
                    }
                    // t498u: the mini player is pushed away with the grid on open, and comes back on close
                    .modifier(BarPushAway(zm: zm))
                    .modifier(CrateChromeLight(active: zm.tab == .library && zm.homeCratePreview))
                    .allowsHitTesting(!homeHoldsDemoWhileLoading)
                }
                .overlay(alignment: .top) {
                    header
                        .modifier(CrateChromeLight(active: zm.tab == .library && zm.homeCratePreview))
                }
                // t499u: tab bar hide removed — it changed the bottom safe area mid-flight and broke push / close
        } else {
            // iOS 17–25 没有该 API：退回渐变遮罩（纯外观降级）。
            // 需要真模糊时接 VariableBlur / Variablur，见 README「底部渐变模糊」一节。
            VStack(spacing: 0) {
                header
                crateOrGrid   // 322: no grid on home
                    .mask(
                        LinearGradient(stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.86),
                            .init(color: .clear, location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                    )
                Group {
                AppleMusicCard().padding(.horizontal, DS.tabBarSideInset).padding(.bottom, 8)   // t634u
                demoBannerAboveMiniPlayer
                if showMini {
                    if zm.tab == .library, !music.demoLibraryEnabled, !homeHoldsDemoWhileLoading {
                        homeSortTimeline
                    }
                    MiniPlayer(open: openNowPlaying, suggestion: miniSuggestion,
                               hideDisc: presented && !zm.sheetEntry && !zm.flyToTile,
                               onDiscFrame: { if !zm.presented, zm.barOut == 0 { zm.miniDiscFrame = $0 } },   // 317: resting frame only
                               onLabelFrame: { if !zm.presented, zm.barOut == 0 { zm.miniLabelFrame = $0 } },
                               coverArtwork: miniCover.0, coverOfficial: miniCover.1,
                               lockedTitle: zm.closeBarLockedTitle, lockedArtist: zm.closeBarLockedArtist,
                               frozenContent: homeTimelineMiniContent,
                               onNext: releaseHomeMiniPlaybackLocks)
                        .padding(.horizontal, DS.tabBarSideInset)   // t634u (iOS < 26 path)
                        .padding(.bottom, 10)
                }
                }
                .allowsHitTesting(!homeHoldsDemoWhileLoading)
            }
        }
    }

    /// Demo connect bar is laid out inside the bottom safeAreaBar (8 pt above the mini player).
    /// An overflowing `.overlay` + `alignmentGuide` drew it on top but outside the bar's hit-test
    /// bounds, so taps fell through to HomeCrateStackView's full-rect `highPriorityGesture`, which
    /// treats a short press as `openCurrent()` (album / song details).
    @ViewBuilder
    private var demoBannerAboveMiniPlayer: some View {
        if !zm.inlineSearch, music.showingDemo, music.demoBannerVisible {
            DemoModeBanner()
                .padding(.horizontal, DS.tabBarSideInset)
                .padding(.bottom, 8)
        }
    }

    /// 313: the grid stays alive underneath (all its state / frames / paging untouched); the crate covers it
    @ViewBuilder private var crateOrGrid: some View {
        let crateItems = homeCrateFadingOut ? homeCrateFadingItems
            : homeItems
        let crateCoverSessionID = homeCrateFadingOut
            ? (homeCrateFadingSessionID ?? homeCrateCoverSessionID)
            : homeCrateCoverSessionID
        let crate = !crateItems.isEmpty && !DemoMode.enabled && canShowHomeCrate(crateItems)
        // 322: 「首页的旧网格闪一下」 — the old 3-per-row grid is no longer in the home tree at all (it sat under the case
        // row at opacity `crate ? 0 : 1`: whenever music.collections was empty for a moment — launch before the library
        // arrives, a library refresh / reload — `crate` went false and the grid drew; and the collections-arrival
        // animations faded its tiles out instead of cutting). Only the demo / simulator path (DemoMode) still builds it.
        Group {
            if DemoMode.enabled { gridScroll } else { homeHost }
        }
            .overlay {
                if crate && caseRowReady && (homeCrateSnapshotReady || homeCrateFadingOut) {
                    HomeCrateStackView(items: crateItems,
                                       itemsRevision: homeCrateDisplayedSnapshot?.key.revision ?? music.homeListRevision,
                                       coverSessionID: crateCoverSessionID,
                                       playbackSelection: cratePlaybackSelection,
                                       lastPlayedAlbum: music.lastPlayedAlbum,
                                       playbackFollow: $cratePlaybackFollow,
                                       browseRequest: homeTimelineBrowseRequest,
                                       timelineScrubbing: homeTimelineScrubbing,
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
                                       onOpen: { c, rect in openFromCrate(c, rect) })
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
                        .allowsHitTesting(zm.tab == .library && !zm.inlineSearch && !zm.presented
                                          && !homeCrateFadingOut && !homeSearchFollowRefresh.hidesCrate
                                          && !homeHoldsDemoWhileLoading)
                        .accessibilityHidden(zm.tab != .library || zm.inlineSearch || zm.presented
                                             || zm.showSettings || homeCrateFadingOut || homeSearchFollowRefresh.hidesCrate)
                        .transition(.opacity)
                }
            }
            .overlay {
                if zm.tab == .library, !zm.inlineSearch, !zm.presented, homeCrateShowsLoading {
                    VStack(spacing: 14) {
                        ProgressView()
                        HomeLibraryConnectingLabel(count: music.albums.count)
                    }
                    .accessibilityIdentifier("home-crate-loading")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .transition(.opacity)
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
            // (keyboard down, same InlineSearchBar.motion). Only over the grid: the search pill lives in the top bar and the
            // keyboard in its own window; gone as soon as a search is submitted (results own their taps).
            .overlay {
                if zm.inlineSearch && zm.searchSubmitted.isEmpty {   // 332: on 收藏 too (search no longer switches tabs)
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { closeInlineSearchFromBackground() }
                        .accessibilityHidden(true)
                }
            }
            .animation(.easeOut(duration: 0.2), value: zm.searchQuery.isEmpty)
    }

    /// 313: crate tap → the existing 搜索 / 收藏 entry (.openAt: zoom from that rect, close flies back to it); the
    /// grid's own open / close path is not used. Swiping in the detail pages through the same list.
    /// 493: crate taps share `openAsSheet`, which waits up to 0.5s when tracks
    /// or the backdrop are not ready. The wash already prefetches the focused
    /// backdrop; this warms tracks (and neighbours) the same way the mini bar
    /// is preloaded, so the sheet can present on the instant path.
    private func warmCrateAlbum(_ c: MusicCollection) {
        var window = [c]
        if let i = homeItems.firstIndex(where: { $0.id == c.id }) {
            if i > 0 { window.append(homeItems[i - 1]) }
            if i + 1 < homeItems.count { window.append(homeItems[i + 1]) }
        }
        TrackPrefetch.shared.prefetch(window)
        // The focused CD and its immediate neighbours are the only likely next opens.
        // Precompute their blurred palette while the user is browsing the crate.
        for item in window { AlbumColorBackdrop.prefetch(item) }
    }

    private func openFromCrate(_ c: MusicCollection, _ rect: CGRect) {
        guard !presented else { return }
        // 481: the new crate-dig preview opens detail as a native cover-vertical
        // sheet (same class as the mini bar / search results). Close slides down.
        // Do not zoom via the crate takeoff, shrink back, or promoteToSheetThenClose.
        // The existing home CaseRow still uses the zoom path below.
        if zm.homeCratePreview {
            ZoomLog.log("CRATE preview sheet \(c.title)")
            zm.fromFavorites = false
            zm.slideChrome = false
            zm.rowEntry = false
            zm.rowGyro = .zero
            zm.cratePreviewEntry = false
            zm.crateOpenQuad = nil
            zm.crateLidWanted = false
            zm.caseEntry = false
            zm.openFromMini = false
            zm.searchResultOpen = false
            zm.searchSheetPresent = false
            zm.extPushFrames = [:]
            zm.extPageList = homeItems
            openAsSheet(c, startPlayback: true)
            return
        }
        ZoomLog.log("CRATE open \(c.title) from \(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))x\(Int(rect.height))")
        zm.fromFavorites = false   // 392: 首页 crate is zoom-only; do not inherit a leftover 收藏 sheet open
        // 402: leftover mini / 收藏 sheet chrome must not turn this zoom into a sheet
        zm.sheetEntry = false
        zm.slideChrome = false
        zm.crateDetail = true
        zm.rowEntry = true   // 316: the whole case flies
        // 481: the new crate preview returns above; this zoom path is CaseRow only.
        zm.cratePreviewEntry = false
        zm.crateOpenQuad = nil
        zm.rowGyro = CaseRowGyro.current   // 332: take off from the exact tapped pose (335: incl. the landing kick)
        zm.crateLidWanted = false
        zm.extPushFrames = [:]
        zm.extPageList = homeItems
        zm.homeRequest = HomeRequest(kind: .openAt(c, rect))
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
        withAnimation(InlineSearchBar.motion) { zm.inlineSearch = false }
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
                } else if !groupByArtist {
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
            // 309: grouped mode → this grid is empty; no bottom pad so the first artist header starts at the first-row y (19)
            .padding(.bottom, groupByArtist && !music.collections.isEmpty ? 0 : 8)
            // t158u：真实封面 0.25s 淡入替换占位
            .animation(.easeOut(duration: 0.25), value: music.collections.isEmpty)
            // 306: grouped by artist — a section per artist (name + album count), its albums in the same grid. Tiles keep
            // their key (1000 + index in music.collections) and view id, so cellFrames / zoom origin / close target /
            // push-away work exactly as in the mixed grid.
            if groupByArtist && !music.collections.isEmpty {
                ForEach(Array(ArtistGrouping.groups(music.collections).enumerated()), id: \.element.name) { gi, g in
                    VStack(alignment: .leading, spacing: 0) {
                        // 308: one line「歌手名 · N 张专辑」— the name truncates, the count never does
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            Text(g.name)
                                .sideATextStyle(.subheadline)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Text(" · " + ArtistGrouping.countText(g.indices.count))
                                .sideATextStyle(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize()
                                .layoutPriority(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, DS.contentInset)
                        // 309: first header top = mixed-mode first-row top; later groups 12pt below the previous row
                        .padding(.top, gi == 0 ? 0 : 12)
                        .padding(.bottom, 6)
                        .opacity(zm.pushAnchor == nil ? 1 : zm.pushOpacity)   // fades with the pushed tiles
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isHeader)
                        LazyVGrid(columns: columns, spacing: DS.coverGap) {
                            ForEach(g.indices, id: \.self) { index in
                                musicCell(index, music.collections[index])
                                    .id(music.collections[index].id)
                                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                            }
                        }
                        .padding(.horizontal, DS.contentInset)
                    }
                }
            }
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
        // t573u: grid-wide blur removed — blurRadius has been 0 on open and close since t530u, so the filter on the whole
        // scroll view did nothing visible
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
            ?? (music.hasCurrentTrack ? music.currentTitle : (miniSuggestion?.title ?? music.demoMiniTitle))
    }
    private var miniBarArtist: String {
        homeTimelineMiniContent?.artist
            ?? (music.hasCurrentTrack ? music.currentArtistDisplay : (miniSuggestion?.artist ?? AlbumData.artist))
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
        return canShowHomeCrate(items) ? items : []
    }

    private func canShowHomeCrate(_ items: [MusicCollection]) -> Bool {
        music.authorized || ProcessInfo.processInfo.arguments.contains("--no-connect")
            || items.allSatisfy(DemoLibrary.isDemo)
    }

    private var homeIncomingItems: [MusicCollection] {
        return homeAlbumItemsCache.items(
            source: music.collections,
            sort: homeAlbumSort,
            revision: music.homeListRevision,
            followedArtistNames: music.followedArtists.reduce(into: [String: String]()) { $0[$1.id] = $1.name },
            artistOwnership: music.homeArtistOwnership,
            onlyFollowed: homeAlbumScope == .followed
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
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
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
            if homeCrateHasVisibleSnapshot {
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
        if homeCrateHasVisibleSnapshot || homeSearchFollowRefresh.pending {
            homeCratePendingSnapshot = snapshot
        } else {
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
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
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
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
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
        if var displayed = homeCrateDisplayedSnapshot {
            let retained = displayed.items.filter(include)
            if retained.count != displayed.items.count {
                displayed.items = retained
                homeCrateDisplayedSnapshot = displayed
                music.setHomePlaybackOrder(displayed.items)
            }
        }
        if var pending = homeCratePendingSnapshot {
            let retained = pending.items.filter(include)
            if retained.count != pending.items.count {
                pending.items = retained
                homeCratePendingSnapshot = pending
            }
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
        prioritizedHomeArtwork(homeItems).map(\.officialQuery)
    }

    private func initialHomeCrateArtwork(_ items: [MusicCollection]) -> [MusicCollection] {
        guard !items.isEmpty else { return [] }
        let focused = cratePlaybackSelection?.index(in: items)
            ?? music.lastPlayedAlbum?.index(in: items)
            ?? items.count / 2
        let size = gridFrame.width > 1 && gridFrame.height > 1 ? gridFrame.size : UIScreen.main.bounds.size
        return HomeCrateStackView.initialArtworkIndices(count: items.count, focusedIndex: focused, viewport: size)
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

    /// Detail routing waits for the rack, independently of the launch overlay.
    private var homeStartupReady: Bool {
        guard caseRowReady else { return false }
        if DemoMode.enabled { return true }
        guard !music.isConnecting else { return false }
        let skipsConnection = ProcessInfo.processInfo.arguments.contains("--no-connect")
        let items = preparedHomeItems
        if !items.isEmpty {
            // Revocation can be observed before the previous collections have
            // been cleared. Only bundled demo albums can show without consent.
            guard canShowHomeCrate(items) else { return false }
            return homeCrateSnapshotReady && homeCrateContentReady
        }
        guard !music.isLoading else { return false }
        if skipsConnection || music.showingDemo { return true }
        return music.authorization != .notDetermined && (!music.authorized || music.homeLoadedOnce)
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
    /// Pre-play mini-bar album: the focused home/关注 case, falling back to the first.
    private var suggestedCollection: MusicCollection? {
        // t1822u: no placeholder album during the hold; live crate + timeline appear together.
        guard !homeHoldsDemoWhileLoading else { return nil }
        let items = homeItems
        let focusedID = zm.homeCratePreview ? focusCrateID : focusHomeID
        if let id = focusedID, let c = items.first(where: { $0.id == id }) { return c }
        return items.first
    }
    private var miniSuggestedCollection: MusicCollection? {
        if homeTimelineMiniContent != nil { return homeTimelineMiniSnapshot?.collection }
        if let bookmark = resumablePlayback { return bookmark.context.collection }
        return suggestedCollection
    }
    private var resumablePlayback: PlaybackBookmark? {
        guard music.authorized, !music.hasCurrentTrack, !DemoMode.enabled, !DemoLibrary.shouldShow else { return nil }
        return music.rememberedPlayback
    }
    private var homeTimelineMiniContent: MiniPlayerContentSnapshot? {
        guard let content = homeTimelineMiniSnapshot?.content,
              content.playbackID == music.currentSongID?.rawValue else { return nil }
        return content
    }
    private func releaseHomeMiniPlaybackLocks() {
        homeTimelineMiniSnapshot = nil
        zm.closeBarLockedTitle = nil
        zm.closeBarLockedArtist = nil
    }
    /// Cancelling this task at press-begin also rejects an in-flight old album response.
    private var miniSuggestionRequestID: String? {
        guard homeTimelineMiniSnapshot == nil, !music.hasCurrentTrack, resumablePlayback == nil else { return nil }
        return suggestedCollection?.id
    }
    private func captureHomeTimelineMiniSnapshot() {
        // A new hold during the previous release's inertia must keep the same visible content.
        guard homeTimelineMiniSnapshot == nil else { return }
        let suggestion = !music.hasCurrentTrack && !DemoMode.enabled ? miniSuggestion : nil
        let cover = miniCover
        homeTimelineMiniSnapshot = HomeTimelineMiniSnapshot(
            collection: miniSuggestedCollection,
            content: MiniPlayerContentSnapshot(
                playbackID: music.currentSongID?.rawValue,
                title: miniBarTitle, artist: miniBarArtist,
                duration: music.hasCurrentTrack ? music.duration
                    : (suggestion?.duration ?? AppleMusicStore.demoDuration),
                coverName: music.demoCoverName,
                artwork: cover.0 ?? (music.hasCurrentTrack ? music.currentArtwork : suggestion?.artwork),
                official: cover.1, suggestion: suggestion))
    }
    private func releaseHomeTimelineMiniSnapshotIfSettled() {
        guard !homeTimelineScrubbing, !crateWashPaused else { return }
        homeTimelineMiniSnapshot = nil
    }
    /// 没播过任何歌：默认显示首页当前聚焦的专辑（封面 + 第一首歌名 + 艺人 · 时长，暂停态）；歌曲未读到前先显示专辑名 / 艺人
    private var miniSuggestion: MiniSuggestion? {
        if let content = homeTimelineMiniContent { return content.suggestion }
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
        let songs = suggestID == c.id ? suggestSongs : nil
        let first = songs?.first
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
                                      if list.isEmpty {
                                          if let cached = await TrackPrefetch.shared.restored(c) { list = cached }
                                          else {
                                              do { list = try await c.songs() }
                                              catch {
                                                  guard music.isCurrentPlaybackRequest(request), !MusicRequestFailure.isCancellation(error) else { return }
                                                  music.errorMessage = MusicRequestFailure.message(error)
                                                  return
                                              }
                                          }
                                      }
                                      guard music.isCurrentPlaybackRequest(request) else { return }
                                      let playable = list.filter { $0.playParameters != nil }
                                      guard !playable.isEmpty else {
                                          music.errorMessage = L("暂无可播放的歌曲")
                                          return
                                      }
                                      TrackPrefetch.shared.store(c, list)
                                      nowPlayingCollection = c; browseAutoplayID = nil   // t463u: explicit play
                                      accepted = await music.play(playable[min(i, playable.count - 1)], in: list, fromCatalog: c.isCatalog, collection: c, request: request)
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
        if let collection = items.first(where: { $0.id == focusedID }) { return collection }
        let initialIndex = cratePlaybackSelection?.index(in: items)
            ?? music.lastPlayedAlbum?.index(in: items)
            ?? items.count / 2
        return items[initialIndex]
    }

    private var homeSortTimelineVisible: Bool {
        // 未连接资料库时，演示模式不显示日期与底部横条。
        guard !music.demoLibraryEnabled else { return false }
        // t1822u: hide the date/letter rail until the live crate is on screen,
        // so it appears together with the albums when loading ends.
        guard !homeHoldsDemoWhileLoading else { return false }
        guard zm.tab == .library, !zm.inlineSearch, !homeCrateFilterTransition,
              !homeSearchFollowRefresh.hidesCrate else { return false }
        return !homeItems.isEmpty || homeCrateLoading || music.isLoading
            || music.isConnecting || music.isRefreshingFollowedHome
    }

    private var homeSortTimelineValue: String? {
        guard zm.tab == .library, !zm.inlineSearch else { return nil }
        guard let collection = homeSortTimelineCollection else { return "—" }
        let sort = homeCrateFadingOut ? homeCrateFadingSort : homeAlbumSort
        return homeSortTimelineCache.label(for: collection, sort: sort,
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
        let index = items.firstIndex(where: { $0.id == selectedID }) ?? 0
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

    private var homeSortTimeline: some View {
        let nodes = homeSortTimelineCache.nodes(
            for: homeSortTimelineItems,
            sort: homeCrateFadingOut ? homeCrateFadingSort : homeAlbumSort,
            revision: homeCrateDisplayedSnapshot?.key.revision ?? music.homeListRevision,
            artistName: { homeAlbumItemsCache.artistName(for: $0) })
        let focusedLabel = homeSortTimelineValue ?? "—"
        let selectedNode = nodes.firstIndex { $0.label == focusedLabel }
            ?? nodes.firstIndex { $0.label == String(focusedLabel.prefix(4)) }
            ?? 0
        return ZStack {
            HomeTimelineScrubber(nodes: nodes, selectedIndex: selectedNode,
                                 onSelect: { node in
                                     homeTimelinePreviewLabel = homeTimelineScrubbing ? node.label : nil
                                     homeTimelineBrowseRequest = CrateBrowseRequest(collectionID: node.collectionID)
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
            .accessibilityHidden(!homeSortTimelineVisible || homeTimelineReturn.hidden)
            .allowsHitTesting(homeSortTimelineVisible && !homeTimelineReturn.hidden && !presented && !homeCrateFadingOut)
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

    /// 屏幕锚点换算成网格自身坐标系的 UnitPoint
    private var gridAnchorUnit: UnitPoint {
        let a = FlightCurves.gridAnchor
        let screen = UIScreen.main.bounds.size
        guard gridFrame.width > 1, gridFrame.height > 1 else { return UnitPoint(x: a.x, y: a.y) }
        return UnitPoint(x: (a.x * screen.width - gridFrame.minX) / gridFrame.width,
                         y: (a.y * screen.height - gridFrame.minY) / gridFrame.height)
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
            nowPlayingCollection = c; browseAutoplayID = nil   // t463u: explicit play
            withAnimation(.easeIn(duration: fadeIn)) { menuCoverHidden = false }
            Task { await music.playCollection(c, shuffle: false, request: request) }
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
        collectionSongs = TrackPrefetch.shared.cached(collection)   // t330u
        open()
        prefetchNeighbours()
        Task {
            defer { if let request { music.releasePlaybackRequest(request) } }
            do {
                let cached = await TrackPrefetch.shared.restored(collection)
                let songs: [Song]
                if let cached {
                    songs = cached
                } else {
                    songs = try await collection.songs()
                    if collection.isCatalog || DemoLibrary.isDemo(collection) {
                        TrackPrefetch.shared.store(collection, songs)
                    }
                }
                guard selectedCollection?.id == collection.id else { return }
                collectionSongs = songs
                if cached == nil { upgradeToCatalogTracks(collection, shown: songs) }
                guard startPlayback, let request, music.isCurrentPlaybackRequest(request) else { return }
                // MusicKit queue setup / playback-state syncs are main-thread work.
                // The list is already published; only playback waits for landing.
                await waitForLanding()
                guard presented, !closing, selectedCollection?.id == collection.id,
                      music.isCurrentPlaybackRequest(request),
                      let first = songs.first(where: { $0.playParameters != nil }) else { return }
                nowPlayingCollection = collection; browseAutoplayID = nil   // t463u: explicit play
                zm.playbackStarting += 1; defer { zm.playbackStarting -= 1 }   // t738u
                let started = await music.play(first, in: songs, fromCatalog: collection.isCatalog, collection: collection, request: request)
                // Autoplay is a play request too: release the manual-open hold after the player accepts it.
                if started { expandDiscIfCurrent(collection) }
            } catch {
                if OpenLog.trace { NSLog("%@", "[open] TMPSONGSFAIL t=\(String(format: "%.3f", CACurrentMediaTime().truncatingRemainder(dividingBy: 1000)))") }
                guard selectedCollection?.id == collection.id else { return }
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
        // t222u：从 mini player 打开 → 封面从 mini 唱片位置放大，关闭时缩回 mini 唱片；格子保持可见、不滚动网格
        // 326 (user): the mini player opens the detail as a sheet sliding up from the bar — no cover flight
        let fromMini = false
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            zm.fromFavorites = false   // 392: mini-bar sheet is not a 收藏 shrink target
            zm.sheetEntry = true
            zm.sheetDrag = 0
            zm.openFromMini = fromMini
            zm.flyToTile = !fromMini
            if fromMini {
                zm.miniArtwork = zm.miniArtwork ?? zm.miniRenderedArtwork
                    ?? MiniArtworkSnapshot(coverName: music.demoCoverName, artwork: miniCover.0,
                                           official: miniCover.1, scale: displayScale)
                zm.miniAngle = zm.miniPhase.hold()
                zm.detailDiscAngle = 0
                zm.miniOwner = .flight
                if ProcessInfo.processInfo.arguments.contains("--debug-mini-cycle") {
                    renderMiniEndpoints()
                }
            }
        }
        if !music.hasCurrentTrack, !DemoMode.enabled, let c = miniSuggestedCollection {
            // t184u / 414：默认条目 → 打开当前聚焦的专辑（不自动开始播放）
            origin = fromMini ? zm.miniLabelFrame : (cellFrames[1000] ?? origin)
            targetKey = 1000
            openPreloaded(c)
            return
        }
        if music.hasCurrentTrack, let collection = nowPlayingCollection {
            let i = music.collections.firstIndex { $0.id == collection.id }
            origin = fromMini ? zm.miniLabelFrame : (i.flatMap { cellFrames[1000 + $0] } ?? origin)
            targetKey = i.map { 1000 + $0 }
            openPreloaded(collection)
        } else {
            let index = AlbumData.featuredIndex
            origin = fromMini ? zm.miniLabelFrame : (cellFrames[index] ?? origin)
            targetKey = index
            selectedIndex = index
            selectedCollection = nil
            collectionSongs = nil
            open()
        }
    }

    /// 342 (user t1159u): the mini bar's album — preloaded (tracks, backdrop / palette, artwork) whenever it changes and
    /// at launch, so the cover shows tabs + rows from its first frame
    private var miniAlbum: MusicCollection? {
        if music.hasCurrentTrack { return nowPlayingCollection }
        return DemoMode.enabled ? nil : miniSuggestedCollection
    }
    private func preloadMiniAlbum() {
        guard homeTimelineMiniSnapshot == nil else { return }
        guard let c = miniAlbum else { return }
        TrackPrefetch.shared.warm(c)
        AlbumColorBackdrop.prefetch(c, seed: zm.miniArtwork?.image)
        ZoomLog.log("PRELOAD mini album \(c.title) cached=\(TrackPrefetch.shared.cached(c) != nil)")
    }
    /// 342: open with the cached list; if the warm is still in flight, wait for it (≤ 0.5s) instead of empty-then-fill
    private func openPreloaded(_ c: MusicCollection) {
        openAsSheet(c, startPlayback: false)
    }

    /// 394: one present path for the mini-bar and 收藏 — native `.fullScreenCover`
    /// cover-vertical, tracks/backdrop warmed so the first sliding frame is complete.
    /// Do not add a second custom slide / zoom on top of this.
    private func openAsSheet(_ c: MusicCollection, startPlayback: Bool) {
        sheetOpenGeneration &+= 1
        let generation = sheetOpenGeneration
        let request = startPlayback && shouldAutoplay(c) ? music.reservePlaybackRequest() : nil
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
            openCollection(c, startPlayback: request != nil, request: request)
            return
        }
        Task {
            var handedOff = false
            defer { if !handedOff, let request { music.releasePlaybackRequest(request) } }
            let t0 = CACurrentMediaTime()
            let songs = await TrackPrefetch.shared.ready(c, timeout: 0.5)
            while !AlbumColorBackdrop.isReady(c), AlbumColorBackdrop.isPending(c), CACurrentMediaTime() - t0 < 0.5 {
                try? await Task.sleep(for: .milliseconds(15))
                guard generation == sheetOpenGeneration, !Task.isCancelled else { return }
            }
            ZoomLog.log("PRELOAD sheet open waited \(Int((CACurrentMediaTime() - t0) * 1000))ms tracks=\(songs?.count ?? -1) backdrop=\(AlbumColorBackdrop.isReady(c))")
            guard generation == sheetOpenGeneration, !Task.isCancelled,
                  !presented, zm.sheetEntry else { return }
            if let songs { TrackPrefetch.shared.store(c, songs) }
            handedOff = true
            openCollection(c, startPlayback: request != nil, request: request)
        }
    }

    private func connectMusic() {
        switch music.authorization {
        case .denied, .restricted:
            music.markConnectionRequested()
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        case .authorized:
            Task { await music.refreshHome() }
        default:
            Task { await music.connect() }
        }
    }

    /// 诊断附加证据：用正在显示的位图、实测 global frame 和角度生成无损端点。
    /// 不把这些静态渲染当成录屏帧；实际动画另由 simctl 记录。
    @MainActor private func renderMiniEndpoints() {
        guard let snapshot = zm.miniArtwork,
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let directory = documents.appendingPathComponent("mini-endpoints", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let size = UIScreen.main.bounds.size
        let start = zm.miniLabelFrame, end = flightEnd, angle = zm.miniAngle
        func save<V: View>(_ view: V, _ name: String) {
            let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height))
            renderer.scale = displayScale
            if let data = renderer.uiImage?.pngData() {
                try? data.write(to: directory.appendingPathComponent(name + ".png"))
            }
        }
        save(MiniDiscLabel(coverName: snapshot.coverName, artwork: nil, key: snapshot.cacheKey,
                           discSize: MiniBar.disc, snapshot: snapshot)
            .rotationEffect(.degrees(angle)).position(x: start.midX, y: start.midY), "mini")
        save(snapshot.content.modifier(MiniCoverFlight(progress: 0, start: start, end: end, angle: angle,
                                                       discAngle: 0, snapshot: snapshot, closing: false,
                                                       perAxis: Motion.zoomPerAxis, fluid: Motion.zoomFluid)), "flight-start")
        save(SleeveArtwork(coverName: snapshot.coverName, snapshot: snapshot, pull: 0, flip: 0,
                           spin: .zero, pageWidth: size.width).position(x: end.midX, y: end.midY), "detail")
        save(snapshot.content.modifier(MiniCoverFlight(progress: 1, start: start, end: end, angle: angle,
                                                       discAngle: 0, snapshot: snapshot, closing: false,
                                                       perAxis: Motion.zoomPerAxis, fluid: Motion.zoomFluid)), "flight-end")
        let values: [String: Any] = [
            "scale": displayScale, "angle": angle, "cache_key": snapshot.cacheKey,
            "start": [start.minX, start.minY, start.width, start.height],
            "end": [end.minX, end.minY, end.width, end.height],
            "note": "Lossless SwiftUI endpoint renders using actual measured frames; separate from native video."
        ]
        if let data = try? JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: directory.appendingPathComponent("geometry.json"))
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
            landed: landed,
            miniOwner: zm.openFromMini && !reduceMotion ? zm.miniOwner : nil,
            miniArtwork: zm.openFromMini ? zm.miniArtwork : nil,
            lyricsMode: lyricsMode,
            holdSleeveScale: zm.mergeHold,
            wipe: wipe,
            topInset: (native || zm.slideChrome) ? (zm.sheetViewport?.topInset ?? pageTopInset) : pageTopInset,
            bottomInset: (native || zm.slideChrome) ? (zm.sheetViewport?.bottomInset ?? pageBottomInset) : 0,
            keepsSpinning: !recordingRequested,
            motionStart: motionStart,
            onClose: { close(haptic: true, reason: .button) },
            onLyricsClose: { closeLyricsDirectly(haptic: true) },
            onHideFromHome: { hideDetailFromHome($0) },
            onGestureClose: { closeFromGesture() },
            allowsSheetPullDismiss: zm.sheetEntry,
            onSpinAngle: { zm.detailDiscAngle = $0 },
            onToggleArtwork: { toggleArtwork() },
            canPage: { dir in zm.extPageList != nil ? extNeighbor(dir) != nil : pageNeighbor(dir) != nil },
            neighbour: { dir in
                if zm.extPageList != nil {
                    guard let c = extNeighbor(dir) else { return nil }
                    return PagerPeek(coverName: DS.coverName(selectedIndex), artwork: c.artwork, official: c.officialQuery,
                                     hasCollection: true, discPulled: shouldShowPulledDisc(for: c))
                }
                guard let key = pageNeighbor(dir) else { return nil }
                if key >= 1000 {
                    let c = music.collections[key - 1000]
                    return PagerPeek(coverName: DS.coverName(selectedIndex), artwork: c.artwork, official: c.officialQuery,
                                     hasCollection: true, discPulled: shouldShowPulledDisc(for: c))
                }
                return PagerPeek(coverName: DS.coverName(key), artwork: nil, official: nil,
                                 discPulled: shouldShowPulledDisc(for: nil))
            },
            onSwipeBegan: { swipeBegan() },
            onPage: { dir in pageAlbum(dir) },
            onSwipeSettled: { swipeSettled() },
            pagingGeneration: detailPageLoadGeneration,
            swipePlaybackPending: swipePlaybackControlsPending,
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
        if presented || closing {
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
                                          discAngle: zm.detailDiscAngle, snapshot: snapshot,
                                          closing: closing, perAxis: Motion.zoomPerAxis && !reduceMotion,
                                          fluid: Motion.zoomFluid && !reduceMotion))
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
                                             offset: zm.rowEntry && !closing && !zm.cratePreviewEntry ? zm.rowOffset : 0,
                                             spine: CaseEdgeStyle.spine(selectedCollection),
                                             gyro: zm.rowEntry && !closing && !zm.cratePreviewEntry ? zm.rowGyro : .zero,
                                             crateQuad: zm.cratePreviewEntry && !closing ? zm.crateOpenQuad : nil,
                                             startRect: start))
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
                                 discCover: DS.coverName(selectedIndex),
                                 discArtwork: selectedCollection?.artwork,
                                 discOfficial: selectedCollection?.officialQuery,
                                 perAxis: Motion.zoomPerAxis && !reduceMotion,
                                 fluid: Motion.zoomFluid && !reduceMotion,
                                 shrink: 0,   // t210u：网格不缩放 → 起落点 = 格子原位
                                 startCorner: zm.flyToTile ? DS.gridCoverCorner(scale: displayScale) : start.width / 2,   // t222u：mini 端 = 圆形唱片；格子圆角 = 6px
                                 endCorner: DS.detailCoverCorner(scale: displayScale),   // 311
                                 caseFlight: caseFlight))   // 316
            .opacity(presented && !reduceMotion ? 1 : 0)
        }
    }

    // MARK: - 动效时序（对应原片 185 帧 / 30fps）

    private func captureSheetViewport() {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
            .flatMap(\.windows)
        let window = windows.first(where: \.isKeyWindow)
        let viewport = DetailSheetViewport(size: window?.bounds.size ?? UIScreen.main.bounds.size,
                                          topInset: window?.safeAreaInsets.top ?? pageTopInset,
                                          bottomInset: window?.safeAreaInsets.bottom ?? pageBottomInset)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { zm.sheetViewport = viewport }
    }

    private func open() {
        guard !presented else { OpenLog.log("open: DROPPED (already presented, closing=\(closing))"); return }
        // Invalidate a previous return/fade before any queued frame can present a new detail.
        var timelineSnap = Transaction(); timelineSnap.disablesAnimations = true
        withTransaction(timelineSnap) { homeTimelineReturn.interruptForOpen() }
        captureSheetViewport()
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
        zm.rowOffset = zm.rowEntry && !zm.cratePreviewEntry && HandoffFix.on ? CaseRow.pendingOffset : 0   // 335
        CaseRow.pendingOffset = 0
        // 478: a hidden CaseRow must not steal this open onto the press curve.
        zm.openFromPress = zm.rowEntry && !zm.cratePreviewEntry && CaseRow.takePressLaunch()   // 343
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
            return
        }
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : Motion.animation(Motion.open),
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
                    ZoomDriver.run(curve: fromPress ? Motion.zoomEaseFromPress : Motion.zoomEase, duration: Motion.zoomOpenDuration) { p in   // 342 / 343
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
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : Motion.zoomBackdrop.delay(GridMotion.blurDelay)) {
            if blurRadius != 0 { blurRadius = 0 }   // t530u: grid-wide blur removed; 332: no redundant publish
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
    private var pageKeys: [Int] {
        if music.collections.isEmpty { return Array(1...AlbumData.coverCount) }
        // 306: grouped → swipe through albums in the on-screen (artist) order
        if groupByArtist { return ArtistGrouping.groups(music.collections).flatMap { $0.indices }.map { 1000 + $0 } }
        return music.collections.indices.map { 1000 + $0 }
    }
    private var currentPageKey: Int {
        if let targetKey { return targetKey }
        if let c = selectedCollection, let i = music.collections.firstIndex(where: { $0.id == c.id }) { return 1000 + i }
        return selectedIndex
    }
    private func pageNeighbor(_ dir: Int) -> Int? {
        let keys = pageKeys
        guard let i = keys.firstIndex(of: currentPageKey) else { return nil }
        let j = i + dir
        return keys.indices.contains(j) ? keys[j] : nil
    }
    /// t341u: the playing album (home's now-playing collection) and its page offset from the page on screen
    private func playingPage() -> (collection: MusicCollection, offset: Int?)? {
        guard music.hasCurrentTrack, let c = nowPlayingCollection else { return nil }
        if let list = zm.extPageList {
            guard let here = list.firstIndex(where: { $0.id == selectedCollection?.id }),
                  let there = list.firstIndex(where: { $0.id == c.id }) else { return (c, nil) }
            return (c, there - here)
        }
        let keys = pageKeys
        guard let here = keys.firstIndex(of: currentPageKey),
              let i = music.collections.firstIndex(where: { $0.id == c.id }),
              let there = keys.firstIndex(of: 1000 + i) else { return (c, nil) }
        return (c, there - here)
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
                let cached = TrackPrefetch.shared.cached(c)
                collectionSongs = cached
                TrackPrefetch.shared.pageChanged(prefetched: cached != nil)
                Task {
                    await loadPagedCollection(c, cached: cached, generation: generation)
                }
            } else {
                selectedIndex = key
                selectedCollection = nil
                collectionSongs = nil
            }
            if extC == nil, let f = cellFrames[key] { origin = f }
            // t222u：不再滚动首页网格去找格子；关闭时格子可见就飞回它，否则飞回 mini player
        }
    }

    private var swipePlaybackControlsPending: Bool {
        guard let pending = swipePlaybackPending else { return false }
        return pending.generation == detailPageLoadGeneration
            && music.isCurrentPlaybackRequest(pending.request)
            && music.playFirstTrackOnAlbumSwipe && presented && !closing && !closeQueued
    }

    private func loadPagedCollection(_ c: MusicCollection, cached: [Song]?, generation: Int) async {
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
        if let cached { songs = cached } else { songs = await TrackPrefetch.shared.quick(c) }
        guard isCurrentPage() else { return }
        if cached == nil {
            collectionSongs = songs
            TrackPrefetch.shared.tracksShown()
            upgradeToCatalogTracks(c, shown: songs)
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
        nowPlayingCollection = c
        browseAutoplayID = c.id
        let started = await music.playWhenReady(first, in: songs, fromCatalog: c.isCatalog, collection: c,
                                                request: request,
                                                isStillDesired: {
            isCurrentPage() && !self.albumSwipeInFlight && self.trackRowsSettledGeneration == generation
        })
        // MusicKit acceptance can precede the published song/playing snapshot.
        // Like explicit cover play, start the full lid animation after acceptance;
        // gating it on that snapshot loses the request while the crate stays held shut.
        guard started, isCurrentPage(), opensDisc else { return }
        browseAutoplayID = nil
        pendingSwipeAutoplayAlbumID = c.id
        finishSwipeAutoplayIfReady()
    }

    /// t283u: library tracks show immediately; the full catalog tracklist replaces them when it arrives
    /// (only if it is longer and the same album is still open). Failures keep the library tracks.
    private func upgradeToCatalogTracks(_ c: MusicCollection, shown: [Song]) {
        guard case .album(_, catalog: false) = c else { return }
        Task {
            let fetched = await c.catalogSongs(librarySongs: shown)
            // A failed catalog completion says nothing about the saved list's completeness.
            guard let full = fetched, full.count >= shown.count else { return }
            guard selectedCollection?.id == c.id, collectionSongs?.count == shown.count else {
                TrackPrefetch.shared.store(c, full); return
            }
            // t353u: don't swap the rows (new IDs) while the swipe slide-in is still running
            let wait = TrackPrefetch.shared.rowsAnimatingFor()
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard selectedCollection?.id == c.id, collectionSongs?.count == shown.count else {
                TrackPrefetch.shared.store(c, full); return
            }
            // t374u: swap with animations disabled → rows (new IDs) just replace in place, nothing re-animates
            var quiet = Transaction(); quiet.disablesAnimations = true
            withTransaction(quiet) { collectionSongs = full }
            TrackPrefetch.shared.store(c, full)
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
        withAnimation(.spring(duration: Lyrics.merge, bounce: 0)) { pull = 0 }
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
            collectionSongs = TrackPrefetch.shared.cached(c)   // t330u
        }
        TrackPrefetch.shared.pageChanged(prefetched: collectionSongs != nil)
        Task {
            defer { if let request { music.releasePlaybackRequest(request) } }
            let cached = TrackPrefetch.shared.cached(c)
            var songs: [Song]
            if let cached { songs = cached } else { songs = await TrackPrefetch.shared.quick(c) }
            // 300: a shared prefetch task that got cancelled (window moved on) hands back [] → the page showed no
            // tracklist. Fetch again directly a couple of times before giving up.
            var tries = 0
            while songs.isEmpty && tries < 3 && selectedCollection?.id == c.id {
                tries += 1
                try? await Task.sleep(nanoseconds: 400_000_000)
                songs = (try? await c.songs()) ?? []
                if songs.isEmpty, let fuller = await c.catalogSongs(librarySongs: []) { songs = fuller }
            }
            ZoomLog.log("ROWS jumpToAlbum loaded \(c.title): \(songs.count) songs cached=\(cached != nil) retries=\(tries) current=\(selectedCollection?.id == c.id)")
            guard selectedCollection?.id == c.id else { return }
            if cached == nil || collectionSongs?.isEmpty != false { collectionSongs = songs; TrackPrefetch.shared.tracksShown(); upgradeToCatalogTracks(c, shown: songs) }
            if let request, music.isCurrentPlaybackRequest(request), shouldAutoplay(c, browsing: true),
               let first = songs.first(where: { $0.playParameters != nil }) {
                nowPlayingCollection = c
                browseAutoplayID = c.id
                await music.play(first, in: songs, fromCatalog: c.isCatalog, collection: c, request: request)
            }
        }
    }
    /// t223u：打开 / 横滑 / 相似专辑时是否自动播第一首：
    /// 没有在播放（从没播过 / 停止 / 暂停）且打开的不是当前这张 → 播；正在播放 → 只展示不打断；就是当前这张 → 什么都不重来
    /// t383u: `browsing` = swipe / jump / return-to-playing inside the detail. Then a loaded queue (playing OR paused)
    /// is never replaced — only an explicit action on the shown album (its play button / cover tap / a row) starts it.
    private func shouldAutoplay(_ c: MusicCollection, browsing: Bool = false) -> Bool {
        if music.isPlaying { return false }
        if browsing && music.hasCurrentTrack { return false }
        if music.hasCurrentTrack, nowPlayingCollection?.id == c.id { return false }
        return true
    }
    /// t226u：mini player 封面 = 正在播放专辑在格子 / 详情里用的同一张图；歌单里的歌 → 该歌自己的专辑
    private var miniCover: (Artwork?, OfficialCoverQuery?) {
        if let content = homeTimelineMiniContent {
            return (content.artwork, content.official)
        }
        if Self.debugMiniOfficialArg {   // t364u
            return (nil, OfficialCoverQuery(id: "mini-official-fixture", title: "Fixture", artist: "Fixture"))
        }
        guard music.hasCurrentTrack else {
            if let bookmark = resumablePlayback {
                return (bookmark.song?.artwork, nil)
            }
            // 417: the disc must follow the same focused album as the bar text (414) until play starts.
            guard let c = suggestedCollection else { return (nil, nil) }
            return (c.artwork, c.officialQuery)
        }
        let album = music.currentAlbumTitle
        if let c = nowPlayingCollection, case .album = c,
           album.isEmpty || c.title.caseInsensitiveCompare(album) == .orderedSame {
            return (c.artwork, c.officialQuery)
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
    /// t330u: warm the full tracklists (library + catalog completion) of the ±2 neighbours of the page on screen;
    /// prefetches for albums outside that window are cancelled.
    private func prefetchNeighbours() {
        guard !music.collections.isEmpty else { return }
        let keys = pageKeys
        guard let i = keys.firstIndex(of: currentPageKey) else { return }
        let window = (-2...2).compactMap { d -> MusicCollection? in
            let j = i + d
            guard d != 0, keys.indices.contains(j), keys[j] >= 1000 else { return nil }
            return music.collections[keys[j] - 1000]
        }
        TrackPrefetch.shared.prefetch(window)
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

    /// t612u: see onChange(of: music.isPlaying). A pause is confirmed after 0.35s so track changes / buffering don't
    /// make the disc bob in and out.
    private func discFollowsPlayback(_ playing: Bool) {
        func eligible() -> Bool {
            guard presented, landed, !closing, !closeQueued, !flipBusy, flip < 90, !zm.mergeHold, !reduceMotion,
                  let c = selectedCollection, nowPlayingCollection?.id == c.id, music.hasCurrentTrack else { return false }
            return true
        }
        if playing {
            guard eligible(), pull < 1, !crateHold else { return }   // 313: crate lid only opens on request
            openLid(pullAnim(true))
        } else {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(0.35))
                // t738u: not while a new queue for this album is being started (the old album stops → isPlaying false for a
                // moment; when MusicKit took > 0.35s the disc was tucked back in right after sliding out)
                guard !music.isPlaying, !music.isPreparing, zm.playbackStarting == 0, eligible(), pull > 0 else { return }   // t624u
                animatePull(to: 0, pullAnim(false))   // 342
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
        prefetchNeighbours()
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
        blurRadius = 0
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
                gridDim = 0
                blurRadius = 0
                zm.homeKeep = true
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
            blurRadius = 0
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
                : (zm.sheetEntry ? .spring(response: 0.38, dampingFraction: 1) : Motion.zoomCurve.closeAnimation),   // 326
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
    /// 324: the lid / disc comes out; the disc may spin only once this has finished (completion-driven, see
    /// AlbumDetailView.discSpinning) — it used to start spinning while the case was still opening
    private func openLid(_ anim: Animation?) {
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
            var noAnim = Transaction(); noAnim.disablesAnimations = true
            let t0 = CACurrentMediaTime()
            FrameRamp.run(.lid, target: Double(target), duration: duration) { k in
                let v = from + (target - from) * CGFloat(k)
                withTransaction(noAnim) {
                    zm.pull = v
                    if v < 0.99, zm.lidSettled { zm.lidSettled = false }
                }
            } done: { finished, frames, worst in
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
        return Motion.animation(out ? Motion.pull : Motion.retract)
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
    /// Waits for the unpark spring's own completion (not a fixed delay). No-op when already at rest.
    @MainActor
    private func unparkLyricsCover() async {
        guard lyricsParked else { return }
        let reduce = reduceMotion
        let anim: Animation = reduce ? .easeOut(duration: 0.2) : LyricsCoverPark.move
        let expected = reduce ? 0.2 : LyricsCoverPark.moveDuration
        let t0 = CACurrentMediaTime()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            withAnimation(anim, completionCriteria: .removed) { lyricsParked = false } completion: { c.resume() }
        }
        // Dropped-animation safeguard (same pattern as the lyrics retract): a cancelled spring can complete at once.
        let done = CACurrentMediaTime() - t0
        let minWait = expected * 0.9
        if done < minWait { try? await Task.sleep(for: .seconds(minWait - done)) }
    }

    /// Strict order: unpark + straighten (flip stays 180) → then Y-flip back to the front.
    /// Caller holds `flipBusy`. Does not open the lid; the caller decides that after this returns.
    @MainActor
    private func returnFromLyrics() async {
        ZoomLog.log("LYRICS unpark start (back still facing)")
        await unparkLyricsCover()
        guard presented && !closing else { return }
        lyricsMode = false
        ZoomLog.log("LYRICS flip back start")
        if !reduceMotion {
            let turn = Animation.spring(duration: Lyrics.flip, bounce: 0)
            let t0 = CACurrentMediaTime()
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                withAnimation(turn, completionCriteria: .removed) { flip = 0 } completion: { c.resume() }
            }
            let done = CACurrentMediaTime() - t0
            let minWait = Lyrics.flip * 0.9
            if done < minWait { try? await Task.sleep(for: .seconds(minWait - done)) }
        } else {
            flip = 0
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
            if !playing {
                nowPlayingCollection = c; browseAutoplayID = nil
                Task { await music.playCollection(c, shuffle: false) }
            }
            return
        }
        if zm.crateDetail && flip < 90 { zm.crateLidWanted = false }
        flipBusy = true
        Task { @MainActor in
            var parkBusyReleased = false
            defer { if !parkBusyReleased { flipBusy = false } }
            let animate = !reduceMotion
            // t160u / t162u：① 封套与唱片同时向中间合拢（spring 0.3s，bounce 0）→ ② 合在一起绕 Y 轴翻转（spring 0.5s，bounce 0）。
            // 返回：先翻回，再一起分开回原位。曲目表点击即淡出 0.2s，歌词在翻转阶段淡入。
            let turn: Animation? = animate ? .spring(duration: Lyrics.flip, bounce: 0) : nil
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
                    // animation completes at once — the same failure the open zoom had), then a 50ms hold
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
                        try? await Task.sleep(for: .seconds(0.05))
                    } else { pull = 0 }
                }
                guard presented && !closing else { return }
                ZoomLog.log("LYRICS flip start")
                lyricsMode = true
                if animate, let turn {
                    let t0 = CACurrentMediaTime()
                    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                        withAnimation(turn, completionCriteria: .removed) { flip = 180 } completion: { c.resume() }
                    }
                    let done = CACurrentMediaTime() - t0
                    let minWait = Lyrics.flip * 0.9
                    if done < minWait { try? await Task.sleep(for: .seconds(minWait - done)) }
                    // 397: wait two committed frames after the flip has truly ended
                    // (388 bar-handoff rhythm), drop flipBusy first, then start the
                    // park spring on the next frame so a same-turn @Published write
                    // or onChange(followAutoAdvance) cannot cancel it.
                    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                        FrameRamp.nextFrame {
                            FrameRamp.nextFrame { c.resume() }
                        }
                    }
                    guard presented && !closing && lyricsMode && !lyricsClosePending else { return }
                    flipBusy = false
                    parkBusyReleased = true
                    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                        FrameRamp.nextFrame { c.resume() }
                    }
                    guard presented && !closing && lyricsMode && !lyricsClosePending else { return }
                    ZoomLog.log("LYRICS park start")
                    withAnimation(LyricsCoverPark.move) { lyricsParked = true }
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
        withAnimation(Motion.animation(Motion.flip)) { flip = 180 }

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

/// Derive geometry and handoff opacity from the *interpolated* presentation value.
private struct CoverFlight: AnimatableModifier {
    var progress: CGFloat
    let start: CGRect
    let end: CGRect
    var closing: Bool = false
    var landed: Bool = false
    var discCover: String = DS.coverName(AlbumData.featuredIndex)
    var discArtwork: Artwork? = nil
    var discOfficial: OfficialCoverQuery? = nil
    var perAxis: Bool = true
    /// t147u：单一进度 + 弧线（与 perAxis 互斥）
    var fluid: Bool = false
    /// t187u：网格整体缩小量（0 = 原尺寸，1 = GridMotion.minScale），与网格同一个动画值 → 落点永远与格子重合
    var shrink: CGFloat = 0
    /// t222u：起落点圆角（格子 = DS.corner，mini 唱片 = 半径 → 圆形）
    var startCorner: CGFloat = DS.corner
    /// 311: on-screen corner at the detail end (was 0 → the cover went square while it grew)
    var endCorner: CGFloat = 0
    /// 316: the flying content is the prerendered jewel case → only scale + offset per frame
    var caseFlight: Bool = false

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(progress, shrink) }
        set { progress = newValue.first; shrink = newValue.second }
    }

    func body(content: Content) -> some View {
        // 位置、尺寸、圆角、挖孔全部跟随同一个弹簧进度 p（不走参考路径、不夹断），
        // 弹簧的轻微过冲自然体现为封面越过终点一点再落定。
        let p: CGFloat = progress
        let _ = OpenLog.trace ? NSLog("%@", "[open] TMPFLIGHT p=\(String(format: "%.3f", p)) t=\(String(format: "%.3f", CACurrentMediaTime().truncatingRemainder(dividingBy: 1000)))") : ()
        // t128u：逐轴曲线（Ref）：progress 是线性时间；x / y / 尺寸各自按原片拟合的贝塞尔取值 → 弧线轨迹。
        // 关闭时 progress 1→0，u = 已用时间 = 1 − progress，分量 = 1 − closeCurve(u)。
        let u = Double(min(1, max(0, closing ? 1 - p : p)))
        let fluidSize: CGFloat = p - Motion.fluidSizeLag * p * (1 - p)
        let fx: CGFloat = fluid ? p : !perAxis ? p : CGFloat(closing ? 1 - FlightCurves.value(FlightCurves.closeX, u) : FlightCurves.value(FlightCurves.openX, u))
        let fy: CGFloat = !perAxis ? p : CGFloat(closing ? 1 - FlightCurves.value(FlightCurves.closeY, u) : FlightCurves.value(FlightCurves.openY, u))
        let fs: CGFloat = fluid ? fluidSize : !perAxis ? p : CGFloat(closing ? 1 - FlightCurves.value(FlightCurves.closeS, u) : FlightCurves.value(FlightCurves.openS, u))
        let clamped: CGFloat = min(1, max(0, fs))
        // t138u：起点格子跟着网格整体缩放（锚点 = 屏幕 46.5% / 68%），落点永远与正在缩放的格子重合
        let gs: CGFloat = (perAxis || fluid) ? 1 - (1 - GridMotion.minScale) * shrink : 1
        let screen = UIScreen.main.bounds.size
        let ax = FlightCurves.gridAnchor.x * screen.width, ay = FlightCurves.gridAnchor.y * screen.height
        let sW = start.width * gs
        let sX = ax + (start.midX - ax) * gs, sY = ay + (start.midY - ay) * gs
        let width: CGFloat = sW + (end.width - sW) * fs
        var midX: CGFloat = sX + (end.midX - sX) * fx
        var midY: CGFloat = sY + (end.midY - sY) * fy
        if fluid {
            // 二次贝塞尔弧线：控制点 = 弦中点 + 法向 bow，朝 (终点 x, 起点 y) 一侧（先横后竖）
            let dx = end.midX - sX, dy = end.midY - sY
            let len = max(1, (dx * dx + dy * dy).squareRoot())
            var nx = -dy / len, ny = dx / len
            let cornerX = end.midX - (sX + dx / 2), cornerY = sY - (sY + dy / 2)
            if nx * cornerX + ny * cornerY < 0 { nx = -nx; ny = -ny }
            let cx = sX + dx / 2 + nx * Motion.fluidBow, cy = sY + dy / 2 + ny * Motion.fluidBow
            let t = p, it = 1 - p
            midX = it * it * sX + 2 * it * t * cx + t * t * end.midX
            midY = it * it * sY + 2 * it * t * cy + t * t * end.midY
        }
        // 原图放大：飞行全程就是格子那张图本身（同图、同裁切、方形等比），只有圆角随尺寸连续变化。
        // 封套挖孔只在尺寸最后 15% 才淡入（关闭时最先 15% 淡出），与详情封套交接处完全一致，
        // 其余 85% 的路程画面就是原图在放大 / 缩小，没有任何换图或叠影。
        // t137u：挖孔不再淡入（那等于在同一位置叠第二层画面）：孔是同一张封面上的遮罩，
        // 在尺寸进度最后 30% 由 0 直径平滑张开到封套孔径（关闭时反向收拢）；孔后的唱片始终不透明，只透过孔可见。
        // t584u: the sleeve has no cut-out any more → the flight is the solid cover all the way (no hole, no disc behind it)
        let visible: Double = (closing || !landed) ? 1 : 0
        // t140u：飞行全程不改布局：固定以终点尺寸（306pt）排版一次，只做 scale + offset 变换（渲染服务端插值），
        // 圆角 / 孔径 / 投影按缩放比反算到内容坐标系，屏幕上的视觉值与之前一致。
        let base: CGFloat = max(1, end.width)
        let k: CGFloat = width / base
        if caseFlight {
            return AnyView(content
                .frame(width: base, height: base)
                .scaleEffect(k, anchor: .center)
                .offset(x: midX - base / 2, y: midY - base / 2)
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
            .offset(x: midX - base / 2, y: midY - base / 2)
            .opacity(visible))
    }
}

/// mini 标签独立用 frame + position 插值；网格保留原 CoverFlight。
private struct MiniCoverFlight: AnimatableModifier {
    var progress: CGFloat
    let start: CGRect
    let end: CGRect
    let angle: Double
    let discAngle: Double
    let snapshot: MiniArtworkSnapshot
    let closing: Bool
    let perAxis: Bool
    let fluid: Bool

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let p = progress
        let u = Double(min(1, max(0, closing ? 1 - p : p)))
        let fx: CGFloat = fluid || !perAxis ? p : CGFloat(closing
            ? 1 - FlightCurves.value(FlightCurves.closeX, u) : FlightCurves.value(FlightCurves.openX, u))
        let fy: CGFloat = !perAxis ? p : CGFloat(closing
            ? 1 - FlightCurves.value(FlightCurves.closeY, u) : FlightCurves.value(FlightCurves.openY, u))
        let fs: CGFloat = fluid ? p - Motion.fluidSizeLag * p * (1 - p) : !perAxis ? p : CGFloat(closing
            ? 1 - FlightCurves.value(FlightCurves.closeS, u) : FlightCurves.value(FlightCurves.openS, u))
        let t = min(1, max(0, fs))
        let width = max(0.1, start.width + (end.width - start.width) * fs)
        var x = start.midX + (end.midX - start.midX) * fx
        var y = start.midY + (end.midY - start.midY) * fy
        if fluid {
            let dx = end.midX - start.midX, dy = end.midY - start.midY
            let length = max(1, hypot(dx, dy))
            var nx = -dy / length, ny = dx / length
            if nx * dx / 2 + ny * -dy / 2 < 0 { nx = -nx; ny = -ny }
            let cx = start.midX + dx / 2 + nx * Motion.fluidBow
            let cy = start.midY + dy / 2 + ny * Motion.fluidBow
            x = (1 - p) * (1 - p) * start.midX + 2 * (1 - p) * p * cx + p * p * end.midX
            y = (1 - p) * (1 - p) * start.midY + 2 * (1 - p) * p * cy + p * p * end.midY
        }
        // t584u: solid sleeve — no hole opening, no disc behind it, no spindle pin / rim strokes
        // SleeveCutout 实际终点是直角；圆角从 mini 正圆半径连续归零。
        // 311: circle (mini disc) → the detail cover's rounded corner, never square
        let endCorner = DS.detailCoverCorner(scale: UIScreen.main.scale)
        let radius = endCorner + (start.width / 2 - endCorner) * (1 - t)
        let rotation = angle * Double(1 - t)
        return content
            .frame(width: width, height: width)
            .mask { RoundedRectangle(cornerRadius: radius, style: .continuous) }
            .rotationEffect(.degrees(rotation))
            .shadow(color: .black.opacity(0.12 * Double(t)), radius: 8 * t, y: 5 * t)
            .position(x: x, y: y)
            .onChange(of: progress) { _, value in
                guard ProcessInfo.processInfo.arguments.contains("--debug-mini-cycle") else { return }
                print("[mini-frame] time=\(Date().timeIntervalSince1970) close=\(closing) p=\(value) center=(\(x),\(y)) side=\(width) angle=\(rotation) key=\(snapshot.cacheKey)")
            }
    }
}

/// t187u：首页网格整体缩放（原片逐帧实测：所有格子同一缩放、同一锚点，无逐格错峰、无过冲）
enum GridMotion {
    /// 原片列距 113.3 → 107.2px（4 列中心跨度 339 → 321.5）≈ 0.95
    static let minScale: CGFloat = 0.95
    /// 打开：f5→f9 缩到 0.95（≈0.13s，ease-out）
    static let open: Animation = .timingCurve(0.556, -0.094, 0.592, 1.094, duration: 0.13)
    /// 模糊 / 变暗在缩小基本完成后才开始（原片 f9→f10 起才糊）
    static let blurDelay: Double = 0.16
    /// 关闭：清晰网格停在 0.95，0.12s 后用 0.43s 放大回 1（原片 f171→f184，拟合 bezier）
    static let close: Animation = .timingCurve(0.293, 0.305, 0.470, 0.829, duration: 0.43).delay(0.12)
}

/// t191u：径向涟漪。每个格子延迟 d / speed 后做一次欠阻尼弹簧振荡：
/// s = 1 − a(d)·f(τ)/f_peak，f(τ) = e^(−ζωτ)·sin(ω_d τ)；ω = 2π/0.45s，ζ = 0.5
/// → 1 → 下沉到 1 − a(d)（τ≈0.087s）→ 轻微回弹 ≈ 1 + 0.16·a(d)（τ≈0.35s）→ 1
/// a(d) = A·e^(−d/350pt)；关闭 A = 0.10（中心 0.90），打开 A = 0.05
enum Wave {
    static let closeAmplitude = 0.10
    static let openAmplitude = 0.05
    static let falloff = 350.0          // pt
    static let speed = 1400.0           // pt/s
    static let response = 0.45
    static let damping = 0.5
    static let omega = 2 * Double.pi / response
    static let omegaD = omega * (1 - damping * damping).squareRoot()
    static let decay = damping * omega
    static let tPeak = atan(omegaD / decay) / omegaD
    static let fPeak = exp(-decay * tPeak) * sin(omegaD * tPeak)
    static let settle = 0.9             // 单格振荡持续
    static let total = 1000.0 / speed + settle
    static func scale(t: Double, distance d: Double, amplitude A: Double) -> Double {
        let tau = t - d / speed
        guard tau > 0, tau < settle else { return 1 }
        let f = exp(-decay * tau) * sin(omegaD * tau) / fPeak
        return 1 - A * exp(-d / falloff) * f
    }
}

struct WaveRipple: AnimatableModifier {
    var t: CGFloat
    let distance: Double
    let amp: Double
    let enabled: Bool
    var animatableData: CGFloat {
        get { t }
        set { t = newValue }
    }
    func body(content: Content) -> some View {
        let s: CGFloat = enabled && distance >= 0 && Double(t) < Wave.total
            ? CGFloat(Wave.scale(t: Double(t), distance: distance, amplitude: amp)) : 1
        return content.visualEffect { c, _ in c.scaleEffect(s, anchor: .center) }
    }
}

struct GridRipple: AnimatableModifier {
    var shrink: CGFloat
    var anchor: UnitPoint
    var enabled: Bool
    var animatableData: CGFloat {
        get { shrink }
        set { shrink = newValue }
    }
    func body(content: Content) -> some View {
        let s = enabled ? 1 - (1 - GridMotion.minScale) * shrink : 1
        let a = anchor
        content.visualEffect { c, _ in c.scaleEffect(s, anchor: a) }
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

    /// t316u: softer push — pushed tiles also blur 0 → 20pt and scale 1 → 0.92, driven by the same `pushAway`
    /// value, so they ride the push springs (open 0.36/0.88, close 0.38/0.9). The tapped tile is untouched.
    /// Per tile by default; `--push-blur-layer` blurs the whole grid layer once instead (cheaper, for A/B on device).
    static let blurRadius: CGFloat = 20
    /// t327u: 0.92 → 1 (Cove.X collapsedScatterScale = 1); the shrink made tiles shift inward against the push
    static let scale: CGFloat = 1
    /// t323u: blur is per tile again (it must follow each tile's own displacement); no grid-layer push blur
    static let layerBlur = false


    /// Unit direction (tapped tile → this tile) and distance; nil for the tapped tile / untracked tiles.
    private var geometry: (dir: CGSize, dist: CGFloat)? {
        // frames snapshotted at open: the live preference frames include this offset (would feed back)
        guard let anchor = zm.pushAnchor, let me = zm.pushFrames[key] else { return nil }
        let dx = me.midX - anchor.midX, dy = me.midY - anchor.midY
        if abs(dx) < 0.5 && abs(dy) < 0.5 { return nil }          // the tapped tile itself
        let d = max(sqrt(dx * dx + dy * dy), 1)
        return (CGSize(width: dx / d, height: dy / d), d)
    }
    /// t324u: peak blur (near tile … far tile, ≥ one screen-length away), lowered from 12…24pt; the single tuning point
    static let peakBlur: ClosedRange<CGFloat> = 0...0   // t291 Pool: no blur (was 6…14)
    func body(content: Content) -> some View {
        let longer = max(UIScreen.main.bounds.width, UIScreen.main.bounds.height)
        let g = geometry
        let t = g.map { min($0.dist / longer, 1) } ?? 0
        content
            .modifier(PushDisplacement(progress: g != nil ? zm.pushP : 0,
                                       vector: g.map { CGSize(width: $0.dir.width * Self.magnitude($0.dist),
                                                              height: $0.dir.height * Self.magnitude($0.dist)) } ?? .zero,
                                       maxBlur: Self.peakBlur.lowerBound + (Self.peakBlur.upperBound - Self.peakBlur.lowerBound) * t,
                                       minScale: Self.scale))
            // t327u: fade restored; the tapped tile (and opens from the mini player) stay at full opacity
            .opacity(zm.pushAnchor == nil || (g == nil && zm.pushFrames[key] != nil) ? 1 : zm.pushOpacity)
    }
}

/// t498u: same push as the tiles for the bottom bar (mini player / Apple Music card): direction = tapped tile → bar
/// centre, blur at the far end of TilePushAway.peakBlur. Drawn with visualEffect so the mini disc frame used by the
/// close flight is not shifted.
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
        let screen = UIScreen.main.bounds
        let longer = max(screen.width, screen.height)
        let active = zm.pushAnchor != nil && !zm.openFromMini
        let vector: CGSize = {
            guard let a = zm.pushAnchor else { return .zero }
            let target = CGPoint(x: screen.midX, y: screen.maxY - 80)
            let dx = target.x - a.midX, dy = target.y - a.midY
            let d = max(sqrt(dx * dx + dy * dy), 1)
            _ = longer
            // 296: pushed like a tile — radial from the tapped tile, Pool length max(150, 600 − 0.5·d), same pushP
            // spring out and back, same opacity (pushOpacity) as the tiles
            let m = TilePushAway.magnitude(d)
            return CGSize(width: dx / d * m, height: dy / d * m)
        }()
        // 314: the radial push vector / fade above is no longer applied to the bar
        let _ = (active, vector)
        return content
            // 314: straight down off the bottom edge on open (every entry), straight back up after the close lands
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
struct BarPushDisplacement: ViewModifier, Animatable {
    var progress: Double
    let vector: CGSize
    let maxBlur: CGFloat
    var animatableData: Double { get { progress } set { progress = newValue } }
    func body(content: Content) -> some View {
        let p = CGFloat(progress), k = min(max(p, 0), 1)
        let v = vector, b = maxBlur
        if b == 0 && v == .zero {
            content.opacity(Double(max(0, 1 - k / 0.4)))
        } else if b == 0 {
            // 296: offset only (visualEffect: layout / measured mini-disc frame untouched)
            content.visualEffect { c, _ in c.offset(x: v.width * p, y: v.height * p) }
        } else {
            content.visualEffect { c, _ in
                c.blur(radius: b * k).offset(x: v.width * p, y: v.height * p)
            }
        }
    }
}

/// t323u: one animated progress p drives offset, blur and scale together, so blur = maxBlur × |offset| / |maxOffset|
/// at every frame of the push springs (out and back); p = 0 ⇒ resting position, blur exactly 0.
/// t516u: no longer Animatable — offset / blur / scale are interpolated by the render server on the same push spring,
/// so the tiles' bodies are not re-evaluated every frame (same curve, far less main-thread work during the push).
struct PushDisplacement: ViewModifier {
    var progress: Double
    let vector: CGSize
    let maxBlur: CGFloat
    let minScale: CGFloat
    func body(content: Content) -> some View {
        let p = CGFloat(progress)
        let k = min(max(p, 0), 1)
        // t291: no blur / scale filters at all (Pool) — offset only, so nothing but transforms runs during the push
        if maxBlur == 0 && minScale == 1 {
            content.offset(x: vector.width * p, y: vector.height * p)
        } else {
            content
                .scaleEffect(minScale == 1 ? 1 : 1 - (1 - minScale) * k)
                .blur(radius: maxBlur * k)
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
        // t275u: 睡眠定时 submenu (native Menu; checkmark on the active option; 关闭 only while active)
        Section { SleepTimerMenu(sleep: music.sleep) }
        if showHide {
            Section {
                Button(hideTitle, systemImage: "eye.slash", role: .destructive) { hide() }
            }
        }
    }
}

/// t616u: 睡眠定时 submenu shared by both album menus
struct SleepTimerMenu: View {
    @ObservedObject var sleep: SleepTimer
    var body: some View {
        Menu {
            option(L("播完这张专辑"), .album)
            ForEach([15, 30, 45, 60], id: \.self) { n in option("\(n) " + L("分钟"), .minutes(n)) }
            if sleep.isActive {
                Section { Button(L("关闭"), systemImage: "xmark") { sleep.cancel() } }
            }
        } label: {
            Label(L("睡眠定时"), systemImage: "moon.zzz")
        }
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
    // Frames are an imperative lookup for the flight origin, not a rendering input.
    // Only the selected live origin is published during closing, exactly as before.
    let gridGeometry = LibraryGridGeometry()
    @Published var homeStartupReady = false
    @Published var selectedCollection: MusicCollection?
    /// t635u: settings sheet, presented from the app root (ContentView) instead of from inside AppTopBar
    @Published var showSettings = false
    /// t638u: a tile tapped while the previous close was still finishing → opened right after it completes
    var pendingOpen: (() -> Void)?
    @Published var pendingHomeHide: MusicCollection?
    var openToken = 0
    /// t490u: open / play requests coming from the 收藏 and 搜索 tabs, handled by the home tab
    @Published var homeRequest: HomeRequest?
    /// t222u：本次详情从哪里打开（网格格子 / 底部 mini player），关闭时回到同一处
    @Published var openFromMini = false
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
    var detailDiscAngle = 0.0
    @Published var collectionSongs: [Song]?
    @Published var presented: Bool = false
    @Published var flipBusy: Bool = false
    @Published var closing: Bool = false
    @Published var autoplay: Bool = false
    @Published var zoom: CGFloat = 0
    @Published var contentAlpha: Double = 0
    @Published var blurRadius: CGFloat = 0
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
    /// 478: opened from the new crate-dig preview (not the existing home CaseRow)
    var cratePreviewEntry = false
    /// Booklet parallelogram of the tapped crate case, in global coordinates
    var crateOpenQuad: CrateOpenQuad? = nil
    /// 343: this open was launched by releasing a pressed home case (Motion.zoomEaseFromPress); not @Published
    var openFromPress = false
    /// 332: bumped when a carousel-entry close lands → the front case's springy settle (CaseRowGyro)
    @Published var rowLandTick = 0
    /// 319: opened from a flat jewel-case tile outside home (the 收藏 grid) → whole-case flight, posed with the zoom
    var caseEntry = false
    @Published var crateLidWanted = false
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
    /// Shared between the home opener and overlay host; do not replace it while the sheet moves.
    @Published var sheetViewport: DetailSheetViewport?
    var pushAnchor: CGRect?
    var pushFrames: [Int: CGRect] = [:]
    /// 343 perf (user: the whole phone gets laggy after a while): the lid / disc progress is NOT a model publish any more.
    /// The case lid ramps it every display frame for 1.3 s (FrameRamp) and every write re-evaluated EVERY view observing
    /// this model (LibraryView's whole body, the detail page, the bars…). It lives in `lid`, observed only by the views
    /// that draw it (AlbumDetailView's sleeve / case and its button anchor, via LidRead). Logic reads / writes unchanged.
    let lid = LidProgress()
    var pull: CGFloat {
        get { lid.value }
        set { if lid.value != newValue { lid.value = newValue } }
    }
    @Published var flip: Double = 0
    /// t187u：网格整体缩小量 0…1（打开 → 1，关闭 → 0）
    @Published var gridShrink: CGFloat = 0
    /// t191u：涟漪时钟（秒）、波源格子、中心振幅
    @Published var waveT: CGFloat = 10
    @Published var waveOrigin: Int? = nil
    @Published var waveAmp: Double = 0.10
    /// t160u：封面翻到背面 = 歌词模式
    @Published var lyricsMode: Bool = false
    /// Corner-parked after the lyrics flip; LibraryView waits for unpark to finish before flipping back.
    @Published var lyricsParked: Bool = false
    /// Bumped once when the user switches 首页 → 收藏 (cascade settle nudge). Not on appear / detail close.
    var cascadeEnterTick: Int = 0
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
    @Published var searchFocusTick = 0   // 298: bumped on every inline-search open → InlineSearchBar focus routine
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

/// t158u：加载中的封面占位：与封面同尺寸、同圆角的浅色方块，无文字
struct HomePlaceholder: View {
    @Environment(\.displayScale) private var displayScale
    /// t178u：铺满整屏（含 mini player / 底部区域）：行数 = ⌈屏高 / 行距⌉ + 1，× 4 列
    static var count: Int {
        let b = UIScreen.main.bounds.size
        let cell = (b.width - 2 * DS.contentInset - CGFloat(DS.gridColumns - 1) * DS.coverGap) / CGFloat(DS.gridColumns)
        let pitch = max(1, cell + DS.coverGap)
        return (Int((b.height / pitch).rounded(.up)) + 1) * DS.gridColumns
    }
    var body: some View {
        RoundedRectangle(cornerRadius: DS.gridCoverCorner(scale: displayScale))
            .fill(Color.primary.opacity(0.05))
            .aspectRatio(1, contentMode: .fit)
            .accessibilityHidden(true)
    }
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
private enum SearchSoloAlbums {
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
        func root(_ name: String) -> String {
            var current = name
            while let next = parent[current], next != current { current = next }
            return current
        }
        func register(_ value: String) -> String? {
            let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = normalize(raw)
            guard !name.isEmpty, !isCollaboration(name) else { return nil }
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
    static func matches(_ song: Song, query: String, aliases: [String: String]) -> Bool {
        let q = SearchSoloAlbums.normalize(query)
        let title = SearchSoloAlbums.normalize(song.title)
        let artist = SearchSoloAlbums.normalize(song.artistName)
        let canonical = SearchSoloAlbums.normalize(aliases[artist] ?? song.artistName)
        let equivalentNames = aliases.compactMap { key, value in
            SearchSoloAlbums.normalize(value) == canonical ? key : nil
        }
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
        let tokens = q.split(whereSeparator: \.isWhitespace).map(String.init)
        return tokens.count > 1 && tokens.contains(where: { title.contains($0) })
            && tokens.allSatisfy { token in title.contains(token) || names.contains { $0.contains(token) } }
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

    private var hasText: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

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

    private var searchField: some View {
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
                            Button { remember(song, catalog: catalog); onPlay(song, [song], catalog) } label: {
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
        var telemetryPartial = false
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
                telemetryPartial = true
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
                telemetryPartial = true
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
            if preferredSongIDs.isEmpty,
               !candidates.contains(where: { SearchSongAlbums.matches($0.0, query: term, aliases: contextAliases) }),
               let alternate = SearchSongAlbums.alternateTerm(term) {
                do {
                    var req = MusicLibrarySearchRequest(term: alternate, types: [Song.self])
                    req.limit = 25
                    let r = try await req.response()
                    guard isCurrent() else { return }
                    candidates += r.songs.prefix(25).map { ($0, false) }
                } catch {
                    guard isCurrent() else { return }
                    telemetryPartial = true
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
                    telemetryPartial = true
                }
            }
            guard isCurrent() else { return }
            do {
                let partial = try await appendSongAlbums(candidates, query: term, aliases: contextAliases,
                                                         preferredSongIDs: preferredSongIDs,
                                                         requestID: requestID, into: &local,
                                                         releaseRanks: &releaseRanks)
                telemetryPartial = telemetryPartial || partial
            } catch {
                guard isCurrent() else { return }
                telemetryPartial = true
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
        searchFailed = telemetryPartial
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
        SideATelemetry.signal(.searchCompleted, parameters: [
            "source": demoMode ? "demo" : "catalog",
            "result": telemetryPartial ? "partial" : "completed",
            "count_bucket": SideATelemetry.countBucket(shownAlbums.count),
        ])
    }

    @MainActor
    private func appendSongAlbums(_ candidates: [(Song, Bool)], query: String, aliases: [String: String],
                                  preferredSongIDs: Set<String>, requestID: UUID,
                                  into results: inout [MusicCollection],
                                  releaseRanks: inout [String: Int]) async throws -> Bool {
        var seen: Set<String> = []
        let matched = candidates.filter { song, catalog in
            guard (catalog && preferredSongIDs.contains(song.id.rawValue))
                    || SearchSongAlbums.matches(song, query: query, aliases: aliases) else { return false }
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
                        || SearchSoloAlbums.normalize(song.title) == SearchSoloAlbums.normalize(query) ? 2 : 3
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

/// 首页右上角齿轮打开的原生设置表单（NavigationStack + Form）。
/// 保留：音乐授权、音频、打赏、写评价、问题反馈、联系我们、版本号。
struct SettingsSheet: View {
    @EnvironmentObject private var music: AppleMusicStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.requestReview) private var requestReview
#if DEBUG
    @State private var tipError: String?
#endif
    @State private var versionTaps = 0          // 302
    @State private var lastVersionTap: Double = 0
    @State private var confettiTest = 0
    /// t490u: false when shown as a tab
    var showsClose = true
    private static let contactEmail = "bytaosu@gmail.com"
    /// t741u: current app language, named in that language (e.g. 简体中文 / English)
    private static var appLanguageName: String {
        let id = Bundle.main.preferredLocalizations.first ?? "zh-Hans"
        return Locale(identifier: id).localizedString(forIdentifier: id)?.capitalized(with: Locale(identifier: id)) ?? id
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            ScrollView {
                // t592u: Readmate-style plain list — full-width 66pt rows, outline symbol + title, secondary value,
                // chevron / arrow.up.right; small gray section headers. Colours stay system black / white.
                LazyVStack(alignment: .leading, spacing: 0) {
                    SettingsHeader(L("音乐"))
                    SettingsRow(icon: "music.note", title: "Apple Music", divider: false) {
                        HStack(spacing: 6) {
                            Text(authText).foregroundStyle(.secondary)
                            SettingsChevron()   // t732u: every state is tappable now
                        }
                    } action: { authAction }
#if DEBUG
                    SettingsRow(icon: "opticaldisc", title: L("演示数据")) {
                        Toggle("", isOn: Binding(
                            get: { music.demoLibraryEnabled },
                            set: { music.setDemoLibraryEnabled($0) }
                        )).labelsHidden().tint(Self.switchTint)
                    }
                    SettingsFooter(L("打开后首页和收藏显示内置演示专辑，你的资料库和收藏不会被清除。"))
#endif
                    SettingsHeader(L("偏好设置"))
                    SettingsRow(icon: "square.stack", title: L("专辑播完后接着播放下一张"), divider: false) {
                        Toggle("", isOn: Binding(
                            get: { music.autoNextAlbum },
                            set: { music.setAutoNextAlbum($0) }
                        )).labelsHidden().tint(Self.switchTint)
                    }
                    SettingsRow(icon: "arrow.left.arrow.right", title: L("横滑专辑时播放第一首")) {
                        Toggle("", isOn: Binding(
                            get: { music.playFirstTrackOnAlbumSwipe },
                            set: { music.setPlayFirstTrackOnAlbumSwipe($0) }
                        )).labelsHidden().tint(Self.switchTint)
                    }

                    // t741u: the app language uses iOS's per-app Language picker (Settings ▸ Vinyl ▸ 语言), shown there
                    // because the bundle has 2+ localizations (en, zh-Hans, zh-Hant). Own 通用 section (294), directly below 偏好设置 (295).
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

#if DEBUG
                    SettingsHeader(L("请开发者吃点好的")).id("tips")
                    ForEach(TipOption.allCases) { option in
                        SettingsRow(icon: option.symbol, title: option.title, divider: option != TipOption.allCases.first) {
                            // 299: StoreKit price in the storefront currency (what is charged); 元 only while loading
                            // 302: shown in the APP language's currency (static rounded tiers); the purchase itself is
                            // still StoreKit, charged in the account's storefront currency
                            Text(option.localPrice).foregroundStyle(.secondary)
                        } action: { { Task { tipError = await option.purchase() } } }
                    }
#endif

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

                    // t657u: 关于 section replaced by a footer — a record you can spin with a finger + the version line
                    // t690u/t691u: one big record (the label is the icon's centre only — the whole icon is itself a record,
                    // which drew a record inside the record), only its top peeking up from the bottom edge; version above
                    VStack(spacing: 22) {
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
                        // overlay, so the 440pt record never widens the list (t651u-style overflow)
                        Color.clear
                            .frame(maxWidth: .infinity)
                            .frame(height: Self.recordPeek)
                            // t702u: diameter = the full sheet width, top slice only
                            .overlay(alignment: .top) {
                                GeometryReader { g in SpinnableRecord(size: g.size.width) }
                            }
                            .clipped()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 36)
                    .id("vfooter")
                }
            }
            .ignoresSafeArea(.container, edges: .bottom)
            .task {   // simulator-only screenshot hook: `--debug-settings-scroll` scrolls to the tips section
                #if targetEnvironment(simulator)
                if ProcessInfo.processInfo.arguments.contains("--debug-settings-bottom") {
                    try? await Task.sleep(for: .seconds(1.5))
                    withAnimation { proxy.scrollTo("vfooter", anchor: .bottom) }
                    return
                }
                guard ProcessInfo.processInfo.arguments.contains("--debug-settings-scroll") else { return }
                try? await Task.sleep(for: .seconds(1.5))
                withAnimation { proxy.scrollTo("tips", anchor: .top) }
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
#if DEBUG
            .alert(L("打赏"), isPresented: Binding(
                get: { tipError != nil },
                set: { if !$0 { tipError = nil } }
            )) {
                Button(L("好"), role: .cancel) { tipError = nil }
            } message: {
                Text(tipError ?? "")
            }
#endif
        }
        // t394u / t468u: tinted text → adaptive .primary (black in light, white in dark)
        .tint(.primary)
        .presentationBackground(Color(.systemBackground))
    }

    /// t592u: switches black in light mode (user: 还是黑色); system green in dark, where a white track would hide the knob
    static let switchTint = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .systemGreen : .black })

    private var authAction: (() -> Void)? {
        switch music.authorization {
        case .denied, .restricted, .authorized:   // t732u: 已连接 → iOS Settings, where access can be turned off
            return { if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) } }
        case .notDetermined:
            return { Task { await music.connect() } }
        default:
            return nil
        }
    }

    private var authText: String {
        switch music.authorization {
        case .authorized:
            let n = Int64(music.albums.count)
            if !music.homeLoadedOnce && n == 0 { return L("已连接") }
            return n == 1 ? L("有 1 张专辑") : String(format: L("有 %lld 张专辑"), n)
        case .denied: return L("已拒绝")
        case .restricted: return L("受限制")
        default: return L("未连接")
        }
    }
    static let recordPeek: CGFloat = 100   // t702u: visible top slice of the full-width record
    static var shortVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }
    static var buildNumber: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?" }
    static var version: String {
        "Side.A Beta \(shortVersion)(\(buildNumber))"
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

/// t592u: settings list pieces (plain full-width rows, Readmate layout, system colours)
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
private struct SettingsFooter: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .sideATextStyle(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, DS.contentInset)   // t634u: settings 20 → page margin
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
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
    let title: String
    var divider = true
    @ViewBuilder let trailing: () -> Trailing
    var action: () -> (() -> Void)? = { nil }
    var body: some View {
        let row = VStack(spacing: 0) {
            if divider { Divider().padding(.horizontal, DS.contentInset) }   // t634u
            // t602u: more compact — icon 15pt in a 24pt column, 12pt gap, 15pt title / value text, 52pt rows
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(.primary)
                    .opacity(0.8)
                    .frame(width: 24)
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

#if DEBUG
/// 设置页打赏档位。商品 ID 需在 App Store Connect 配置后才能真正扣款。
private enum TipOption: Int, CaseIterable, Identifiable {
    case rmb6 = 6, rmb18 = 18, rmb88 = 88
    var id: Int { rawValue }
    var yuan: Int { rawValue }
    var productID: String { "com.zhaolegs.Vinyl.tip.\(rawValue)" }
    /// 302: display price by app language (跟随系统 → the system's preferred language), formatted with that locale
    var localPrice: String {
        var lang = AppLanguage.current
        if lang.isEmpty {
            let pref = Locale.preferredLanguages.first ?? "zh-Hans"
            if pref.hasPrefix("zh-Hant") || pref.hasPrefix("zh-TW") || pref.hasPrefix("zh-HK") || pref.hasPrefix("zh-MO") { lang = "zh-Hant" }
            else if pref.hasPrefix("zh") { lang = "zh-Hans" }
            else { lang = ["ja", "ko", "es", "fr", "de"].first { pref.hasPrefix($0) } ?? "en" }
        }
        let i = TipOption.allCases.firstIndex(of: self) ?? 0
        let (loc, code, tiers): (String, String, [Double]) = {
            switch lang {
            case "zh-Hans": return ("zh_CN", "CNY", [6, 18, 88])
            case "zh-Hant": return ("zh_TW", "TWD", [30, 90, 390])
            case "ja": return ("ja_JP", "JPY", [150, 400, 1800])
            case "ko": return ("ko_KR", "KRW", [1200, 4400, 17000])
            case "es": return ("es_ES", "EUR", [0.99, 2.99, 11.99])
            case "fr": return ("fr_FR", "EUR", [0.99, 2.99, 11.99])
            case "de": return ("de_DE", "EUR", [0.99, 2.99, 11.99])
            default: return ("en_US", "USD", [0.99, 2.99, 12.99])
            }
        }()
        let v = tiers[i]
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.locale = Locale(identifier: loc)
        f.currencyCode = code
        if code == "TWD" { f.currencySymbol = "NT$" }
        if code == "CNY" { f.currencySymbol = "¥" }
        if v == v.rounded() { f.minimumFractionDigits = 0; f.maximumFractionDigits = 0 }
        return f.string(from: NSNumber(value: v)) ?? "\(v)"
    }
    /// t574u: display text only (product IDs unchanged)
    var title: String {
        switch self {
        case .rmb6: return L("一杯奶茶")
        case .rmb18: return L("一碗牛肉面")
        case .rmb88: return L("一张专辑")
        }
    }
    var symbol: String {
        switch self {
        case .rmb6: return "takeoutbag.and.cup.and.straw"
        case .rmb18: return "fork.knife"
        case .rmb88: return "music.mic"
        }
    }

    /// 返回 nil 表示已提交购买或已取消；非 nil 为要展示的说明。
    func purchase() async -> String? {
        do {
            let products = try await Product.products(for: [productID])
            guard let product = products.first else {
                return "\(yuan) 元档位尚未在 App Store 开通。"
            }
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                let _ = try verification.payloadValue
                return L("感谢打赏。")
            case .userCancelled:
                return nil
            case .pending:
                return L("购买确认中，请稍后再看。")
            @unknown default:
                return L("购买未能完成。")
            }
        } catch {
            return L("暂时无法完成打赏。")
        }
    }
}
#endif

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
        return MusicAccessPromptPolicy.kind(authorization: music.authorization,
            showingDemo: music.showingDemo, subscriptionKnown: music.subscriptionKnown,
            isChecking: music.isCheckingSubscription, canPlayCatalog: music.canPlayCatalog,
            canBecomeSubscriber: music.canBecomeSubscriber)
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
            .transition(.move(edge: .bottom).combined(with: .opacity))   // t642u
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
        if case .album(_, catalog: false) = c {} else { store(c, songs) }   // library albums: cached after completion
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
        if let hit = await restored(c) { return hit }
        warm(c)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let hit = cached(c) { return hit }
            if tasks[c.id] == nil { break }
            do { try await Task.sleep(for: .milliseconds(15)) } catch { return nil }
        }
        return cached(c)
    }

    func prefetch(_ window: [MusicCollection]) {
        let keep = Set(window.map(\.id))
        windowIDs = keep
        for (id, task) in tasks where !keep.contains(id) && id != pinned && id != playbackNextID && activeReaders[id] == nil {
            task.cancel(); tasks[id] = nil; taskTokens[id] = nil; boundedTasks.remove(id)
        }
        for c in window where cached(c) == nil && tasks[c.id] == nil { _ = start(c) }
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
        let task = Task<[Song], Never>(priority: priority) { @MainActor in
            defer {
                if self.taskTokens[id] == token {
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
            do { library = try await c.songs(); complete = c.isCatalog }
            catch let partial as IncompleteTracklist { library = partial.songs }
            catch { library = [] }
            guard !Task.isCancelled, generation == self.generation,
                  fingerprint == self.fingerprint(c) else { return [] }
            var songs = library
            if let fuller = await c.catalogSongs(librarySongs: library), fuller.count >= library.count {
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


/// t335u: the detail page's background colour = a static snapshot of the home screen taken at open (before the
/// tiles are pushed away), captured at 0.2× scale and pre-blurred once with Core Image, so nothing is re-blurred
/// per frame. Shown under the detail content with a paper wash for legibility (white-family in light, dark paper in dark).
@MainActor
final class GridBackdrop: ObservableObject {
    static let shared = GridBackdrop()
    static let blur: CGFloat = 40          // pt (8 px at the 0.2× capture scale)
    static let wash: Double = 0.6          // paper veil over the blurred covers
    static let scale: CGFloat = 0.2
    @Published private(set) var image: UIImage?
    /// mean relative luminance of the washed backdrop (what the detail text actually sits on)
    private(set) var pageLuminance: CGFloat = ThemeColor.pageLuminance
    private let context = CIContext(options: [.cacheIntermediates: false])
    private static let work = DispatchQueue(label: "vinyl.backdrop", qos: .userInitiated)
    private var generation = 0

    func capture() {
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first(where: \.isKeyWindow) else { return }
        let t0 = Date()
        let format = UIGraphicsImageRendererFormat(); format.scale = Self.scale; format.opaque = true
        let shot = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        guard let cg = shot.cgImage else { return }
        let input = CIImage(cgImage: cg)
        // t573u: the blur render runs on a background queue (it used to block the main thread right as the open
        // animation starts). The image is only visible once contentAlpha fades in (≥ 4/30 s later).
        generation += 1
        let gen = generation, ctx = context, sigma = Double(Self.blur * Self.scale) / 2
        Self.work.async {
            let blurred = input.clampedToExtent()
                .applyingGaussianBlur(sigma: sigma)
                .cropped(to: input.extent)
            guard let out = ctx.createCGImage(blurred, from: input.extent) else { return }
            let img = UIImage(cgImage: out, scale: GridBackdrop.scale, orientation: .up)
            DispatchQueue.main.async {
                let b = GridBackdrop.shared
                if b.generation == gen { b.image = img }
            }
        }
        var px = [UInt8](repeating: 0, count: 4)
        let avg = input.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: input.extent)])
        context.render(avg, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        let w = CGFloat(Self.wash)
        let dark = window.traitCollection.userInterfaceStyle == .dark
        // Mix toward the same paper veil drawn in DetailBackdrop (not always white).
        let pr: CGFloat = dark ? 28.0 / 255 : 244.0 / 255
        let pg: CGFloat = dark ? 27.0 / 255 : 241.0 / 255
        let pb: CGFloat = dark ? 26.0 / 255 : 238.0 / 255
        func mix(_ v: UInt8, _ paper: CGFloat) -> CGFloat { w * paper + (1 - w) * CGFloat(v) / 255 }
        pageLuminance = ThemeColor.RGB(r: mix(px[0], pr), g: mix(px[1], pg), b: mix(px[2], pb)).luminance
        if TrackPrefetch.log { print("[t335u] backdrop mean luminance \(String(format: "%.2f", pageLuminance))") }
        if TrackPrefetch.log { print("[t335u] backdrop captured in \(Int(Date().timeIntervalSince(t0) * 1000))ms") }
    }
}

struct DetailBackdrop: View {
    @ObservedObject private var backdrop = GridBackdrop.shared
    var body: some View {
        DS.paper        // neutral fallback (no snapshot yet); follows system appearance
            .overlay {
                if let image = backdrop.image {
                    Image(uiImage: image).resizable().interpolation(.medium).scaledToFill()
                }
            }
            .overlay { DS.paper.opacity(GridBackdrop.wash) }
            .clipped()
            .ignoresSafeArea()
            .allowsHitTesting(false)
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

/// 343 (user): 收藏 layout — true = the stacked crate (叠架, CrateView); false = the 2-column case grid (≤ 342)
enum FavLayout {
    static let stacked = true
    /// 346 (user t1213u screenshot): true = the flat cascade (CascadeView); false = the 343–345 jewel-case crate (CrateView)
    static let cascade = true
}

struct FavoritesView: View {
    static let gap: CGFloat = 18, rowGap: CGFloat = 18   // 319: 2-column case grid; 326: row gap = column gap (the disc reaches the cell edge, so both visual gaps are 18 pt)
    @EnvironmentObject private var music: AppleMusicStore
    /// 334 (perf): NOT observed. As an @EnvironmentObject every zm publish (each zoom-driver frame, flip, closing…)
    /// re-ran this whole body + the grid's ForEach during 收藏 opens / closes (the close's first frame spent ~25 ms
    /// here). The few reactive reads live in small observing views: FavTopBarRow, FavZoomEvents,
    /// ExternalTileHide (now-playing id mirrored via onReceive). Read-at-tap uses (zm.presented in buttons) don't need observation.
    let zm: LibraryZoomModel
    var onOpen: (MusicCollection) -> Void
    var onOpenAt: ((MusicCollection, CGRect, [String: CGRect], [MusicCollection]) -> Void)? = nil   // t506u / t513u (frames for push) / t517u (paging list)
    @State private var tileFrames = TileFrameStore()
    @Environment(\.displayScale) private var displayScale
    @State private var tuckedID: String? = nil   // 327
    @State private var tuckRoll: Double = PeekDisc.roll   // 334: −12° only for the close slide-out
    @State private var nowPlayingID: String? = nil   // 334: zm.nowPlayingCollection?.id mirrored (zm isn't observed here)
    @Namespace private var pinNS   // 333: grid cell ↔ pinned stack
    @State private var revealHidden: Set<String> = []   // 329: tab-switch reveal
    @State private var revealOrder: [String: Int] = [:]

    /// t283: starred albums (albums only). 333: the grid excludes the pinned ones (they sit in the stack above)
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
    /// 343: the stacked crate's front case → the whole-case zoom (every album maps to the front slot: when the detail
    /// pages to another album the crate follows it, so the close lands on that album's case in the same slot)
    private func openCrate(_ c: MusicCollection, _ cover: CGRect) {
        guard !zm.presented else { return }
        zm.caseEntry = true
        zm.fromFavorites = true
        let rect = cover.width > 0 ? cover : CGRect(x: UIScreen.main.bounds.midX - 40, y: UIScreen.main.bounds.midY - 40, width: 80, height: 80)
        let list = pagingItems
        var frames: [String: CGRect] = [:]
        for i in list { frames[i.id] = rect }
        if let onOpenAt {
            onOpenAt(c, rect, frames, list)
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
                             zm.nowPlayingCollection = c; zm.browseAutoplayID = nil
                             Task { await music.playCollection(c, shuffle: false) }
                         },
                         hide: {})
            .menuItemDefaults()
    }

    var body: some View {
        NavigationStack {
            Group {
                if !music.authorized && music.displayedLovedItems.isEmpty && music.lovedItems.isEmpty {   // 343: unauthorized → the demo albums (never blank)
                    EmptyNotice(text: L("连接 Apple Music") + "\n" + L("连接后，你在 Side.A 上收藏的专辑将显示在这里。"),
                                globalCenterY: zm.gridFrame.midY)   // 310: was ContentUnavailableView
                } else if music.displayedLovedItems.isEmpty && music.lovedItems.isEmpty {
                    EmptyNotice(text: L("还没有收藏专辑\n点击专辑右上角的 ☆，即可添加收藏。"),
                                globalCenterY: zm.gridFrame.midY)
                        .transition(.opacity)
                } else if FavLayout.stacked && FavLayout.cascade {
                    // 346 (user t1213u): big flat covers cascading down the page, each ~29 % of a cover lower than the one
                    // above and in front of it; vertical paging one cover at a time; tap → the plain cover zoom
                    CascadeView(items: pagingItems, frames: tileFrames, zm: zm, onOpen: openCascade, onReorder: { music.reorderLoved($0) }, menu: { c in menu(c) })
                        .transition(.opacity)
                } else if FavLayout.stacked {
                    // 343 (user: 收藏 → 叠架, CRATTO-like): the front case stands, the ones behind rise and lean back,
                    // a vertical drag flips the front one forward onto the pile below (and back up), one by one with
                    // a light tick; tap the front case → the same whole-case zoom as a 收藏 tile. The 2-column grid
                    // below stays in code (FavLayout.stacked = false switches back).
                    CrateView(items: pagingItems, zm: zm, onOpen: openCrate)
                        .padding(.bottom, 118)   // the shared bottom bar (mini player + tab bar), as the grid's content margin
                        .transition(.opacity)
                } else {
                    ScrollView {
                      VStack(spacing: Self.rowGap) {
                        // 333: pinned stack (hidden when nothing is pinned)
                        if !pinnedItems.isEmpty {
                            FavPinStack(zm: zm, items: pinnedItems, frames: tileFrames, open: openTile, menu: { c in menu(c) }, ns: pinNS)
                                .transition(.opacity)
                        }
                        // 319: 2 per row of the home grid's jewel cases (prerendered chrome, the cover as the booklet); the
                        // reported frame is the booklet's, which is what the whole-case flight starts from / lands on
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.gap), count: 2), spacing: Self.rowGap) {
                            ForEach(items) { c in
                                Button {
                                    // 327: the disc slides into the case first (0.25 s, completion-driven), then the zoom
                                    guard tuckedID == nil, !zm.presented else { return }
                                    tuckRoll = PeekDisc.roll   // 334: slide-in keeps its −25° (untucked → no visible change)
                                    withAnimation(.easeInOut(duration: 0.25), completionCriteria: .logicallyComplete) {
                                        tuckedID = c.id
                                    } completion: {
                                        guard !zm.presented else { return }
                                        openTile(c)
                                        // never left tucked if the open didn't happen
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                                            if !zm.presented && tuckedID != nil { withAnimation(PeekDisc.out) { tuckedID = nil } }
                                        }
                                    }
                                } label: {
                                    DiscPeekCell(collection: c, tucked: tuckedID == c.id,
                                                 revealHidden: revealHidden.contains(c.id),
                                                 revealDelay: Double(revealOrder[c.id] ?? 0) * 0.06, tuckRoll: tuckRoll) {   // 326: the CD peeks out to the right behind the case
                                        JewelCaseCell(cover: ArtworkFill(artwork: c.artwork, official: c.officialQuery, useDisplaySize: true)
                                                        .clipped()
                                                        .overlay { PaperGrainOverlay() }   // t79u: same paper as detail / flight
                                                        .reportTileFrame(c.id, into: tileFrames),
                                                      large: true)
                                            .matchedGeometryEffect(id: c.id, in: pinNS)   // 333: pin / unpin move
                                    }
                                        .modifier(ExternalTileHide(id: c.id))
                                        .modifier(ExternalPushAway(id: c.id))
                                }
                                .buttonStyle(TileTapStyle())   // 335 (t1118u): .plain dimmed the whole cell while pressed → the case went see-through over its disc
                                .accessibilityLabel("\(c.title)，\(c.artist)")
                                // t283: the same long-press menu + preview as home (unstar here removes the tile)
                                .contextMenu {
                                    menu(c)
                                } preview: {
                                    ArtworkFill(artwork: c.artwork, official: c.officialQuery)
                                        .frame(width: 280, height: 280)
                                        .clipShape(RoundedRectangle(cornerRadius: DS.gridCoverCorner(scale: displayScale) * 280 / 76.5))
                                }
                            }
                        }
                        .animation(.spring(duration: 0.4, bounce: 0), value: items.map(\.id))
                      }
                        .animation(.spring(duration: 0.4, bounce: 0), value: pinnedItems.map(\.id))
                        .padding(.horizontal, DS.contentInset)
                        .padding(.top, 19)   // t543u: same top bar as home now, so the same 19pt puts the first row at y 137
                        .padding(.bottom, 8)
                    }
                }
            }
            .pageTopBar {
                FavTopBarRow()   // 334: observes zm on its own (same modifiers as before)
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
            // 327: the close has landed (page gone) → the disc slides back out to the right
            .onReceive(zm.$nowPlayingCollection.map { $0?.id }.removeDuplicates()) { nowPlayingID = $0 }
            .modifier(FavZoomEvents(onPresented: { now in
                guard !now, tuckedID != nil else { return }
                // 334 (user): gentler close slide-out. The roll swap −25° → −12° happens while the disc is still fully
                // behind the case (no animation), then the slide-out starts 0.05 s later on its own spring.
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { tuckRoll = PeekDisc.closeRoll }
                DispatchQueue.main.asyncAfter(deadline: .now() + PeekDisc.closeDelay) {
                    guard !zm.presented, tuckedID != nil else { return }
                    withAnimation(PeekDisc.closeOut) { tuckedID = nil }
                }
            }, onTab: { old, new in
            // 329 (user): 首页 → 收藏: the on-screen discs start behind their cases and slide out one after another
            // (row by row, left then right; 0.25 s each, 0.05 s stagger). Off-screen cells are never hidden. Once per switch.
                guard new == .favorites, old == .library, !zm.presented else { return }
                let screen = UIScreen.main.bounds
                var order: [String: Int] = [:]
                for c in items {
                    guard let r = tileFrames.frames[c.id] else { continue }
                    if r.maxY > 0 && r.minY < screen.height { order[c.id] = order.count }
                }
                if order.isEmpty { for c in items.prefix(8) { order[c.id] = order.count } }
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { revealOrder = order; revealHidden = Set(order.keys) }
                DispatchQueue.main.async { revealHidden = [] }   // each cell animates with its own delay
            }))
            .toolbar(.hidden, for: .navigationBar)
        }
        .tint(.primary)
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }
}

/// 334 (perf): the 收藏 page's reactive zm reads, split out so FavoritesView itself doesn't observe zm
private struct FavTopBarRow: View {
    @EnvironmentObject private var zm: LibraryZoomModel
    var body: some View {
        // Keep the original 收藏 top reservation, but draw ONE shared native
        // chrome above both pages. Two independently animated tab hosts caused
        // ambiguous visibility; do not remount either page to change search.
        Color.clear.frame(height: DS.barButtonSize + 6)
            .allowsHitTesting(false)
    }
}
private struct FavZoomEvents: ViewModifier {
    @EnvironmentObject private var zm: LibraryZoomModel
    let onPresented: (Bool) -> Void
    let onTab: (AppTab, AppTab) -> Void
    func body(content: Content) -> some View {
        content
            .onChange(of: zm.presented) { _, now in onPresented(now) }
            .onChange(of: zm.tab) { old, new in onTab(old, new) }
    }
}

/// 333 (user): 收藏 pinned stack — up to 3 jewel cases overlapping with small individual tilts (Xiaoyuzhou-style).
/// Horizontal swipe sends the front card to the back (springy); tap on the front card = the same whole-case zoom as
/// the grid (its booklet frame is reported into the 收藏 frame store, so the close lands back here).
/// Front card is flat (0°) so the flight's first frame matches it; only the cards behind carry tilts.
enum FavPinStackStyle {
    static var cardWidth: CGFloat { min(210, UIScreen.main.bounds.width * 0.52) }
    static let spring = Animation.spring(response: 0.45, dampingFraction: 0.7)
    // depth 0 = front; behind cards peek out to the right, alternating small tilts
    static let tilt: [Double] = [0, 6, -5]
    static let dx: [CGFloat] = [0, 34, 62]
    static let dy: [CGFloat] = [0, -6, 4]
    static let scale: [CGFloat] = [1, 0.92, 0.85]
    /// pin / unpin move (grid cell ↔ stack front)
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
struct FavPinStack<Menu: View>: View {
    let zm: LibraryZoomModel   // 334: not observed (only read inside the swipe gesture)
    let items: [MusicCollection]
    let frames: TileFrameStore
    let open: (MusicCollection) -> Void
    @ViewBuilder let menu: (MusicCollection) -> Menu
    @State private var front = 0          // index into items of the front card
    @State private var dragX: CGFloat = 0
    /// 335: the swipe spring is still moving the cards (the tile frame the zoom takes off from is the resting one, so a
    /// tap now took off from where the card WILL be, not where it was drawn) → the tap waits for the settle
    @State private var settling = false
    @State private var pendingTap: MusicCollection? = nil
    let ns: Namespace.ID   // 333: shared with the 收藏 grid → pin / unpin moves the case between them
    private typealias S = FavPinStackStyle

    var body: some View {
        let n = items.count
        ZStack {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, c in
                let depth = n == 0 ? 0 : (i - front % n + n) % n
                let isFront = depth == 0
                let lift = isFront ? dragX : 0
                JewelCaseCell(cover: ArtworkFill(artwork: c.artwork, official: c.officialQuery, useDisplaySize: true)
                                .clipped()
                                .overlay { PaperGrainOverlay() }   // t79u: same paper as detail / flight
                                .reportTileFrame(c.id, into: frames),
                              large: true)
                    .frame(width: S.cardWidth)
                    .matchedGeometryEffect(id: c.id, in: ns)   // 333: flies here from its grid cell on 置顶
                    .scaleEffect(S.scale[depth], anchor: .center)
                    .rotationEffect(.degrees(S.tilt[depth] + Double(lift / 22)), anchor: .bottom)
                    .offset(x: S.dx[depth] + lift, y: S.dy[depth])
                    .zIndex(Double(3 - depth))
                    .modifier(ExternalTileHide(id: c.id))
                    .contentShape(Rectangle())
                    .allowsHitTesting(isFront)
                    .onTapGesture {
                        guard abs(dragX) < 1 else { return }
                        if settling && HandoffFix.on { pendingTap = c } else { open(c) }
                    }
                    .contextMenu { menu(c) }
                    .accessibilityLabel("\(c.title)，\(c.artist)")
                    .accessibilityAddTraits(.isButton)
            }
        }
        .offset(x: -S.dx[min(max(n - 1, 0), 2)] / 2)   // the fan, not the front card alone, is centred
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 12)
                .onChanged { v in
                    guard n > 1, !zm.presented, abs(v.translation.width) > abs(v.translation.height) else { return }
                    dragX = v.translation.width
                }
                .onEnded { v in
                    guard n > 1 else { return }
                    let flick = abs(v.predictedEndTranslation.width) > 160 || abs(dragX) > 70
                    settling = true
                    withAnimation(S.spring) {
                        if flick { front = (front + 1) % n }   // front card goes to the back, the next one comes forward
                        dragX = 0
                    } completion: {
                        settling = false
                        if let c = pendingTap { pendingTap = nil; if !zm.presented { open(c) } }
                    }
                }
        )
        .onChange(of: items.map(\.id)) { _, ids in
            if front >= ids.count { front = 0 }
        }
        .sensoryFeedback(.selection, trigger: front)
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
        let longer = max(UIScreen.main.bounds.width, UIScreen.main.bounds.height)
        let g: (dir: CGSize, dist: CGFloat)? = {
            guard let a = zm.externalOrigin, let me = zm.extPushFrames[id] else { return nil }
            let dx = me.midX - a.midX, dy = me.midY - a.midY
            if abs(dx) < 0.5 && abs(dy) < 0.5 { return nil }
            let d = max(sqrt(dx * dx + dy * dy), 1)
            return (CGSize(width: dx / d, height: dy / d), d)
        }()
        let t = g.map { min($0.dist / longer, 1) } ?? 0
        let r = TilePushAway.peakBlur
        // Shared driver with the occluder: the same extPushP / extPushOpacity, not a Bool 0/1
        // that a newly inserted layer would only see at the destination.
        content
            .modifier(PushDisplacement(progress: g != nil ? zm.extPushP : 0,
                                       vector: g.map { CGSize(width: $0.dir.width * longer * TilePushAway.factor,
                                                              height: $0.dir.height * longer * TilePushAway.factor) } ?? .zero,
                                       maxBlur: r.lowerBound + (r.upperBound - r.lowerBound) * t,
                                       minScale: minScale))
            .opacity((g == nil || !fade) ? 1 : zm.extPushOpacity)
    }
}

/// t543u: one top bar for 首页 and 收藏. Left logo and right search / settings unchanged (t544u);
/// the app name in the middle became a native segmented 首页 / 收藏 switch; search ↔ settings gap tightened (t545u).
/// 471: keep top / mini chrome in light appearance when the crate wash forces a
/// dark color scheme (so glass glyphs stay dark on the light glass pills).
private struct CrateChromeLight: ViewModifier {
    var active: Bool
    @Environment(\.colorScheme) private var inheritedColorScheme
    func body(content: Content) -> some View {
        // A conditional content branch rebuilds the whole native top/bottom
        // bar when changing tabs. Preserve its identity and update only tint.
        content.environment(\.colorScheme, active ? .light : inheritedColorScheme)
    }
}

struct AppTopBar: View {
    @EnvironmentObject private var music: AppleMusicStore
    @EnvironmentObject private var zm: LibraryZoomModel
    @Environment(\.openURL) private var openURL
    @AppStorage(ArtistGrouping.key) private var groupByArtist = false   // 306
    private func toggleGrouping() {
        if zm.tab != .library { var t = Transaction(); t.disablesAnimations = true; withTransaction(t) { zm.tab = .library } }
        withAnimation(.easeInOut(duration: 0.3)) { groupByArtist.toggle() }
        ZoomLog.log("HOME grouping → \(groupByArtist ? "by artist" : "mixed")")
    }
    static let searchInTopBar = false       // 294: search lives bottom-right next to the mini player

    var body: some View {
        HStack(spacing: 0) {
            // 323: the top-left button (old grid ⇄ case-row toggle / connect badge) is deleted — it flashed at launch
            // while authorization was still unknown (needsConnect true for a moment). Connect lives on the bottom card.
            Spacer(minLength: 0)
            // 294 (t750u): search moved to the bottom-right, beside the mini player (LibraryView bottom bar)
            if Self.searchInTopBar {
            GlassCircleButton(systemImage: "magnifyingglass", accessibilityText: L("搜索")) {
                guard music.authorized else { connectMusic(); return }
                if zm.tab != .library {
                    zm.tab = .library
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { zm.searchFocusTick &+= 1; zm.inlineSearch = true }
                } else {
                    zm.searchFocusTick &+= 1; withAnimation(InlineSearchBar.motion) { zm.inlineSearch = true }
                }
            }
            .padding(.trailing, 10)   // t548u: 4 was too tight
            }
            GlassCircleButton(systemImage: "gearshape", accessibilityText: L("设置")) { zm.showSettings = true }
                .task {   // t574u: `--debug-settings` (simulator only) opens the sheet once for a screenshot
                    #if targetEnvironment(simulator)
                    guard ProcessInfo.processInfo.arguments.contains("--debug-settings"), !DebugOnce.settings else { return }
                    DebugOnce.settings = true
                    try? await Task.sleep(for: .seconds(1))
                    zm.showSettings = true
                    #endif
                }
                // t635u: the sheet itself is presented by ContentView (see there)
        }
        // background (not overlay) so the round buttons win any touch overlap at the edges
        .background {
            // t551u / t555u: the system tab bar itself (UITabBar) moved to the top — system glass + selection.
            // Its platter is a fixed ~67pt tall (measured in the simulator: frame-wide minus ~43pt, top-aligned),
            // so it gets laid out at its own size and scaled uniformly to 44pt instead of being squashed.
            NativeTopTabBar(titles: [L("首页"), L("收藏")],
                            selected: Binding(get: { zm.tab == .favorites ? 1 : 0 },
                                              set: { zm.tab = $0 == 1 ? .favorites : .library }))
                // t564u: the host measures the real platter at runtime (iOS 26 vs 27 differ) and fits it to 44pt
                // 298: wider for longer (non-Chinese) labels — both pills stay equal (UITabBar slots are equal width),
                // never narrower than the Chinese layout
                .frame(width: 150 * TopTabHost.naturalWidth(for: [L("首页"), L("收藏")]) / 247, height: DS.barButtonSize)
        }
        .padding(.horizontal, DS.contentInset)
        .padding(.top, 6)
    }

    private func connectMusic() {
        switch music.authorization {
        case .denied, .restricted:
            music.markConnectionRequested()
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        case .authorized:
            Task { await music.refreshHome() }
        default:
            Task { await music.connect() }
        }
    }
}

/// t657u: settings footer record. Drag spins it around its centre (follows the finger's angle); on release it keeps
/// turning with the release angular velocity and decays exponentially to a stop. Same disc look as the detail page.
/// 358 (t65u): decorative only (app_icon_label) — not a playback control. A standing
/// `TimelineView(.animation)` can keep ticking with the settings sheet's own animations
/// even when `paused` is set, which reads as the footer CD spinning on its own.
/// Idle (and Reduce Motion) uses a frozen `angle` with no Timeline. Fling decay is
/// unchanged, does not reset to 0, and does not follow isPlaying / demoPlaying.
/// MiniDiscRotation and the detail disc's spinClock are intentionally untouched.
struct SpinnableRecord: View {
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var angle: Double = 0            // resting / dragged angle (degrees)
    @State private var lastTouch: Double?           // finger angle at the previous drag sample
    @State private var lastTime: Date?
    @State private var velocity: Double = 0         // deg/s, smoothed over the drag
    @State private var decayStart: Date?
    @State private var a0: Double = 0
    @State private var v0: Double = 0
    private static let k: Double = 1.4              // decay rate (1/s)

    @ViewBuilder
    private func disc(at degrees: Double) -> some View {
        VinylDiscView(angle: .degrees(degrees), pull: 1, coverName: "app_icon_label", showsShadow: false)
            .scaleEffect(size / DS.disc)
            .frame(width: size, height: size)
    }

    var body: some View {
        Group {
            if decayStart != nil && !reduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: false)) { tl in
                    disc(at: shown(at: tl.date))
                }
            } else {
                disc(at: angle)
            }
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .highPriorityGesture(drag)
        .task(id: decayStart) {
            guard let s = decayStart, !reduceMotion else { return }
            let dur = log(max(1, abs(v0) / 4)) / Self.k     // until it is slower than 4°/s
            try? await Task.sleep(for: .seconds(dur))
            guard decayStart == s else { return }
            angle = decay(at: s.addingTimeInterval(dur)); decayStart = nil
        }
        .accessibilityHidden(true)
    }

    private func decay(at d: Date) -> Double {
        guard let s = decayStart else { return angle }
        let t = max(0, d.timeIntervalSince(s))
        return a0 + v0 / Self.k * (1 - exp(-Self.k * t))
    }
    private func shown(at d: Date) -> Double { decayStart == nil ? angle : decay(at: d) }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { g in
                let c = CGPoint(x: size / 2, y: size / 2)
                let a = atan2(g.location.y - c.y, g.location.x - c.x) * 180 / .pi
                let now = Date()
                if decayStart != nil { angle = decay(at: now); decayStart = nil }   // catch it
                if let p = lastTouch, let t = lastTime {
                    var d = a - p
                    if d > 180 { d -= 360 } else if d < -180 { d += 360 }
                    angle += d
                    let dt = max(1.0 / 240, now.timeIntervalSince(t))
                    velocity = velocity * 0.6 + (d / dt) * 0.4
                } else {
                    velocity = 0
                }
                lastTouch = a; lastTime = now
            }
            .onEnded { _ in
                let stale = lastTime.map { Date().timeIntervalSince($0) > 0.12 } ?? true   // held still before lifting
                let v = stale ? 0 : max(-2400, min(2400, velocity))
                lastTouch = nil; lastTime = nil; velocity = 0
                guard !reduceMotion, abs(v) > 20 else { return }
                a0 = angle; v0 = v; decayStart = Date()
            }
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

    var body: some View {
        GeometryReader { geometry in
            let frame = geometry.frame(in: .global)
            let requestedY = globalCenterY ?? frame.midY
            let candidate = requestedY - frame.minY
            let localCenterY = (0...geometry.size.height).contains(candidate)
                ? candidate : geometry.size.height / 2
            Text(text)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.horizontal, 40)
                .frame(maxWidth: .infinity)
                .position(x: geometry.size.width / 2, y: localCenterY)
        }
    }
}

/// 308: one medium impact the moment an album open starts; generator kept prepared so it lands on the tap.
@MainActor enum OpenHaptic {
    private static let gen: UIImpactFeedbackGenerator = { let g = UIImpactFeedbackGenerator(style: .medium); g.prepare(); return g }()
    static func prepare() { gen.prepare() }
    static func fire() { gen.impactOccurred(); gen.prepare() }
}

enum ArtistGrouping {
    static let key = "vinyl.homeGroupByArtist"
    struct Group { let name: String; let indices: [Int] }
    /// one group per primary artist string; artists by album count (desc), ties by name; albums keep home order (pins first)
    static func groups(_ list: [MusicCollection]) -> [Group] {
        var order: [String] = []
        var map: [String: [Int]] = [:]
        for (i, c) in list.enumerated() {
            if case .librarySongs = c { continue }
            let raw = c.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = raw.isEmpty ? L("未知艺人") : raw
            if map[name] == nil { order.append(name) }
            map[name, default: []].append(i)
        }
        return order.map { Group(name: $0, indices: map[$0]!) }.sorted {
            $0.indices.count != $1.indices.count ? $0.indices.count > $1.indices.count
                : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
    static func countText(_ n: Int) -> String {
        n == 1 ? L("1 张专辑") : String(format: L("%lld 张专辑"), n)
    }
}

struct TopBarBadge: View {
    let systemImage: String
    var body: some View {
        let glyph = Image(systemName: systemImage)
            .font(.system(size: DS.barButtonGlyph, weight: .medium))
            .imageScale(.large)
            .foregroundStyle(DS.ink)
            .frame(width: DS.barButtonSize, height: DS.barButtonSize)
        Group {
            if #available(iOS 26.0, *) {
                glyph.glassEffect(.regular, in: .circle)
            } else {
                glyph.background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.65), lineWidth: 0.8))
            }
        }
        .contentShape(.circle)
        .accessibilityLabel("Vinyl")
        .accessibilityAddTraits(.isImage)
    }
}

/// t551u: a standalone UITabBar with title-only items, placed in the top bar. Apple's own look and selection.
/// t564u: the platter height differs by iOS version (≈67pt on 26.5, different on 27.x), so the host lays the bar
/// out at its natural size, finds the glass platter, and scales it uniformly so the platter is exactly as tall as
/// the host (44pt), centered. Titles are re-centered in the platter by measurement too.
struct NativeTopTabBar: UIViewRepresentable {
    let titles: [String]
    @Binding var selected: Int
    func makeUIView(context: Context) -> TopTabHost {
        let host = TopTabHost(naturalWidth: TopTabHost.naturalWidth(for: titles))
        let bar = host.bar
        bar.items = titles.enumerated().map {
            let item = UITabBarItem(title: $0.element, image: nil, tag: $0.offset)
            item.setTitleTextAttributes([.font: TopTabHost.titleFont], for: .normal)
            item.setTitleTextAttributes([.font: TopTabHost.titleFont], for: .selected)
            return item
        }
        bar.tintColor = .label
        bar.selectedItem = bar.items?[selected]
        bar.delegate = context.coordinator
        return host
    }
    func updateUIView(_ host: TopTabHost, context: Context) {
        context.coordinator.parent = self
        if host.bar.selectedItem?.tag != selected { host.bar.selectedItem = host.bar.items?[selected] }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    final class Coordinator: NSObject, UITabBarDelegate {
        var parent: NativeTopTabBar
        init(_ p: NativeTopTabBar) { parent = p }
        func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) { parent.selected = item.tag }
    }
}

final class TopTabHost: UIView {
    static let titleFont = UIFont.systemFont(ofSize: 22, weight: .semibold)
    let bar = UITabBar()
    private let natural: CGSize
    private var titleDY: CGFloat = 0
    /// 298: 247pt fits the two 2-character Chinese labels; each slot grows by the widest label's extra width (+4pt
    /// margin) so English / Japanese / European labels never truncate. Both slots stay equal (UITabBar distributes).
    /// 332 (profiled): AppTopBar re-evaluates on every zoom-model publish (both 首页 and 收藏 bars) and this text
    /// measurement was its main cost inside the open / close update passes — memoised per title set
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

/// t539u: the search field that replaces the home header row (field + close), like the reference recording
struct InlineSearchBar: View {
    /// t571u: search field in / header out / bottom bar out all run on this one curve, so they move as one
    static let motion = Animation.smooth(duration: 0.3)
    @EnvironmentObject private var zm: LibraryZoomModel
    @FocusState private var focused: Bool
    @State private var keyboardShown = false   // 296
    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(L("搜索专辑"), text: $zm.searchQuery)
                    .focused($focused)
                    .submitLabel(.search)
                    .onSubmit { zm.submitSearch(zm.searchQuery) }
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onChange(of: zm.searchQuery) { _, q in
                        if q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { zm.searchSubmitted = "" }
                    }
                // t541u: inside the capsule = clear text only; closing is the round button on the right
                if !zm.searchQuery.isEmpty {
                    Button { zm.searchQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 17))
                            .foregroundStyle(.tertiary)
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("清除文字"))
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .frame(height: 44)
            .modifier(InlineFieldGlass())
            // t541u: round close button on the right, same glass circle as the header buttons
            GlassCircleButton(systemImage: "xmark", accessibilityText: L("关闭搜索"), ink: .primary) {
                focused = false
                zm.searchQuery = ""; zm.searchSubmitted = ""; zm.searchBackdrop = false
                withAnimation(InlineSearchBar.motion) { zm.inlineSearch = false }
            }
        }
        .tint(.primary)
        // 297: keyboard on every open, no bouncing. 296's retry loop reset focus every 0.25s until keyboardDidShow —
        // which only fires after the ~0.3s keyboard animation — so it kept hiding / re-showing the keyboard. Now:
        // one focus request after mount, and a single retry at 0.45s only if no keyboard has started to show
        // (keyboardWillShow) and the field isn't focused. No onChange ping-pong; the field's identity is stable.
        .defaultFocus($focused, zm.inlineSearch)
        .onChange(of: zm.inlineSearch) { _, active in
            if !active { focused = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            if !keyboardShown { keyboardShown = true; ZoomLog.log("SEARCH keyboard will show") }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            if keyboardShown { keyboardShown = false; ZoomLog.log("SEARCH keyboard will hide (inline=\(zm.inlineSearch))") }
        }
        .onChange(of: focused) { _, f in ZoomLog.log("SEARCH focus=\(f)") }
        // 298 root cause (device log): the misses were re-opens ~0.6s after a close — the previous field was still in
        // its removal transition, SwiftUI cancelled the removal and kept that same view, so `.task` (run once per
        // appear) never ran again and nothing asked for focus. Now the focus routine is keyed on an open counter
        // bumped by every open, so it re-runs for a re-used field as well as a fresh one.
        .task(id: zm.searchFocusTick) {
            ZoomLog.log("SEARCH field focus routine #\(zm.searchFocusTick) (keyboard=\(keyboardShown), focused=\(focused))")
            try? await Task.sleep(for: .seconds(0.06))
            guard zm.inlineSearch, !Task.isCancelled else { return }
            if !focused { focused = true; ZoomLog.log("SEARCH focus set") }
            for tick in 1...2 {   // second chance(s): only while no keyboard has started to show
                try? await Task.sleep(for: .seconds(0.4))
                guard zm.inlineSearch, !keyboardShown, !Task.isCancelled else { return }
                ZoomLog.log("SEARCH retry \(tick) (focused=\(focused))")
                if focused { focused = false; try? await Task.sleep(for: .seconds(0.03)) }
                focused = true
            }
        }
    }
}
private struct InlineFieldGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content.background(Color(.secondarySystemFill), in: Capsule())
        }
    }
}

/// t530u: the mini player on 收藏 rides the same push as the tiles (it used to stay put, with its disc in the way)
struct ExternalBarPushAway: ViewModifier {
    @EnvironmentObject var zm: LibraryZoomModel
    func body(content: Content) -> some View {
        let screen = UIScreen.main.bounds
        let longer = max(screen.width, screen.height)
        let vector: CGSize = {
            guard let a = zm.externalOrigin else { return .zero }
            let dx = screen.midX - a.midX, dy = screen.maxY - 80 - a.midY
            let d = max(sqrt(dx * dx + dy * dy), 1)
            return CGSize(width: dx / d * longer * TilePushAway.factor, height: dy / d * longer * TilePushAway.factor)
        }()
        let active = zm.externalOrigin != nil
        content
            .modifier(BarPushDisplacement(progress: active ? zm.extPushP : 0, vector: vector,
                                          maxBlur: TilePushAway.peakBlur.upperBound))
            // Follow extPushOpacity for the whole return (0 → 1). Gating on the Bool extPushAway
            // switched the expression to a constant 1 the moment away flipped, so a new or
            // newly-revealed bar appeared already faded in.
            .opacity(active ? zm.extPushOpacity : 1)
    }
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

/// 343 perf: re-evaluates only its content when the lid progress changes (the host's body is untouched)
struct LidRead<Content: View>: View {
    @ObservedObject var lid: LidProgress
    @ViewBuilder let content: (CGFloat) -> Content
    var body: some View { content(lid.value) }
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
            let header = "Vinyl zoom log — build \(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"), iOS \(UIDevice.current.systemVersion)\n"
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


// MARK: - 313 crate mode

enum CrateMode { static let key = "vinyl.homeCrate.315" }   // 315: new key → every install starts on the grid


/// clear-plastic jewel-case front: hinge strip on the left, a soft sheen, a hairline rim (4pt continuous corners)
struct CaseGloss: View {
    let side: CGFloat
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        let hinge = max(6, side * 0.055)
        ZStack(alignment: .leading) {
            LinearGradient(colors: [.white.opacity(0.24), .white.opacity(0)], startPoint: .topLeading, endPoint: .center)
            HStack(spacing: 0) {
                LinearGradient(colors: [.white.opacity(0.42), .white.opacity(0.14), .white.opacity(0.30)],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: hinge)
                Rectangle().fill(.white.opacity(0.55)).frame(width: 0.75)
                Spacer(minLength: 0)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.35), lineWidth: 0.75))
        .allowsHitTesting(false)
    }
}

/// the case tray under the lid (seen once it swings open): clear smoky plastic, hinge strip
struct CaseTray: View {
    let side: CGFloat
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        shape.fill(Color.black.opacity(0.10))
            .overlay(shape.strokeBorder(Color.white.opacity(0.35), lineWidth: 0.75))
            .overlay(alignment: .leading) { Rectangle().fill(Color.white.opacity(0.25)).frame(width: max(6, side * 0.055)) }
            .shadow(color: .black.opacity(0.12), radius: 8, y: 5)
            .allowsHitTesting(false)
    }
}

/// lid hinge: around the left edge, opens with pull (crate detail only; grid detail gets the content untouched)
struct CaseLidSwing: ViewModifier {
    let active: Bool
    let pull: CGFloat
    func body(content: Content) -> some View {
        if active {
            content.rotation3DEffect(.degrees(-78 * Double(min(max(pull, 0), 1))), axis: (x: 0, y: 1, z: 0),
                                     anchor: .leading, perspective: 0.45)
        } else {
            content
        }
    }
}

struct CaseFace: View {
    let c: MusicCollection
    let side: CGFloat
    var body: some View {
        // 316: the same Discography jewel case as the home grid (prerendered chrome, the large pair), square booklet;
        // the case (side wide, 125/142 of that tall) stands on the bottom of the side × side slot
        JewelCaseCell(cover: ArtworkFill(artwork: c.artwork, official: c.officialQuery).clipped()
            .overlay { PaperGrainOverlay() }, large: true)   // t79u: same paper as detail / flight
            .frame(width: side, height: side * JewelCase.caseHeight / JewelCase.caseWidth)
            .frame(width: side, height: side, alignment: .bottom)
    }
    /// the booklet (cover) rect inside a case slot — the zoom starts / lands on it
    static func coverRect(in slot: CGRect) -> CGRect {
        let k = slot.width / JewelCase.caseWidth
        let top = slot.maxY - JewelCase.caseHeight * k
        return CGRect(x: slot.minX + JewelCase.bookletLeft * k, y: top + (JewelCase.caseHeight - JewelCase.bookletSize) / 2 * k,
                      width: JewelCase.bookletSize * k, height: JewelCase.bookletSize * k)
    }
}

/// 315: one crate case as a slab with thickness (caseDepth 10.4 mm of its 125 mm height), posed from its distance to
/// the (animated) crate position. Cases behind: raised, smaller, darker, leaning back 7°. The front case falls
/// forward about its pinned bottom edge and STOPS at `maxFall` (lying almost flat just below the upright one, as in the
/// user's reference); older ones stack there as slabs 4 pt apart and fade. Face and edge are two projective layer
/// transforms with one shared camera (eye above the crate) — no shadow / filter passes, no per-frame view rebuilds
/// beyond this view.
/// 345 (user t1213u): 收藏 crate pose — true = tight pile (thin rise, slight shrink, every case behind leaning back
/// `lean`°); false = the 343/344 pose (10.5 % rise, 5.5 % shrink per case, 6 behind)
enum CrateStyle {
    static let tight = true
    static let depth: CGFloat = 9        // cases drawn behind the front one (the last fades)
    static let rise: CGFloat = 0.062     // of the case side, per case behind
    static let shrink: CGFloat = 0.018   // per case behind
    static let lean: Double = 9          // degrees back, same for the whole pile
}

struct CaseSlab: View, Animatable {
    let c: MusicCollection
    let side: CGFloat
    let index: Int
    var position: CGFloat
    var animatableData: CGFloat { get { position } set { position = newValue } }
    static let maxFall: Double = 76          // degrees forward for the newest fallen case, never past
    static let stackStep: Double = 2.5       // 316: each older one leans 2.5° less → a stack of thin tilted slabs
    static let perspective: CGFloat = 0.13   // weak lens; vanishing point `eye` sides above the bottom edge
    static let eye: CGFloat = 2.5

    /// view-local → screen: about the bottom edge by `angle` (negative = top toward the viewer), shared camera
    static func pose(_ angle: Double, side: CGFloat) -> CATransform3D {
        var m = CATransform3DMakeTranslation(-side / 2, -side, 0)
        m = CATransform3DConcat(m, CATransform3DMakeRotation(CGFloat(angle * .pi / 180), 1, 0, 0))
        m = CATransform3DConcat(m, CATransform3DMakeTranslation(0, side * eye, 0))
        var p = CATransform3DIdentity; p.m34 = -perspective / side
        m = CATransform3DConcat(m, p)
        m = CATransform3DConcat(m, CATransform3DMakeTranslation(0, -side * eye, 0))
        return CATransform3DConcat(m, CATransform3DMakeTranslation(side / 2, side, 0))
    }

    var body: some View {
        let d = CGFloat(index) - position
        let t = CrateStyle.tight
        let behind = min(max(d, 0), t ? CrateStyle.depth : 6)
        let fall = min(max(-d, 0), 1)
        let older = min(max(-d - 1, 0), 5)
        // 345 (user t1213u, 收藏 = a tight pile, each case a little lower than the one behind it, every top showing):
        // the cases behind all lean back the same few degrees, rise by a thin strip each and barely shrink, so 8–9 tops
        // read as one crate; the front case stays upright (its open / close rect is unchanged). ≤ 344 values kept (tight = false).
        let lean = t ? CrateStyle.lean * Double(min(behind, 1)) : 7 * Double(min(behind, 1))
        let angle = d >= 0 ? lean : -Self.maxFall * Double(fall) + Self.stackStep * Double(older)
        let y = d >= 0 ? -behind * side * (t ? CrateStyle.rise : 0.105) : 0   // 316: bottom edges stay pinned
        let scale = d >= 0 ? 1 - (t ? CrateStyle.shrink : 0.055) * behind : 1
        let far = t ? CrateStyle.depth - 1 : 5
        let fade = d > far ? max(0, far + 1 - d) : (older > 3 ? max(0, 4 - older) : 1)
        let shade = d >= 0 ? (t ? 0.035 : 0.05) * Double(behind) : 0.12 * Double(fall)
        let thick = max(3, side * 0.014)   // 316: a thin slab (~4 pt), not the 10.4 mm case
        // the edge: perpendicular to the face along its top edge, going back (−z) by the case's depth
        var edge = CATransform3DMakeTranslation(-side / 2, 0, 0)
        edge = CATransform3DConcat(edge, CATransform3DMakeRotation(-.pi / 2, 1, 0, 0))
        edge = CATransform3DConcat(edge, CATransform3DMakeTranslation(side / 2, side - side * JewelCase.caseHeight / JewelCase.caseWidth, 0))   // the case's top edge
        edge = CATransform3DConcat(edge, Self.pose(angle, side: side))
        return ZStack(alignment: .topLeading) {
            // 316: a jewel-case slab edge tinted by the album: the cover's top band (same cached image), darkened, under
            // the clear shell's edge highlights
            ArtworkFill(artwork: c.artwork, official: c.officialQuery)
                .frame(width: side, height: side)
                .frame(width: side, height: thick, alignment: .top)
                .clipped()
                .overlay(Color.black.opacity(0.28))
                .overlay(LinearGradient(stops: [.init(color: .white.opacity(0.55), location: 0), .init(color: .white.opacity(0), location: 0.3),
                                                .init(color: .white.opacity(0), location: 0.75), .init(color: .white.opacity(0.35), location: 1)],
                                        startPoint: .top, endPoint: .bottom))
                .projectionEffect(ProjectionTransform(edge))
            CaseFace(c: c, side: side)
                .overlay(alignment: .bottom) {   // only over the case, not the empty top of its square slot
                    if shade > 0.001 { Color.black.opacity(shade).frame(height: side * JewelCase.caseHeight / JewelCase.caseWidth) }
                }
                .projectionEffect(ProjectionTransform(Self.pose(angle, side: side)))
        }
        .frame(width: side, height: side, alignment: .topLeading)
        .scaleEffect(scale, anchor: .bottom)
        .offset(y: y)
        .opacity(Double(fade))
    }
}

/// 313: home as a crate of CD jewel cases (same order as the grid). Drag down flips the front case forward onto the
/// pile (drag up brings it back), momentum + snap, light tick per case; tap the front case to open it.
struct CrateView: View {
    let items: [MusicCollection]
    /// 343 (perf, as FavoritesView 334): NOT observed — every zoom-driver frame would re-run this body and its slabs
    let zm: LibraryZoomModel
    let onOpen: (MusicCollection, CGRect) -> Void
    @State private var position: CGFloat = 0
    @State private var dragStart: CGFloat? = nil
    @State private var slot: CGRect = .zero
    @State private var tick = 0
    static let step: CGFloat = 180   // pt of drag per case (315: 90 → 180, deliberate)
    static let maxFlick = 2           // 315: a flick carries at most 2 cases past the finger's release

    private func clampIndex(_ v: CGFloat) -> CGFloat { min(max(v, 0), CGFloat(max(items.count - 1, 0))) }
    private var current: Int { Int(clampIndex(position).rounded()) }

    var body: some View {
        GeometryReader { g in
            let side = max(120, min(g.size.width - 2 * 64, g.size.height * 0.46))
            let n = items.count
            let cur = current
            let lo = max(0, cur - 3), hi = min(n - 1, cur + (CrateStyle.tight ? Int(CrateStyle.depth) : 5))
            VStack(spacing: 0) {
                Spacer(minLength: side * 0.62)   // room for the cases peeking out above
                ZStack {
                    Color.clear.frame(width: side, height: side)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { slot = $0 }
                    if n > 0 && lo <= hi {
                        ForEach(lo...hi, id: \.self) { i in
                            CaseSlab(c: items[i], side: side, index: i, position: position)
                                .modifier(ExternalTileHide(id: items[i].id))
                                .zIndex(CGFloat(i) - position < -0.5 ? 100 + Double(CGFloat(i) - position) : 50 - Double(CGFloat(i) - position))
                        }
                    }
                }
                .frame(width: side, height: side)
                .contentShape(Rectangle())
                .onTapGesture {
                    guard n > 0, dragStart == nil else { return }
                    if abs(position - CGFloat(cur)) < 0.05 { onOpen(items[cur], CaseFace.coverRect(in: slot)) } else { snap(to: cur) }
                }
                .accessibilityElement()
                .accessibilityLabel(n > 0 ? "\(items[cur].title)，\(items[cur].artist)" : "")
                .accessibilityAddTraits(.isButton)
                if n > 0 {
                    VStack(spacing: 4) {
                        Text(items[cur].artist)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text(items[cur].title)
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 32)
                    .padding(.top, side * 0.12)
                    .modifier(CrateTitleFade())   // 343: observes zm on its own
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { v in
                        if dragStart == nil { dragStart = position }
                        let raw = (dragStart ?? 0) + v.translation.height / Self.step
                        position = min(max(raw, -0.35), CGFloat(max(n - 1, 0)) + 0.35)
                    }
                    .onEnded { v in
                        let start = dragStart ?? position
                        dragStart = nil
                        let released = start + v.translation.height / Self.step
                        let predicted = start + v.predictedEndTranslation.height / Self.step
                        let carry = min(max(predicted - released, -CGFloat(Self.maxFlick)), CGFloat(Self.maxFlick))
                        snap(to: Int(clampIndex((released + carry).rounded())))
                    }
            )
        }
        .sensoryFeedback(.impact(weight: .light), trigger: tick)
        .onChange(of: current) { _, _ in tick &+= 1 }
        // the detail paged to another album → the crate follows, so the close lands on that album's case
        .onReceive(zm.$selectedCollection.map { $0?.id }.removeDuplicates()) { id in
            // 343 (t1211u): only a detail opened from this crate (caseEntry) — not the mini bar's sheet, not 搜索
            guard zm.presented, zm.crateDetail, zm.caseEntry, !zm.sheetEntry, let id, let i = items.firstIndex(where: { $0.id == id }), i != current else { return }
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { position = CGFloat(i) }
        }
        .onChange(of: items.count) { _, _ in position = clampIndex(position) }
    }

    private func snap(to i: Int) {
        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { position = CGFloat(i) }
    }
}

/// 346 (user t1213u screenshot) / 347 (t1224u 盒子随机放着 · t1226u 点中的往上抽出来 · t1227u 角度更随意 + reference video):
/// 收藏 as a loose pile of the app's jewel cases — case width `widthRatio` of the page, each case a per-album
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
    @State private var draggingID: String? = nil
    @State private var dragY: CGFloat = 0
    @State private var dragShift: CGFloat = 0
    @State private var hapticTick = 0
    @State private var enterNudge: CGFloat = 0   // 1 = start slightly above rest; 0 = parked rest pose (no bounce-back)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static var widthRatio: CGFloat { CascadeTuning.widthRatio }

    /// stable per album (String.hashValue is seeded per launch)
    static func seed(_ id: String) -> UInt64 {
        var h: UInt64 = 5381
        for b in id.utf8 { h = (h &* 33) &+ UInt64(b) }
        return h &* 0x9E3779B97F4A7C15   // spread the bits (djb2 alone is weak in the high bits)
    }

    var body: some View {
        GeometryReader { g in
            let w = (g.size.width * CascadeTuning.widthRatio).rounded()
            let h = (w * JewelCase.caseHeight / JewelCase.caseWidth).rounded()
            let rowItems: [MusicCollection] = {
                guard let ids = orderIDs else { return items }
                return ids.compactMap { id in items.first { $0.id == id } }
            }()
            let tapped = displayedPulled.flatMap { id in rowItems.firstIndex { $0.id == id } }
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
            let dys = rowItems.map { (J * CascadeTuning.jitterY(Self.seed($0.id))).rounded() }
            // 349: the strip of the case above = its step S + d_t − d_(t−1); the next case starts S + d_(t+1) − d_t below
            let lift: CGFloat = tapped.map { t in
                t == 0 ? 0 : CascadeTuning.aboveLift(pull: pull, step: S + dys[t] - dys[t - 1])
            } ?? 0
            let rawPush: CGFloat = tapped.map { t in
                t + 1 < items.count ? CascadeTuning.pushDown(caseHeight: h, pull: pull, nextStep: S + dys[t + 1] - dys[t]) : 0
            } ?? 0
            let push: CGFloat = rawPush
                        // 348 (t1231u 滑动的时候 cd 还是消失): every row's LAYOUT frame covers its whole case (a row that was only a
            // `step` tall strip was dropped by the lazy stack while most of its case was still on screen)
            let trailing = J - (dys.last ?? 0)   // row space under the last case
            ScrollView(.vertical) {
                caseStack(eager: CascadeMaterializationPolicy.rendersAllInitially(itemCount: rowItems.count),
                          spacing: S - rowH) {
                    ForEach(Array(rowItems.enumerated()), id: \.element.id) { i, c in
                        let sd = Self.seed(c.id)
                        let dy: CGFloat = tapped.map { t in
                            i == t ? -pull : (i > t ? push : -lift)
                        } ?? 0
                        let lifting = draggingID == c.id
                        CascadeCase(c: c, width: w, pageWidth: g.size.width, seed: sd, straight: displayedPulled == c.id || lifting, frames: frames)
                            .modifier(CascadeEnterNudgeEffect(progress: enterNudge, seed: sd))
                            .contentShape(Rectangle())
                            .onTapGesture { if draggingID == nil { tap(c) } }
                            .accessibilityElement()
                            .accessibilityLabel("\(c.title)，\(c.artist)")
                            .accessibilityAddTraits(.isButton)
                            .scaleEffect(lifting ? 1.04 : 1)
                            .shadow(color: .black.opacity(lifting ? 0.28 : 0), radius: lifting ? 18 : 0, y: lifting ? 10 : 0)
                            .offset(y: J + dys[i] + dy + (lifting ? dragY : 0))
                            .frame(width: g.size.width, height: rowH, alignment: .top)   // the whole case (348), one height (349)
                            .zIndex(lifting ? 1000 : Double(i))   // lower = in front; dragged case on top
                            .modifier(CascadeProbe.Row(i: i, n: rowItems.count))
                    }
                }
                .scrollTargetLayout()
                .modifier(CascadeProbe.Size(expected: CGFloat(max(0, items.count - 1)) * S + rowH, n: items.count))
                // 349 (t1237u 最后一张距离底部间距太大): was h × 0.6 + 118, ON TOP of the scroll view's own bottom safe area
                // (152 pt: the mini bar's safeAreaBar + home indicator, already ending ≈ 60 pt above the bar's visible pill).
                // So at the scroll end ≈ 180 (push room for a last case that has nothing in front) + 118 (bar, counted twice)
                // + 60 pt stood between the last case and the bar. Now only the gap to the pill.
                .padding(.bottom, CascadeTuning.bottomGap - CascadeTuning.barInsetSlack - trailing)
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
            .safeAreaPadding(.top, CascadeTuning.topInset)   // 349: initial position AND snap line below the top bar
            .modifier(CascadeProbe.Anchor())
            .coordinateSpace(name: "cascade")
            .scrollIndicators(.hidden)
            // 378: put sorting on the SAME host as the scroll pan. On iOS 26+
            // child simultaneousGesture is not simultaneous with ancestor gestures.
            .simultaneousGesture(reorderGesture(step: S, count: rowItems.count))
            .scrollDisabled(draggingID != nil)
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
            .modifier(CascadeScrollPutBack(active: displayedPulled != nil && draggingID == nil && !zm.presented, putBack: putBack))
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
            .onChanged { value in
                guard !zm.presented, count > 1 else { return }
                guard case .second(true, let drag?) = value else { return }
                if draggingID == nil {
                    // Resolve the frontmost case at the original touch, not whichever
                    // row the finger moves over later. Frames are already global.
                    let ids = orderIDs ?? items.map(\.id)
                    guard let id = ids.reversed().first(where: {
                        frames.frames[$0]?.contains(drag.startLocation) == true
                    }) else { return }
                    putBack()
                    orderIDs = ids
                    draggingID = id
                    dragY = 0
                    dragShift = 0
                    hapticTick += 1
                }
                guard let id = draggingID, var ids = orderIDs, let cur = ids.firstIndex(of: id) else { return }
                let translation = drag.translation.height
                let visual = translation - dragShift
                if visual > step * 0.5, cur + 1 < ids.count {
                    ids.swapAt(cur, cur + 1)
                    orderIDs = ids
                    dragShift += step
                    hapticTick += 1
                } else if visual < -step * 0.5, cur > 0 {
                    ids.swapAt(cur, cur - 1)
                    orderIDs = ids
                    dragShift -= step
                    hapticTick += 1
                }
                dragY = translation - dragShift
            }
            .onEnded { _ in
                guard draggingID != nil else { return }
                let ids = orderIDs
                withAnimation(CascadeTuning.pullAnim) { dragY = 0; draggingID = nil; dragShift = 0 }
                let next = ids?.compactMap { id in items.first { $0.id == id } } ?? []
                orderIDs = nil
                if !next.isEmpty, next.map(\.id) != items.map(\.id) { onReorder(next) }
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
struct CascadeScrollPutBack: ViewModifier {
    static var legacy: Bool {
        if CascadeProbe.forceLegacy { return true }
        if #available(iOS 18.0, *) { return false } else { return true }
    }
    let active: Bool
    let putBack: () -> Void
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), !Self.legacy {
            content.onScrollPhaseChange { old, phase in
                ZoomLog.log("SCROLL377 phase=\(old)→\(phase) putBackActive=\(active)")
                if active, phase == .interacting { putBack() }
            }
        } else { content }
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
                                    .clipped()
                                    .overlay { PaperGrainOverlay() },   // t79u: same paper as the live CascadeCase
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

private struct CascadeCase: View {
    let c: MusicCollection
    let width: CGFloat
    let pageWidth: CGFloat
    let seed: UInt64
    let straight: Bool
    let frames: TileFrameStore
    var body: some View {
        let tilt = straight ? 0 : CascadeTuning.tilt(seed)
        let dx = straight ? 0 : CascadeTuning.jitter(seed, pageWidth: pageWidth)
        JewelCaseCell(cover: ArtworkFill(artwork: c.artwork, official: c.officialQuery, useDisplaySize: true)
                        .clipped()
                        .overlay { PaperGrainOverlay() }   // t79u: same paper as detail / flight / home row → no grain pop on zoom
                        .reportTileFrame(c.id, into: frames),
                      large: true)
            .frame(width: width)
            // 350 (t1244u/t1245u): the case's rest frame (before push / tilt / jitter) → the close flight's occluder mask
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { f in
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

/// 348 (t1232u): home case shadow — the 收藏 bitmap, a little lighter; offset down by `yRatio` of the case width
enum HomeCaseShadow {
    static let enabled = true
    static let opacity: Double = 0.12     // 收藏 0.14
    static let yRatio: CGFloat = 0.02     // ≈ 6 pt on a 300 pt case (收藏 8 pt)
}

/// 343: the crate's artist / title fade out under an open detail (the only zm read of the crate that must re-render)
private struct CrateTitleFade: ViewModifier {
    @EnvironmentObject private var zm: LibraryZoomModel
    func body(content: Content) -> some View {
        content
            .opacity(zm.presented && !zm.homeKeep ? 0 : 1)
            .animation(zm.presented ? .easeOut(duration: 0.2) : .easeIn(duration: 0.25), value: zm.presented)
    }
}


// MARK: - 315 jewel-case home grid (Discography port — see Licenses/ThirdPartyNotices.md)

/// Port of the Discography jewel case (https://github.com/dmtrbrl/discography, src/scene.ts `C` / `CASE` /
/// `ease`; PolyForm Noncommercial 1.0.0, Copyright (c) 2026 Dmytro Barylo): the case in millimetres, its
/// colours, and the open motion (linear open tween → face / swing eases, the phone's 110° "book" V).
enum JewelCase {
    // C: a standard case 142 × 125 × 10.4 mm, hinged on the left; booklet 120 × 120, 5 mm in from the free edge
    static let caseWidth: CGFloat = 142, caseHeight: CGFloat = 125, caseDepth: CGFloat = 10.4
    // 318: back to the site's own booklet (120 mm, 5 mm in from the free edge) — the cover sits inside, under the lid
    static let hingeInset: CGFloat = 1, bookletSize: CGFloat = 120, bookletInset: CGFloat = 5
    // 318 (scene.ts C): lidPlate, lidFlange, basePlate, caseWall, insert + spines, trayDepth, lidStopY
    static let lidPlate: CGFloat = 1.5, lidFlange: CGFloat = 8, basePlate: CGFloat = 1, caseWall: CGFloat = 1
    static let insertWidth: CGFloat = 138, insertHeight: CGFloat = 118, spineWidth: CGFloat = 6.5, trayDepth: CGFloat = 5
    static let lidStopY: (CGFloat, CGFloat) = (16, 40)
    // makeCasePlastic: plasticTint #b9bcc0, plasticEdge (fresnel) 0.45, caseScratches 0.32, caseSmudges 0.8, caseSheenWidth 0.1
    static let plasticEdge: CGFloat = 0.45, caseScratches: CGFloat = 0.32, caseSmudges: CGFloat = 0.8, trayStipple: CGFloat = 0.35
    /// where the strip light's band lands on a case under the gallery's 22° tilt (reflected caseSheenDir, 48.7° up,
    /// within caseSheenWidth 0.1 rad over the case's ±0.18 rad of view angle) — as fractions of the case height
    static let sheenBandCenter: CGFloat = 0.55, sheenBandWidth: CGFloat = 0.28
    static var plasticTintUI: UIColor { UIColor(red: 0xb9 / 255, green: 0xbc / 255, blue: 0xc0 / 255, alpha: 1) }
    static var insertFallbackUI: UIColor { UIColor(red: 0x3b / 255, green: 0x3a / 255, blue: 0x36 / 255, alpha: 1) }   // album.color fallback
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
    static var trayUI: UIColor { UIColor(red: trayRGB.0, green: trayRGB.1, blue: trayRGB.2, alpha: 1) }
    static let trayWidth: CGFloat = 136, trayHeight: CGFloat = 121, discOffsetX: CGFloat = 6
    static let hingeStrip: CGFloat = 14, hingeRibs = 18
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
    /// ease.power3InOut
    static func power3InOut(_ t: Double) -> Double { t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2 }
    static func clamp01(_ x: Double) -> Double { min(max(x, 0), 1) }
    /// animateOpen: ease.linear over openDuration (closing × 0.85); face / swing ease it per part
    static func openAnimation(_ opening: Bool) -> Animation { .linear(duration: openDuration * (opening ? 1 : closeScale)) }
}

/// 315: the grid's closed case chrome, drawn ONCE into two bitmaps at the cell size (shadow + base + tray + ribbed
/// hinge under the booklet; clear lid, sheen band, edges and tabs over it). A cell is then 2 images + its cover:
/// no per-cell shadow / blur / offscreen pass, nothing per frame.
@MainActor
enum JewelCaseArt {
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
    static let detailBody: UIImage = render([.body], width: largeWidth, pad: detailPad)
    static let detailTabs: UIImage = render([.tabs], width: largeWidth, pad: detailPad)
    static let detailLid: UIImage = render([.lid], width: largeWidth, pad: detailPad)

    /// 318: which parts of the closed case to draw (scene.ts makeCase: body = baseShell + insert + tray; the lid = tabs
    /// behind the booklet, then the lid plate in front of it)
    struct Parts: OptionSet { let rawValue: Int
        static let shadow = Parts(rawValue: 1), body = Parts(rawValue: 2), tabs = Parts(rawValue: 4), lid = Parts(rawValue: 8) }

    /// The closed jewel case seen square-on, part by part from scene.ts (makeBaseShellGeometry, makeInsertGeometry,
    /// makeTrayGeometry, makeLidShellGeometry, makeCasePlastic, makeCaseWearCanvas) in its millimetres, back to front.
    /// Clear plastic = plasticTint at casePlasticOpacity; faces `sheet()` flags as cut edges get + caseEdgeAlpha; the
    /// grazing rims the fresnel term (plasticEdge) lights are drawn as hairlines at that alpha.
    static func render(_ parts: Parts, width cellWidth: CGFloat, pad padMM: CGFloat) -> UIImage {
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
            let discX = W / 2 + J.discOffsetX                                               // the disc's centre (77 mm)
            let trayTop = (H - J.trayHeight) / 2                                            // 2 mm
            if parts.contains(.shadow) {
                c.saveGState()
                c.setShadow(offset: CGSize(width: 0, height: 2.4 * k), blur: 5 * k, color: UIColor.black.withAlphaComponent(0.30).cgColor)
                c.setFillColor(UIColor.black.cgColor); c.fill(caseRect)
                c.restoreGState()
                c.setBlendMode(.clear); c.fill(caseRect); c.setBlendMode(.normal)
            }
            if parts.contains(.body) {
                // makeBaseShellGeometry: back plate (caseWidth − 2) × (caseHeight − 2), its rim
                let plate = mm(1, 1, W - 2, H - 2)
                c.setFillColor(face.cgColor); c.fill(plate)
                c.setStrokeColor(edge.cgColor); c.setLineWidth(hair); c.stroke(plate)
                // makeInsertGeometry: the back insert's panel, insertWidth × insertHeight (album.color, '#3b3a36' fallback)
                c.setFillColor(J.insertFallbackUI.cgColor)
                c.fill(mm((W - J.insertWidth) / 2, (H - J.insertHeight) / 2, J.insertWidth, J.insertHeight))
                // side walls over the spines: caseWall wide, trayHeight tall, at ±(caseWidth / 2 − 1); front face = edge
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
                // makeTrayGeometry: the black tray (trayColor, satin, stippled — trayStipple), trayWidth × trayHeight
                let tray = mm((W - J.trayWidth) / 2, trayTop, J.trayWidth, J.trayHeight)
                c.setFillColor(J.trayUI.cgColor); c.fill(tray)
                c.saveGState(); c.clip(to: tray)
                var rng = SplitMix(seed: 7)
                let dots = Int(J.trayWidth * J.trayHeight * k * k / 6)
                for _ in 0..<dots {
                    let x = tray.minX + CGFloat(rng.unit()) * tray.width, y = tray.minY + CGFloat(rng.unit()) * tray.height
                    c.setFillColor(UIColor(white: 1, alpha: 0.05 * J.trayStipple * CGFloat(rng.unit())).cgColor)
                    c.fill(CGRect(x: x, y: y, width: 0.6, height: 0.6))
                }
                // the low ring round the disc well (60.8…62.4 mm), cut by the tray's top and bottom edges
                c.setStrokeColor(UIColor(white: 1, alpha: 0.07).cgColor); c.setLineWidth(1.6 * k)
                c.addArc(center: CGPoint(x: discX * k, y: cy * k), radius: 61.6 * k, startAngle: 0, endAngle: 2 * .pi, clockwise: false); c.strokePath()
                // the rosette's platform (r 17) and hub (r 2.6) — under the disc / booklet, kept for the open case
                c.setFillColor(UIColor(white: 1, alpha: 0.05).cgColor)
                c.fillEllipse(in: mm(discX - 17, cy - 17, 34, 34))
                c.fillEllipse(in: mm(discX - 2.6, cy - 2.6, 5.2, 5.2))
                c.restoreGState()
                // half-ring clips on the tray's top and bottom edges, trayClipSpread either side of the disc's centre
                c.setStrokeColor(UIColor(white: 1, alpha: 0.10).cgColor); c.setLineWidth(0.7 * k)
                for x in [discX - J.trayClipSpread, discX + J.trayClipSpread] {
                    c.addArc(center: CGPoint(x: x * k, y: trayTop * k), radius: (J.trayClipRadius - 0.35) * k, startAngle: 0, endAngle: .pi, clockwise: false); c.strokePath()
                    c.addArc(center: CGPoint(x: x * k, y: (H - trayTop) * k), radius: (J.trayClipRadius - 0.35) * k, startAngle: .pi, endAngle: 2 * .pi, clockwise: false); c.strokePath()
                }
                // the ribbed hinge strip: hingeStrip wide, full tray height, 1.5 mm in; hingeRibs ribs ribGap · 0.45 wide
                let stripLeft: CGFloat = 1.5
                c.setFillColor(J.trayUI.cgColor); c.fill(mm(stripLeft, trayTop, J.hingeStrip, J.trayHeight))
                let ribGap = (J.hingeStrip - 2) / CGFloat(J.hingeRibs)
                c.setFillColor(UIColor(white: 1, alpha: 0.09).cgColor)
                for n in 0..<J.hingeRibs {
                    let x = stripLeft + 1 + ribGap * (CGFloat(n) + 0.5) - ribGap * 0.225
                    c.fill(mm(x, trayTop + 1, ribGap * 0.45, J.trayHeight - 2))
                }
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
                // the lid plate (caseWidth × caseHeight × lidPlate), clear
                c.setFillColor(face.cgColor); c.fill(caseRect)
                // flanges along the top and bottom: caseWall thick, lidFlange deep — their front faces are edges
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
                // the plate's cut edges (lidPlate thick), lit by the fresnel term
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
                    cover.overlay { PaperGrainOverlay() }   // 319: same paper as the detail booklet → no change at landing
                        .mask(FeatherMask.view)   // 320: filtered edge under the row pose (also over a UIKit tap snapshot)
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
    var large = false   // 316: the crate's big cases use the detail-size pair (no upscaled chrome)
    var body: some View {
        JewelCaseCellLayout {
            Image(uiImage: large ? JewelCaseArt.underLarge : JewelCaseArt.under).resizable().allowsHitTesting(false).accessibilityHidden(true)
            cover
            Image(uiImage: large ? JewelCaseArt.overLarge : JewelCaseArt.over).resizable().allowsHitTesting(false).accessibilityHidden(true)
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
/// Touch: a drag moves touchDragSpan (1.8) cases per screen width; release = one case in the flick's direction when
/// faster than touchFlickVelocity, else the nearest, on ease.glide over snapDuration + 0.1 s. Each case is the grid's
/// prerendered jewel case + two edge strips, one projective transform each — no shadow / blur passes.
enum CaseRow {
    /// 335: what each case was last DRAWN with (the animated position, not the model value; gyro incl. the landing kick)
    struct Drawn { var position: CGFloat; var gyro: CGSize; var unit: CGFloat; var center: CGPoint; var t: CFTimeInterval }
    @MainActor static var drawn: [Int: Drawn] = [:]
    @MainActor static var rowOrigin: CGPoint = .zero
    @MainActor static var pendingOffset: CGFloat = 0   // 335: set by the tap, taken by LibraryView.open
    /// 342 (user t1206u) / 343 (t1210u): the front case presses in while the finger is DOWN — 6 % smaller over 0.1 s easeOut;
    /// the release launches the zoom straight from the drawn pressed size (no wait, no return to 1 first)
    static let pressScale: CGFloat = 0.94, pressDuration: Double = 0.1
    /// 344: finger travel that turns a press into a drag (below the row drag's minimumDistance 6, so a drag never opens)
    static let pressSlop: CGFloat = 5
    /// 343: set by a press-release launch, taken once by LibraryView.open → the open uses Motion.zoomEaseFromPress
    @MainActor static var pressLaunch = false
    @MainActor static func takePressLaunch() -> Bool { defer { pressLaunch = false }; return pressLaunch }
    /// 342: the pressed take-off rect and the case's resting cover rect (the close flies back to the resting one)
    @MainActor static var pressedOpen: (pressed: CGRect, rest: CGRect)? = nil
    /// 335 (t1113u) launch intro, 337 (t1131u) reversed: the row glides FORWARD `introSpan` albums (albums travel
    /// right → left across the screen) — from 3 before the current one onto it, or from the current one to 3 after — decelerating, over
    /// `introDuration`; `introDelay` holds the start pose first. Only within `introWindow` s of the process start.
    static let introSpan: CGFloat = 3, introDuration: Double = 1.5, introDelay: Double = 0.25, introWindow: Double = 3.0
    /// a long native-feeling deceleration (UIScrollView-like tail)
    static let introCurve = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.22, y: 0.62), endControlPoint: UnitPoint(x: 0.24, y: 1))
    @MainActor static var introDecided = false
    @MainActor static func noteDrawn(index: Int, position: CGFloat, gyro: CGSize, unit: CGFloat, center: CGPoint) {
        drawn[index] = Drawn(position: position, gyro: gyro, unit: unit, center: center, t: CACurrentMediaTime())
    }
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
    static let cameraDistance: CGFloat = 4.4, touchDragSpan: CGFloat = 1.8, touchFlickVelocity: CGFloat = 0.035
    static let snapDuration: Double = 0.46
    static var rowGap: CGFloat { hGap * hGapNarrow }
    static var depth: CGFloat { max(0.12, depthGap) * 2.4 }
    /// ease.glide = cubicBezier(0.32, 0.72, 0, 1); a flick: snapDuration + 0.1
    static var flick: Animation { .timingCurve(0.32, 0.72, 0, 1, duration: snapDuration + 0.1) }
    /// 343 (user: 横滑节奏学参考视频 card-interaction*.mp4). Measured there (60 fps, phase correlation of the card band):
    /// the cards keep the finger's speed at the release, then decelerate smoothly onto the next card in ~0.3 s — tail
    /// decay ≈ 0.6 per 33 ms, no overshoot, no bounce, one card per swipe. The old release restarted a fixed 0.56 s
    /// glide from zero speed (a hitch after a fast drag, a lurch after a slow one). Now: a critically damped spring
    /// (ω = releaseOmega) that starts at the finger's velocity; the start speed is capped at ω·distance (above it a
    /// critically damped spring overshoots). Target choice unchanged (touchFlickVelocity → next / nearest case).
    static let releaseOmega: Double = 18
    static func release(distance: CGFloat, velocity: CGFloat) -> Animation {
        let k = releaseOmega * releaseOmega, c = 2 * releaseOmega
        guard abs(distance) > 0.0005 else { return .interpolatingSpring(mass: 1, stiffness: k, damping: c) }
        // SwiftUI's initialVelocity is in units of the animated distance per second
        let rel = min(max(Double(velocity / distance), -releaseOmega), releaseOmega)
        return .interpolatingSpring(mass: 1, stiffness: k, damping: c, initialVelocity: rel)
    }
    /// case width in units (one unit = 60 mm, the disc's radius)
    static var caseUnits: CGFloat { JewelCase.caseWidth / 60 }

    /// view-local (top-left origin, `w` × `h`) → row-centred screen space, for one layer of the case at `offset`
    /// 319: SheenBand strengths for a case of the row (its turn, then the gallery's), face height h at scale 1
    static func band(offset: CGFloat, unit: CGFloat, height h: CGFloat, tilt a: CGFloat = 1, gyro: CGSize = .zero) -> [Double] {
        let angle = Double(offset) * 0.35
        let rot = SheenBand.rotation([(CGFloat(-angle), 0, 1, 0),
                                      (CGFloat(galleryRotY * .pi / 180) * a, 0, 1, 0),
                                      (CGFloat(-galleryRotX * .pi / 180) * a, 1, 0, 0),
                                      (gyro.height * .pi / 180, 0, 1, 0), (-gyro.width * .pi / 180, 1, 0, 0)])
        return SheenBand.strengths(rotation: rot, camera: Double(cameraDistance * unit), halfHeight: Double(h * caseScale / 2))
    }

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
        // 319: the phone's tilt (CaseRowGyro, a few degrees) turns the whole gallery a little more
        if gyro != .zero {
            m = CATransform3DConcat(m, CATransform3DMakeRotation(gyro.height * .pi / 180, 0, 1, 0))
            m = CATransform3DConcat(m, CATransform3DMakeRotation(-gyro.width * .pi / 180, 1, 0, 0))
        }
        var p = CATransform3DIdentity; p.m34 = -1 / (cameraDistance * unit)
        return CATransform3DConcat(m, p)
    }
}

/// one case of the row: the right and bottom edges (clear shell, black tray inside), then the face on top
struct CaseRowItem: View, Animatable {
    let c: MusicCollection
    let index: Int
    var position: CGFloat
    let unit: CGFloat
    let center: CGPoint
    var gyro: CGSize = .zero   // 319: degrees (width: about x, height: about y)
    var animatableData: CGFloat { get { position } set { position = newValue } }

    var body: some View {
        let offset = CGFloat(index) - position
        let _ = CaseRow.noteDrawn(index: index, position: position, gyro: gyro, unit: unit, center: center)   // 335
        let w = CaseRow.caseUnits * unit, h = w * JewelCase.caseHeight / JewelCase.caseWidth
        let depth = w * JewelCase.caseDepth / JewelCase.caseWidth
        let toScreen = CATransform3DMakeTranslation(center.x, center.y, 0)
        func t(_ layer: CATransform3D, _ lw: CGFloat, _ lh: CGFloat) -> ProjectionTransform {
            // layer-local → face-centred: undo the generic centring, place the strip, re-centre
            ProjectionTransform(CATransform3DConcat(
                CaseRow.transform(offset: offset, unit: unit, layer: layer, w: lw, h: lh, gyro: gyro), toScreen))
        }
        // right edge: depth × h strip, its x going back (−z) from the face's right edge
        var right = CATransform3DMakeTranslation(depth / 2, 0, 0)   // centre → strip's left edge at the origin
        right = CATransform3DConcat(right, CATransform3DMakeRotation(.pi / 2, 0, 1, 0))
        right = CATransform3DConcat(right, CATransform3DMakeTranslation(w / 2, 0, 0))
        // bottom edge: w × depth strip, its y going back from the face's bottom edge
        var bottom = CATransform3DMakeTranslation(0, depth / 2, 0)
        bottom = CATransform3DConcat(bottom, CATransform3DMakeRotation(-.pi / 2, 1, 0, 0))
        bottom = CATransform3DConcat(bottom, CATransform3DMakeTranslation(0, h / 2, 0))
        // 318: the case's edges as cross-sections of scene.ts's model (front → back over caseDepth 10.4 mm, d / 10.4):
        // free edge — lid plate 0…1.5 (cut edge), open gap onto the tray 1.5…2.85, the insert's spine (album colour,
        // '#3b3a36' without one) behind the clear side wall 2.85…9.35, base plate 9.35…10.4;
        // bottom — lid plate 0…1.5, the clear flange (lidFlange 8) over the booklet's edge 1.5…4.3, the black tray seen
        // through it and past it 4.3…9.35, base plate 9.35…10.4
        let shell = CaseEdgeStyle.right(spine: CaseEdgeStyle.spine(c))
        let shellV = CaseEdgeStyle.bottom
        // 348 (t1232u 首页 cd 也给一些阴影): the 收藏 soft shadow bitmap (CaseShadowArt), lighter, in the case's own plane
        // under its face, posed with the same projection — so it moves / tilts with the case and leaves with it (the
        // item's opacity / ExternalTileHide), never a live blur
        let sk = w / CaseShadowArt.refWidth
        let sw = (CaseShadowArt.refWidth + 2 * CaseShadowArt.pad) * sk
        let sh = (CaseShadowArt.refWidth * JewelCase.caseHeight / JewelCase.caseWidth + 2 * CaseShadowArt.pad) * sk
        let shadowLayer = CATransform3DMakeTranslation(0, HomeCaseShadow.yRatio * w, 0)
        return ZStack(alignment: .topLeading) {
            if HomeCaseShadow.enabled {
                Image(uiImage: CaseShadowArt.image).resizable().frame(width: sw, height: sh)
                    .opacity(HomeCaseShadow.opacity)
                    .projectionEffect(t(shadowLayer, sw, sh))
            }
            // 319: each strip rasterized with a 1 pt transparent border (drawingGroup; gradients only) → filtered edges
            shell.frame(width: depth, height: h).padding(1).drawingGroup().padding(-1).projectionEffect(t(right, depth, h))
            shellV.frame(width: w, height: depth).padding(1).drawingGroup().padding(-1).projectionEffect(t(bottom, w, depth))
            // 332: + the booklet's paper grain, as the flight / detail booklet draw it → nothing appears at take-off
            JewelCaseCell(cover: ArtworkFill(artwork: c.artwork, official: c.officialQuery).clipped()
                            .overlay { PaperGrainOverlay() }.mask(FeatherMask.view), large: true)
                .frame(width: w, height: h)
                .overlay {   // 319: softReflection for this case's pose in the row (SheenBand)
                    if let g = SheenBand.gradient(CaseRow.band(offset: offset, unit: unit, height: h, gyro: gyro), peak: JewelCase.caseSheen) {
                        // 334: rasterized with a 1 pt clear border (as the edge strips) → its posed edge is filtered, not jagged
                        Rectangle().fill(g).padding(1).drawingGroup().padding(-1).allowsHitTesting(false)
                    }
                }
                .projectionEffect(t(CATransform3DIdentity, w, h))
        }
        .frame(width: 0, height: 0, alignment: .topLeading)
        .opacity(abs(offset) > 3.2 ? 0 : 1)
        .allowsHitTesting(false)
    }
}

/// 335 (t1119u, user): the 收藏 pinned stack + its 置顶 / 取消置顶 menu items are hidden for now. The stored pins are
/// kept untouched (flip this to true to bring the stack back exactly as it was). Home's own 置顶 is not affected.
enum PinFeature { static let enabled = false }

/// 335 (t1118u): 收藏 / search tiles — no pressed-state effect. `.plain` lowers the label's opacity while the finger is
/// down, and the label is the case WITH the disc tucked behind it, so the cover flashed see-through (disc showing) at
/// every tap, right before the tuck + zoom.
struct TileTapStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.contentShape(Rectangle()) }
}

/// 335 (t1113u): the carousel's launch intro, sampled per display frame (a SwiftUI animation could not be stopped
/// where it is drawn by a touch — non-animated writes are additive to a running one)
@MainActor final class CaseRowIntro: NSObject {
    private var link: CADisplayLink?
    private var t0: CFTimeInterval = 0
    private(set) var from: CGFloat = 0, target: CGFloat = 0
    private var apply: ((CGFloat) -> Void)?
    private var done: (() -> Void)?
    private var samples: [(CFTimeInterval, CGFloat)] = []

    func run(from: CGFloat, to target: CGFloat, apply: @escaping (CGFloat) -> Void, done: @escaping () -> Void) {
        self.from = from; self.target = target; self.apply = apply; self.done = done
        t0 = CACurrentMediaTime() + CaseRow.introDelay
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }
    func stop() { link?.invalidate(); link = nil; apply = nil; done = nil }
    @objc private func tick() {
        let t = CACurrentMediaTime() - t0
        guard t >= 0 else { return }
        let k = min(1, t / CaseRow.introDuration)
        let v = from + (target - from) * CGFloat(CaseRow.introCurve.value(at: k))
        if PerfRun.enabled { samples.append((CACurrentMediaTime(), v)) }
        apply?(v)
        if k >= 1 {
            if PerfRun.enabled, samples.count > 2 {
                let steps = zip(samples.dropFirst(), samples).map { (a, b) in (dt: a.0 - b.0, dv: a.1 - b.1) }
                let monotonic = steps.allSatisfy { $0.dv * (target - from) >= 0 }
                Self.log("frames=\(samples.count) maxFrameGap=\(Int((steps.map(\.dt).max() ?? 0) * 1000))ms maxStep=\(String(format: "%.3f", steps.map { abs($0.dv) }.max() ?? 0)) lastStep=\(String(format: "%.4f", abs(steps.last?.dv ?? 0))) monotonic=\(monotonic)")
            }
            let d = done; stop(); d?()
        }
    }

    /// seconds since this process started (kinfo_proc start time)
    static var processAge: Double {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return 0 }
        let st = info.kp_proc.p_un.__p_starttime
        return Date().timeIntervalSince1970 - (Double(st.tv_sec) + Double(st.tv_usec) / 1e6)
    }
    /// the simulator measurement passes drive the row themselves → no intro unless `--intro-probe`
    static var allowed: Bool { !PerfRun.enabled || ProcessInfo.processInfo.arguments.contains("--intro-probe") }
    static func log(_ s: String) { OpenLog.log("intro335: \(s)"); if PerfRun.enabled { NSLog("%@", "[intro335] \(s)") } }
}

/// 316: home's second mode (top-left button) — Discography's horizontal row of jewel cases
struct CaseRowView: View {
    let items: [MusicCollection]
    var onFocus: ((MusicCollection) -> Void)? = nil
    let onOpen: (MusicCollection, CGRect) -> Void
    @EnvironmentObject private var music: AppleMusicStore   // 325: load-more
    @EnvironmentObject private var zm: LibraryZoomModel
    @State private var position: CGFloat = 0
    @State private var dragStart: CGFloat? = nil
    @State private var tick = 0
    @State private var backdrop: UIImage? = nil   // 317: the focused album's pre-blurred cover
    @State private var backdropID = ""
    /// 335 (t1113u): the launch intro — frame-driven (so a touch can stop it where it is drawn) and not a SwiftUI animation
    @State private var intro: CaseRowIntro? = nil
    @State private var introTouch = false
    /// 355 (t52u): the album the row should stay on after the launch intro (or after the user settles).
    /// `position` is an index, so a later home rebuild that shifts the list would otherwise swap the cover.
    @State private var rowAnchorID: String? = nil
    @State private var rowAnchorKeys: [String] = []
    /// 342 (user t1204u / t1206u): tap on the front case → it presses in a little first, then the zoom pops it open
    @State private var pressScale: CGFloat = 1
    @State private var pressing = false
    /// 343: when the finger went down on the front case (nil = no press armed)
    @State private var pressStart: CFTimeInterval? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private func clampIndex(_ v: CGFloat) -> CGFloat { min(max(v, 0), CGFloat(max(items.count - 1, 0))) }
    private var current: Int { Int(clampIndex(position).rounded()) }

    /// 397: the centred home CD is the album now playing (id, or title if the id is missing).
    private func isPlayingFocusedAlbum(_ c: MusicCollection) -> Bool {
        music.hasCurrentTrack && (zm.nowPlayingCollection?.id == c.id ||
            music.currentAlbumTitle.caseInsensitiveCompare(c.title) == .orderedSame)
    }

    var body: some View {
        GeometryReader { g in
            let n = items.count
            let cur = current
            let unit = min(g.size.width * 0.72, g.size.height * 0.5) / (CaseRow.caseUnits * CaseRow.caseScale)
            let center = CGPoint(x: g.size.width / 2, y: g.size.height * 0.42)
            let w = CaseRow.caseUnits * unit * CaseRow.caseScale, h = w * JewelCase.caseHeight / JewelCase.caseWidth
            // the front case's flat rect (zoom origin; the flight takes it from here)
            let slot = CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
            let _ = PerfRun.noteRow(slot: slot, in: g)
            ZStack(alignment: .topLeading) {
                if n > 0 {
                    let lo = max(0, cur - 3), hi = min(n - 1, cur + 3)
                    // far cases first, the front case last (on top)
                    // 319: the cases live in CaseRowGyro, which alone observes the motion (60 Hz never reaches this view)
                    CaseRowGyro(items: items, order: (lo...hi).sorted { abs($0 - cur) > abs($1 - cur) }, position: position,
                                unit: unit, center: center, active: zm.tab == .library && !zm.presented && !zm.inlineSearch && !zm.homeCratePreview,
                                landTick: zm.rowLandTick, front: cur,
                                freeze: zm.presented && zm.rowEntry && !zm.closing ? zm.rowGyro : nil,   // 335
                                pressScale: pressScale,
                                pressAnchor: UnitPoint(x: center.x / max(1, g.size.width), y: center.y / max(1, g.size.height)))   // 342
                    VStack(spacing: 4) {
                        // 317: the detail top title's switch animation — FloatingText (word-by-word float-up, same params)
                        FloatingText(key: items[cur].id, tokens: FloatingText.words(items[cur].artist, font: .system(size: 12)),
                                     color: .secondary, alignment: .center, animateOnAppear: false)
                        HStack(spacing: 8) {
                            // 397: same EqualizerGlyph as the detail now-playing row, only in
                            // front of this home title, and only when this centred CD is the
                            // album that is current. Pause uses the glyph's rest heights.
                            if isPlayingFocusedAlbum(items[cur]) {
                                EqualizerGlyph(playing: music.isPlaying, color: .primary, height: 13 * 0.85,
                                               leftBarScale: 1.16)
                                    .environment(\.detailLive, zm.tab == .library && !zm.presented)
                            }
                            FloatingText(key: items[cur].id, tokens: FloatingText.words(items[cur].title, font: .system(size: 22, weight: .semibold)),
                                         color: .primary, startDelay: 0.08, alignment: .center, animateOnAppear: false)
                        }
                    }
                    .padding(.horizontal, 32)
                    .frame(width: g.size.width)
                    .position(x: g.size.width / 2, y: center.y + h * 0.5 + 64)
                    // 332 (user): open → plain fade out (0.2 s); close → fade back in as the case lands (0.25 s).
                    // Album-to-album swipes keep FloatingText (key = album id, unaffected by this)
                    .opacity(zm.presented && !zm.homeKeep ? 0 : 1)   // 337 (t1132u): stays under the mini-bar sheet
                    .animation(zm.presented ? .easeOut(duration: 0.2) : .easeIn(duration: 0.25), value: zm.presented)
                }
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .onAppear { reportFocus() }
            .onChange(of: current) { _, _ in reportFocus() }
            .onAppear { if PerfRun.enabled { PerfRun.rowStep = { d in snap(to: Int(clampIndex(CGFloat(current + d)))) } } }
            .onAppear { if PerfRun.enabled { PerfRun.rowTap = { tapRow(CGPoint(x: slot.midX, y: slot.midY), g: g, slot: slot, w: w) } } }
            .onTapGesture { p in tapRow(p, g: g, slot: slot, w: w) }
            .gesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { v in
                        if dragStart == nil { dragStart = position }
                        let raw = (dragStart ?? 0) - v.translation.width / max(1, g.size.width) * CaseRow.touchDragSpan
                        var t = Transaction(); t.disablesAnimations = true
                        withTransaction(t) { position = clampIndex(raw) }
                    }
                    .onEnded { v in
                        dragStart = nil
                        // per-frame velocity in cases (60 Hz), as the site's inertia
                        let inertia = -v.velocity.width / max(1, g.size.width) * CaseRow.touchDragSpan / 60
                        let dir = abs(inertia) >= CaseRow.touchFlickVelocity ? (inertia > 0 ? 1 : -1) : 0
                        let target = dir > 0 ? Int(floor(position)) + 1 : dir < 0 ? Int(ceil(position)) - 1 : Int(position.rounded())
                        // 343: the settle carries on from the finger's speed (cases / s) — CaseRow.release
                        let to = clampIndex(CGFloat(target))
                        let speed = -v.velocity.width / max(1, g.size.width) * CaseRow.touchDragSpan
                        withAnimation(CaseRow.release(distance: to - position, velocity: speed)) { position = to }
                        rememberRowAnchor(at: Int(to.rounded()))
                    }
            )
            // 344 (user t1212u: 首页无法左右滑动): the press must be attached OUTSIDE the row drag. In 343 it sat inside it
            // (`.simultaneousGesture` before `.gesture(DragGesture)`): a minimumDistance-0 drag recognises on touch-down,
            // and a gesture inside wins over the outer `.gesture`, so it took every touch and the row drag never started.
            // Out here it runs alongside the row drag (like the intro stop below); moving past pressSlop releases the press.
            .simultaneousGesture(pressGesture(g: g, slot: slot))
            // 335: any touch on the row stops the launch intro where it is drawn; a drag takes over from there, a plain
            // touch settles on the nearest album (same snap as a release)
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard let i = intro else { return }
                        i.stop(); intro = nil; introTouch = true
                        CaseRowIntro.log("cancelled by touch at \(String(format: "%.3f", position))")
                    }
                    .onEnded { _ in
                        guard introTouch else { return }
                        introTouch = false
                        if dragStart == nil, abs(position - position.rounded()) > 0.001 { snap(to: current) }
                    },
                including: intro != nil || introTouch ? .all : .subviews)
            .onAppear { startIntroIfDue() }
            .onChange(of: items.count) { _, _ in startIntroIfDue() }
            .onChange(of: zm.tab) { _, _ in finishIntro() }
            .onChange(of: zm.presented) { _, _ in finishIntro() }
            .onChange(of: scenePhase) { _, ph in if ph != .active { finishIntro() } else { startIntroIfDue() } }
        }
        // 317: colored blur of the focused cover — a static, pre-blurred 64 px image (CaseRowBackdrop), crossfaded
        .background {
            ZStack {
                if let backdrop {
                    Image(uiImage: backdrop).resizable().scaledToFill()
                        .overlay(Color(.systemBackground).opacity(0.28))
                        .id(backdropID)
                        .transition(.opacity)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
        .task(id: items.indices.contains(current) ? items[current].id : "") {
            guard items.indices.contains(current), !zm.presented else { return }   // never during a zoom
            let c = items[current]
            try? await Task.sleep(for: .milliseconds(120))   // a fast swipe past albums doesn't blur each one
            guard !Task.isCancelled, let img = await CaseRowBackdrop.image(for: c), !Task.isCancelled, !zm.presented else { return }
            withAnimation(.easeInOut(duration: 0.45)) { backdrop = img; backdropID = c.id }
        }
        .sensoryFeedback(.selection, trigger: tick)
        .onChange(of: current) { _, _ in if intro == nil { tick &+= 1 } }   // 335: no selection ticks during the launch intro
        // 325: load-more — within 6 cases of the end, ask for the next home page (re-armed when it arrives); paused
        // while a detail is open (the grid's old sentinel did the same; it went with the grid in 322)
        .task(id: "\(current >= items.count - 6)-\(items.count)-\(music.homePageRevision)-\(zm.presented)") {
            guard current >= items.count - 6, !items.isEmpty, !zm.presented, music.hasMoreHome else { return }
            try? await Task.sleep(for: .milliseconds(300))   // not mid-flick
            guard !Task.isCancelled, !zm.presented else { return }
            await music.loadMoreHome()
        }
        // the detail paged to another album → the row follows, so the close lands on that album's case.
        // 343 (user t1211u): only for a detail opened FROM this row. The mini bar's detail (sheetEntry) shows the
        // now-playing album — following it re-centred home on that CD after the close; 搜索 / 收藏 entries don't move it either.
        .onChange(of: zm.selectedCollection?.id) { _, id in
            guard zm.rowEntry, !zm.sheetEntry else { return }
            guard let id, let i = items.firstIndex(where: { $0.id == id }), i != current else { return }
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { position = CGFloat(i) }
            rememberRowAnchor(at: i)
        }
        .onChange(of: items.count) { _, _ in
            position = clampIndex(position)
            followRowAnchorIfNeeded()
        }
        .onChange(of: items.map(\.id)) { _, _ in followRowAnchorIfNeeded() }
    }

    /// 335 (t1113u): once per cold launch, only when the library is already there at launch (not after the first
    /// authorization, not on returning from a detail / 收藏 — the row is never rebuilt then, and the flag is static)
    private func startIntroIfDue() {
        guard !CaseRow.introDecided else { return }
        guard items.count >= 2 else {
            if CaseRowIntro.processAge > CaseRow.introWindow { CaseRow.introDecided = true; CaseRowIntro.log("skipped: no albums within \(CaseRow.introWindow)s of launch") }
            return
        }
        // the scene is still .inactive while the app launches → wait for .active (within the window)
        if scenePhase != .active && CaseRowIntro.processAge <= CaseRow.introWindow { return }
        CaseRow.introDecided = true
        guard CaseRowIntro.processAge <= CaseRow.introWindow, CaseRowIntro.allowed, !reduceMotion,
              zm.tab == .library, !zm.presented, scenePhase == .active, dragStart == nil else {
            CaseRowIntro.log("skipped (age \(String(format: "%.2f", CaseRowIntro.processAge))s, reduceMotion \(reduceMotion), presented \(zm.presented), tab \(zm.tab), phase \(scenePhase))"); return
        }
        // 337 (user t1131u): reversed — the albums travel RIGHT → LEFT. The row never shows anything before album 0 and
        // doesn't loop, so: current ≥ 3 → start 3 before it and glide forward onto it; otherwise (the usual launch,
        // current = 0) start on the current album and glide forward 3, ending on album 3. The row position is purely
        // visual (title / backdrop follow it) — playback / the now-playing album are untouched.
        let cur = CGFloat(current)
        let from: CGFloat, target: CGFloat
        if cur >= CaseRow.introSpan { from = cur - CaseRow.introSpan; target = cur }
        else { from = cur; target = min(CGFloat(items.count - 1), cur + CaseRow.introSpan) }
        guard target > from else { return }
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) { position = from }
        rememberRowAnchor(at: Int(target))
        CaseRowIntro.log("start \(from) → \(target) at age \(String(format: "%.2f", CaseRowIntro.processAge))s")
        let i = CaseRowIntro()
        intro = i
        i.run(from: from, to: target) { v in
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { position = v }
        } done: {
            intro = nil
            rememberRowAnchor(at: Int(target))
            followRowAnchorIfNeeded()
            CaseRowIntro.log("settled on \(target)")
        }
    }

    /// leave the intro at its resting album at once (tab switch, a zoom, the app backgrounded)
    private func finishIntro() {
        guard let i = intro else { return }
        i.stop(); intro = nil
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) { position = CGFloat(i.target) }
        rememberRowAnchor(at: Int(i.target))
    }

    private func tapRow(_ p: CGPoint, g: GeometryProxy, slot: CGRect, w: CGFloat) {
        let n = items.count, cur = current
        guard n > 0, dragStart == nil, !pressing else { return }
        CaseRow.rowOrigin = g.frame(in: .global).origin   // 335
        if slot.insetBy(dx: -12, dy: -12).contains(p), abs(position - CGFloat(cur)) < 0.05 {
            // 343: the press path (pressGesture) owns the front-case open; a plain tap only opens without it
            guard !pressEnabled else { return }
            openFront(g: g, slot: slot, scale: 1)
        } else if p.x > g.size.width / 2 + w / 2 { snap(to: min(n - 1, cur + 1)) }
        else if p.x < g.size.width / 2 - w / 2 { snap(to: max(0, cur - 1)) }
    }

    /// 343: press-and-release on the front case (not Reduce Motion / the simulator probe)
    private var pressEnabled: Bool { !reduceMotion && !PerfRun.enabled }

    /// 343 (user t1210u): finger down on the resting front case → it presses in (easeOut 0.1 s) and stays in while held;
    /// release (no drag) → the zoom launches at once from the size drawn right now and its first frames are the rebound
    /// (Motion.zoomEaseFromPress); moving into a drag releases the press back to 1 (spring) and the row scrolls.
    private func pressGesture(g: GeometryProxy, slot: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                guard pressEnabled, !zm.presented, items.indices.contains(current) else { return }
                let moved = hypot(v.translation.width, v.translation.height) > CaseRow.pressSlop
                if pressStart == nil, !pressing, !moved, dragStart == nil, abs(position - CGFloat(current)) < 0.05,
                   slot.insetBy(dx: -12, dy: -12).contains(v.startLocation) {
                    pressStart = CACurrentMediaTime()
                    withAnimation(.easeOut(duration: CaseRow.pressDuration)) { pressScale = CaseRow.pressScale }
                } else if pressStart != nil, moved || dragStart != nil {
                    pressStart = nil
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { pressScale = 1 }
                }
            }
            .onEnded { v in
                guard let t0 = pressStart else { return }
                pressStart = nil
                let cur = current
                guard !zm.presented, items.indices.contains(cur), dragStart == nil,
                      hypot(v.translation.width, v.translation.height) <= CaseRow.pressSlop else {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { pressScale = 1 }; return
                }
                // the size drawn now (a quick tap releases mid-press): easeOut progress of the 0.1 s press-in
                let u = min(1, (CACurrentMediaTime() - t0) / CaseRow.pressDuration)
                let eased = 1 - (1 - u) * (1 - u)
                let drawn = 1 - (1 - CaseRow.pressScale) * CGFloat(eased)
                pressing = true
                CaseRow.rowOrigin = g.frame(in: .global).origin
                CaseRow.pressLaunch = true
                openFront(g: g, slot: slot, scale: drawn)
                // the row case is hidden in the flight's first frame (LibraryView.open) → back to 1 unseen
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { pressScale = 1 }
                pressing = false
            }
    }

    /// the front case's open (335 take-off logic); `scale` = the pressed size the flight takes off from (342)
    private func openFront(g: GeometryProxy, slot: CGRect, scale: CGFloat) {
        let cur = current
        guard items.indices.contains(cur) else { return }
        do {
            // 335: `position` is the MODEL value — already the target while a snap is still easing in, so a tap in the
            // snap's tail took off from the resting pose while the case was still drawn turned / shifted / smaller (up to
            // 229 pt / 11° off in the simulator probe). A SwiftUI animation can't be stopped (a non-animated set is
            // additive: the snap keeps running), so the flight takes off from the DRAWN offset instead and eases it out
            // with the tilt; the row case is hidden in the same frame (LibraryView.open).
            CaseRow.pendingOffset = 0
            if HandoffFix.on, let d = CaseRow.drawn[cur], abs(d.position - CGFloat(cur)) > 0.0005 {
                CaseRow.pendingOffset = CGFloat(cur) - d.position
                HandoffProbe.log("tap during snap: drawn \(String(format: "%.4f", d.position)) → \(cur), flight takes off at offset \(String(format: "%.4f", CaseRow.pendingOffset))")
            }
            let gf = g.frame(in: .global)
            let r0 = slot.offsetBy(dx: gf.minX, dy: gf.minY)
            // 342: the pressed case, scaled about its centre (same anchor as CaseRowGyro's scaleEffect)
            let r = CGRect(x: r0.midX - r0.width * scale / 2, y: r0.midY - r0.height * scale / 2,
                           width: r0.width * scale, height: r0.height * scale)
            let k = r.width / JewelCase.caseWidth
            let cover = CGRect(x: r.minX + JewelCase.bookletLeft * k, y: r.minY + (JewelCase.caseHeight - JewelCase.bookletSize) / 2 * k,
                               width: JewelCase.bookletSize * k, height: JewelCase.bookletSize * k)
            let rk = r0.width / JewelCase.caseWidth
            let rest = CGRect(x: r0.minX + JewelCase.bookletLeft * rk, y: r0.minY + (JewelCase.caseHeight - JewelCase.bookletSize) / 2 * rk,
                              width: JewelCase.bookletSize * rk, height: JewelCase.bookletSize * rk)
            CaseRow.pressedOpen = scale == 1 ? nil : (pressed: cover, rest: rest)
            HandoffProbe.tapped(index: cur, origin: cover, image: ShownCover.image(artwork: items[cur].artwork, official: items[cur].officialQuery, pixels: ShownCover.sourcePixels(cover.width, scale: UIScreen.main.scale)))
            onOpen(items[cur], cover)
        }
    }

    private func snap(to i: Int) {
        withAnimation(CaseRow.flick) { position = CGFloat(i) }
        rememberRowAnchor(at: i)
    }

    /// 355 (t52u): keep the row on the same album when the home list is rebuilt after the intro.
    private func rememberRowAnchor(at index: Int) {
        guard items.indices.contains(index) else { return }
        let c = items[index]
        rowAnchorID = c.id
        rowAnchorKeys = c.identityKeys
        reportFocus(c)
    }
    /// 414: tell LibraryView which album is in front so the mini-bar can follow it before play starts.
    private func reportFocus(_ c: MusicCollection? = nil) {
        let album = c ?? (items.indices.contains(current) ? items[current] : nil)
        guard let album else { return }
        onFocus?(album)
    }
    private func followRowAnchorIfNeeded() {
        guard intro == nil, dragStart == nil else { return }
        guard let i = indexOfRowAnchor() else { return }
        let target = CGFloat(i)
        guard abs(position - target) > 0.001 else { return }
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) { position = target }
    }
    private func indexOfRowAnchor() -> Int? {
        if let id = rowAnchorID, let i = items.firstIndex(where: { $0.id == id }) { return i }
        let keys = Set(rowAnchorKeys)
        guard !keys.isEmpty else { return nil }
        return items.firstIndex { !Set($0.identityKeys).isDisjoint(with: keys) }
    }
}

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
    static func noteRow(slot: CGRect, in g: GeometryProxy) {
        guard enabled else { return }
        let gf = g.frame(in: .global), r = slot.offsetBy(dx: gf.minX, dy: gf.minY), k = r.width / JewelCase.caseWidth
        rowCover = CGRect(x: r.minX + JewelCase.bookletLeft * k, y: r.minY + (JewelCase.caseHeight - JewelCase.bookletSize) / 2 * k,
                          width: JewelCase.bookletSize * k, height: JewelCase.bookletSize * k)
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

/// 335: `--handoff-probe` (simulator only) — measures every carousel / 收藏 take-off: the source case's DRAWN pose (CaseRowItem's
/// animated position + gyro) against the flight's first pose (CaseFlightTilt) as projected screen corners, for every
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


/// 317: one blurred, saturated 64px copy of a cover per album — CIGaussianBlur off the main thread, cached
enum CaseRowBackdrop {
    nonisolated(unsafe) private static let cache = NSCache<NSString, UIImage>()
    nonisolated(unsafe) private static let ci = CIContext(options: [.useSoftwareRenderer: false])
    static func image(for c: MusicCollection) async -> UIImage? {
        if let hit = cache.object(forKey: c.id as NSString) { return hit }
        guard let url = c.artwork?.url(width: 96, height: 96),
              let src = await ArtworkCache.shared.image(for: url, pixelSize: 96) else { return nil }
        let id = c.id
        let out: UIImage? = await Task.detached(priority: .utility) {
            guard let cg = src.cgImage else { return nil }
            let input = CIImage(cgImage: cg)
            let side: CGFloat = 64
            let scaled = input.transformed(by: CGAffineTransform(scaleX: side / input.extent.width, y: side / input.extent.height))
            let blurred = scaled.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 9])
                .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.35, kCIInputBrightnessKey: 0.02])
                .cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
            guard let res = ci.createCGImage(blurred, from: blurred.extent) else { return nil }
            return UIImage(cgImage: res)
        }.value
        if let out { cache.setObject(out, forKey: id as NSString) }
        return out
    }
}


/// 318 / 319: the closed case's two visible edges as cross-sections of scene.ts's model (front → back over caseDepth):
/// free edge — lid plate 0…1.5 (cut edge), open gap onto the tray 1.5…2.85, the insert's spine (album colour,
/// '#3b3a36' without one) behind the clear side wall 2.85…9.35, base plate 9.35…10.4; bottom — lid plate 0…1.5, the
/// clear flange over the booklet's edge 1.5…4.3, the black tray seen through it 4.3…9.35, base plate 9.35…10.4.
/// 319: cut plastic = plasticTint at casePlasticOpacity + caseEdgeAlpha + plasticEdge (fresnel at a grazing face) =
/// 0.04 + 0.15 + 0.45 = 0.64 (makeCasePlastic), seen through; a face plate (flange) at 0.04 + fresnel ≈ 0.49.
enum CaseEdgeStyle {
    static let cut = Color(red: 0xb9 / 255, green: 0xbc / 255, blue: 0xc0 / 255)
        .opacity(Double(JewelCase.casePlasticOpacity + JewelCase.caseEdgeAlpha) + Double(JewelCase.plasticEdge))
    static let plate = Color(red: 0xb9 / 255, green: 0xbc / 255, blue: 0xc0 / 255)
        .opacity(Double(JewelCase.casePlasticOpacity) + Double(JewelCase.plasticEdge))
    static func spine(_ c: MusicCollection?) -> Color {
        c?.artwork?.backgroundColor.map { Color(cgColor: $0) } ?? Color(uiColor: JewelCase.insertFallbackUI)
    }
    static func right(spine: Color) -> LinearGradient {
        let D = JewelCase.caseDepth
        return LinearGradient(stops: [.init(color: cut, location: 0), .init(color: cut, location: 1.5 / D),
                                      .init(color: JewelCase.trayColor, location: 1.5 / D), .init(color: JewelCase.trayColor, location: 2.85 / D),
                                      .init(color: spine, location: 2.85 / D), .init(color: spine, location: 9.35 / D),
                                      .init(color: cut, location: 9.35 / D), .init(color: cut, location: 1)],
                              startPoint: .leading, endPoint: .trailing)
    }
    static let bottom: LinearGradient = {
        let D = JewelCase.caseDepth
        return LinearGradient(stops: [.init(color: cut, location: 0), .init(color: cut, location: 1.5 / D),
                                      .init(color: plate, location: 1.5 / D), .init(color: plate, location: 4.3 / D),
                                      .init(color: JewelCase.trayColor, location: 4.3 / D), .init(color: JewelCase.trayColor, location: 9.35 / D),
                                      .init(color: cut, location: 9.35 / D), .init(color: cut, location: 1)],
                              startPoint: .top, endPoint: .bottom)
    }()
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
    let spine: Color
    /// 332: 「放大时跳一下」 — the row case carries the phone-tilt parallax (CaseRowGyro, up to ≈ 3.9°) when tapped; the
    /// flight started from the plain row pose, so on a device the case snapped by that much at take-off. Now the
    /// flight starts from the exact tapped pose (gyro captured at the tap) and eases it out with the tilt.
    var gyro: CGSize = .zero
    /// 478: crate-preview open only — booklet quad in global space. Nil on close and on every other entry.
    var crateQuad: CrateOpenQuad? = nil
    var startRect: CGRect = .zero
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

    /// the pose at amount `a` for a flight laid out with its booklet at (0, 0, side, side) — about the case's centre,
    /// under the row's camera (scales with the case, so it is the same at every flight size)
    static func matrix(a: CGFloat, booklet side: CGFloat) -> CATransform3D {
        let k = side / JewelCase.bookletSize
        let W = JewelCase.caseWidth * k, H = JewelCase.caseHeight * k
        let x0 = -JewelCase.bookletLeft * k, y0 = -(JewelCase.caseHeight - JewelCase.bookletSize) / 2 * k
        return tilt(a, center: CGPoint(x: x0 + W / 2, y: y0 + H / 2), camera: JewelCase.detailCamera(caseWidth: W))
    }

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
        // 478: crate preview takeoff — warp the flying booklet onto the
        // isometric face, then ease that warp out with the existing amount
        // (1 − zoom). CaseRow tilt, edges and sheen stay on the other path.
        if let quad = crateQuad, startRect.width > 1 {
            return AnyView(
                content
                    .compositingGroup()
                    .projectionEffect(ProjectionTransform(quad.residual(base: base, start: startRect, amount: a)))
            )
        }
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
        return AnyView(ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                CaseEdgeStyle.right(spine: spine).frame(width: depth, height: H).padding(1).drawingGroup().padding(-1)
                    .projectionEffect(ProjectionTransform(CATransform3DConcat(right, T)))
                CaseEdgeStyle.bottom.frame(width: W, height: depth).padding(1).drawingGroup().padding(-1)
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
        })
    }
}


/// 319: 「横滑cd支持陀螺仪」 — the phone's tilt adds a few degrees to the row's pose (and so moves the sheen band). It
/// owns the CoreMotion source (GyroTiltMotion: 60 Hz device motion, low-passed, slowly re-centring), so only this view
/// and its cases re-evaluate per sample — never CaseRowView / LibraryView. Off (eased out) when a detail is up, on 收藏,
/// during search, in the background, or with Reduce Motion.
struct CaseRowGyro: View {
    let items: [MusicCollection]
    let order: [Int]
    let position: CGFloat
    let unit: CGFloat
    let center: CGPoint
    let active: Bool
    var landTick: Int = 0
    var front: Int = 0
    /// 335: while a carousel open is taking off / out, the row holds the exact gyro the flight took off with (it used to
    /// drop to 0 the moment the detail was presented while the tapped case was still on screen under the flight)
    var freeze: CGSize? = nil
    /// 342: the front case's press-in scale (tap → shrink, then the zoom pops it open)
    var pressScale: CGFloat = 1
    var pressAnchor: UnitPoint = .center
    /// 332 (user): after a carousel close lands, the front case carries on a little past its resting tilt and springs
    /// back (response 0.4, damping 0.7). Starts at 0 in the handoff frame → no jump; the flight is untouched.
    // Preserve the existing 1.98° landing kick when the home static pose is adjusted.
    static let landOvershoot: CGFloat = 0.09
    static let landKickReferenceTilt: CGFloat = -22
    static func kick(_ v: CGFloat) -> CGSize {
        CGSize(width: landKickReferenceTilt * landOvershoot * v, height: landKickReferenceTilt * landOvershoot * v)
    }
    static let gain: CGFloat = 0.55
    /// 332: the gyro turn last drawn (read at a tap by openFromCrate)
    @MainActor static var current: CGSize = .zero
    @MainActor static func note(_ g: CGSize) { current = g }   // GyroTiltMotion caps at 7° → ≤ ~3.9° here
    @StateObject private var motion = GyroTiltMotion()
    @State private var strength: CGFloat = 0
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var running: Bool { active && !reduceMotion && scenePhase == .active }

    var body: some View {
        let k = strength * Self.gain
        let live = CGSize(width: motion.tilt.width * k, height: motion.tilt.height * k)
        let g = (HandoffFix.on ? freeze : nil) ?? live
        let _ = HandoffFix.on ? () : Self.note(g)
        ZStack(alignment: .topLeading) {
            ForEach(order, id: \.self) { i in
                // 332: the content closure only re-runs while the settle keyframes play (≈0.7 s after a close lands)
                KeyframeAnimator(initialValue: CGFloat(0), trigger: landTick) { v in
                    let kk = i == front && (freeze == nil || !HandoffFix.on) ? Self.kick(v) : .zero
                    // 335: the tap reads the front case's drawn gyro INCLUDING the landing kick (a tap within ~0.7 s of a
                    // close landing took off ≈2° off the drawn pose)
                    let _ = i == front && HandoffFix.on && freeze == nil ? Self.note(CGSize(width: g.width + kk.width, height: g.height + kk.height)) : ()
                    CaseRowItem(c: items[i], index: i, position: position, unit: unit, center: center,
                                gyro: CGSize(width: g.width + kk.width, height: g.height + kk.height))
                } keyframes: { _ in
                    CubicKeyframe(1, duration: 0.12)
                    SpringKeyframe(0, duration: 0.6, spring: Spring(response: 0.4, dampingRatio: 0.7))
                }
                .scaleEffect(i == front ? pressScale : 1, anchor: pressAnchor)   // 342
                .modifier(ExternalTileHide(id: items[i].id))
            }
        }
        .onAppear { update(running) }
        .onChange(of: running) { _, on in update(on) }
        .onDisappear { motion.stop() }
    }

    private func update(_ on: Bool) {
        if on {
            motion.start()
            withAnimation(.easeOut(duration: 0.6)) { strength = 1 }
        } else {
            // 320: eased back to the plain row pose over 0.3 s (was an instant snap at the tap), then the sensor stops
            withAnimation(.easeOut(duration: 0.3)) { strength = 0 }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(0.32))
                if !running { motion.stop() }
            }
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


/// 326 (user reference): 收藏 / search cell — the flat jewel case with the album's CD peeking out to the right from
/// behind it: disc diameter = case height, vertically centred, centre on the case's right edge (half visible).
/// The case shrinks so both fit the cell; the case (and its reported booklet frame) is still what the zoom flies from.
struct DiscPeekLayout: Layout {
    static var ratio: CGFloat { JewelCase.caseHeight / JewelCase.caseWidth }
    /// 327: disc diameter = 92 % of the case height (inside the case's top / bottom edges)
    static let discK: CGFloat = 0.80   // 333 (user): 92% → 86%; 337 (t1125u): 86% → 80% of the case height
    /// 338 (user t1140u): how much of the disc's diameter shows beyond the case's right edge — was ½ (centre on the
    /// edge, 327–337), now ¼ (half the protrusion). The tuck / reveal slides (−d/2) still end fully behind the case.
    static let peekFrac: CGFloat = 0.25
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 160
        // the case keeps its 337 size (cell layout + flight hand-off unchanged); the freed d/4 at the right stays empty
        let caseW = w / (1 + Self.ratio * Self.discK / 2)
        return CGSize(width: w, height: caseW * Self.ratio)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let caseW = b.width / (1 + Self.ratio * Self.discK / 2), h = caseW * Self.ratio, d = h * Self.discK
        subviews[0].place(at: CGPoint(x: b.minX + caseW + d * (Self.peekFrac - 0.5), y: b.midY), anchor: .center,
                          proposal: ProposedViewSize(width: d, height: d))   // the disc, behind
        subviews[1].place(at: CGPoint(x: b.minX, y: b.minY), proposal: ProposedViewSize(width: caseW, height: h))
    }
}

/// 329: the 收藏 / search peek disc — our black disc (grooves, fixed sheen, centre hole, no label), drawn once.
/// 1 px transparent padding (inset) so the circle's edge is filtered when scaled.
enum PeekDisc {
    /// 331: slide-OUT spring (tab reveal + after a close lands); the slide-in before a zoom stays a clean 0.25 s ease
    static var out: Animation { .spring(response: 0.45, dampingFraction: 0.68) }
    /// 334 (user): 收藏 close only — gentler slide-out after the case lands: slower spring, small overshoot,
    /// smaller roll (−12° → 0), 0.05 s after landing. Tab reveal / search keep `out` and −25°.
    static var closeOut: Animation { .spring(response: 0.6, dampingFraction: 0.82) }
    static let closeDelay: Double = 0.05
    static let roll: Double = -25
    static let closeRoll: Double = -12
    static let image: UIImage = {
        let side: CGFloat = 240, pad: CGFloat = 1
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = max(2, UIScreen.main.scale); fmt.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: fmt).image { ctx in
            let c = ctx.cgContext
            let R = side / 2 - pad, o = CGPoint(x: side / 2, y: side / 2)
            let disc = CGRect(x: o.x - R, y: o.y - R, width: 2 * R, height: 2 * R)
            c.setFillColor(UIColor(white: 0.05, alpha: 1).cgColor); c.fillEllipse(in: disc)
            c.saveGState(); c.addEllipse(in: disc); c.clip()
            // grooves (VinylGrooves: 26 rings, every 5th brighter)
            c.setLineWidth(0.6)
            for i in 0..<26 {
                let r = R - 2 * R * (0.05 + CGFloat(i) * 0.012)
                guard r > R * 0.34 else { break }
                c.setStrokeColor(UIColor(white: 1, alpha: i.isMultiple(of: 5) ? 0.07 : 0.03).cgColor)
                c.strokeEllipse(in: CGRect(x: o.x - r, y: o.y - r, width: 2 * r, height: 2 * r))
            }
            // plain centre (no label): a slightly lifted matte disc
            let lr = R * 0.33
            c.setFillColor(UIColor(white: 0.085, alpha: 1).cgColor)
            c.fillEllipse(in: CGRect(x: o.x - lr, y: o.y - lr, width: 2 * lr, height: 2 * lr))
            // fixed sheen (VinylDiscView's angular gradient: two soft white lobes), as thin wedges
            let n = 180
            for k in 0..<n {
                let t = Double(k) / Double(n)
                let a = max(0, cos((t * 360 - 30 - 60) * .pi / 90)) * 0.07 * (t < 0.5 ? 1 : 0.7)
                guard a > 0.002 else { continue }
                let a0 = CGFloat(t) * 2 * .pi, a1 = a0 + 2 * .pi / CGFloat(n) + 0.002
                c.move(to: o); c.addArc(center: o, radius: R, startAngle: a0, endAngle: a1, clockwise: false); c.closePath()
                c.setFillColor(UIColor(white: 1, alpha: a).cgColor); c.fillPath()
            }
            c.restoreGState()
            // rim hairline + spindle hole
            c.setStrokeColor(UIColor(white: 1, alpha: 0.08).cgColor); c.setLineWidth(0.5)
            c.strokeEllipse(in: disc.insetBy(dx: 0.25, dy: 0.25))
            let h = 2 * R * 0.022
            c.setFillColor(UIColor(red: 0.025, green: 0.03, blue: 0.04, alpha: 1).cgColor)
            c.fillEllipse(in: CGRect(x: o.x - h / 2, y: o.y - h / 2, width: h, height: h))
        }
    }()
}

struct DiscPeekCell<Case: View>: View {
    let collection: MusicCollection
    /// 327: the disc slid left, fully behind the case (before the zoom / until the close has landed)
    var tucked: Bool = false
    /// 329: staggered tab-switch reveal — hidden behind the case until this flips false (own delay per cell)
    var revealHidden: Bool = false
    var revealDelay: Double = 0
    /// 334: roll while tucked (−25°; the 收藏 close swaps it to −12° while the disc is still hidden behind the case)
    var tuckRoll: Double = PeekDisc.roll
    @ViewBuilder let content: () -> Case
    var body: some View {
        DiscPeekLayout {
            GeometryReader { g in
                // 329 (user): a plain black disc (no art label — it duplicated the cover); one cached image for every cell
                Image(uiImage: PeekDisc.image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: g.size.width, height: g.size.height)
                    // 331: pushed out with a little roll (−25° → 0) on a lively spring (slight overshoot)
                    .rotationEffect(.degrees(revealHidden ? -25 : 0))
                    .offset(x: revealHidden ? -g.size.width / 2 : 0)
                    .animation(revealHidden ? nil : PeekDisc.out.delay(revealDelay), value: revealHidden)
                    .rotationEffect(.degrees(tucked ? tuckRoll : 0))
                    .offset(x: tucked ? -g.size.width / 2 : 0)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            content()
        }
    }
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

/// Same row as the home bar (mini player + search), driven by the same zm.barOut / BarSlideDown.
struct SheetBarCopy: View {
    @EnvironmentObject private var zm: LibraryZoomModel
    let suggestion: MiniSuggestion?
    let artwork: Artwork?
    let official: OfficialCoverQuery?
    let search: Bool
    var restMinY: CGFloat? = nil
    var showBlur: Bool = false
    var lockedTitle: String? = nil
    var lockedArtist: String? = nil

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(alignment: .center, spacing: 10) {
                MiniPlayer(open: {}, suggestion: suggestion, hideDisc: false,
                           onDiscFrame: { _ in }, onLabelFrame: { _ in },
                           coverArtwork: artwork, coverOfficial: official,
                           lockedTitle: lockedTitle, lockedArtist: lockedArtist)
                if search {
                    GlassCircleButton(systemImage: "magnifyingglass", accessibilityText: L("搜索")) {}
                }
            }
            .padding(.horizontal, DS.tabBarSideInset)
            .padding(.bottom, DS.miniPlayerBottomPadding)
            .background { if showBlur { BottomGradientBlur() } }
            .modifier(BarSlideDown(progress: zm.barOut, restMinY: restMinY))
        }
        .allowsHitTesting(false)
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


/// Search changes alpha only: close fades the field out before revealing chrome.
private struct SearchChromeVisibility: ViewModifier {
    @EnvironmentObject private var zm: LibraryZoomModel
    var homeOnly = false
    func body(content: Content) -> some View {
        let visible = !zm.inlineSearch && (!homeOnly || zm.tab == .library)
        content
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
            .animation(.easeInOut(duration: 0.15).delay(zm.inlineSearch ? 0 : 0.15), value: zm.inlineSearch)
    }
}


/// One fixed header for both pages. UISearchBar owns actual text input and
/// keyboard behavior; the explicitly requested centered expansion and tab blur
/// are application-managed transitions, not a claimed native navigation morph.
private struct NativeSearchChrome: UIViewControllerRepresentable {
    @ObservedObject var zm: LibraryZoomModel
    func makeUIViewController(context: Context) -> NativeSearchHeaderController {
        NativeSearchHeaderController(zm: zm)
    }
    func updateUIViewController(_ vc: NativeSearchHeaderController, context: Context) {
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
    private var pendingExpand: DispatchWorkItem?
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
        fieldClearGlyph.tintColor = .black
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
        tabSurface.view.frame = CGRect(x: (view.bounds.width - w) / 2, y: 6, width: w, height: h)
        settings.frame = CGRect(x: view.bounds.width - DS.contentInset - h, y: 6, width: h, height: h)
        let field = CGRect(x: DS.contentInset, y: settings.frame.minY,
                           width: max(0, settings.frame.minX - 10 - DS.contentInset), height: h)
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
        pendingExpand?.cancel()
        pendingExpand = nil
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

    /// Start the compact-to-full expand once tabs are no longer solid, without
    /// waiting for the remaining blur frames or the SwiftUI completion hop.
    private func scheduleExpandWhenTabsClear(token: Int, immediately: Bool) {
        pendingExpand?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingExpand = nil
            let next = self.presentation.tabsHidden(token, openNow: self.zm.inlineSearch, coveredNow: self.detailCoversSearch)
            self.perform(next, token: token)
        }
        pendingExpand = work
        // Only the already-clear path (a reverse left tabs faded) skips the blur wait.
        // Otherwise expand waits for animateTabVisual's completion so tab blur finishes first.
        if immediately { DispatchQueue.main.async(execute: work) }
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
            pendingExpand?.cancel()
            pendingExpand = nil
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
