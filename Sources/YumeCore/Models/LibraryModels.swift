import Foundation
import Observation

public enum LibraryCategory: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case reading
    case planToRead
    case completed

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .reading: return "In lettura"
        case .planToRead: return "Da leggere"
        case .completed: return "Completati"
        }
    }

    public var systemImage: String {
        switch self {
        case .reading: return "book"
        case .planToRead: return "clock"
        case .completed: return "checkmark.circle"
        }
    }
}

public enum LibraryFilter: String, Hashable, Identifiable, CaseIterable, Sendable {
    case all
    case reading
    case planToRead
    case completed

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: return "Tutti"
        case .reading: return "In lettura"
        case .planToRead: return "Da leggere"
        case .completed: return "Completati"
        }
    }

    public func matches(_ category: LibraryCategory) -> Bool {
        switch self {
        case .all: return true
        case .reading: return category == .reading
        case .planToRead: return category == .planToRead
        case .completed: return category == .completed
        }
    }
}

public enum LibrarySortOrder: String, Codable, CaseIterable, Identifiable, Sendable {
    case recentActivity
    case dateAdded
    case title

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .recentActivity: return "Attività recente"
        case .dateAdded: return "Aggiunti di recente"
        case .title: return "Titolo"
        }
    }
}

public struct LibraryEntry: Identifiable, Codable, Hashable, Sendable {
    public var id: String { manga.id }
    public var manga: MangaSummary
    public var category: LibraryCategory
    public var addedAt: Date
    public var lastReadAt: Date?
    public var knownChapterCount: Int?

    public init(
        manga: MangaSummary,
        category: LibraryCategory = .reading,
        addedAt: Date = Date(),
        lastReadAt: Date? = nil,
        knownChapterCount: Int? = nil
    ) {
        self.manga = manga
        self.category = category
        self.addedAt = addedAt
        self.lastReadAt = lastReadAt
        self.knownChapterCount = knownChapterCount
    }
}

@MainActor
@Observable
public final class LibraryStore {
    public private(set) var entries: [LibraryEntry] = [] {
        didSet { rebuildIndex() }
    }

    public var sortOrder: LibrarySortOrder {
        didSet { saveSortOrder() }
    }

    private let storageFile: URL
    private let userDefaults: UserDefaults
    private let ioQueue = DispatchQueue(label: "dev.yume.library.io", qos: .utility)
    private var indexById: [String: Int] = [:]
    private static let sortOrderKey = "yume.librarySortOrder"

