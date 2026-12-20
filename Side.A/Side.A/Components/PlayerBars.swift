import UIKit
import SwiftUI
import Foundation
import MusicKit

/// SF Symbols 播放 / 暂停字形（系统字形，非自绘）。
struct PlaybackSymbol: View {
    let isPlaying: Bool
    var size: CGFloat = 13
    /// t180u：详情页内 = 专辑主题色；首页 mini player 不在详情环境里 → 默认墨色
    @Environment(\.detailTheme) private var theme
    var body: some View {
        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(theme.ink)
            // t134u：播放 ↔ 暂停字形用系统 replace 符号过渡交叉淡入
            .contentTransition(.symbolEffect(.replace))
            .animation(.easeInOut(duration: 0.2), value: isPlaying)
    }
}

/// t136u：迷你播放条字形光学平衡（SF Symbols semibold 实测墨迹）：
/// 13pt 时 pause.fill 8.25×12.00（面积 80）、play.fill 10.15×11.95（73）、forward.fill 18.05×10.95（121）——
/// 播放 / 暂停其实比 forward 更高，「显小」来自墨迹面积只有它的 66% / 61%。
/// 两个播放条的控制图标统一微调为 15.5pt / 14pt，热区保持不变。
enum MiniGlyph {
    static let playPause: CGFloat = 15.5
    static let forward: CGFloat = 14
}

/// Keep tap feedback through request acceptance and transient startup state changes.
struct PlaybackButtonFeedback {
    private(set) var target: Bool?
    private(set) var accepted = false
    private(set) var generation = 0
    mutating func begin(isPlaying: Bool) {
        generation &+= 1
        accepted = false
        target = !isPlaying
    }
    func displayed(actual: Bool) -> Bool { target ?? actual }
    mutating func finish(accepted: Bool) {
        guard target != nil else { return }
        self.accepted = accepted
        if !accepted { target = nil }
    }
    /// Called only after the matching observation has remained stable.
    mutating func confirm(actual: Bool, generation: Int) {
        guard self.generation == generation, accepted, target == actual else { return }
        target = nil
    }
    mutating func expire(generation: Int) {
        guard self.generation == generation else { return }
        target = nil
    }
}

struct SystemPlaybackButton: View {
    @EnvironmentObject private var music: AppleMusicStore
    @State private var feedback = PlaybackButtonFeedback()
    let isPlaying: Bool
    var size: CGFloat = 13
    var disabled = false
    /// t631u: hit frame height (mini player 48, detail waveform bar 40)
    var height: CGFloat = 40
    let action: () -> Void
    var body: some View {
        let displayed = feedback.displayed(actual: isPlaying)
        Button {
            feedback.begin(isPlaying: isPlaying)
            action()
        } label: {
            PlaybackSymbol(isPlaying: displayed, size: size)
                .frame(width: 32, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressShrink)
        .disabled(disabled || feedback.target != nil)
        .opacity(disabled ? 0.35 : 1)
        .accessibilityLabel(displayed ? L("暂停") : L("播放"))
        .onChange(of: music.playbackRequestRevision) { _, _ in
            feedback.finish(accepted: music.playbackRequestAccepted)
        }
        .modifier(PlaybackFeedbackLifecycle(feedback: $feedback, isPlaying: isPlaying))
    }
}

/// Mini player and detail controls share confirmation, cancellation and timeout rules.
struct PlaybackFeedbackLifecycle: ViewModifier {
    @EnvironmentObject private var music: AppleMusicStore
    @Binding var feedback: PlaybackButtonFeedback
    let isPlaying: Bool

    private struct Observation: Equatable {
        let generation: Int
        let target: Bool?
        let actual: Bool
        let accepted: Bool
        let preparing: Bool
    }

    func body(content: Content) -> some View {
        let observation = Observation(generation: feedback.generation, target: feedback.target,
                                      actual: isPlaying, accepted: feedback.accepted,
                                      preparing: music.isPreparing)
        content
            .onChange(of: music.demoUnavailable) { _, unavailable in
                if unavailable { feedback.finish(accepted: false) }
            }
            .task(id: observation) {
                guard observation.target == observation.actual, observation.accepted,
                      !observation.preparing else { return }
                do { try await Task.sleep(for: .milliseconds(650)) }
                catch { return }
                guard !Task.isCancelled else { return }
                feedback.confirm(actual: observation.actual, generation: observation.generation)
            }
            .task(id: feedback.generation) {
                guard feedback.target != nil else { return }
                let generation = feedback.generation
                do { try await Task.sleep(for: .seconds(12)) }
                catch { return }
                guard !Task.isCancelled else { return }
                feedback.expire(generation: generation)
            }
    }
}

/// 首页和详情共用的「下一首」。切歌可能立即替换播放条，在提交动作前触发一次触感。
struct NextTrackButton: View {
    var size: CGFloat = 13
    var height: CGFloat = 40   // t631u
    var color: Color = DS.ink  // t633u: detail bar passes its theme ink
    var disabled = false       // t633u: detail bar, album not the one playing
    let action: () -> Void
    var body: some View {
        Button {
            OpenHaptic.fire()
            action()
        } label: {
            Image(systemName: "forward.fill")
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 36, height: height)
                .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(.pressShrink)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .animation(.easeOut(duration: 0.2), value: disabled)
        .accessibilityLabel(L("下一首"))
    }
}

/// t744u: single playback-mode button — `repeat` (all) → `repeat.1` (one) → `shuffle` → …; icon swap only, no background
struct PlayModeButton: View {
    let mode: Int
    var size: CGFloat = 13
    var color: Color = DS.ink
    var disabled = false
    let action: () -> Void
    var body: some View {
        Button {
            OpenHaptic.fire()
            action()
        } label: {
            Image(systemName: mode == 2 ? "shuffle" : (mode == 1 ? "repeat.1" : "repeat"))
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(color)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 36, height: 40)
                .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(.pressShrink)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .accessibilityLabel(mode == 2 ? L("随机播放") : (mode == 1 ? L("单曲循环") : L("列表循环")))
    }
}

/// 系统 SF Symbols 播放/暂停控件（苹果控件库），工程内不自绘任何 Capsule 图标。
struct SystemPauseButton: View {
    var size: CGFloat = 14

