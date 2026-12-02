import SwiftUI
import UIKit
import WidgetKit

struct ArtistPileEntry: TimelineEntry {
    let date: Date
    let snapshot: ArtistPileSnapshot
    let containerAvailable: Bool
    let tiles: [ArtistPileTile]
}

struct ArtistPileProvider: TimelineProvider {
    func placeholder(in context: Context) -> ArtistPileEntry {
        entries(snapshot: .preview, family: context.family, containerAvailable: true, count: 1)[0]
    }

    func getSnapshot(in context: Context, completion: @escaping (ArtistPileEntry) -> Void) {
        let snapshot = ArtistPileStore.load() ?? (context.isPreview ? .preview : .empty)
        completion(entries(snapshot: snapshot, family: context.family,
                           containerAvailable: ArtistPileStore.containerURL() != nil, count: 1)[0])
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ArtistPileEntry>) -> Void) {
        let snapshot = ArtistPileStore.load() ?? .empty
        let timeline = entries(snapshot: snapshot, family: context.family,
                               containerAvailable: ArtistPileStore.containerURL() != nil, count: 24)
        if snapshot.albums.isEmpty {
            completion(Timeline(entries: timeline, policy: .never))
        } else {
            completion(Timeline(entries: timeline,
                                policy: .after(timeline.last!.date.addingTimeInterval(ArtistPileFlipTimeline.interval))))
        }
    }

    private func entries(snapshot: ArtistPileSnapshot, family: WidgetFamily,
                         containerAvailable: Bool, count: Int) -> [ArtistPileEntry] {
        ArtistPileFlipTimeline.frames(snapshot: snapshot, format: family == .systemLarge ? .large : .medium,
                                      from: Date(), count: count).map {
            ArtistPileEntry(date: $0.date, snapshot: snapshot,
                            containerAvailable: containerAvailable, tiles: $0.tiles)
        }
    }
}

struct ArtistPileWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isLuminanceReduced) private var luminanceReduced
    let entry: ArtistPileEntry

    var body: some View {
        Group {
            if !entry.containerAvailable {
                unavailable
            } else if entry.snapshot.albums.isEmpty {
                empty
            } else {
                covers
            }
        }
        // Both cover grids use the neutral system surface; no decorative fridge background.
        // WidgetKit still owns Clear/Tinted appearance behavior.
        .containerBackground(for: .widget) {
            Color(uiColor: .systemBackground)
        }
    }

    private var unavailable: some View {
        Text("请先完成共享权限配置")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(12)
    }

    private var empty: some View {
        Text("打开 Side A 同步唱片")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(12)
            .widgetURL(URL(string: "sidea://album")!)
    }

    private var covers: some View {
        GeometryReader { geo in
            let layout = ArtistPileGridLayout(size: geo.size, format: family == .systemLarge ? .large : .medium)
            ZStack(alignment: .topLeading) {
                ForEach(entry.tiles) { tile in
                    if entry.snapshot.albums.indices.contains(tile.albumIndex) {
                        let album = entry.snapshot.albums[tile.albumIndex]
                        let frame = layout.frame(for: tile.id)
                        coverLink(album, tile: tile, size: frame.size)
                            .frame(width: frame.width, height: frame.height)
                            .position(x: frame.midX, y: frame.midY)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
    }

    @ViewBuilder
    private func coverLink(_ album: ArtistPileAlbum, tile: ArtistPileTile, size: CGSize) -> some View {
        let cover = albumCover(album, size: size)
            .id("\(album.id)-\(tile.flipRevision)")
            .transition(reduceMotion || luminanceReduced ? .identity : .coverFlip)
            .animation(reduceMotion || luminanceReduced ? nil : .easeInOut(duration: 0.7), value: tile)
        if !album.id.hasPrefix("preview-") {
            Link(destination: ArtistPileDeepLink.url(forAlbumID: album.id)) {
                ZStack { cover }
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(album.title)，\(album.artist)")
        } else {
            ZStack { cover }
                .frame(width: size.width, height: size.height)
                .clipped()
        }
    }

    @ViewBuilder
    private func albumCover(_ album: ArtistPileAlbum, size: CGSize) -> some View {
        let image: UIImage? = album.artworkFileName.flatMap { name in
            ArtistPileStore.coverURL(fileName: name).flatMap { UIImage(contentsOfFile: $0.path) }
        }
        if let image {
            if #available(iOS 18.0, *) {
                Image(uiImage: image)
                    .resizable()
                    .widgetAccentedRenderingMode(.fullColor)
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
            } else {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
            }
        } else {
            ZStack {
                Color(white: 0.12)
                Image(systemName: "opticaldisc")
                    .font(.system(size: min(size.width, size.height) * 0.4, weight: .ultraLight))
                    .foregroundStyle(.white.opacity(0.65))
            }
            .frame(width: size.width, height: size.height)
        }
    }
}

private struct CoverFlipRotation: ViewModifier {
    let angle: Double

    func body(content: Content) -> some View {
        content.rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
    }
}

private extension AnyTransition {
    static var coverFlip: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: CoverFlipRotation(angle: -90), identity: CoverFlipRotation(angle: 0))
                .animation(.easeOut(duration: 0.35).delay(0.35)),
            removal: .modifier(active: CoverFlipRotation(angle: 90), identity: CoverFlipRotation(angle: 0))
                .animation(.easeIn(duration: 0.35))
        )
    }
}


