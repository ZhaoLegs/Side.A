import Foundation
import MusicKit

/// Only metadata is persisted. MusicKit continues to own audio delivery and DRM.
struct PlaybackMemoryContext: Codable, Sendable {
    enum Source: Codable, Sendable {
        case album(Album, catalog: Bool)
        case playlist(Playlist)
        case songs
    }
    static let maximumSongs = 200
    let id: UUID
    let songs: [Song]
    let source: Source
    let fromCatalog: Bool
    let favorites: Bool
    let complete: Bool

    init(songs: [Song], collection: MusicCollection?, fromCatalog: Bool, favorites: Bool, complete: Bool) {
        id = UUID()
        self.songs = songs
        self.fromCatalog = fromCatalog
        self.favorites = favorites
        self.complete = complete
        switch collection {
        case .album(let album, let catalog): source = .album(album, catalog: catalog)
        case .playlist(let playlist): source = .playlist(playlist)
        default: source = .songs
        }
    }

    var collection: MusicCollection {
        switch source {
        case .album(let album, let catalog): return .album(album, catalog: catalog)
        case .playlist(let playlist): return .playlist(playlist)
        case .songs: return .librarySongs(songs)
        }
    }
}

struct PlaybackMemoryCheckpoint: Codable, Sendable {
    var version: Int = 1
    var contextID: UUID
    var songID: String
    var position: Double
    var duration: Double
    var playMode: Int
    var savedAt: Date
}

struct PlaybackBookmark: Codable, Sendable {
    let context: PlaybackMemoryContext
    let checkpoint: PlaybackMemoryCheckpoint
    var song: Song? { context.songs.first { $0.id.rawValue == checkpoint.songID } }
    var isValid: Bool {
        checkpoint.version == 1 && checkpoint.contextID == context.id &&
        !context.songs.isEmpty && context.songs.count <= PlaybackMemoryContext.maximumSongs &&
        song != nil && checkpoint.position.isFinite && checkpoint.position >= 0 &&
        checkpoint.duration.isFinite && checkpoint.duration > 0 &&
        checkpoint.position <= checkpoint.duration + 1 && (0...2).contains(checkpoint.playMode) &&
        checkpoint.savedAt.timeIntervalSince1970.isFinite
    }
    var resumePosition: Double {
        checkpoint.position >= checkpoint.duration - 1 ? 0 : checkpoint.position
    }
    var hasNextSong: Bool {
        guard let index = context.songs.firstIndex(where: { $0.id.rawValue == checkpoint.songID }) else { return false }
        return !context.complete || index + 1 < context.songs.count
    }
}

/// Displayed metadata, queue preparation and unconfirmed seeks do not prove listening.
struct PlaybackMemoryGate {
    private var songID: String?
    private var position = 0.0
    private var playing = false
    private var verified = false
    private var savedAt: Double?

    mutating func shouldSave(songID: String, position: Double, playing: Bool,
                             now: Double, force: Bool = false) -> Bool {
        guard position.isFinite, position >= 0, now.isFinite else { return false }
        if self.songID != songID {
            self.songID = songID
            self.position = position
            self.playing = playing
            verified = false
            savedAt = nil
            return false
        }
        let paused = self.playing && !playing
        if playing && self.playing && position > self.position + 0.05 { verified = true }
        self.position = position
        self.playing = playing
        guard verified, force || paused || savedAt == nil || now - (savedAt ?? now) >= 10 else { return false }
        savedAt = now
        return true
    }
}