    var body: some View {
        Button(L("暂停"), systemImage: "pause.fill") { }
            .labelStyle(.iconOnly)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(DS.ink)
            .buttonStyle(.plain)
    }
}

/// Retain the visible metadata while the home timeline is scrubbing or settling.
/// Playback buttons continue to read the live player.
struct MiniPlayerContentSnapshot {
    let playbackID: String?
    let title: String
    let artist: String
    let duration: Double
    let coverName: String
    let artwork: Artwork?
    let official: OfficialCoverQuery?
    let suggestion: MiniSuggestion?
}

/// 首页底部正在播放条：有真实 Apple Music 曲目时显示其标题 / 艺人 / 播放状态，否则显示演示内容。
struct MiniPlayer: View {
    @Environment(\.discBackStyle) private var backStyle
    @EnvironmentObject private var music: AppleMusicStore
    @EnvironmentObject private var zm: LibraryZoomModel
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 点击播放条（除右侧播放键外）= 打开当前专辑的播放页
    var open: () -> Void = {}
    /// The focused album can preview a song while an unrelated queue is paused.
    var suggestion: MiniSuggestion? = nil
    var previewingSelection = false
    /// 详情从 mini 打开/缩回期间只隐藏封面标签，黑胶盘面保留。
    var hideDisc: Bool = false
    var onDiscFrame: (CGRect) -> Void = { _ in }
    /// t226u：标签封面与首页格子 / 详情封套同源（官方封面优先，否则同一个 Apple Artwork + 同一缓存尺寸）
    var coverArtwork: Artwork? = nil
    var coverOfficial: OfficialCoverQuery? = nil
    var homeCoverURL: URL? = nil
    @State private var homeCover: (url: URL, image: UIImage?)?
    /// When set (standing-in bar copy), keep the exact title/artist the primary bar
    /// was already showing. Do not re-bind to a later player or album-title string.
    var lockedTitle: String? = nil
    var lockedArtist: String? = nil
    var frozenContent: MiniPlayerContentSnapshot? = nil
    var onNext: () -> Void = {}

    /// Browsing may retain metadata, but an accepted new track always supersedes it.
    private var displaySnapshot: MiniPlayerContentSnapshot? {
        guard let frozenContent, frozenContent.playbackID == music.currentSongID?.rawValue,
              !music.isPlaying || frozenContent.suggestion == nil else { return nil }
        return frozenContent
    }

    private var usesCurrentTrack: Bool {
        music.hasCurrentTrack && (!previewingSelection || music.isPlaying)
    }
    private var sug: MiniSuggestion? {
        guard !usesCurrentTrack, !DemoMode.enabled else { return nil }
        if let snapshot = displaySnapshot { return snapshot.suggestion }
        return suggestion
    }
    private var title: String { lockedTitle ?? displaySnapshot?.title ?? (usesCurrentTrack ? music.currentTitle : (sug?.title ?? music.demoMiniTitle)) }
    private var artist: String { lockedArtist ?? displaySnapshot?.artist ?? (usesCurrentTrack ? music.currentArtistDisplay : (sug?.artist ?? AlbumData.artist)) }
    private var durationValue: Double { displaySnapshot?.duration ?? (usesCurrentTrack ? music.duration : (sug.map { $0.duration } ?? AppleMusicStore.demoDuration)) }
    private var discCoverName: String { displaySnapshot?.coverName ?? music.demoCoverName }
    private var discOfficial: OfficialCoverQuery? {
        if let snapshot = displaySnapshot { return snapshot.official }
        return coverOfficial
    }
    /// 只在换歌时变化（时长后到不会触发动画）
    private var trackKey: String { title + "\u{1}" + artist }
    private var discArtwork: Artwork? {
        if let snapshot = displaySnapshot { return snapshot.artwork }
        return coverArtwork ?? (usesCurrentTrack ? music.currentArtwork : sug?.artwork)
    }

    // A shelf thumbnail, a full-size Apple image and a late official match
    // can all represent the same album. Only the album owns a transition.
    private struct DiscRequest: Equatable {
        let id: String
        let url: URL?
        let waiting: Bool
    }
    private struct DiscPrint: Identifiable {
        let id: String
        let snapshot: MiniArtworkSnapshot?
    }
    @State private var prints: [DiscPrint] = []

    private var discRequest: DiscRequest {
        let pixels = ArtworkFill.pixels(side: ArtworkFill.detailSide, scale: displayScale)
        let art = discArtwork
        let url = art?.url(width: pixels, height: pixels)
        let key = discOfficial.map { "album:\($0.id)" } ?? url?.absoluteString
            ?? art.map { "local:\($0.hashValue)" }
            ?? (DemoMode.enabled ? "asset:\(discCoverName)" : "silver")
        let pending = zm.coverPlaybackPending.map { music.isCurrentPlaybackRequest($0.request) } == true
        let emptyEntry = music.isPlaying && music.currentSongID == nil && art == nil && discOfficial == nil
        return DiscRequest(id: key, url: url, waiting: pending || music.isPreparing || emptyEntry ||
                           (homeCoverURL != nil && homeCover?.url != homeCoverURL))
    }

    // Hold just the current image if the shared cache evicts it. A delayed
    // response for another URL must never paint over a new selection.
    private func homeImage(for url: URL) -> UIImage? {
        if homeCover?.url == url, let image = homeCover?.image { return image }
        return ArtworkCache.shared.cachedHomeCover(for: url)
    }

    private func resolveHomeCover() async {
        guard let url = homeCoverURL else { homeCover = nil; return }
        var image = homeImage(for: url)
        if image == nil { image = await ArtworkCache.shared.homeCrateImage(for: url) }
        guard !Task.isCancelled else { return }
        homeCover = (url, image)
    }

    /// Keep the already rendered bitmap when a detail page returns. Artwork
    /// values can be reconstructed by MusicKit during the close, so their
    /// object value is not a stable cache identity; the render cache key is.
    private var discSnapshot: MiniArtworkSnapshot? {
        let art = discArtwork
        // A missing library image must not fall back to a sample album's asset.
        guard art != nil || discOfficial != nil || DemoMode.enabled else { return nil }
        if let url = homeCoverURL, let image = homeImage(for: url) {
            return MiniArtworkSnapshot(coverName: discCoverName, artwork: art, homeURL: url, image: image)
        }
        let expected = MiniArtworkSnapshot(coverName: discCoverName, artwork: art,
                                           official: discOfficial, scale: displayScale)
        if art == nil, let official = discOfficial, expected.image == nil {
            return zm.miniRenderedArtwork.flatMap { $0.cacheKey == "official:\(official.id)" ? $0 : nil }
        }
        for snap in [zm.miniArtwork, zm.miniRenderedArtwork].compactMap({ $0 }) {
            if snap.image != nil, snap.cacheKey == expected.cacheKey { return snap }
        }
        if expected.image == nil {
            let pixels = ArtworkFill.pixels(side: ArtworkFill.detailSide, scale: displayScale)
            if let image = ArtworkCache.shared.detailPreview(for: art, official: discOfficial, pixels: pixels) {
                var preview = expected
                preview.image = image
                return preview
            }
        }
        return expected.image == nil ? nil : expected
    }

