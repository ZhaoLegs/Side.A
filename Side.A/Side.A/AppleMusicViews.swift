import MusicKit
import SwiftUI
import ImageIO
import CoreImage
import UniformTypeIdentifiers

/// One native alert presenter follows the topmost page, including player and settings sheets.
struct MusicErrorAlertHost: UIViewControllerRepresentable {
    @EnvironmentObject private var music: AppleMusicStore
    func makeUIViewController(context: Context) -> MusicErrorAlertController {
        let controller = MusicErrorAlertController()
        controller.music = music
        return controller
    }
    func updateUIViewController(_ controller: MusicErrorAlertController, context: Context) {
        controller.music = music
        controller.requestPresentation()
    }
}

@MainActor
final class MusicErrorAlertController: UIViewController {
    weak var music: AppleMusicStore?
    private weak var currentAlert: UIAlertController?
    private var presentationTask: Task<Void, Never>?

    override func loadView() {
        view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        requestPresentation()
    }

    func requestPresentation() {
        // A recovered/superseded request can clear its notice after the alert appeared.
        // Dismiss only that stale alert, then re-check any newer error through the same presenter.
        if let alert = currentAlert, alert.message != music?.errorMessage {
            guard !alert.isBeingDismissed else { return }
            alert.dismiss(animated: true) { [weak self, weak alert] in
                guard let self, self.currentAlert === alert else { return }
                self.currentAlert = nil
                self.requestPresentation()
            }
            return
        }
        guard currentAlert == nil, presentationTask == nil, music?.errorMessage != nil else { return }
        presentationTask = Task { @MainActor [weak self] in
            defer { self?.presentationTask = nil }
            while !Task.isCancelled {
                guard let message = self?.music?.errorMessage else { return }
                if let top = self?.presentationTarget() {
                    let alert = UIAlertController(title: L("提示"), message: message, preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: L("好"), style: .default) { [weak self] _ in
                        guard let self else { return }
                        if self.music?.errorMessage == message { self.music?.errorMessage = nil }
                        self.currentAlert = nil
                        // The old alert must finish dismissing before a queued error appears.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                            self?.requestPresentation()
                        }
                    })
                    self?.currentAlert = alert
                    top.present(alert, animated: true)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(250)) }
                catch { return }
            }
        }
    }

    private func presentationTarget() -> UIViewController? {
        guard UIApplication.shared.applicationState == .active,
              let window = view.window, var top = window.rootViewController else { return nil }
        while true {
            guard !top.isBeingPresented, !top.isBeingDismissed else { return nil }
            if let presented = top.presentedViewController {
                top = presented
            } else if let nav = top as? UINavigationController, let visible = nav.visibleViewController {
                top = visible
            } else if let tabs = top as? UITabBarController, let selected = tabs.selectedViewController {
                top = selected
            } else { break }
        }
        guard !(top is UIAlertController), top.viewIfLoaded?.window != nil else { return nil }
        return top
    }
}

/// 用固定渲染尺寸取 MusicKit 封面，再按容器缩放：转场每帧改 frame 时不会反复重新请求图片。
struct ArtworkFill: View {
    static let detailSide: CGFloat = 320
    static func pixels(side: CGFloat, scale: CGFloat) -> Int {
        max(1, Int((side * scale).rounded(.up)))
    }
    let artwork: Artwork?
    var render: CGFloat = Self.detailSide
    /// t197u：有值时后台查 MusicBrainz Cover Art Archive；命中后平滑换成官方封面
    var official: OfficialCoverQuery? = nil
    var useDisplaySize = false
    var animatesOfficial = true
    var onResolved: ((UIImage?) -> Void)? = nil