    public init(baseDirectory: URL? = nil, userDefaults: UserDefaults = .standard) {
        let dir: URL
        if let baseDirectory {
            dir = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            dir = appSupport.appendingPathComponent("Yume", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.storageFile = dir.appendingPathComponent("library.json")
        self.userDefaults = userDefaults

        if let rawSort = userDefaults.string(forKey: Self.sortOrderKey),
           let parsedSort = LibrarySortOrder(rawValue: rawSort) {
            self.sortOrder = parsedSort
        } else {
            self.sortOrder = .recentActivity
        }

        loadEntries()
    }

    public func contains(mangaId: String) -> Bool {
        indexById[mangaId] != nil
    }

    public func entry(for mangaId: String) -> LibraryEntry? {
        guard let idx = indexById[mangaId], entries.indices.contains(idx) else { return nil }
        return entries[idx]
    }

    public func add(_ manga: MangaSummary, category: LibraryCategory = .reading) {
        if let idx = indexById[manga.id] {
            entries[idx].manga = manga
            persistEntries()
            return
        }
        entries.append(LibraryEntry(manga: manga, category: category, addedAt: Date()))
        persistEntries()
    }

    public func remove(mangaId: String) {
        let countBefore = entries.count
        entries.removeAll { $0.id == mangaId }
        if entries.count != countBefore {
            persistEntries()
        }
    }

    @discardableResult
    public func toggle(_ manga: MangaSummary, defaultCategory: LibraryCategory = .reading) -> Bool {
        if contains(mangaId: manga.id) {
            remove(mangaId: manga.id)
            return false
        } else {
            add(manga, category: defaultCategory)
            return true
        }
    }

    public func setCategory(_ category: LibraryCategory, for mangaId: String) {
        guard let idx = indexById[mangaId] else { return }
        guard entries[idx].category != category else { return }
        entries[idx].category = category
        persistEntries()
    }

    public func updateMetadata(for manga: MangaSummary, chapterCount: Int? = nil) {
        guard let idx = indexById[manga.id] else { return }
        entries[idx].manga = manga
        if let chapterCount {
            entries[idx].knownChapterCount = chapterCount
        }
        persistEntries()
    }

    public func markReadActivity(for mangaId: String) {
        guard let idx = indexById[mangaId] else { return }
        entries[idx].lastReadAt = Date()
        if entries[idx].category == .planToRead {
            entries[idx].category = .reading
        }
        persistEntries()
    }

    public func filteredEntries(filter: LibraryFilter, query: String) -> [LibraryEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let filtered = entries.filter { entry in
            guard filter.matches(entry.category) else { return false }
            if !q.isEmpty {
                let m = entry.manga
                return m.name.lowercased().contains(q)
                    || m.sourceName.lowercased().contains(q)
                    || (m.author?.lowercased().contains(q) ?? false)
            }
            return true
        }

        return filtered.sorted { lhs, rhs in
            switch sortOrder {
            case .recentActivity:
                let lhsAct = max(lhs.lastReadAt ?? lhs.addedAt, lhs.addedAt)
                let rhsAct = max(rhs.lastReadAt ?? rhs.addedAt, rhs.addedAt)
                if lhsAct != rhsAct {
                    return lhsAct > rhsAct
                }
                if lhs.addedAt != rhs.addedAt {
                    return lhs.addedAt > rhs.addedAt
                }
                return lhs.manga.name.localizedCaseInsensitiveCompare(rhs.manga.name) == .orderedAscending

            case .dateAdded:
                if lhs.addedAt != rhs.addedAt {
                    return lhs.addedAt > rhs.addedAt
                }
                return lhs.manga.name.localizedCaseInsensitiveCompare(rhs.manga.name) == .orderedAscending

            case .title:
                return lhs.manga.name.localizedCaseInsensitiveCompare(rhs.manga.name) == .orderedAscending
            }
        }
    }

    public func resumeEntries(readingProgress: ReadingProgressStore, limit: Int = 3) -> [LibraryEntry] {
        let candidates: [(entry: LibraryEntry, activity: Date)] = entries.compactMap { entry in
            guard entry.category != .completed else { return nil }
            let progressDate = readingProgress.latestProgress(forSeriesKey: entry.id)?.updatedAt
            let readDate = entry.lastReadAt
            guard progressDate != nil || readDate != nil else { return nil }
            let latest = max(readDate ?? .distantPast, progressDate ?? .distantPast)
            return (entry, latest)
        }

        return candidates
            .sorted { lhs, rhs in
                if lhs.activity != rhs.activity {
                    return lhs.activity > rhs.activity
                }
                return lhs.entry.manga.name.localizedCaseInsensitiveCompare(rhs.entry.manga.name) == .orderedAscending
            }
            .prefix(max(0, limit))
            .map(\.entry)
    }

    public func flushSync() {
        let snapshot = entries
        let target = storageFile
        ioQueue.sync {
            Self.writeEntries(snapshot, to: target)
        }
    }

    private func rebuildIndex() {
        var map: [String: Int] = [:]
        map.reserveCapacity(entries.count)
        for (idx, item) in entries.enumerated() {
            map[item.id] = idx
        }
        indexById = map
    }

    private func loadEntries() {
        guard let data = try? Data(contentsOf: storageFile) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([LibraryEntry].self, from: data) {
            entries = decoded
            rebuildIndex()
        }
    }

    private func persistEntries() {
        let snapshot = entries
        let target = storageFile
        ioQueue.async {
            Self.writeEntries(snapshot, to: target)
        }
    }

    nonisolated private static func writeEntries(_ snapshot: [LibraryEntry], to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(snapshot) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func saveSortOrder() {
        userDefaults.set(sortOrder.rawValue, forKey: Self.sortOrderKey)
    }
}
