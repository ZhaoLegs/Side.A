import SwiftUI

enum AlbumHint: String, CaseIterable {
    case wall, spread, pinch, sleeveLyrics, sleeveTracks, shelf, flipCase, timeline, swipe, openCase, lyrics, tracks

    var text: String { text(parkedLeft: false) }

    func text(parkedLeft: Bool) -> String {
        switch self {
        case .wall: L("轻点封面，打开专辑")
        case .spread: L("双指张开，放大封面")
        case .pinch: L("双指捏合，缩小封面")
        case .sleeveLyrics: L("向右滑动，查看歌词")
        case .sleeveTracks: L("向左滑动，返回曲目")
        case .shelf: L("轻点 CD 盒，打开专辑")
        case .flipCase: L("长按 CD 盒，查看曲目")
        case .timeline: L("长按底部时间轴")
        case .swipe: L("左右滑动 CD 盒，切换专辑")
        case .openCase: L("轻点封面，打开 CD 盒")
        case .lyrics: L("轻点 CD 盒，查看歌词")
        case .tracks: parkedLeft ? L("轻点左上角 CD 盒，返回曲目") : L("轻点右上角 CD 盒，返回曲目")
        }
    }
}

/// Preview albums never consume the guide for a newly connected library.
enum DetailHintHistory {
    enum Scope: String, CaseIterable { case preview, connected }

    static func scope(authorized: Bool, isDemo: Bool) -> Scope {
        authorized && !isDemo ? .connected : .preview
    }

    private static func key(_ scope: Scope, _ name: String) -> String {
        "vinyl.albumHints.v4.\(scope.rawValue).\(name)"
    }

    private static func completionKey(_ hint: AlbumHint, _ scope: Scope) -> String {
        // Connected builds used to mark done.timeline on timeout, even without a gesture.
        if scope == .connected && hint == .timeline { return key(scope, "scrubbed") }
        return key(scope, hint == .swipe ? "switched" : "done." + hint.rawValue)
    }

    static func completed(_ hint: AlbumHint, scope: Scope, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: completionKey(hint, scope))
    }

    static func complete(_ hint: AlbumHint, scope: Scope, defaults: UserDefaults = .standard) {
        guard !completed(hint, scope: scope, defaults: defaults) else { return }
        defaults.set(true, forKey: completionKey(hint, scope))
    }

    static func wallStep(_ density: CoverWallDensity, scope: Scope, maximum: CoverWallDensity = .five,
                         showingLyrics: Bool = false, defaults: UserDefaults = .standard) -> AlbumHint? {
        guard density != .random else { return .wall }
        if density == .one {
            if showingLyrics {
                return completed(.sleeveTracks, scope: scope, defaults: defaults) ? nil : .sleeveTracks
            }
            if !completed(.sleeveLyrics, scope: scope, defaults: defaults) { return .sleeveLyrics }
        } else if !completed(.spread, scope: scope, defaults: defaults) {
            return .spread
        }
        if density.columns < maximum.columns, !completed(.pinch, scope: scope, defaults: defaults) { return .pinch }
        // A single cover starts playback on tap, unlike the multi-cover wall.
        return density == .one ? nil : .wall
    }

    static func verticalStep(showingBack: Bool, scope: Scope, defaults: UserDefaults = .standard) -> AlbumHint? {
        guard !showingBack else { return nil }
        return completed(.flipCase, scope: scope, defaults: defaults) ? .shelf : .flipCase
    }

    static func reset(defaults: UserDefaults = .standard) {
        for scope in Scope.allCases {
            for hint in AlbumHint.allCases {
                defaults.removeObject(forKey: key(scope, hint.rawValue))
                defaults.removeObject(forKey: completionKey(hint, scope))
            }
        }
    }
}

struct DetailHintSession {
    var scope: DetailHintHistory.Scope?
    var swipeOrigin: String?
    private var pendingTap: (album: String, action: AlbumHint)?
    private var switched = false

    init(scope: DetailHintHistory.Scope? = nil, defaults: UserDefaults = .standard) {
        self.scope = scope
        if let scope { switched = DetailHintHistory.completed(.swipe, scope: scope, defaults: defaults) }
    }