    var body: some View {
        GeometryReader { geo in
            let side = max(1, geo.size.width)
            let render = useDisplaySize ? side : self.render
            Group {
                if let artwork {
                    // t193u：http(s) 封面走本地内存 + 磁盘缓存；资料库本地封面（musicKit://）仍交给系统 ArtworkImage
                    // t197u：先显示 Apple 封面，官方封面就绪后交叉淡入替换（不挡 UI）
                    CachedArtwork(artwork: artwork, side: render, official: official,
                                  animatesOfficial: animatesOfficial, onResolved: onResolved)
                } else if let official {
                    CachedArtwork(artwork: nil, side: render, official: official,
                                  animatesOfficial: animatesOfficial, onResolved: onResolved)
                } else {
                    ZStack {
                        DS.paper
                        Image(systemName: "music.note")
                            .font(.system(size: render * 0.3))
                            .foregroundStyle(DS.secondary)
                    }
                    .frame(width: render, height: render)
                }
            }
            .frame(width: render, height: render)
            .scaleEffect(side / render, anchor: .topLeading)
            .frame(width: side, height: side, alignment: .topLeading)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// 起飞时锁定当前已显示的位图和请求键，网络返回的新封面留到交接结束后再采用。
/// 本地 musicKit:// 图仍使用同一 ArtworkImage；远端未加载时保留相同主题色占位。
struct MiniArtworkSnapshot: Equatable {
    let coverName: String
    let artwork: Artwork?
    var image: UIImage?
    let cacheKey: String
    let remote: Bool
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.cacheKey == rhs.cacheKey && lhs.image === rhs.image && lhs.artwork == rhs.artwork
    }

    init(coverName: String, artwork: Artwork?, homeURL: URL, image: UIImage) {
        self.coverName = coverName
        self.artwork = artwork
        self.image = image
        cacheKey = ArtworkCache.key(for: homeURL, pixelSize: ArtworkCache.homeCrateCoverPixelSize)
        remote = true
    }

    init(coverName: String, artwork: Artwork?, official: OfficialCoverQuery?, scale: CGFloat) {
        self.coverName = coverName
        self.artwork = artwork
        let px = Int((320 * scale).rounded())
        let url = artwork?.url(width: px, height: px)
        remote = ["http", "https", "vinyl-demo", "sidea-spotify-art"].contains(url?.scheme ?? "")
        if let official, let hit = OfficialCoverStore.shared.cachedImage(for: official.id) {
            image = hit
            cacheKey = "official:\(official.id)"
        } else if remote, let url {
            if url.scheme == "vinyl-demo" {
                image = ArtworkCache.shared.cached(for: url, pixelSize: px)
                    ?? DemoLibrary.decodedCover(for: url)
            } else {
                image = ArtworkCache.shared.cached(for: url, pixelSize: px)
                    ?? ArtworkCache.shared.cached(url.absoluteString)
            }
            cacheKey = url.absoluteString
        } else {
            image = artwork == nil && official == nil ? UIImage(named: coverName) : nil
            cacheKey = artwork == nil ? "asset:\(coverName)" : (url?.absoluteString ?? "local-artwork")
        }
    }

    @ViewBuilder var content: some View {
        if let image {
            // 321: aspect-fill whatever square it is given, centred crop (no stretch / bars)
            Color.clear.overlay { Image(uiImage: image).resizable().interpolation(.high).scaledToFill() }.clipped()
        } else if let artwork {
            if remote {
                Rectangle().fill(artwork.backgroundColor.map { Color(cgColor: $0) } ?? DS.paper)
            } else {
                ArtworkImage(artwork, width: 320, height: 320)
            }
        } else {
            Rectangle().fill(DS.paper)
        }
    }
}


// MARK: - t193u：封面持久缓存（内存 NSCache + 磁盘 Caches/artwork，键 = 请求像素尺寸下的封面 URL）

/// 335: the bitmap each album's cover view last put on screen (any size), so a zoom can take off with exactly the pixels
/// the tapped cell shows — the flight's own CachedArtwork could pick another bitmap (other pixel key / official vs Apple)
/// or none (memory cache evicted while the cell still holds its @State image) → the old fallback was a WINDOW snapshot
/// cropped to the flat booklet rect, which on the carousel cut out the already-tilted case and tilted it again.
@MainActor enum ShownCover {
    /// 343 perf: + a byte budget (count alone allowed 120 full-size bitmaps, up to a few hundred MB)
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>(); c.countLimit = 120; c.totalCostLimit = 48 * 1024 * 1024; return c
    }()
    static func key(artwork: Artwork?, official: OfficialCoverQuery?) -> String? {
        artwork?.url(width: 1, height: 1)?.absoluteString ?? official.map { "official:\($0.id)" }
    }
    /// the render sizes a tapped cell of on-screen width `w` can have drawn at: its display size (useDisplaySize
    /// tiles) or ArtworkFill's default 320 pt (the carousel cases, the grouped / pinned tiles)
    static func sourcePixels(_ w: CGFloat, scale: CGFloat) -> [Int] {
        [max(1, Int((w * scale).rounded(.up))), max(1, Int((320 * scale).rounded(.up)))]
    }
    /// keyed per album AND render size: a 96 px song row or the detail page must not stand in for the tapped cell
    static func note(_ image: UIImage, artwork: Artwork?, official: OfficialCoverQuery?, pixels: Int) {
        guard let k = key(artwork: artwork, official: official) else { return }
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        cache.setObject(image, forKey: "\(k)#\(pixels)" as NSString, cost: cost)
    }
    static func image(artwork: Artwork?, official: OfficialCoverQuery?, pixels: [Int]) -> UIImage? {
        guard let k = key(artwork: artwork, official: official) else { return nil }
        for p in pixels { if let i = cache.object(forKey: "\(k)#\(p)" as NSString) { return i } }
        return nil
    }
}

final class ArtworkCache: @unchecked Sendable {
    static let shared = ArtworkCache()
    private static let spotifySession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        return URLSession(configuration: config)
    }()
    private let memory = NSCache<NSString, UIImage>()
    // Keep a small version of the same cover available after the 448px
    // image is evicted. It must never satisfy a full-size cache lookup.
    private let wallThumbnails = NSCache<NSString, UIImage>()
    /// 335: `--handoff-probe` only — drop the memory cache so a cell keeps its loaded @State image while a fresh view misses
    func purgeMemoryForProbe() { memory.removeAllObjects(); wallThumbnails.removeAllObjects() }
    private let dir: URL
    private let io = DispatchQueue(label: "vinyl.artwork.io", qos: .utility)
    private let decoder = DispatchQueue(label: "vinyl.artwork.decode", qos: .userInitiated)
    private let encoder = DispatchQueue(label: "vinyl.artwork.encode", qos: .utility)
    private var inflight: [String: Task<UIImage?, Never>] = [:]
    private let lock = NSLock()
    private var previews: [String: String] = [:]
    private var variants: [String: [String]] = [:]
    private var trimScheduled = false
    static let homeCoverPixelSize = 768
    /// A full home crate can contain dozens of CD faces. This size keeps every
    /// prewarmed Apple cover inside the artwork memory budget while exceeding
    /// the rendered booklet resolution on current iPhones.
    static let homeCrateCoverPixelSize = 448
    static let memoryLimit = 64 * 1024 * 1024
    static let diskLimit = 80 * 1024 * 1024
    private static let diskCompressionThreshold = 512 * 1024
    static let persistedMaximumPixel = 1536
    private static let persistedJPEGQuality: CGFloat = 0.82
    private(set) var stats = (memory: 0, disk: 0, network: 0)

