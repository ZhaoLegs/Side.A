import Foundation
import CoreGraphics

enum ArtistPileDeepLink {
    static let scheme = "sidea"
    static let host = "album"

    static func url(forAlbumID id: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.queryItems = [URLQueryItem(name: "id", value: id)]
        return components.url ?? URL(string: "\(scheme)://\(host)?id=\(id)")!
    }

    static func albumID(from url: URL) -> String? {
        guard url.scheme == scheme else { return nil }
        if url.host == host, let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "id" })?.value, !id.isEmpty {
            return id
        }
        // sidea://album/album-123
        if url.host == host {
            let tail = url.path.split(separator: "/").map(String.init)
            if let id = tail.last, !id.isEmpty { return id }
        }
        return nil
    }
}

struct ArtistPileAlbum: Codable, Equatable, Identifiable {
    var id: String
    var title: String
    var artist: String
    var catalog: Bool
    var artworkFileName: String?
}

struct ArtistPileSnapshot: Codable, Equatable {
    var artist: String
    var albums: [ArtistPileAlbum]
    var frontID: String?
    var layoutNonce: Int
    var updatedAt: Date

    var frontIndex: Int {
        guard !albums.isEmpty else { return 0 }
        if let frontID, let i = albums.firstIndex(where: { $0.id == frontID }) { return i }
        return 0
    }

    var front: ArtistPileAlbum? {
        let i = frontIndex
        return albums.indices.contains(i) ? albums[i] : nil
    }

    static let empty = ArtistPileSnapshot(artist: "", albums: [], frontID: nil, layoutNonce: 0, updatedAt: .distantPast)

    static let preview = ArtistPileSnapshot(
        artist: "示例歌手",
        albums: (0..<12).map { i in
            ArtistPileAlbum(id: "preview-\(i)", title: "专辑 \(i + 1)", artist: "示例歌手", catalog: true, artworkFileName: nil)
        },
        frontID: "preview-0",
        layoutNonce: 1,
        updatedAt: Date()
    )
}

enum ArtistPileGridFormat {
    case medium, large

    var columns: Int { 3 }
    var rows: Int { self == .large ? 3 : 1 }
    var capacity: Int { columns * rows }
}

/// Medium fills three equal edge-to-edge columns; large keeps its flush square grid.
struct ArtistPileGridLayout {
    let format: ArtistPileGridFormat
    let side: CGFloat
    private let size: CGSize

    init(size: CGSize, format: ArtistPileGridFormat) {
        self.format = format
        self.size = size
        side = format == .medium
            ? max(0, size.width / 3)
            : max(0, min(size.width / CGFloat(format.columns), size.height / CGFloat(format.rows)))
    }

    func frame(for slot: Int) -> CGRect {
        if format == .medium {
            return CGRect(x: CGFloat(slot) * side, y: 0,
                          width: side, height: max(0, size.height))
        }
        return CGRect(x: CGFloat(slot % format.columns) * side,
               y: CGFloat(slot / format.columns) * side,
               width: side, height: side)
    }
}

struct ArtistPileTile: Identifiable, Equatable {
    let id: Int
    var albumIndex: Int
    var flipRevision: Int
}

struct ArtistPileFlipFrame {
    let date: Date
    let tiles: [ArtistPileTile]
}

enum ArtistPileFlipTimeline {
    /// WidgetKit schedules these dates; extensions cannot run continuous timers.
    static let interval: TimeInterval = 300

    static func frames(snapshot: ArtistPileSnapshot, format: ArtistPileGridFormat,
                       from date: Date, count: Int) -> [ArtistPileFlipFrame] {
        guard !snapshot.albums.isEmpty else {
            return [ArtistPileFlipFrame(date: date, tiles: [])]
        }
        let order = uniqueAlbumIndices(in: snapshot)
        var tiles = order.prefix(format.capacity).enumerated().map {
            ArtistPileTile(id: $0.offset, albumIndex: $0.element, flipRevision: 0)
        }
        // Stable hashing keeps a system reload in the same interval from reshuffling all covers.
        let identity = ([String(format.capacity), String(snapshot.layoutNonce), snapshot.frontID ?? ""]
                        + snapshot.albums.map(\.id)).joined(separator: "\0")
        let seed = identity.utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        var random = RandomSequence(state: seed)
        let tick = Int(max(0, date.timeIntervalSince(snapshot.updatedAt)) / interval)

        func flip(_ revision: Int) {
            let slot = random.index(upperBound: tiles.count)
            let displayed = Set(tiles.map(\.albumIndex))
            let candidates = order.filter { !displayed.contains($0) }
            if !candidates.isEmpty {
                tiles[slot].albumIndex = candidates[random.index(upperBound: candidates.count)]
            }
            // Even when all available albums are visible, only the selected cover turns.
            tiles[slot].flipRevision = revision
        }

        if tick > 0 {
            for step in 1...tick { flip(step) }
        }
        var result = [ArtistPileFlipFrame(date: date, tiles: tiles)]
        for offset in 1..<max(1, count) {
            let step = tick + offset
            flip(step)
            result.append(ArtistPileFlipFrame(
                date: snapshot.updatedAt.addingTimeInterval(Double(step) * interval), tiles: tiles
            ))
        }
        return result
    }