    mutating func settled(on album: String?, defaults: UserDefaults = .standard) {
        defer { swipeOrigin = nil }
        guard let scope, let swipeOrigin, let album, swipeOrigin != album, !switched else { return }
        switched = true
        DetailHintHistory.complete(.swipe, scope: scope, defaults: defaults)
    }

    mutating func tapped(album: String?, lyrics: Bool, closed: Bool) {
        guard scope != nil, let album else { return }
        pendingTap = (album, lyrics ? .tracks : closed ? .openCase : .lyrics)
    }

    mutating func arrived(_ action: AlbumHint, album: String?, defaults: UserDefaults = .standard) {
        guard let scope, let pendingTap, pendingTap.action == action else { return }
        self.pendingTap = nil
        guard pendingTap.album == album else { return }
        DetailHintHistory.complete(action, scope: scope, defaults: defaults)
    }

    func next(lyrics: Bool, closed: Bool, canPage: @autoclosure () -> Bool) -> AlbumHint? {
        guard scope != nil else { return nil }
        if lyrics { return .tracks }
        if !switched && canPage() { return .swipe }
        return closed ? .openCase : .lyrics
    }
}

/// A passive overlay. A tap or drag anywhere on the tip reaches the original control.
struct AlbumGestureHint: View {
    let step: AlbumHint?
    let scope: DetailHintHistory.Scope?
    /// Duo outer parks the lyrics case top-left, so its "back to tracks" tip names the left corner.
    var parkedLeft = false
    @Environment(\.scenePhase) private var scene
    @State private var visible: AlbumHint?

    private struct Target: Equatable {
        let step: AlbumHint
        let scope: DetailHintHistory.Scope
    }

    private var target: Target? {
        guard scene == .active, let step, let scope else { return nil }
        return Target(step: step, scope: scope)
    }

    var body: some View {
        // Keep the outgoing card mounted until its opacity transition finishes.
        ZStack {
            if let visible {
                AlbumHintCard(step: visible, parkedLeft: parkedLeft)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: visible)
        .allowsHitTesting(false)
        .task(id: target) { [target] in
            guard !Task.isCancelled else { return }
            visible = nil
            guard let target, !DetailHintHistory.completed(target.step, scope: target.scope) else { return }
            do {
                try await Task.sleep(for: .milliseconds(550))
                guard !Task.isCancelled, !DetailHintHistory.completed(target.step, scope: target.scope) else { return }
                visible = target.step
                // t1967u: once the shelf tap guide has been shown, it counts as seen
                // and never comes back, even if the user never taps a case.
                if target.step == .shelf {
                    DetailHintHistory.complete(.shelf, scope: target.scope)
                }
                if UIAccessibility.isVoiceOverRunning {
                    UIAccessibility.post(notification: .announcement, argument: target.step.text(parkedLeft: parkedLeft))
                }
            } catch { return }
        }
    }
}

private struct AlbumHintCard: View {
    let step: AlbumHint
    var parkedLeft = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animate = false