    private init() {
        memory.totalCostLimit = Self.memoryLimit
        wallThumbnails.countLimit = 384
        wallThumbnails.totalCostLimit = 6 * 1024 * 1024
        dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("artwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        io.asyncAfter(deadline: .now() + 5) { [weak self] in self?.trim() }
    }

    private func file(_ key: String) -> URL {
        var h: UInt64 = 1469598103934665603
        for b in key.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return dir.appendingPathComponent(String(h, radix: 16) + ".jpg")
    }

    func cached(_ key: String) -> UIImage? { memory.object(forKey: key as NSString) }

    func seedMiniDiagnostic(_ image: UIImage, key: String) {
        guard ProcessInfo.processInfo.arguments.contains("--debug-mini-official") else { return }
        memory.setObject(image, forKey: key as NSString)
    }

    static func key(for url: URL, pixelSize: Int?) -> String {
        pixelSize.map { "\(url.absoluteString)#pixels=\(max(1, $0))" } ?? url.absoluteString
    }

    func cached(for url: URL, pixelSize: Int?) -> UIImage? {
        if url.scheme == "sidea-spotify-art" { return SpotifyArtwork.image(for: url) }
        return cached(Self.key(for: url, pixelSize: pixelSize))
    }

    func cachedHomeCover(for url: URL) -> UIImage? {
        cached(for: url, pixelSize: Self.homeCrateCoverPixelSize) ?? cachedPreview(for: url)
    }

    func wallThumbnail(for url: URL) -> UIImage? {
        wallThumbnails.object(forKey: url.absoluteString as NSString)
    }

    func cachedPreview(for url: URL) -> UIImage? {
        if let full = cached(url.absoluteString) { return full }
        let keys = lock.withLock { variants[url.absoluteString] ?? [] }
        return keys.compactMap(cached).max {
            ($0.cgImage?.width ?? 0) < ($1.cgImage?.width ?? 0)
        }
    }

    func rememberPreview(_ url: URL, pixelSize: Int?, source: String) {
        lock.withLock { previews[source] = Self.key(for: url, pixelSize: pixelSize) }
    }

    func preview(for artwork: Artwork?) -> UIImage? {
        guard let url = artwork?.url(width: 1, height: 1) else { return nil }
        if url.scheme == "sidea-spotify-art" { return SpotifyArtwork.image(for: url) }
        guard let key = lock.withLock({ previews[url.absoluteString] }) else { return nil }
        return cached(key)
    }

    /// The wall and shelf can load a 448 px bitmap without registering a preview.
    /// Keep this lookup memory-only, scoped to the incoming album, even mid-drag.
    @MainActor
    func detailPreview(for artwork: Artwork?, official: OfficialCoverQuery?, pixels: Int) -> UIImage? {
        let home = Self.homeCrateCoverPixelSize
        if let url = artwork?.url(width: home, height: home), let hit = cachedHomeCover(for: url) {
            return hit
        }
        return ShownCover.image(artwork: artwork, official: official, pixels: [pixels, home])
            ?? preview(for: artwork)
    }

    /// Hydrate a known disk entry without joining a network request. Home uses
    /// this before it builds the CD stack, so a cover's first visible bitmap is
    /// final for that visit.
    func warmCachedImage(for url: URL, pixelSize: Int? = nil) async -> UIImage? {
        if url.scheme == "sidea-spotify-art" || SpotifyAlbum.isSpotifyCover(url) {
            return cached(for: url, pixelSize: pixelSize)
        }
        if url.scheme == "vinyl-demo" {
            return await image(for: url, pixelSize: pixelSize, priority: .utility)
        }
        let key = Self.key(for: url, pixelSize: pixelSize)
        if let image = cached(key) { return image }
        let f = file(url.absoluteString)
        let data = await Task.detached(priority: .utility) { () -> Data? in
            try? Data(contentsOf: f)
        }.value
        guard let data, let image = await decode(data, pixelSize: pixelSize) else { return nil }
        store(image, key: key, source: 1, url: url)
        return image
    }

    func image(for url: URL, pixelSize: Int? = nil, official: Bool = false,
               downloadedData: Data? = nil, priority: TaskPriority = .userInitiated) async -> UIImage? {
        if url.scheme == "sidea-spotify-art" { return SpotifyArtwork.image(for: url) }
        let key = Self.key(for: url, pixelSize: pixelSize)
        if let m = cached(key) { return m }
        let (task, created) = lock.withLock { () -> (Task<UIImage?, Never>, Bool) in
            if let existing = inflight[key] { return (existing, false) }
            let task = Task.detached(priority: priority) { [self] () -> UIImage? in
                // DemoLibrary caches the original JPEG. Share the decode, without
                // copying each size into the network cache or triggering eviction.
                if url.scheme == "vinyl-demo" {
                    guard let data = downloadedData ?? DemoLibrary.coverData(url),
                          let img = await decode(data, pixelSize: pixelSize) else { return nil }
                    store(img, key: key, source: 1, url: url)
                    return img
                }
                // Spotify artwork stays memory-only, including URL loading.
                let spotify = SpotifyAlbum.isSpotifyCover(url)
                let f = spotify ? nil : file(url.absoluteString)
                if let f, let data = try? Data(contentsOf: f), let img = await decode(data, pixelSize: pixelSize) {
                    try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: f.path)
                    store(img, key: key, source: 1, url: url)
                    return img
                }
                // t255u merge：官方封面走 OfficialCoverHTTPClient（UA / 重试）；已下载的数据直接解码
                let data: Data
                if let downloadedData {
                    data = downloadedData
                } else if official {
                    guard let (bytes, response) = try? await OfficialCoverHTTPClient.shared.request(url, accept: "image/*"),
                          response.statusCode == 200 else { return nil }
                    data = bytes
                } else {
                    let session = spotify ? Self.spotifySession : URLSession.shared
                    guard let (bytes, response) = try? await session.data(from: url),
                          let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else { return nil }
                    data = bytes
                }
                guard let img = await decode(data, pixelSize: pixelSize, trim: !spotify) else { return nil }
                if let f {
                    try? data.write(to: f, options: .atomic)
                    compactOnDisk(data, at: f)
                }
                store(img, key: key, source: 2, url: url)
                return img
            }
            inflight[key] = task
            return (task, true)
        }
        let img = await task.value
        if created { lock.withLock { inflight[key] = nil } }
        return img
    }