    // Never mount a blank loader as a replacement for the visible print.
    // Awaiting the shared cache here also prevents a retired view's callback
    // from putting a previous album back into the return cache.
    private func resolveDisc(_ request: DiscRequest, initial: MiniArtworkSnapshot?) async {
        guard !request.waiting, !Task.isCancelled else { return }
        if let shown = prints.last, shown.id == request.id, shown.snapshot != nil { return }
        var ready = initial ?? discSnapshot
        if ready == nil {
            let art = discArtwork, official = discOfficial, name = discCoverName
            let pixels = ArtworkFill.pixels(side: ArtworkFill.detailSide, scale: displayScale)
            var snap = MiniArtworkSnapshot(coverName: name, artwork: art, official: official, scale: displayScale)
            if art != nil, !snap.remote {
                // MusicKit renders device-only artwork directly, without a bitmap callback.
                ready = snap
            } else if let url = request.url, snap.remote,
                      let image = await ArtworkCache.shared.image(for: url, pixelSize: pixels) {
                snap.image = image
                ready = snap
            } else if !Task.isCancelled, let official,
                      let image = await OfficialCoverStore.shared.image(for: official, pixelSize: pixels) {
                snap = MiniArtworkSnapshot(coverName: name, artwork: art, official: official, scale: displayScale)
                snap.image = image
                ready = snap
            }
        }
        guard !Task.isCancelled, request == discRequest else { return }
        let next = DiscPrint(id: request.id, snapshot: ready)
        if let ready, ready.image != nil { zm.miniRenderedArtwork = ready }
        guard let old = prints.last, old.id != next.id, !reduceMotion else {
            withoutAnimation { prints = [next] }
            return
        }
        // Keep the outgoing pixels fully opaque below the incoming layer.
        // Fading both at once lets the bright glass background show through.
        withAnimation(.easeInOut(duration: 0.24)) {
            prints = [old, next]
        } completion: {
            guard prints.count == 2, prints.last?.id == next.id else { return }
            withoutAnimation { prints.removeFirst() }
        }
    }