    var body: some View {
        let swipe = step == .swipe || step == .timeline
        let oneWay = step == .sleeveLyrics || step == .sleeveTracks
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        let card = VStack(spacing: 0) {
            ZStack {
                let dot = Circle()
                    .strokeBorder(.white, lineWidth: 2)
                    .frame(width: 32, height: 32)
                    .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                if step == .spread || step == .pinch || oneWay {
                    if reduceMotion {
                        if oneWay { dot } else { HStack(spacing: 16) { dot; dot } }
                    } else {
                        // Reset while invisible so a swipe never demonstrates the reverse gesture.
                        PhaseAnimator([0, 1, 2, 3]) { phase in
                            ZStack {
                                if oneWay {
                                    let right = (phase >= 2) == (step == .sleeveLyrics)
                                    dot.offset(x: right ? 38 : -38)
                                } else {
                                    let wide = (phase >= 2) == (step == .spread)
                                    dot.offset(x: wide ? -53 : -19)
                                    dot.offset(x: wide ? 53 : 19)
                                }
                            }
                            .opacity(phase == 0 || phase == 3 ? 0 : 1)
                        } animation: { phase in
                            switch phase {
                            case 1: .easeOut(duration: 0.18)
                            case 2: .easeInOut(duration: 0.75).delay(0.2)
                            case 3: .easeOut(duration: 0.2).delay(0.25)
                            default: .linear(duration: 0.15)
                            }
                        }
                    }
                } else if step == .flipCase && !reduceMotion {
                    dot.phaseAnimator([false, true]) { content, pressed in
                        content.scaleEffect(pressed ? 0.78 : 1)
                    } animation: { pressed in
                        .easeInOut(duration: 0.22).delay(pressed ? 0.35 : 0.8)
                    }
                } else if step == .timeline && !reduceMotion {
                    dot.phaseAnimator([0, 1, 2, 3, 4]) { content, phase in
                        content.scaleEffect(phase == 0 ? 1 : 0.78)
                            .offset(x: phase == 2 ? 38 : phase == 3 ? -38 : 0)
                    } animation: { phase in
                        switch phase {
                        case 1: .easeOut(duration: 0.22)
                        case 2: .easeInOut(duration: 0.45).delay(0.35)
                        case 3: .easeInOut(duration: 0.78)
                        case 4: .easeInOut(duration: 0.4)
                        default: .easeOut(duration: 0.25)
                        }
                    }
                } else {
                    dot.scaleEffect(!swipe && animate ? 0.77 : 1)
                        .offset(x: swipe && !reduceMotion ? (animate ? 38 : -38) : 0)
                }
            }
            .frame(height: 84)
            .accessibilityHidden(true)
            Text(step.text(parkedLeft: parkedLeft))
                .sideATextStyle(.subheadline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 22)
        }
        .padding(.top, 10)
        .frame(minWidth: 204)
        .fixedSize(horizontal: false, vertical: true)

        Group {
            if #available(iOS 26.0, *) {
                card.glassEffect(.regular, in: shape)
            } else {
                card.background(.black.opacity(0.12))
                    .background(.ultraThinMaterial)
                    .clipShape(shape)
            }
        }
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: 310)
        .padding(.horizontal, 12)
        .accessibilityIdentifier("guide.\(step.rawValue)")
        .onAppear {
            guard !reduceMotion, !oneWay, step != .flipCase, step != .timeline, step != .spread, step != .pinch else { return }
            withAnimation(.easeInOut(duration: swipe ? 0.85 : 0.48).repeatForever(autoreverses: true)) {
                animate = true
            }
        }
    }
}

#Preview {
    VStack {
        AlbumHintCard(step: .swipe)
        AlbumHintCard(step: .tracks)
    }
}

/// Only a completed user action posts feedback. Expiring it never invalidates the music store.
@MainActor
final class CollectionActionFeedback: ObservableObject {
    @Published private(set) var message: String?
    private(set) var presentationID: UInt = 0
    private var dismissal: Task<Void, Never>?

    func favoriteChanged(_ enabled: Bool) {
        show(enabled ? L("收藏成功") : L("已取消收藏"))
    }

    func show(_ text: String) {
        dismissal?.cancel()
        // Two consecutive favorites can have the same text but need separate entrances.
        presentationID &+= 1
        message = text
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement, argument: text)
        }
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            self?.message = nil
        }
    }
}

/// Temporarily cover a passive gesture guide without consuming or restarting it.
private struct CollectionFeedbackModifier: ViewModifier {
    @ObservedObject var feedback: CollectionActionFeedback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let visible: Bool

    func body(content: Content) -> some View {
        let message = visible ? feedback.message : nil
        let presentationID = message == nil ? nil : feedback.presentationID
        let fade = Animation.easeInOut(duration: 0.18)
        ZStack {
            content.opacity(message == nil ? 1 : 0)
                .animation(fade, value: message == nil)
            if let message {
                Text(message)
                    .sideATextStyle(.subheadline)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, DS.contentInset)
                    .padding(.vertical, 12)
                    .frame(minHeight: DS.barButtonSize)
                    .background {
                        GeometryReader { size in
                            Color.clear.nativeGlassCapsule(height: size.size.height)
                        }
                    }
                    .padding(.horizontal, DS.contentInset)
                    .accessibilityIdentifier("collection-action-feedback")
                    .id(presentationID)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .scale(scale: 0.55).combined(with: .opacity),
                        removal: .opacity.animation(fade)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion || message == nil ? fade : Motion.pull, value: presentationID)
        .allowsHitTesting(false)
    }
}

extension View {
    func collectionFeedback(_ feedback: CollectionActionFeedback, visible: Bool = true) -> some View {
        modifier(CollectionFeedbackModifier(feedback: feedback, visible: visible))
    }
}