    /// Recover a transient failure within the current visit. Each attempt joins
    /// the normal shared cache request; cancellation stops any further attempts.
    func homeCrateImage(for url: URL, pixelSize: Int = ArtworkCache.homeCrateCoverPixelSize) async -> UIImage? {
        for attempt in 0..<3 {
            guard !Task.isCancelled else { return nil }
            if attempt > 0 {
                do {
                    try await Task.sleep(for: .milliseconds(attempt == 1 ? 250 : 750))
                } catch { return nil }
            }
            guard !Task.isCancelled else { return nil }
            let image = await self.image(for: url, pixelSize: pixelSize)
            guard !Task.isCancelled else { return nil }
            if let image { return image }
        }
        return nil
    }

    /// Keep large source artwork from accumulating unchanged in the disk cache.
    /// This runs after the display image is decoded so initial rendering never
    /// waits on JPEG encoding.
    private func compactOnDisk(_ data: Data, at file: URL) {
        guard data.count > Self.diskCompressionThreshold else { return }
        Task.detached(priority: .utility) { [self] in
            let compacted = await compactDiskData(data)
            guard compacted.count < data.count else { return }
            io.async {
                // A trim may have evicted the original while the encoder was busy.
                guard FileManager.default.fileExists(atPath: file.path) else { return }
                try? compacted.write(to: file, options: .atomic)
            }
        }
    }