    private var discFace: some View {
        let request = discRequest
        let initial = prints.isEmpty ? discSnapshot : nil
        let layers = prints.isEmpty ? [DiscPrint(id: request.id, snapshot: initial)] : prints
        return ZStack {
            ForEach(layers) { layer in
                Group {
                    if let snap = layer.snapshot {
                        CaseCD(open: 1, turn: 0, coverName: snap.coverName, artwork: snap.artwork,
                               official: nil, snapshot: snap, spinClock: nil,
                               angle: .zero, showsPrint: !hideDisc, onResolved: { resolved in
                                   // Local MusicKit prints use this path to retain the CD rim.
                                   guard resolved.image != nil, prints.last?.id == layer.id else { return }
                                   zm.miniRenderedArtwork = resolved
                               })
                    } else if !hideDisc {
                        Image(uiImage: backStyle.image).resizable().interpolation(.high)
                    }
                }
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
        }
        .task(id: request) { await resolveDisc(request, initial: initial) }
        .task(id: homeCoverURL) { await resolveHomeCover() }
        .frame(width: DS.disc, height: DS.disc)
        // The full-size jewel case has a dark cut edge from radius 0.978.
        // Crop only the mini face inside that lip, keeping the 32pt footprint.
        .scaleEffect(MiniBar.faceScale)
        .clipShape(CDRing(inner: MiniBar.hubRatio), style: FillStyle(eoFill: true))
    }

    /// Leave the whole hub transparent, including when the silver placeholder is visible.
    private var centerRing: some View {
        let diameter = MiniBar.disc * MiniBar.hubRatio
        return CDRing(inner: 0.127 / 0.31)
            .stroke(.linearGradient(colors: [.white.opacity(0.9), .black.opacity(0.32)],
                                    startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.55)
            .frame(width: diameter, height: diameter)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 7) {
                // t631u: 48pt slot (was 40) is the capsule's leading circular cap. The disc is
                // centered inside that cap, not inset by an extra leading pad.
                discFace
                    .scaleEffect(MiniBar.disc / DS.disc)
                    .frame(width: MiniBar.disc, height: MiniBar.disc)
                    // t122u：播放时小唱片匀速旋转（5s 一圈），暂停停在当前角度，继续时从该角度接着转
                    .modifier(MiniDiscRotation(phase: zm.miniPhase,
                                              playing: usesCurrentTrack ? music.isPlaying : (sug == nil && music.demoPlaying),
                                              offscreen: zm.presented && zm.landed && zm.barOut == 1 && !zm.closing))
                .frame(width: MiniBar.disc, height: MiniBar.disc)
                // The hub stays centered while the printed cover spins or crossfades.
                .overlay { if !hideDisc { centerRing } }
                // Cover now fills the disc, so report the full 32pt circle (not the old vinyl sticker).
                .onGeometryChange(for: CGRect.self) { geo in
                    geo.frame(in: .global)
                } action: { onDiscFrame($0) }
                // t631u: 唱片居中于 48pt 胶囊左端圆帽（(48-27)/2 = 10.5pt 左边距；Apple Music mini player 实测 48pt 高），
                // 右侧不留空白：唱片右缘 → 文字左缘 = HStack spacing。
                .padding(.leading, MiniBar.discInset)
                .frame(height: MiniBar.height)

                VStack(alignment: .leading, spacing: 1) {
                    // t123u：换歌时逐词上飘动画（旧词向上淡出，新词从下方 8pt 模糊淡入，逐词错开）
                    FloatingText(key: trackKey,
                                 tokens: FloatingText.words(title, font: .system(size: MiniText.title, weight: .semibold)),
                                 color: DS.ink)
                    // 第二行：艺人 · 歌曲时长（灰色，m:ss 用 SF Mono）；比第一行稍晚开始
                    FloatingText(key: trackKey,
                                 tokens: FloatingText.words(artist, font: .system(size: MiniText.artist))
                                    + (durationValue > 0 ? [
                                        .init(text: "·", font: .system(size: MiniText.artist)),
                                        .init(text: musicTime(durationValue), font: .system(size: MiniText.artist, design: .monospaced))
                                    ] : []),
                                 color: DS.ink,          // t130u：第二行与歌名同为黑色
                                 startDelay: 0.08)
                }

                Spacer(minLength: 0)
                // t275u: sleep timer indicator, just left of the play / next buttons
                SleepBadge(color: DS.secondary)
                    .padding(.trailing, 6)
                // 给右侧「播放 + 下一首」两键留位（32 + 36 − 6pt 外伸 = 62pt），标题在此之前截断
                Color.clear.frame(width: 62, height: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(GlassCapsulePressButtonStyle())
        .overlay(alignment: .trailing) {
            // 播放键 / 下一首独立于整条的点击
            HStack(spacing: 0) {
                // Keep one button identity when the suggested track becomes the real queue entry.
                SystemPlaybackButton(isPlaying: usesCurrentTrack ? music.isPlaying : (sug == nil && music.demoPlaying),
                                     size: MiniGlyph.playPause,
                                     disabled: music.freezesTransportWithoutMembership,
                                     height: MiniBar.height) {
                    guard !music.freezesTransportWithoutMembership else { return }
                    if music.isRestoringPlayback {
                        music.pausePlayback()
                    } else if usesCurrentTrack {
                        Task { await music.togglePlayback() }
                    } else if let sug {
                        sug.play(0)
                    } else {
                        music.selectDemo(music.demoTrack)
                    }
                }
                // 下一首的触感由共用按钮触发。
                NextTrackButton(size: MiniGlyph.forward, height: MiniBar.height,
                                disabled: music.freezesTransportWithoutMembership
                                    || music.isRestoringPlayback || (sug?.canPlayNext == false)
                                    || (usesCurrentTrack && !music.hasNextTrack)) {   // t704u
                    guard !music.freezesTransportWithoutMembership else { return }
                    onNext()
                    if usesCurrentTrack { Task { await music.skip(next: true) } }
                    else if let sug { sug.play(1) }      // t184u：下一首 = 第 2 首
                    else { music.nextDemo() }
                }
            }
            .padding(.trailing, -6)
        }
        .padding(.trailing, 14)
        .playButtonGlassCapsule(height: MiniBar.height)
    }
}

/// t631u: home / tab mini player capsule = Apple Music's (iPhone 16 Pro screenshot: 181px / 3.73 ≈ 48pt; was 40)
enum MiniBar {
    static let height: CGFloat = 48
    static let faceScale: CGFloat = 1.04
    static let hubRatio: CGFloat = faceScale * 0.31
    static let disc: CGFloat = 32   // t696u: 27 → 32 (+18.5%), still centred in the 48pt cap
    static var discInset: CGFloat { (height - disc) / 2 }   // 8
}

/// Global frame of the detail-page waveform capsule, so the page-wide album swipe can ignore drags that start inside it.
enum WaveformScrubFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// Use points for the fractional stroke. Drawing and feedback share the same fixed centres.
private struct WaveformAxis {
    static let barWidth: CGFloat = 1.2
    static let pressedWidth: CGFloat = 2
    static let pitch = barWidth + 4

    let width: CGFloat
    let count: Int
    let firstCenter: CGFloat

    init(width: CGFloat) {
        self.width = max(1, width)
        // Reserve room at both ends so pressing the first or last bar never clips it.
        count = 1 + Int(max(0, self.width - Self.pressedWidth) / Self.pitch)
        firstCenter = (self.width - CGFloat(count - 1) * Self.pitch) / 2
    }

    func center(at index: Int) -> CGFloat {
        firstCenter + CGFloat(index) * Self.pitch
    }

    static func headWidth(growth: CGFloat) -> CGFloat {
        barWidth + (pressedWidth - barWidth) * min(1, max(0, growth))
    }

    func fraction(at x: CGFloat) -> Double {
        min(1, max(0, Double(x / width)))
    }

    func index(at fraction: Double) -> Int {
        let index = ((CGFloat(fraction) * width - firstCenter) / Self.pitch).rounded()
        return min(count - 1, max(0, Int(index)))
    }
}

/// 详情页底部波形控制条，竖线数量随可用宽度变化。
/// `levels` 为 0…1 的振幅（本地音频 = RMS 实测；Apple Music = 歌曲 ID 种子伪波形）；
/// 为 nil 时用原片风格的演示波形。
struct WaveformBar: View {
    let progress: Double
    var levels: [Double]? = nil
    var isPlaying: Bool = true
    var toggle: (() -> Void)? = nil
    /// Only the play/pause key is gated; scrub, mode and next retain their existing rules.
    var playbackDisabled = false
    /// t633u: next track, right of play (mini player order); nil = no next button
    var next: (() -> Void)? = nil
    var nextEnabled = true
    /// t744u: playback-mode button (left end, mirrors play / next on the right); nil = no button
    var playModeCycle: (() -> Void)? = nil
    var playMode = 0
    var playModeEnabled = true
    /// 波形内按下立即预览，轻点或拖动松手时只提交一次 seek（0…1）。
    var seek: ((Double) -> Void)? = nil
    @Environment(\.displayScale) private var displayScale
    @GestureState private var dragFraction: Double? = nil
    @State private var committedFraction: Double?
    @State private var seekRevision = 0
    private var scrub: Double? { dragFraction ?? committedFraction }
    @GestureState private var capsulePressOrigin: CGPoint? = nil
    private var capsulePressed: Bool { capsulePressOrigin != nil }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// t180u：已播放竖条 / 播放头 / 时间气泡 = 主题色，未播放 = 主题色低透明度
    @Environment(\.detailTheme) private var theme
    /// 擦洗时手指所在的竖条序号：每跨进一根新竖条触发一次 selection「刻度」触觉
    private var scrubBar: Int? { dragFraction.map { axis.index(at: $0) } }
    /// t167u：按下播放头 / 擦洗中 → 播放头变粗（0 = 常态，1 = 选中）
    @State private var headGrow: CGFloat = 0
    /// t385u: the bar heights morph between two level sets (A ⇄ B) instead of swapping: phase 0 = A, 1 = B
    @State private var waveA: [Double]? = nil
    @State private var waveB: [Double]? = nil
    @State private var wavePhase: CGFloat = 0
    static let morphSpring = Animation.spring(response: 0.45, dampingFraction: 0.85)
    private var headActive: Bool { dragFraction != nil }
    /// 竖条区域在整条胶囊坐标系（"wave"）里的 frame：手指 x → 进度
    @State private var barsFrame: CGRect = CGRect(x: 0, y: 0, width: 1, height: 26)
    /// 歌曲总时长（秒），用于时间气泡
    var duration: Double = 0
    /// t306u: browsing an album other than the playing one → "<title> · <artist>" in the time-bubble style,
    /// shown when `labelPulse` changes (cover landed) and on a tap of the bar; stays (t317u)
    var nowPlayingLabel: String? = nil
    var labelPulse: Int = 0
    /// t395u: artist part of the bubble, drawn one step smaller (12 → 11pt) after "<title> · "
    var nowPlayingArtist: String? = nil
    /// t341u: tap on the now-playing bubble (detail page: back to the playing album); nil = bubble ignores touches
    var onLabelTap: (() -> Void)? = nil
    @State private var labelVisible = false
    /// Keep the final content mounted while the live label becomes nil, so its exit can fade.
    @State private var displayedNowPlayingLabel: String?
    @State private var displayedNowPlayingArtist: String?
    private let count = Waveform.barCount
    private static let bubbleHeight: CGFloat = 24
    /// The glass sits 12 pt above the waveform. Keep the transparent tap margin outside that measurement.
    private static func bubbleOffset(hitSlop: CGFloat = 0) -> CGFloat {
        -(bubbleHeight + 12 + hitSlop)
    }

    private var axis: WaveformAxis { WaveformAxis(width: barsFrame.width) }

    var body: some View {
        HStack(spacing: 10) {
            if let playModeCycle {
                // t744u: one playback-mode button on the left (was shuffle + repeat)
                PlayModeButton(mode: playMode, size: MiniGlyph.forward, color: theme.ink,
                               disabled: !playModeEnabled, action: playModeCycle)
                    .padding(.leading, -9)
            }
            // 295: Canvas gets 3pt of headroom above / below — the thickened head (26.4pt) used to be clipped
            // flat by the 26pt Canvas bounds, so its round ends looked square. Layout height stays 26.
            bars
                .frame(height: 32)
                .padding(.vertical, -3)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("wave")) } action: {
                    barsFrame = $0
                }
                // （t167u：进度去隐式动画移到 bars 内部 transaction(value: shown)，播放头变粗动画不受影响）

            // t633u / 398: play / pause + next at the RIGHT end, like the mini player (same glyphs, 32 / 36pt slots, 0 spacing,
            // 6pt reach past the 14pt side padding → 8pt to the capsule edge); the waveform takes the rest on the left
            HStack(spacing: 0) {
                if let toggle {
                    // t300u/t301u: same symbol, 14.5pt semibold and 32×40 target as the mini player; colour = theme ink
                    SystemPlaybackButton(isPlaying: isPlaying, size: MiniGlyph.playPause,
                                         disabled: playbackDisabled, action: toggle)
                } else {
                    SystemPauseButton(size: MiniGlyph.playPause)
                }
                if let next {
                    NextTrackButton(size: MiniGlyph.forward, color: theme.ink,
                                    disabled: !nextEnabled, action: next)
                }
            }
            .padding(.trailing, -6)
        }
        .padding(.horizontal, 14)
        .playButtonGlassCapsule(height: 42, pressed: capsulePressed)
        .contentShape(Capsule())
        // Keep the hit area fixed as the head moves. The 6pt reach stops before the transport buttons.
        .overlay(alignment: .topLeading) {
            if seek != nil, duration.isFinite, duration > 0 {
                Color.clear
                    .frame(width: barsFrame.width + 12, height: 42)
                    .contentShape(Rectangle())
                    .gesture(scrubGesture)
                    .position(x: barsFrame.midX, y: 21)
            }
        }
        .coordinateSpace(.named("wave"))
        // Global capsule frame: AlbumDetailView's page-wide albumSwipe must not run when a drag starts here.
        .background {
            GeometryReader { g in
                Color.clear.preference(key: WaveformScrubFrameKey.self, value: g.frame(in: .global))
            }
        }
        // Observe the whole capsule, including the waveform and transport controls.
        .simultaneousGesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("wave"))
            .updating($capsulePressOrigin) { value, origin, _ in origin = value.startLocation })
        .onChange(of: capsulePressed) { _, down in
            // Transport controls already own their feedback; only waveform touches add this impact.
            if down, let origin = capsulePressOrigin,
               barsFrame.insetBy(dx: -6, dy: -10).contains(origin) {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }
        .sensoryFeedback(.selection, trigger: scrubBar) { old, new in old != nil && new != nil }
        // 时间气泡：跟随手指 / 播放头，SF Mono
        .overlay(alignment: .top) {
            if let s = scrub {
                Text(duration > 0 ? "\(musicTime(s * duration)) / \(musicTime(duration))" : musicTime(s * duration))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(theme.ink)
                    .padding(.horizontal, 9)
                    .frame(height: Self.bubbleHeight)
                    .fixedSize()
                    .modifier(BubbleGlass())
                    .offset(y: Self.bubbleOffset())
                    .transaction { $0.animation = nil }
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.2), value: scrub == nil)
        // t306u / 404: same 24pt height, 12pt gap and BubbleGlass as the time bubble; width hugs the text
        .overlay(alignment: .top) {
            if let label = displayedNowPlayingLabel, scrub == nil {
                NowPlayingGlassLabel(
                    title: label,
                    artist: displayedNowPlayingArtist,
                    isPlaying: isPlaying,
                    ink: theme.ink,
                    maxWidth: max(80, barsFrame.width),
                    action: onLabelTap
                )
                    .offset(y: Self.bubbleOffset(hitSlop: NowPlayingGlassLabel.hitSlop))
                    .opacity(labelVisible ? 1 : 0)
                    .transition(.opacity)
                    .allowsHitTesting(labelVisible && onLabelTap != nil)
            }
        }
        .animation(.easeOut(duration: 0.2), value: labelVisible)
        .animation(.easeOut(duration: 0.2), value: scrub == nil)   // t317u: same 0.2s fade out / back around a scrub
        .simultaneousGesture(TapGesture().onEnded { pulseLabel() })
        .onChange(of: labelPulse) { _, v in if v > 0 { pulseLabel() } }
        .onChange(of: nowPlayingLabel) { _, label in
            if label != nil { pulseLabel() }
            else { withAnimation(.easeOut(duration: 0.2)) { labelVisible = false } }
        }
        .onChange(of: nowPlayingArtist) { _, artist in
            guard nowPlayingLabel != nil else { return }
            displayedNowPlayingArtist = artist
        }
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("--demo-scrub") { committedFraction = 0.42 }
            if labelPulse > 0 { pulseLabel() }
        }
        .task(id: seekRevision) {
            // Let the player clock catch up. A newer release cancels the previous hold.
            guard seekRevision != 0 else { return }
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            committedFraction = nil
        }
        .onChange(of: headActive) { _, on in
            // t167u：选中 = 弹性 0.25s（轻微回弹）；松手 = 平滑 0.3s 回到常态
            withAnimation(on ? .spring(duration: Head.pressDuration, bounce: Head.pressBounce)
                             : .spring(duration: Head.releaseDuration, bounce: 0)) { headGrow = on ? 1 : 0 }
        }
    }