    private static func uniqueAlbumIndices(in snapshot: ArtistPileSnapshot) -> [Int] {
        let order = [snapshot.frontIndex] + snapshot.albums.indices.filter { $0 != snapshot.frontIndex }
        var seen = Set<String>()
        return order.filter { index in
            let album = snapshot.albums[index]
            var keys = ["id:\(album.id)"]
            let title = normalized(album.title)
            let artist = normalized(album.artist)
            if !title.isEmpty && !artist.isEmpty {
                keys.append("release:\(title)\0\(artist)")
            }
            if let fileName = album.artworkFileName, !fileName.isEmpty {
                keys.append("cover:\(fileName)")
            }
            let duplicate = keys.contains { seen.contains($0) }
            seen.formUnion(keys)
            return !duplicate
        }
    }

    private static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                      locale: Locale(identifier: "en_US_POSIX"))
            .filter { !$0.isWhitespace }
    }

    private struct RandomSequence {
        var state: UInt64

        mutating func index(upperBound: Int) -> Int {
            state &+= 0x9e3779b97f4a7c15
            var value = state
            value = (value ^ (value >> 30)) &* 0xbf58476d1ce4e5b9
            value = (value ^ (value >> 27)) &* 0x94d049bb133111eb
            return Int((value ^ (value >> 31)) % UInt64(upperBound))
        }
    }
}

enum ArtistPileStore {
    static let appGroupID = "group.com.zhaolegs.Vinyl"
    static let snapshotName = "artist-pile.json"
    static let coversDirectoryName = "ArtistPileCovers"
    /// Tests can point the store at a temporary folder instead of the App Group container.
    static var containerOverride: URL?

    static func containerURL() -> URL? {
        if let containerOverride { return containerOverride }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
    }

    static func snapshotURL() -> URL? {
        containerURL()?.appendingPathComponent(snapshotName)
    }

    static func coversURL() -> URL? {
        containerURL()?.appendingPathComponent(coversDirectoryName, isDirectory: true)
    }

    static func coverURL(fileName: String) -> URL? {
        coversURL()?.appendingPathComponent(fileName)
    }

    static func load() -> ArtistPileSnapshot? {
        guard let url = snapshotURL(), let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ArtistPileSnapshot.self, from: data)
    }

    @discardableResult
    static func save(_ snapshot: ArtistPileSnapshot) -> Bool {
        guard let url = snapshotURL() else { return false }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            let data = try encoder.encode(snapshot)
            try data.write(to: url, options: .atomic)
            return true
        } catch { return false }
    }

    static func clear() -> Bool {
        guard let snapshot = snapshotURL(), let covers = coversURL() else { return false }
        var removed = false
        for url in [snapshot, covers] {
            do {
                try FileManager.default.removeItem(at: url)
                removed = true
            } catch { continue }
        }
        return removed
    }

    static func pruneCovers(keeping fileNames: Set<String>) {
        guard let directory = coversURL(),
              let files = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil) else { return }
        for file in files where file.pathExtension == "jpg" && !fileNames.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Advances the visible front case. Returns nil when the App Group container is unavailable.
    @discardableResult
    static func cycle(by step: Int) -> ArtistPileSnapshot? {
        guard containerURL() != nil else { return nil }
        var snapshot = load() ?? .empty
        guard !snapshot.albums.isEmpty else {
            save(snapshot)
            return snapshot
        }
        let count = snapshot.albums.count
        let next = (snapshot.frontIndex + step % count + count) % count
        snapshot.frontID = snapshot.albums[next].id
        snapshot.updatedAt = Date()
        save(snapshot)
        return snapshot
    }
}
