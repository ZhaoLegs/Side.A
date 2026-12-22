import SwiftUI
import ImageIO

enum MusicServiceOptions {
    // Only controls the connection UI. Existing sessions keep their credentials.
    static let showsSpotify = false
}

/// Let the app root switch services only after OAuth and the first library request succeed.
struct SpotifyLink<Label: View>: View {
    @EnvironmentObject private var spotify: SpotifySession
    @State private var connecting = false
    @State private var failure: String?
    @ViewBuilder let label: (@escaping () -> Void) -> Label

    var body: some View {
        label { connecting = true }
            .disabled(connecting)
            .overlay {
                if connecting {
                    ProgressView().padding(12).background(.regularMaterial, in: Circle())
                }
            }
            .task(id: connecting) {
                guard connecting else { return }
                defer { connecting = false }
                do { try await spotify.connect() }
                catch is CancellationError { }
                catch { failure = spotifyErrorMessage(error, connecting: true) }
            }
            .alert("Spotify", isPresented: Binding(
                get: { failure != nil },
                set: { if !$0 { failure = nil } }
            )) {
                Button(L("重试")) { connecting = true }
                Button(L("取消"), role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
    }
}

struct MusicServiceOnboarding: ViewModifier {
    @EnvironmentObject private var music: AppleMusicStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @State private var visible: Bool
    @State private var ready = false

    init(eligible: Bool) {
        // Snapshot once per launch. Skipping must survive foreground visits
        // and language changes, but never hide a disconnected cold start.
        let arguments = ProcessInfo.processInfo.arguments
        let preview = arguments.contains("--preview-service-guide")
        let diagnostic = arguments.contains {
            $0.hasPrefix("--debug-") || $0.hasPrefix("--stress-") || $0.hasPrefix("--verify-")
        }
        _visible = State(initialValue: !AppLaunchPresentation.completed && (preview || (eligible && !diagnostic)))
    }

    private func finish() {
        visible = false
    }

    func body(content: Content) -> some View {
        // Don't construct the shelf and decode large CD textures underneath the guide.
        if visible {
            MusicServiceGuide(skip: finish, apple: {
                switch music.authorization {
                case .authorized:
                    finish()
                case .denied, .restricted:
                    music.markConnectionRequested()
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                default:
                    Task { await music.connect(); finish() }
                }
            }, onReady: {
                AppLaunchPresentation.completed = true
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { ready = true }
            })
            .disabled(!ready || music.isConnecting)
            .overlay { if !ready { AppLaunchPresentation.screen } }
            .onChange(of: music.authorization) { _, status in
                if status == .authorized || (music.isConnecting && status != .notDetermined) { finish() }
            }
            .onOpenURL { url in
                // Keep a widget selection queued until the shelf is ready.
                ArtistPileWidgetBridge.open(url, music: music)
            }
        } else {
            content
        }
    }
}

/// The service chooser has no access to either provider's account or library.
struct MusicServiceGuide: View {
    let skip: () -> Void
    let apple: () -> Void
    let onReady: () -> Void
    @Environment(\.homeToolsEdge) private var toolsEdge
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 32

    var body: some View {
        GeometryReader { viewport in
            let bars = PlayerBarPlacement.resolve(in: viewport, toolsEdge: toolsEdge)
            controls(bars: bars)
                .ignoresSafeArea(.container, edges: bars.usesDisplayBottom ? .bottom : [])
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .background { GuideAlbumStack(onReady: onReady).ignoresSafeArea() }
    }

    private func controls(bars: PlayerBarPlacement) -> some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button(action: skip) {
                    Text(L("先试听"))
                        .sideATextStyle(.subheadline, weight: .semibold)
                        .frame(minHeight: 44)
                        .padding(.horizontal, 18)
                }
                .modifier(GuideGlass())
                .accessibilityIdentifier("guide.skip")
            }
            .padding(.horizontal, 18)
            .padding(.top, 6)
            Spacer(minLength: 12)
            connectionPanel
                .frame(maxWidth: .infinity)
                .padding(bars.insets)
        }
        .padding(.bottom, bars.usesDisplayBottom ? bars.bottom : 18)
    }

    private var connectionPanel: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                Text(L("今天听哪张？"))
                    .font(.system(size: titleSize, weight: .heavy))
                    .accessibilityAddTraits(.isHeader)
                Text(MusicServiceOptions.showsSpotify
                     ? L("选个音乐平台，或者先试听几首。")
                     : L("连接 Apple Music，或者先试听几首。"))
                    .sideATextStyle(.body)
                    .foregroundStyle(.white.opacity(0.7))
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 420)
            .padding(.horizontal, 24)
            .padding(.bottom, 48)
            if #available(iOS 26, *) {
                GlassEffectContainer(spacing: 8) { providers }
            } else {
                providers
            }
        }
    }

    private var providers: some View {
        VStack(spacing: 12) {
            service(L("连接 Apple Music"), "guide.apple", apple)
            if MusicServiceOptions.showsSpotify {
                SpotifyLink { open in
                    service(L("连接 Spotify"), "guide.spotify", open)
                }
            }
        }
        .frame(maxWidth: 420)
        .padding(.horizontal, 24)
    }

    private func service(_ name: String, _ identifier: String,
                         _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(name)
                .sideATextStyle(.headline)
                .frame(maxWidth: .infinity, minHeight: 58)
                .contentShape(Capsule())
        }
        .modifier(GuideGlass())
        .accessibilityIdentifier(identifier)
    }
}