    private var shown: Double { min(1, max(0, scrub ?? progress)) }

    /// t317u: once shown (cover landed / tap) the bubble stays while browsing a non-playing album — no auto-hide;
    /// it still yields to the scrub time bubble (scrub != nil) and returns on release
    private func pulseLabel() {
        guard let nowPlayingLabel else { return }
        displayedNowPlayingLabel = nowPlayingLabel
        displayedNowPlayingArtist = nowPlayingArtist
        labelVisible = true
    }

    /// t167u：播放头选中态参数
    enum Head {
        static let restHeight: CGFloat = 24
        static let activeHeight: CGFloat = 26.4   // ×1.1
        static let pressDuration = 0.25, pressBounce = 0.3, releaseDuration = 0.3
    }

    private var bars: some View {
        WaveMorphLayer(grow: headGrow, phase: wavePhase) { g, m in barsCanvas(g, morph: m) }
            // 只有进度变化时去掉隐式动画（逐帧跟手）；播放头变粗的动画照常插值
            .transaction(value: shown) { $0.animation = nil }
            // t385u: new track → the same bars spring from their current height to the new one
            .onChange(of: levels) { old, new in
                if waveA == nil && waveB == nil { waveA = old }
                if wavePhase >= 0.5 {
                    waveA = new
                    withAnimation(Self.morphSpring) { wavePhase = 0 }
                } else {
                    waveB = new
                    withAnimation(Self.morphSpring) { wavePhase = 1 }
                }
            }
    }