    private func compactDiskData(_ data: Data) async -> Data {
        await withCheckedContinuation { continuation in
            encoder.async {
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
                    continuation.resume(returning: data)
                    return
                }
                let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
                let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
                let longest = max(width, height)
                guard longest > 0,
                      longest > Double(Self.persistedMaximumPixel) || data.count > Self.diskCompressionThreshold else {
                    continuation.resume(returning: data)
                    return
                }
                let maxPixel = min(Self.persistedMaximumPixel, max(1, Int(longest.rounded(.up))))
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: false,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixel
                ] as CFDictionary) else {
                    continuation.resume(returning: data)
                    return
                }
                let output = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(
                    output, UTType.jpeg.identifier as CFString, 1, nil
                ) else {
                    continuation.resume(returning: data)
                    return
                }
                let cover = CoverTrim.squareFill(image)
                CGImageDestinationAddImage(destination, cover, [
                    kCGImageDestinationLossyCompressionQuality: Self.persistedJPEGQuality
                ] as CFDictionary)
                guard CGImageDestinationFinalize(destination) else {
                    continuation.resume(returning: data)
                    return
                }
                let compacted = output as Data
                continuation.resume(returning: compacted.count < data.count ? compacted : data)
            }
        }
    }

    private func decode(_ data: Data, pixelSize: Int?, trim: Bool = true) async -> UIImage? {
        await withCheckedContinuation { continuation in
            decoder.async {
                assert(!Thread.isMainThread)
                guard let pixelSize else {
                    let raw = UIImage(data: data)
                    let image = trim ? raw?.cgImage.map { UIImage(cgImage: CoverTrim.squareFill($0)) } ?? raw : raw
                    continuation.resume(returning: image?.preparingForDisplay())
                    return
                }
                let options = [kCGImageSourceShouldCache: false] as CFDictionary
                guard let source = CGImageSourceCreateWithData(data as CFData, options) else {
                    continuation.resume(returning: nil)
                    return
                }
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
                let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? Double(pixelSize)
                let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? Double(pixelSize)
                // Both axes must cover the square display. Preserve the old image's
                // sampling quality for rectangular CAA covers as well as square artwork.
                let longest = max(1, max(width, height))
                let shortest = max(1, min(width, height))
                let limit = max(1, Int(min(longest, ceil(Double(pixelSize) * longest / shortest))))
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceShouldCacheImmediately: true,
                        kCGImageSourceThumbnailMaxPixelSize: limit
                      ] as CFDictionary) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: UIImage(cgImage: trim ? CoverTrim.squareFill(image) : image))   // 323
            }
        }
    }

    private func store(_ img: UIImage, key: String, source: Int, url: URL) {
        let cost = img.cgImage.map { $0.bytesPerRow * $0.height }
            ?? Int(img.size.width * img.size.height * img.scale * img.scale * 4)
        memory.setObject(img, forKey: key as NSString, cost: cost)
        if key.hasSuffix("#pixels=\(Self.homeCrateCoverPixelSize)"), wallThumbnail(for: url) == nil {
            encoder.async { [weak img, self] in
                guard let small = img?.preparingThumbnail(of: CGSize(width: 64, height: 64)),
                      let pixels = small.cgImage else { return }
                wallThumbnails.setObject(small, forKey: url.absoluteString as NSString,
                                         cost: pixels.bytesPerRow * pixels.height)
            }
        }
        lock.lock()
        var keys = variants[url.absoluteString] ?? []
        keys.removeAll { $0 == key }
        keys.insert(key, at: 0)
        variants[url.absoluteString] = Array(keys.prefix(8))
        if source == 1 { stats.disk += 1 } else { stats.network += 1 }
        let n = stats.disk + stats.network, st = stats
        lock.unlock()
        if source == 2 { scheduleTrim() }
        if n == 16 {
            print("[t193u] first 16 covers ready at \(String(format: "%.2f", Date().timeIntervalSince(HomeCache.launch)))s since launch (disk \(st.disk), network \(st.network))")
        }
    }

    private func scheduleTrim() {
        let shouldSchedule = lock.withLock { () -> Bool in
            guard !trimScheduled else { return false }
            trimScheduled = true
            return true
        }
        guard shouldSchedule else { return }
        // One scan per burst. Clear the gate before scanning so writes that
        // land during enumeration schedule a final pass on the same queue.
        io.asyncAfter(deadline: .now() + .milliseconds(500)) { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.trimScheduled = false }
            self.trim()
        }
    }

    /// Exceeding the disk budget removes least-recently-used artwork first.
    private func trim() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return }
        var total = 0
        var items = files.compactMap { u -> (URL, Int, Date)? in
            guard let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
            let size = v.fileSize ?? 0
            total += size
            return (u, size, v.contentModificationDate ?? .distantPast)
        }
        guard total > Self.diskLimit else { return }
        items.sort { $0.2 < $1.2 }
        for (u, size, _) in items {
            guard total > Self.diskLimit else { break }
            do { try fm.removeItem(at: u); total -= size } catch { continue }
        }
    }

    /// 预取（首页可见 + 后几行）
    func prefetch(_ urls: [URL], pixelSize: Int? = nil) {
        Task.detached(priority: .utility) {
            for start in stride(from: 0, to: urls.count, by: 4) {
                await withTaskGroup(of: Void.self) { group in
                    for url in urls[start..<min(urls.count, start + 4)] {
                        group.addTask { _ = await self.image(for: url, pixelSize: pixelSize) }
                    }
                }
            }
        }
    }

    /// Let the visible covers settle together, with a deadline even when a
    /// shared image download cannot be cancelled by this caller.
    func warmInitialHomeAppleArtwork(_ collections: [MusicCollection],
                                     timeout: Duration = .seconds(3)) async {
        guard !collections.isEmpty, !Task.isCancelled else { return }
        let (completion, continuation) = AsyncStream<Void>.makeStream()
        let preparation = Task {
            _ = await warmHomeAppleArtwork(collections)
            continuation.finish()
        }
        let deadline = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            continuation.finish()
        }
        defer {
            preparation.cancel()
            deadline.cancel()
        }
        var iterator = completion.makeAsyncIterator()
        _ = await iterator.next()
    }

    /// Restore Apple Music artwork in priority order in bounded batches.
    func warmHomeAppleArtwork(_ collections: [MusicCollection],
                              pixelSize: Int = ArtworkCache.homeCrateCoverPixelSize) async -> Bool {
        var index = collections.startIndex
        var pending: [(url: URL, source: String)] = []
        pending.reserveCapacity(8)
        var allPrepared = true
        while index < collections.endIndex {
            // Build only the next batch. Rapid scrolling often cancels the
            // window while these first covers are still in flight.
            pending.removeAll(keepingCapacity: true)
            var batchSize = 0
            while index < collections.endIndex && batchSize < 8 {
                guard !Task.isCancelled else { return false }
                let collection = collections[index]
                index += 1
                guard let artwork = collection.artwork,
                      let url = artwork.url(width: pixelSize, height: pixelSize),
                      ["http", "https", "vinyl-demo", "sidea-spotify-art"].contains(url.scheme ?? ""),
                      let source = artwork.url(width: 1, height: 1)?.absoluteString else { continue }
                batchSize += 1
                if cached(for: url, pixelSize: pixelSize) != nil {
                    rememberPreview(url, pixelSize: pixelSize, source: source)
                } else {
                    pending.append((url, source))
                }
            }
            guard !pending.isEmpty else { continue }
            let batchPrepared = await withTaskGroup(of: Bool.self) { group in
                for request in pending {
                    group.addTask {
                        guard !Task.isCancelled else { return false }
                        if await self.homeCrateImage(for: request.url, pixelSize: pixelSize) != nil {
                            self.rememberPreview(request.url, pixelSize: pixelSize, source: request.source)
                            return true
                        }
                        return false
                    }
                }
                var prepared = true
                for await success in group { prepared = success && prepared }
                return prepared
            }
            allPrepared = batchPrepared && allPrepared
        }
        return allPrepared && !Task.isCancelled
    }

    /// Only the current page and its two neighbours on each side. The booklet
    /// and the CD join these exact requests when a drag mounts the incoming page.
    func warmDetailArtwork(_ window: [MusicCollection], pixelSize: Int) async {
        guard !Task.isCancelled else { return }
        async let covers = warmHomeAppleArtwork(window, pixelSize: pixelSize)
        async let official: Void = OfficialCoverStore.shared.warmCached(
            window.map(\.officialQuery), pixelSize: pixelSize)
        // A previous home visit may have left only the small file on disk.
        // Restore it without a second download while the detail size is in flight.
        let home = Self.homeCrateCoverPixelSize
        for item in window {
            guard !Task.isCancelled else { return }
            guard let art = item.artwork,
                  let url = art.url(width: home, height: home),
                  url.scheme == "https" || url.scheme == "http",
                  let full = art.url(width: pixelSize, height: pixelSize), full != url,
                  cached(for: full, pixelSize: pixelSize) == nil,
                  cachedHomeCover(for: url) == nil else { continue }
            _ = await warmCachedImage(for: url, pixelSize: home)
        }
        _ = await (covers, official)
    }
}