private struct GuideGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if #available(iOS 26, *), !reduceTransparency {
            content.buttonStyle(.plain)
                .glassEffect(.regular.tint(.black.opacity(0.18)).interactive(), in: .capsule)
        } else {
            content.buttonStyle(.plain)
                .background(.thickMaterial, in: Capsule())
        }
    }
}

/// The first four sleeves remain in focus. The rest supply only the soft
/// colours behind the text and glass, so they use small thumbnails.
private struct GuideSleeve {
    let album: Int
    let angle: Double
    let x: CGFloat

    static let stack = [
        GuideSleeve(album: 2, angle: -3.1, x: -6),
        GuideSleeve(album: 4, angle: 2.7, x: 5),
        GuideSleeve(album: 87, angle: -2.5, x: -4),
        GuideSleeve(album: 59, angle: 3.1, x: 6),
        GuideSleeve(album: 39, angle: -3.6, x: -7),
        GuideSleeve(album: 73, angle: 2.2, x: 5),
        GuideSleeve(album: 81, angle: -2.7, x: -6)
    ]

    static func top(_ index: Int, height: CGFloat) -> CGFloat {
        height * 0.151 + CGFloat(index) * (height * 0.080).rounded()
            + (index >= 4 ? height * 0.142 : 0)
    }
}

private struct GuideAlbumStack: View {
    let onReady: () -> Void
    @Environment(\.homeToolsEdge) private var toolsEdge
    @State private var artwork: [Int: UIImage] = [:]

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let bars = PlayerBarPlacement.resolve(in: proxy, toolsEdge: toolsEdge)
            let width = CascadeTuning.stackWidths(in: size, limitToPlayer: bars.width != nil).sleeve
            let height = width * JewelCase.caseHeight / JewelCase.caseWidth
            ZStack(alignment: .topLeading) {
                Color.black
                ForEach(GuideSleeve.stack.indices, id: \.self) { index in
                    let sleeve = GuideSleeve.stack[index]
                    if let image = artwork[sleeve.album] {
                        JewelCaseCell(cover: Image(uiImage: image).resizable()
                            .scaledToFill().clipped(), large: true)
                            .frame(width: width)
                            .background {
                                CaseShadowArt.view(width: width, opacity: CascadeTuning.shadowOpacity, y: CascadeTuning.shadowY)
                            }
                            .rotationEffect(.degrees(sleeve.angle))
                            .position(x: size.width * 0.5 + sleeve.x,
                                      y: GuideSleeve.top(index, height: size.height) + height * 0.5)
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .modifier(WallBlur(size: size, bottom: Float(size.height) - 26, radius: 8))
            .modifier(WallBlur(size: size, bottom: Float(size.height) - 26, radius: 70))
            .overlay {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0.50),
                    .init(color: .black.opacity(0.06), location: 0.55),
                    .init(color: .black.opacity(0.57), location: 0.675),
                    .init(color: .black.opacity(0.63), location: 0.745),
                    .init(color: .black.opacity(0.45), location: 0.90),
                    .init(color: .black.opacity(0.53), location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task {
            guard artwork.isEmpty else { return }
            var images: [Int: UIImage] = [:]
            for (index, sleeve) in GuideSleeve.stack.enumerated() {
                guard !Task.isCancelled else { return }
                images[sleeve.album] = await Self.decode(sleeve.album, pixels: index < 4 ? 800 : 128)
            }
            guard !Task.isCancelled else { return }
            artwork = images
            onReady()
        }
    }

    private nonisolated static func decode(_ number: Int, pixels: Int) async -> UIImage? {
        guard let url = Bundle.main.url(forResource: "demo\(number)", withExtension: "jpg",
                                        subdirectory: DemoLibrary.folder),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

private struct WallBlur: ViewModifier {
    let size: CGSize
    let bottom: Float
    let radius: CGFloat

    func body(content: Content) -> some View {
        content
            .layerEffect(ShaderLibrary.coverWallGaussian(.float2(size), .float2(1, 0),
                         .float(bottom), .float(radius)), maxSampleOffset: CGSize(width: radius, height: 0))
            .layerEffect(ShaderLibrary.coverWallGaussian(.float2(size), .float2(0, 1),
                         .float(bottom), .float(radius)), maxSampleOffset: CGSize(width: 0, height: radius))
    }
}