    private func barsCanvas(_ g: CGFloat, morph: CGFloat) -> some View {
        let a = waveA ?? levels
        let b = waveB ?? levels
        return Canvas { context, size in
            let axis = WaveformAxis(width: size.width)
            let scale = displayScale
            let n = axis.count
            let headWidth = WaveformAxis.headWidth(growth: g)
            let headIndex = axis.index(at: shown)
            let playedBars = shown == 0 ? 0 : headIndex + 1
            let theme = self.theme
            for i in 0..<n {
                let head = i == headIndex
                // t167u：播放头宽 / 高按 g 插值，以竖条中心为轴向两侧变粗（不位移、不影响其它竖条）
                let headH = Head.restHeight + (Head.activeHeight - Head.restHeight) * g
                // t385u: same bar, height interpolated between the old and new level set (spring-driven phase)
                let hA = barHeight(i, of: n, levels: a)
                let hB = morph == 0 ? hA : barHeight(i, of: n, levels: b)
                let h = head ? headH : ((hA + (hB - hA) * morph) * scale).rounded() / scale
                let w = head ? headWidth : WaveformAxis.barWidth
                let y = head ? (size.height - h) / 2 : (((size.height - h) / 2) * scale).rounded() / scale
                let rect = CGRect(x: axis.center(at: i) - w / 2, y: y, width: w, height: h)
                // t183u：两端始终是正圆（圆形 Capsule；默认 continuous 圆角在 r = w/2 时两端会发平）
                // t384u: every bar incl. the thickened head = capsule, corner radius exactly w / 2 (circular ends)
                let path = Path(roundedRect: rect, cornerRadius: min(rect.width, rect.height) / 2, style: .circular)
                // The played portion, including its terminal playhead, matches
                // the page's primary text ink; the remaining bars stay muted.
                let color = i < playedBars ? theme.ink : theme.track
                // t267u: playhead = round-capped Capsule, no shadow (same size / colour / position)
                context.fill(path, with: .color(color))
            }
        }
    }

    private var scrubGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("wave"))
            .updating($dragFraction) { drag, fraction, _ in
                fraction = axis.fraction(at: drag.location.x - barsFrame.minX)
            }
            .onEnded { drag in
                let target = axis.fraction(at: drag.location.x - barsFrame.minX)
                committedFraction = target
                seekRevision &+= 1
                seek?(target)
            }
    }

    /// 第 i 根（共 n 根）的高度：振幅数组按比例取样到 n 根。
    private func barHeight(_ i: Int, of n: Int, levels: [Double]?) -> CGFloat {
        if let levels, !levels.isEmpty {
            let k = min(levels.count - 1, i * levels.count / max(1, n))
            return 4 + CGFloat(levels[k]) * 18
        }
        let j = Double(i * count / max(1, n))
        let a = abs(sin(j * 1.7) * cos(j * 0.41))
        let b = abs(sin(j * 0.13))
        return 6 + CGFloat(a) * 13 + CGFloat(b) * 5
    }
}


// MARK: - 迷你播放条：旋转唱片

/// 只在播放/暂停及交接时发布状态；TimelineView 的逐帧角度不广播到整个首页。
@MainActor
final class MiniDiscPhase: ObservableObject {
    @Published private(set) var base = 0.0
    @Published private(set) var start: Date?
    private(set) var playing = false
    private var held = false
    var presentedAngle = 0.0

    func angle(at date: Date) -> Double {
        base + (start.map { max(0, date.timeIntervalSince($0)) * 72 } ?? 0)
    }

    func setPlaying(_ value: Bool) {
        guard playing != value else { return }
        base = angle(at: Date()).truncatingRemainder(dividingBy: 360)
        playing = value
        start = value && !held ? Date() : nil
    }

    func hold() -> Double {
        let angle = presentedAngle.truncatingRemainder(dividingBy: 360)
        held = true
        base = angle
        start = nil
        return angle
    }

    func resume(from angle: Double) {
        held = false
        base = angle
        presentedAngle = angle
        start = playing ? Date() : nil
    }
}

struct MiniDiscRotation: ViewModifier {
    @ObservedObject var phase: MiniDiscPhase
    let playing: Bool
    let offscreen: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Restore t122u spin (t266u had left the disc static). Reuses MiniDiscPhase so pause keeps the
    /// current angle, play continues from it, and hold()/resume() can still hand the angle to a flight.
    /// TimelineView is paused when not spinning; tick rate capped at 60 Hz (same as SpinWhilePlaying).
    /// Reduce Motion matches the detail disc: no spin, angle 0.
    func body(content: Content) -> some View {
        let spin = playing && !reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: offscreen || !spin || phase.start == nil)) { context in
            let angle = reduceMotion ? 0 : phase.angle(at: context.date)
            content.rotationEffect(.degrees(angle))
                .onChange(of: angle, initial: true) { _, value in phase.presentedAngle = value }
        }
        .onAppear { phase.setPlaying(spin) }
        .onChange(of: spin) { _, value in phase.setPlaying(value) }
    }
}

// MARK: - 迷你播放条：逐词上飘文字

/// 迷你播放条的标题与第二行字号。
enum MiniText {
    static let title: CGFloat = 12
    static let artist: CGFloat = 10
}

struct FloatingText: View {
    struct Token: Equatable {
        var text: String
        var font: Font
        var separator = " "

        func displayText(at index: Int) -> String {
            (index == 0 ? "" : separator) + text
        }

        static func == (a: Token, b: Token) -> Bool {
            a.text == b.text && a.separator == b.separator
        }
    }
    let key: String
    let tokens: [Token]
    let color: Color
    var startDelay: Double = 0
    /// t188u：详情页标题居中用 .center
    var alignment: Alignment = .leading
    /// false = 首次出现直接显示（只在 key 变化时上飘）
    var animateOnAppear = true