@MainActor
final class GridArtworkPrefetcher {
    private var row: Int?
    private var task: Task<Void, Never>?

    func update(_ collections: [MusicCollection], around index: Int, side: CGFloat, scale: CGFloat) {
        let nextRow = index / DS.gridColumns
        guard row != nextRow, side > 1 else { return }
        row = nextRow
        task?.cancel()
        let pixels = max(1, Int((side * scale).rounded(.up)))
        let start = max(0, (nextRow - 2) * DS.gridColumns)
        let end = min(collections.count, (nextRow + 5) * DS.gridColumns)
        let requests = collections[start..<end].compactMap { collection -> (URL, String)? in
            guard let artwork = collection.artwork,
                  let url = artwork.url(width: pixels, height: pixels),
                  url.scheme == "http" || url.scheme == "https",
                  let source = artwork.url(width: 1, height: 1)?.absoluteString else { return nil }
            return (url, source)
        }
        task = Task {
            // Four downloads per batch; fast scrolling cancels queued batches.
            // A request shared with a visible tile is allowed to finish and warm its cache.
            for start in stride(from: 0, to: requests.count, by: 4) {
                guard !Task.isCancelled else { return }
                let batch = Array(requests[start..<min(requests.count, start + 4)])
                await withTaskGroup(of: Void.self) { group in
                    for (url, source) in batch {
                        group.addTask {
                            if await ArtworkCache.shared.image(for: url, pixelSize: pixels) != nil {
                                ArtworkCache.shared.rememberPreview(url, pixelSize: pixels, source: source)
                            }
                        }
                    }
                }
            }
        }
    }

    deinit { task?.cancel() }
}

struct CachedArtwork: View {
    var artwork: Artwork? = nil
    let side: CGFloat
    var official: OfficialCoverQuery? = nil
    var animatesOfficial = true
    var onResolved: ((UIImage?) -> Void)? = nil
    @Environment(\.displayScale) private var scale
    @Environment(\.crateCase) private var inCase
    private var isCasePrint: Bool { inCase && side == ArtworkFill.detailSide }
    // t211u：图片带上来源 key，输入变了旧图立即失效（不会把上一个专辑的封面留在格子里）
    @State private var appleLoaded: (key: String, image: UIImage)?
    @State private var officialLoaded: (key: String, image: UIImage)?
    private var pixels: Int { ArtworkFill.pixels(side: side, scale: scale) }
    private var appleKey: String? { appleURL.map { ArtworkCache.key(for: $0, pixelSize: pixels) } }
    private var officialKey: String? { official.map { "\($0.id)#pixels=\(pixels)" } }
    private var appleImage: UIImage? { appleLoaded.flatMap { $0.key == appleKey ? $0.image : nil } }
    private var officialImage: UIImage? { officialLoaded.flatMap { $0.key == officialKey ? $0.image : nil } }

    private var appleURL: URL? {
        let px = pixels
        guard let artwork, let u = artwork.url(width: px, height: px),
              ["http", "https", "vinyl-demo", "sidea-spotify-art"].contains(u.scheme ?? "") else { return nil }
        return u
    }