/// Large queue metadata is encoded once per context; frequent checkpoints are tiny.
/// Actor ordering plus revisions reject saves dispatched before a clear/newer save.
actor PlaybackMemoryDisk {
    static let shared = PlaybackMemoryDisk()
    private let directory: URL
    private let maximumBytes = 4 * 1_024 * 1_024
    private let maximumProgressBytes = 4_096
    private var revision = -1
    private var writtenContext: UUID?

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory,
            in: .userDomainMask)[0].appendingPathComponent("PlaybackMemory", isDirectory: true)
    }

    func load() -> PlaybackBookmark? {
        let progress = read(PlaybackMemoryCheckpoint.self, named: "progress.json", limit: maximumProgressBytes)
        if let base = read(PlaybackBookmark.self, named: "bookmark.json",
                           limit: maximumBytes + maximumProgressBytes), base.isValid {
            if let progress {
                let updated = PlaybackBookmark(context: base.context, checkpoint: progress)
                if updated.isValid, progress.savedAt >= base.checkpoint.savedAt { return updated }
            }
            return base
        }
        // Older builds kept the two halves in separate files.
        guard let context = read(PlaybackMemoryContext.self, named: "queue.json", limit: maximumBytes),
              let progress else { return nil }
        let legacy = PlaybackBookmark(context: context, checkpoint: progress)
        return legacy.isValid ? legacy : nil
    }

    private func read<Value: Decodable>(_ type: Value.Type, named name: String, limit: Int) -> Value? {
        let url = directory.appendingPathComponent(name)
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= limit,
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    func save(_ bookmark: PlaybackBookmark, revision: Int) {
        guard revision > self.revision, bookmark.isValid else { return }
        self.revision = revision
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var excluded = URLResourceValues()
            excluded.isExcludedFromBackup = true
            var url = directory
            try url.setResourceValues(excluded)
            if writtenContext != bookmark.context.id {
                // Commit a complete replacement in one rename. An old or missing
                // progress file cannot invalidate this context's first checkpoint.
                let data = try JSONEncoder().encode(bookmark)
                guard data.count <= maximumBytes + maximumProgressBytes else { return }
                try data.write(to: directory.appendingPathComponent("bookmark.json"), options: .atomic)
                writtenContext = bookmark.context.id
                try? FileManager.default.removeItem(at: directory.appendingPathComponent("queue.json"))
            } else {
                let progress = try JSONEncoder().encode(bookmark.checkpoint)
                try progress.write(to: directory.appendingPathComponent("progress.json"), options: .atomic)
            }
        } catch {
            // Persistence is best effort; it must never block or fail playback.
        }
    }

    func clear(revision: Int) {
        guard revision > self.revision else { return }
        self.revision = revision
        writtenContext = nil
        try? FileManager.default.removeItem(at: directory)
    }
}

/// Explicit local diagnostics only: no song IDs, titles or accounts are printed or uploaded.
/// MusicKit's playing/progress signals are measured separately from API acceptance.
@MainActor enum PlaybackPerformance {
    struct Trace {
        let id = UUID()
        let startedAt: Double
    }
    private struct Observation {
        let trace: Trace
        let songID: String
        var firstPosition: Double?
    }
    private static let enabled = ProcessInfo.processInfo.arguments.contains("--log-playback-performance")
    private static var observation: Observation?

    static func begin(songID: String, tappedAt: Double?) -> Trace? {
        guard enabled else { return nil }
        let trace = Trace(startedAt: tappedAt ?? ProcessInfo.processInfo.systemUptime)
        observation = Observation(trace: trace, songID: songID)
        mark(trace, stage: tappedAt == nil ? "request" : "tapToRequest")
        mark(trace, stage: "metadataReady")
        return trace
    }

    static func mark(_ trace: Trace?, stage: String) {
        guard enabled, let trace else { return }
        let milliseconds = Int(max(0, ProcessInfo.processInfo.systemUptime - trace.startedAt) * 1_000)
        print("[playback-performance] request=\(trace.id) stage=\(stage) elapsed_ms=\(milliseconds)")
    }

    static func observe(songID: String?, position: Double, playing: Bool) {
        guard enabled, var pending = observation else { return }
        guard ProcessInfo.processInfo.systemUptime - pending.trace.startedAt < 30 else {
            observation = nil
            return
        }
        guard songID == pending.songID, playing, position.isFinite else { return }
        if let first = pending.firstPosition {
            if position > first + 0.05 {
                mark(pending.trace, stage: "timeAdvancing")
                observation = nil
            }
        } else {
            mark(pending.trace, stage: "playing")
            pending.firstPosition = position
            observation = pending
        }
    }
}