    @State private var shownKey: String? = nil
    @State private var previous: [Token] = []
    @State private var phase: Double = 1

    private static let stagger = 0.045
    private static let wordDuration = 0.35

    /// 按空格切词；没有空格的中日韩文本按字切
    static func words(_ s: String, font: Font) -> [Token] {
        let text = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let cjk = text.unicodeScalars.contains { (0x3000...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) }
        if parts.count <= 1 && cjk {
            return text.map { Token(text: String($0), font: font, separator: "") }
        }
        return parts.map { Token(text: $0, font: font) }
    }

    private var total: Double { startDelay + Self.wordDuration + Self.stagger * Double(max(tokens.count, previous.count)) }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ZStack(alignment: alignment) {
                if !previous.isEmpty { row(previous, entering: false) }
                row(tokens, entering: true)
            }
            // 放不下时退回单行 … 截断文字；t188u：整行同样上飘（旧行上移淡出、新行从下方淡入）
            ZStack(alignment: alignment) {
                if !previous.isEmpty {
                    plainText(previous)
                        .modifier(WordFloat(phase: phase, index: 0, entering: false, total: total, delay: startDelay))
                }
                plainText(tokens)
                    .modifier(WordFloat(phase: phase, index: 0, entering: true, total: total, delay: startDelay))
            }
        }
        .onAppear { animate(fromScratch: true) }
        .onChange(of: key) { _, _ in animate(fromScratch: false) }
    }

    private func plainText(_ list: [Token]) -> some View {
        list.enumerated().reduce(Text("")) { acc, item in
            acc + Text(item.element.displayText(at: item.offset)).font(item.element.font)
        }
        .foregroundStyle(color)
        .lineLimit(1)
        .truncationMode(.tail)
    }

    private func row(_ list: [Token], entering: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.offset) { i, t in
                Text(t.displayText(at: i))
                    .font(t.font)
                    .foregroundStyle(color)
                    .fixedSize()
                    .modifier(WordFloat(phase: phase, index: i, entering: entering,
                                        total: total, delay: startDelay))
            }
        }
        .lineLimit(1)
    }

    private func animate(fromScratch: Bool) {
        guard shownKey != key else { return }
        var t = Transaction(); t.disablesAnimations = true
        if fromScratch && !animateOnAppear {
            withTransaction(t) { previous = []; phase = 1 }
            shownKey = key; lastTokens = tokens
            return
        }
        withTransaction(t) {
            previous = fromScratch || shownKey == nil ? [] : lastTokens
            phase = 0
        }
        shownKey = key
        lastTokens = tokens
        withAnimation(.linear(duration: total)) { phase = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + total + 0.05) {
            if shownKey == key { previous = [] }
        }
    }
    @State private var lastTokens: [Token] = []
}

/// 单个词的上飘：phase 为整体线性时钟，按词序错开后各自 easeOut
private struct WordFloat: AnimatableModifier {
    var phase: Double
    let index: Int
    let entering: Bool
    let total: Double
    let delay: Double
    var animatableData: Double { get { phase } set { phase = newValue } }

    func body(content: Content) -> some View {
        let t = phase * total - delay - Double(index) * 0.045
        let local = min(1, max(0, t / 0.35))
        let e = 1 - pow(1 - local, 3)        // easeOutCubic
        let y: CGFloat = entering ? 8 * (1 - e) : -8 * e
        let alpha: Double = entering ? e : 1 - e
        let blur: CGFloat = entering ? 4 * (1 - e) : 3 * e
        content
            .offset(y: y)
            .opacity(alpha)
            .blur(radius: blur)
    }
}


/// t127u：时间气泡背景 = 系统 Liquid Glass（iOS 26+），旧系统退回 material
struct BubbleGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        }
    }
}

/// t167u：让 Canvas 里的播放头粗细可以被 withAnimation 逐帧插值
/// t385u: head-grow + waveform morph phase, both interpolated by SwiftUI and handed to the Canvas
struct WaveMorphLayer<Content: View>: View, Animatable {
    var grow: CGFloat
    var phase: CGFloat
    let content: (CGFloat, CGFloat) -> Content
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(grow, phase) }
        set { grow = newValue.first; phase = newValue.second }
    }
    var body: some View { content(grow, phase) }
}

/// t184u：首页 mini player 的默认条目（还没播放任何歌时）
struct MiniSuggestion {
    let key: String
    let title: String
    let artist: String
    let duration: Double
    let artwork: Artwork?
    /// 从第 i 首开始播放
    let play: (Int) -> Void
    var canPlayNext: Bool = true
}

// MARK: - 295 confetti (after Apple Music authorization succeeds)

/// Ladder-style paper strips falling from the top: each strip tumbles (3D flip = width scale by cos) and flutters
/// (sideways sway + spin) while gravity pulls it down. Vinyl palette. Runs once per token bump; nothing under
/// Reduce Motion; never takes touches.
/// 306: confetti over EVERYTHING (sheets included) — its own pass-through window at alert level, torn down after the burst.
/// The Settings 5-tap uses this; an overlay inside the sheet could end up behind / clipped by the sheet presentation.
@MainActor enum ConfettiCenter {
    private static var window: UIWindow?
    private final class Root: UIHostingController<ConfettiFireOnAppear> {}
    static func fire() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { ZoomLog.log("CONFETTI fire: no window scene"); return }
        ZoomLog.log("CONFETTI fire: scene state=\(scene.activationState.rawValue)")
        window?.isHidden = true
        let w = UIWindow(windowScene: scene)
        w.windowLevel = .alert + 1
        w.isUserInteractionEnabled = false
        w.backgroundColor = .clear
        let host = Root(rootView: ConfettiFireOnAppear())
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        w.rootViewController = host
        w.isHidden = false
        window = w
        ZoomLog.log("CONFETTI fire: window \(Int(w.bounds.width))x\(Int(w.bounds.height)) level=\(w.windowLevel.rawValue)")
        DispatchQueue.main.asyncAfter(deadline: .now() + ConfettiOverlay.duration + 0.6) {
            if window === w { window?.isHidden = true; window = nil }
        }
    }
}


/// a fresh ConfettiOverlay whose token bumps once it is on screen (the overlay only plays on a token CHANGE)
struct ConfettiFireOnAppear: View {
    @State private var token = 0
    var body: some View {
        ConfettiOverlay(token: token, ignoreReduceMotion: true)
            .onAppear { DispatchQueue.main.async { token &+= 1 } }
    }
}

struct ConfettiOverlay: View {
    let token: Int
    var ignoreReduceMotion = false   // 306: the explicit test trigger always plays
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start: Date? = nil
    @State private var sim: ConfettiSim? = nil
    static let duration: Double = 3.6   // 308/311: pieces fall off the bottom; fade only in the last 0.45s