/// Static, deterministic brushed-silver door drawing. No bitmap, timer, or wallpaper capture.
struct VintageFridgeBackground: View {
    private func silver(_ value: Double, opacity: Double = 1) -> Color {
        Color(white: value).opacity(opacity)
    }

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            let bounds = CGRect(origin: .zero, size: size)
            let radius = min(27, min(w, h) * 0.15)
            let door = Path(roundedRect: bounds, cornerRadius: radius)
            // Broad vertical reflected light: bright edges, darker center, soft right highlight.
            context.fill(door, with: .linearGradient(Gradient(stops: [
                .init(color: silver(0.58), location: 0),
                .init(color: silver(0.91), location: 0.035),
                .init(color: silver(0.77), location: 0.12),
                .init(color: silver(0.64), location: 0.42),
                .init(color: silver(0.71), location: 0.66),
                .init(color: silver(0.93), location: 0.83),
                .init(color: silver(0.74), location: 0.96),
                .init(color: silver(0.53), location: 1)
            ]), startPoint: .zero, endPoint: CGPoint(x: w, y: 0)))
            context.fill(door, with: .linearGradient(Gradient(colors: [
                .white.opacity(0.17), .clear, .black.opacity(0.07)
            ]), startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))

            // Fine horizontal brushed grain; integer hashing keeps every refresh identical.
            let rows = min(620, Int(h / 0.65))
            for row in 0..<max(rows, 1) {
                let hash = (row &* 1103515245 &+ 12345) & 0x7fffffff
                let y = CGFloat(row) * h / CGFloat(max(rows, 1))
                let inset = CGFloat(hash % 23) * 0.35
                var line = Path()
                line.move(to: CGPoint(x: inset, y: y))
                line.addLine(to: CGPoint(x: w - inset, y: y))
                let opacity = 0.018 + Double(hash % 19) / 1000
                context.stroke(line, with: .color(row.isMultiple(of: 2) ? .white.opacity(opacity) : .black.opacity(opacity)), lineWidth: 0.35)
            }

            // Thin rolled chrome bezel, kept subordinate to the CD magnets.
            let trim = Path(roundedRect: bounds.insetBy(dx: 2.8, dy: 2.8), cornerRadius: max(1, radius - 2.8))
            context.stroke(trim, with: .linearGradient(Gradient(stops: [
                .init(color: silver(0.97), location: 0),
                .init(color: silver(0.65), location: 0.18),
                .init(color: silver(0.39), location: 0.48),
                .init(color: silver(0.89), location: 0.79),
                .init(color: silver(0.97), location: 1)
            ]), startPoint: .zero, endPoint: CGPoint(x: w, y: h)), lineWidth: 3.3)
            context.stroke(Path(roundedRect: bounds.insetBy(dx: 5, dy: 5), cornerRadius: max(1, radius - 5)),
                           with: .color(.white.opacity(0.38)), lineWidth: 0.65)

            // Quiet paired-door seam, with two modest horizontal vintage handles.
            let seamY = h * 0.34
            for (dy, color) in [(CGFloat(-0.8), silver(0.35, opacity: 0.42)),
                                (CGFloat(0.5), silver(0.98, opacity: 0.70)),
                                (CGFloat(2.0), silver(0.39, opacity: 0.25))] {
                var seam = Path()
                seam.move(to: CGPoint(x: 6, y: seamY + dy))
                seam.addLine(to: CGPoint(x: w - 6, y: seamY + dy))
                context.stroke(seam, with: .color(color), lineWidth: 0.65)
            }
            for cy in [seamY - 17, seamY + 21] {
                let rect = CGRect(x: 17, y: cy - 2.8, width: min(33, w * 0.10), height: 5.6)
                let handle = Path(roundedRect: rect, cornerRadius: 2.5)
                context.fill(Path(roundedRect: rect.offsetBy(dx: 0, dy: 0.8), cornerRadius: 2.5), with: .color(.black.opacity(0.15)))
                context.fill(handle, with: .linearGradient(Gradient(stops: [
                    .init(color: silver(0.95), location: 0),
                    .init(color: silver(0.65), location: 0.40),
                    .init(color: silver(0.39), location: 0.65),
                    .init(color: silver(0.85), location: 1)
                ]), startPoint: CGPoint(x: 0, y: rect.minY), endPoint: CGPoint(x: 0, y: rect.maxY)))
                context.stroke(handle, with: .color(.white.opacity(0.52)), lineWidth: 0.45)
            }

            // Restrained stepped metal strip at the lower edge, not a pedestal.
            for i in 0..<3 {
                let y = h - 7 - CGFloat(i) * 2
                var strip = Path()
                strip.move(to: CGPoint(x: radius * 0.8, y: y))
                strip.addLine(to: CGPoint(x: w - radius * 0.8, y: y))
                context.stroke(strip, with: .color(i.isMultiple(of: 2) ? .white.opacity(0.50) : .black.opacity(0.15)), lineWidth: 0.7)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 25, style: .continuous))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
