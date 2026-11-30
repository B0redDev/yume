import CryptoKit
import Foundation

public struct CachedDetailResult: Sendable {
    public let detail: MangaDetail
    public let isStale: Bool

    public init(detail: MangaDetail, isStale: Bool) {
        self.detail = detail
        self.isStale = isStale
    }
}

/// Persistent stale-while-revalidate disk cache for manga details and chapter lists under `~/Library/Caches/Yume/Metadata`.
public actor MetadataDiskCache {
    private struct Envelope: Codable {
        let cachedAt: Date
        let detail: MangaDetail
    }

    private let directory: URL
    private let maxEntries: Int
    private var writeCount: Int = 0

    public init(directory: URL? = nil, maxEntries: Int = 200) {
        self.maxEntries = max(20, maxEntries)
        if let directory {
            self.directory = directory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.directory = caches
                .appendingPathComponent("Yume", isDirectory: true)
                .appendingPathComponent("Metadata", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    public func loadDetail(
        for mangaId: String,
        softTTL: TimeInterval = 15 * 60,
        hardTTL: TimeInterval = 24 * 3600
    ) -> CachedDetailResult? {
        let url = fileURL(for: mangaId)
        guard let data = try? Data(contentsOf: url) else { return nil }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let envelope = try? decoder.decode(Envelope.self, from: data) else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }

        let age = Date().timeIntervalSince(envelope.cachedAt)
        if age > hardTTL {
            try? FileManager.default.removeItem(at: url)
            return nil
        }

        return CachedDetailResult(detail: envelope.detail, isStale: age > softTTL)
    }

    public func saveDetail(_ detail: MangaDetail, for mangaId: String) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let envelope = Envelope(cachedAt: Date(), detail: detail)
        guard let data = try? encoder.encode(envelope) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: fileURL(for: mangaId), options: .atomic)

        writeCount += 1
        if writeCount % 20 == 0 {
            pruneOldEntriesIfNeeded()
        }
    }

    public func clearAll() {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func fileURL(for mangaId: String) -> URL {
        let digest = SHA256.hash(data: Data(mangaId.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(hex).json")
    }

    private func pruneOldEntriesIfNeeded() {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        guard let files = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ), files.count > maxEntries else {
            return
        }

        let sorted = files.sorted { lhs, rhs in
            let lDate = (try? lhs.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
            let rDate = (try? rhs.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
            return lDate < rDate
        }

        let excess = sorted.count - (maxEntries * 8) / 10
        guard excess > 0 else { return }
        for url in sorted.prefix(excess) {
            try? fm.removeItem(at: url)
        }
    }
}