    var body: some View {
        GeometryReader { geo in
            if let start, let sim {
                TimelineView(.animation) { tl in
                    let t = tl.date.timeIntervalSince(start)
                    Canvas { ctx, size in
                        sim.advance(to: t)
                        sim.draw(in: &ctx)
                    }
                }
                .ignoresSafeArea()
                .task(id: start) {
                    try? await Task.sleep(for: .seconds(Self.duration + 0.2))
                    self.start = nil; self.sim = nil
                }
            }
            Color.clear
                .onChange(of: token) { _, _ in
                    guard !reduceMotion || ignoreReduceMotion else { return }
                    ZoomLog.log("CONFETTI play \(Int(geo.size.width))x\(Int(geo.size.height))")
                    sim = ConfettiSim(size: geo.size)
                    start = Date()
                }
        }
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }
}

/// 311: flat 2D geometric confetti (Houseparty-style): solid circles, rounded squares, triangles and wavy squiggles in
/// five flat colours — no gradients, edges or 3D shading. Motion: a pop from the upper centre (timing from the Instagram
/// "confetti pop" reference: burst out in ~0.3s, drift down for ~3s, fade at the end). Launch speed decays exponentially
/// (canvas-confetti's decay model) then a light eased-in fall, slow z-spin, slight sway, gentle scaleX flip. Closed form.
final class ConfettiSim {
    enum Kind: CaseIterable { case circle, square, triangle, squiggle }
    struct P {
        var ox: CGFloat, oy: CGFloat, dx: CGFloat, dy: CGFloat
        var dist: CGFloat, k: Double, fall: CGFloat, fallTau: Double
        var size: CGFloat, kind: Kind
        var wob0: Double, wobW: Double, sway: CGFloat
        var flip0: Double, flipW: Double, rot0: Double, rotW: Double
        var delay: Double, color: Color
    }
    static let palette: [Color] = [
        Color(red: 0xE8 / 255, green: 0x34 / 255, blue: 0x4E / 255),   // red
        Color(red: 0xF7 / 255, green: 0xCF / 255, blue: 0x46 / 255),   // yellow
        Color(red: 0x5E / 255, green: 0xDB / 255, blue: 0x9E / 255),   // mint
        Color(red: 0x4F / 255, green: 0xC3 / 255, blue: 0xE6 / 255),   // sky blue
        Color(red: 0x70 / 255, green: 0x56 / 255, blue: 0xF0 / 255),   // purple
    ]
    private(set) var ps: [P] = []
    private var t: Double = 0
    private let size: CGSize

    init(size: CGSize, count: Int = 90) {
        // 313: two cannons in the bottom-left / bottom-right corners blasting up and inward (was a pop from 38% down)
        self.size = size
        let s = max(0.8, size.width / 390)
        let kinds = Kind.allCases
        ps = (0..<count).map { i in
            let left = i % 2 == 0
            let aim = Double.random(in: 58...84) * .pi / 180          // above horizontal, leaning inward
            let dx = CGFloat(cos(aim)) * (left ? 1 : -1), dy = -CGFloat(sin(aim))
            let kind = kinds[(i / 2) % kinds.count]                    // ~equal mix per cannon
            let sz: CGFloat = switch kind {
                case .circle: .random(in: 8...14)
                case .square: .random(in: 9...13)
                case .triangle: .random(in: 10...16)
                case .squiggle: .random(in: 10...18)
            }
            return P(ox: left ? -6 : size.width + 6, oy: size.height + 6,
                     dx: dx, dy: dy,
                     dist: size.height * CGFloat(Double.random(in: 0.42...0.92)), k: .random(in: 5.0...7.0),
                     fall: .random(in: 120...190) * s, fallTau: .random(in: 0.5...0.8),
                     size: sz * s, kind: kind,
                     wob0: .random(in: 0...(2 * .pi)), wobW: .random(in: 1.6...3.0), sway: .random(in: 4...10),
                     flip0: .random(in: 0...(2 * .pi)), flipW: .random(in: 1.5...3.5),
                     rot0: .random(in: 0...(2 * .pi)), rotW: .random(in: -1.8...1.8),
                     delay: .random(in: 0...0.08), color: Self.palette.randomElement()!)
        }
    }

    func advance(to time: Double) { t = min(time, ConfettiOverlay.duration) }

    func draw(in ctx: inout GraphicsContext) {
        let alpha = min(1, max(0, (ConfettiOverlay.duration - t) / 0.6))   // fade out only at the end
        guard alpha > 0 else { return }
        for p in ps {
            let tt = t - p.delay
            guard tt > 0 else { continue }
            let out = p.dist * CGFloat(1 - exp(-p.k * tt))                                   // the pop
            let fallen = p.fall * CGFloat(tt - p.fallTau * (1 - exp(-tt / p.fallTau)))     // light gravity
            let x = p.ox + p.dx * out + p.sway * CGFloat(sin(p.wob0 + p.wobW * tt))
            let y = p.oy + p.dy * out + fallen
            guard y < size.height + 30, y > -30, x > -30, x < size.width + 30 else { continue }   // (start just off the corners)
            var c = ctx
            c.opacity = alpha
            c.translateBy(x: x, y: y)
            c.rotate(by: .radians(p.rot0 + p.rotW * tt))
            c.scaleBy(x: CGFloat(0.7 + 0.3 * cos(p.flip0 + p.flipW * tt)), y: 1)   // gentle flip, still reads flat
            let d = p.size
            switch p.kind {
            case .circle:
                c.fill(Path(ellipseIn: CGRect(x: -d / 2, y: -d / 2, width: d, height: d)), with: .color(p.color))
            case .square:
                c.fill(Path(roundedRect: CGRect(x: -d / 2, y: -d / 2, width: d, height: d), cornerRadius: d * 0.22),
                       with: .color(p.color))
            case .triangle:
                var tri = Path()
                let h = d * 0.866
                tri.move(to: CGPoint(x: 0, y: -h * 0.62))
                tri.addLine(to: CGPoint(x: d / 2, y: h * 0.38))
                tri.addLine(to: CGPoint(x: -d / 2, y: h * 0.38))
                tri.closeSubpath()
                c.fill(tri, with: .color(p.color))
            case .squiggle:
                var sq = Path()
                let n = 10
                for k in 0...n {
                    let u = CGFloat(k) / CGFloat(n)
                    let pt = CGPoint(x: (u - 0.5) * d, y: d * 0.16 * CGFloat(sin(Double(u) * 2 * .pi)))   // one S / tilde
                    if k == 0 { sq.move(to: pt) } else { sq.addLine(to: pt) }
                }
                c.stroke(sq, with: .color(p.color), style: StrokeStyle(lineWidth: 2.75, lineCap: .round, lineJoin: .round))
            }
        }
    }
}
