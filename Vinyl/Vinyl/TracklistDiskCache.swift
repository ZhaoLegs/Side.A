import Foundation
import CryptoKit
import MusicKit

struct TracklistCacheDescriptor: Codable, Equatable, Sendable {
    var albumID: String
    var title: String
    var artist: String
    var releaseDate: Date?
    var trackCount: Int
    var language: String
}

/// Disposable catalog metadata, never audio. Keep disk IO and Song coding off the UI actor.
actor TracklistDiskCache {
    static let shared = TracklistDiskCache()
    private struct Record: Codable {
        let schema: Int
        let descriptor: TracklistCacheDescriptor
        let savedAt: Date
        let songs: [Song]
    }
    private let directory: URL
    private let limit: Int
    private let byteLimit: Int
    private let entryByteLimit: Int
    private var generation = 0
    private static let lifetime: TimeInterval = 86_400

    init(directory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("vinyl-tracklists-v1", isDirectory: true),
         limit: Int = 64, byteLimit: Int = 32 * 1024 * 1024, entryByteLimit: Int = 2 * 1024 * 1024) {
        self.directory = directory
        self.limit = limit
        self.byteLimit = byteLimit
        self.entryByteLimit = entryByteLimit
    }

    nonisolated static func filename(for descriptor: TracklistCacheDescriptor) -> String {
        let key = "\(descriptor.albumID)|\(descriptor.language)"
        return SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
    }

    func load(for descriptor: TracklistCacheDescriptor, generation: Int, now: Date = Date()) -> [Song]? {
        guard generation == self.generation else { return nil }
        let file = directory.appendingPathComponent(Self.filename(for: descriptor))
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= entryByteLimit, let data = try? Data(contentsOf: file),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.schema == 1, record.descriptor == descriptor,
              now >= record.savedAt, now.timeIntervalSince(record.savedAt) < Self.lifetime,
              descriptor.trackCount > 0, record.songs.count >= descriptor.trackCount else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        // LRU access time is separate from the immutable metadata expiry.
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
        return record.songs
    }

    func save(_ songs: [Song], for descriptor: TracklistCacheDescriptor, generation: Int, now: Date = Date()) {
        guard generation == self.generation, descriptor.trackCount > 0,
              songs.count >= descriptor.trackCount,
              let data = try? JSONEncoder().encode(Record(schema: 1, descriptor: descriptor, savedAt: now, songs: songs)),
              data.count <= entryByteLimit, data.count <= byteLimit else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent(Self.filename(for: descriptor))
            try data.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
            prune(now: now)
        } catch {
            // A cache failure must never delay or prevent MusicKit playback.
        }
    }

    func reset(to generation: Int) {
        self.generation = generation
        try? FileManager.default.removeItem(at: directory)
    }

    private func prune(now: Date) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        var entries: [(url: URL, size: Int, accessed: Date)] = []
        for file in files where file.pathExtension == "json" {
            guard let values = try? file.resourceValues(forKeys: keys),
                  let size = values.fileSize, size <= entryByteLimit,
                  let data = try? Data(contentsOf: file),
                  let record = try? JSONDecoder().decode(Record.self, from: data),
                  record.schema == 1, now >= record.savedAt,
                  now.timeIntervalSince(record.savedAt) < Self.lifetime else {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            entries.append((file, size, values.contentModificationDate ?? .distantPast))
        }
        entries.sort { $0.accessed < $1.accessed }
        var bytes = entries.reduce(0) { $0 + $1.size }
        while entries.count > limit || bytes > byteLimit {
            let old = entries.removeFirst()
            bytes -= old.size
            try? FileManager.default.removeItem(at: old.url)
        }
    }
}