    var body: some View {
        // t204u：同步读官方封面内存缓存 → 新建的视图（飞行封面 / 封套 / 标签）第一帧就和格子是同一张图，不会中途交叉淡入成「两个封面」
        let _ = GridScrollProfile.recordUpdate("CachedArtwork")
        let shown = resolvedImage
        ZStack {
            if let shown {
                // 321: aspect-FILL the square, centred crop — a non-square source (official / CAA covers, some Apple
                // art) was stretched by a bare .resizable() in a square frame
                Image(uiImage: shown).resizable().interpolation(.high).scaledToFill()
                    .frame(width: side, height: side).clipped()
                    .transition(.opacity)   // 321: fades in where nothing was shown (a synchronous hit shows at once)
            } else if let artwork {
                // musicKit:// 本地封面或尚在加载：系统视图 / 321: nothing while loading (was a grey / theme-colour square)
                if appleURL == nil {
                    ArtworkImage(artwork, width: side, height: side)
                } else {
                    Color.clear
                }
            } else if official != nil {
                Color.clear   // 321: official cover still on its way
            } else {
                Rectangle().fill(DS.paper)   // no artwork at all (not a loading state)
            }
        }
        .frame(width: side, height: side)
        .animation(.easeOut(duration: 0.25), value: shown == nil)
        .onChange(of: shown, initial: true) { _, image in
            onResolved?(image)
            if let image { ShownCover.note(image, artwork: artwork, official: official, pixels: pixels) }   // 335
        }

        .task(id: appleKey) {
            guard let appleURL, let appleKey else { return }
            let image: UIImage?
            if isCasePrint {
                image = await ArtworkCache.shared.homeCrateImage(for: appleURL, pixelSize: pixels)
            } else {
                image = await ArtworkCache.shared.image(for: appleURL, pixelSize: pixels)
            }
            if let i = image, !Task.isCancelled {
                if let source = artwork?.url(width: 1, height: 1)?.absoluteString {
                    ArtworkCache.shared.rememberPreview(appleURL, pixelSize: pixels, source: source)
                }
                appleLoaded = (appleKey, i)
            }
        }
        .task(id: officialKey) {
            guard let official, let officialKey else { return }
            if let cached = OfficialCoverStore.shared.cachedImage(for: official.id, pixelSize: pixels,
                                                                  allowFullSizeFallback: false) {
                officialLoaded = (officialKey, cached); return
            }
            let alreadyShown = OfficialCoverStore.shared.cachedImage(for: official.id) != nil
            if let img = await OfficialCoverStore.shared.image(for: official, pixelSize: pixels), !Task.isCancelled {
                // 首次命中才淡入（之后都同步命中缓存，无动画）
                if alreadyShown { officialLoaded = (officialKey, img) }
                else { withAnimation(animatesOfficial ? .easeInOut(duration: 0.25) : nil) { officialLoaded = (officialKey, img) } }
            }
        }
    }

    private var resolvedImage: UIImage? {
        if let hit = officialImage ?? official.flatMap({ OfficialCoverStore.shared.cachedImage(for: $0.id, pixelSize: pixels) }) {
            return hit
        }
        if let url = appleURL, let hit = appleImage ?? ArtworkCache.shared.cached(for: url, pixelSize: pixels) {
            return hit
        }
        if isCasePrint {
            return ArtworkCache.shared.detailPreview(for: artwork, official: official, pixels: pixels)
        }
        return ArtworkCache.shared.preview(for: artwork)
    }
}

extension MusicCollection {
    /// t573u: memoised per collection id — MusicKit title / artist getters were a measurable share of every home tile
    /// body pass (each tile builds this twice: grid cover + context-menu preview)
    var officialQuery: OfficialCoverQuery {
        let key = id
        if let q = OfficialQueryMemo.get(key) { return q }
        let q = OfficialCoverQuery(id: key, title: title, artist: artist)
        OfficialQueryMemo.set(key, q)
        return q
    }
}
private enum OfficialQueryMemo {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var map: [String: OfficialCoverQuery] = [:]
    static func get(_ k: String) -> OfficialCoverQuery? { lock.withLock { map[k] } }
    static func set(_ k: String, _ q: OfficialCoverQuery) { lock.withLock { map[k] = q } }
}

/// Keep the existing image/fallback interface while the shared resolver handles matching and persistent metadata.
final class OfficialCoverStore: Sendable {
    static let shared = OfficialCoverStore()
    static let initialHomePrefetchCount = 8
    static let deferredHomePrefetchDelay: Duration = .seconds(1)
    private init() {}

    // A station title may include the listener's name. Never send it to an album lookup.
    private static func allowsLookup(_ id: String) -> Bool {
        !id.hasPrefix("station-") && !id.hasPrefix("album-spotify-") && !id.hasPrefix("library-song-spotify-")
    }

    func cachedImage(for id: String, pixelSize: Int? = nil, allowFullSizeFallback: Bool = true) -> UIImage? {
        guard Self.allowsLookup(id) else { return nil }
        if id == "mini-official-fixture", let d = Self.diagnosticHit { return d }
        guard let url = OfficialCoverLookup.shared.cachedURL(for: id) else { return nil }
        return ArtworkCache.shared.cached(for: url, pixelSize: pixelSize)
            ?? (allowFullSizeFallback ? ArtworkCache.shared.cachedPreview(for: url) : nil)
    }

    /// ai/mini-flight：只在 --debug-mini-official 下用内置图模拟已命中的官方缓存（不联网、不落盘）
    nonisolated(unsafe) private static var diagnosticHit: UIImage?
    func seedMiniDiagnostic(_ image: UIImage) {
        guard ProcessInfo.processInfo.arguments.contains("--debug-mini-official") else { return }
        Self.diagnosticHit = image
        ArtworkCache.shared.seedMiniDiagnostic(image, key: "https://vinyl.invalid/mini-official-fixture")
    }

    func image(for query: OfficialCoverQuery, pixelSize: Int? = nil,
               priority: TaskPriority = .userInitiated) async -> UIImage? {
        guard Self.allowsLookup(query.id), !GridScrollProfile.enabled, !DemoLibrary.isDemoID(query.id) else { return nil }
        do {
            guard let result = try await OfficialCoverLookup.shared.resolve(query) else { return nil }
            return await ArtworkCache.shared.image(for: result.match.url, pixelSize: pixelSize, official: true,
                                                   downloadedData: result.imageData, priority: priority)
        } catch { return nil }
    }

    /// Startup hydration deliberately never resolves a new match or reaches the
    /// network. It makes persisted official covers available for the CD stack's
    /// first frame and leaves new downloads for the regular background prefetch.
    func warmCached(_ items: [OfficialCoverQuery], pixelSize: Int = ArtworkCache.homeCoverPixelSize) async {
        guard !GridScrollProfile.enabled else { return }
        let urls = items.filter { Self.allowsLookup($0.id) }.compactMap { query in
            OfficialCoverLookup.shared.cachedURL(for: query.id)
        }
        for start in stride(from: 0, to: urls.count, by: 4) {
            await withTaskGroup(of: Void.self) { group in
                for url in urls[start..<min(urls.count, start + 4)] {
                    group.addTask {
                        _ = await ArtworkCache.shared.warmCachedImage(for: url, pixelSize: pixelSize)
                    }
                }
            }
        }
    }

    /// New official matches must never race the first home CD rendering. They
    /// are fetched after the crate settles and become eligible on the next visit.
    func prefetchAfterHomeSettles(_ items: [OfficialCoverQuery],
                                  pixelSize: Int = ArtworkCache.homeCoverPixelSize) -> Task<Void, Never> {
        Task.detached(priority: .background) {
            let items = items.filter { Self.allowsLookup($0.id) }
            guard !items.isEmpty else { return }
            do { try await Task.sleep(for: .seconds(1)) }
            catch { return }
            guard !Task.isCancelled else { return }
            for (index, query) in items.enumerated() {
                if index >= Self.initialHomePrefetchCount {
                    do { try await Task.sleep(for: Self.deferredHomePrefetchDelay) }
                    catch { return }
                }
                guard !Task.isCancelled else { return }
                _ = await self.image(for: query, pixelSize: pixelSize, priority: .background)
            }
        }
    }
}


/// 323/332: every decoded cover leaves here square — baked-in letterbox / pillarbox bars (uniform near-black bands on ONE
/// axis) are trimmed; non-square art is aspect-filled (centred crop; no stretch, no black, no blurred fill).
/// Runs on the decode queue, once per image (before caching), so the case layers / flight / blur / mini all get it.
enum CoverTrim {
    /// 332 (user, reverses 324): baked-in bars trimmed, then aspect-FILL — scaled to cover the square, centred, the
    /// overflow cropped (a wide cover loses its left / right edges, a tall one its top / bottom). No blurred fill layer.
    static func squareFill(_ cg: CGImage) -> CGImage {
        let r = trimmedRect(cg) ?? CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        let content = (r.width >= CGFloat(cg.width) && r.height >= CGFloat(cg.height)) ? cg : (cg.cropping(to: r.integral) ?? cg)
        let w = content.width, h = content.height
        if abs(w - h) <= max(2, Int(0.01 * Double(max(w, h)))) { return content }   // square enough
        let side = min(w, h)
        let crop = CGRect(x: (w - side) / 2, y: (h - side) / 2, width: side, height: side)   // centred square crop
        return content.cropping(to: crop) ?? content
    }

    /// content rect without the dark bars, or nil when there are none (or they look like part of the artwork)
    private static func trimmedRect(_ cg: CGImage) -> CGRect? {
        let W = cg.width, H = cg.height
        guard W > 16, H > 16 else { return nil }
        let k = max(1.0, Double(max(W, H)) / 160)   // sample at ≤ 160 px on the long side
        let w = max(8, Int(Double(W) / k)), h = max(8, Int(Double(H) / k))
        var px = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        // bar line = near-black and flat along its whole length
        func colBar(_ x: Int) -> Bool {
            (0..<h).allSatisfy { px[$0 * w + x] < 30 }
        }
        func rowBar(_ y: Int) -> Bool {
            (0..<w).allSatisfy { px[y * w + $0] < 30 }
        }
        var l = 0; while l < w / 3 && colBar(l) { l += 1 }
        var rr = 0; while rr < w / 3 && colBar(w - 1 - rr) { rr += 1 }
        var t = 0; while t < h / 3 && rowBar(t) { t += 1 }
        var b = 0; while b < h / 3 && rowBar(h - 1 - b) { b += 1 }
        let minBar = max(2, Int(Double(min(w, h)) * 0.02))
        let sides = l >= minBar && rr >= minBar
        let tops = t >= minBar && b >= minBar
        // exactly one axis, roughly symmetric (a black-field cover with art in the middle trims on both axes → kept)
        if sides && !tops && t == 0 && b == 0 && abs(l - rr) <= max(2, w / 25) {
            return CGRect(x: Double(l) * Double(W) / Double(w), y: 0,
                          width: Double(w - l - rr) * Double(W) / Double(w), height: Double(H))
        }
        if tops && !sides && l == 0 && rr == 0 && abs(t - b) <= max(2, h / 25) {
            return CGRect(x: 0, y: Double(t) * Double(H) / Double(h),
                          width: Double(W), height: Double(h - t - b) * Double(H) / Double(h))
        }
        return nil
    }
}
