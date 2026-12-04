import Foundation
import Observation

public enum LibraryCategory: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case reading
    case planToRead
    case completed

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .reading: return L10n.text("Reading")
        case .planToRead: return L10n.text("Plan to read")
        case .completed: return L10n.text("Finished reading")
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
    case newChapters

    public var id: String { rawValue }

    public init(_ category: LibraryCategory) {
        switch category {
        case .reading: self = .reading
        case .planToRead: self = .planToRead
        case .completed: self = .completed
        }
    }

    public var displayName: String {
        switch self {
        case .all: return L10n.text("All")
        case .reading: return LibraryCategory.reading.displayName
        case .planToRead: return LibraryCategory.planToRead.displayName
        case .completed: return LibraryCategory.completed.displayName
        case .newChapters: return L10n.text("New chapters")
        }
    }

    public func matches(_ entry: LibraryEntry) -> Bool {
        switch self {
        case .all: return true
        case .reading: return entry.category == .reading
        case .planToRead: return entry.category == .planToRead
        case .completed: return entry.category == .completed
        case .newChapters: return entry.newChapterCount > 0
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
        case .recentActivity: return L10n.text("Recent activity")
        case .dateAdded: return L10n.text("Recently added")
        case .title: return L10n.text("Title")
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
    /// Chapter count the user last saw; the difference with `knownChapterCount` is what's new.
    public var seenChapterCount: Int?
    /// The same series on other sources, so the user can switch or migrate without searching again.
    public var linkedSources: [MangaSummary]

    public var newChapterCount: Int {
        guard let knownChapterCount, let seenChapterCount else { return 0 }
        return max(0, knownChapterCount - seenChapterCount)
    }

    /// The main source first, then the linked ones.
    public var group: MangaGroup {
        MangaGroup(members: [manga] + linkedSources)
    }

    public init(
        manga: MangaSummary,
        category: LibraryCategory = .reading,
        addedAt: Date = Date(),
        lastReadAt: Date? = nil,
        knownChapterCount: Int? = nil,
        seenChapterCount: Int? = nil,
        linkedSources: [MangaSummary] = []
    ) {
        self.manga = manga
        self.category = category
        self.addedAt = addedAt
        self.lastReadAt = lastReadAt
        self.knownChapterCount = knownChapterCount
        self.seenChapterCount = seenChapterCount
        self.linkedSources = linkedSources
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        manga = try container.decode(MangaSummary.self, forKey: .manga)
        category = try container.decode(LibraryCategory.self, forKey: .category)
        addedAt = try container.decode(Date.self, forKey: .addedAt)
        lastReadAt = try container.decodeIfPresent(Date.self, forKey: .lastReadAt)
        knownChapterCount = try container.decodeIfPresent(Int.self, forKey: .knownChapterCount)
        seenChapterCount = try container.decodeIfPresent(Int.self, forKey: .seenChapterCount)
        linkedSources = try container.decodeIfPresent([MangaSummary].self, forKey: .linkedSources) ?? []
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
    private var linkedIndexById: [String: Int] = [:]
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

    /// The entry whose main or linked source is `mangaId`.
    public func entry(containing mangaId: String) -> LibraryEntry? {
        guard let idx = indexById[mangaId] ?? linkedIndexById[mangaId], entries.indices.contains(idx) else { return nil }
        return entries[idx]
    }

    public func add(_ manga: MangaSummary, category: LibraryCategory = .reading, linkedSources: [MangaSummary] = []) {
        if let idx = indexById[manga.id] {
            entries[idx].manga = manga
            persistEntries()
            return
        }
        entries.append(LibraryEntry(
            manga: manga,
            category: category,
            addedAt: Date(),
            linkedSources: Self.merging(linkedSources, into: [], excluding: manga)
        ))
        persistEntries()
    }

    /// Adds sources not linked yet; one per source, the main source excluded.
    public func link(_ sources: [MangaSummary], to entryId: String) {
        guard let idx = indexById[entryId] else { return }
        let merged = Self.merging(sources, into: entries[idx].linkedSources, excluding: entries[idx].manga)
        guard merged != entries[idx].linkedSources else { return }
        entries[idx].linkedSources = merged
        persistEntries()
    }

    /// Makes `target` the main source. The old main source stays linked, so migrating back is one click.
    public func migrate(entryId: String, to target: MangaSummary, chapterCount: Int) {
        guard let old = entry(for: entryId), entryId != target.id else { return }
        var migrated = old
        migrated.manga = target
        migrated.linkedSources = Self.merging([old.manga] + old.linkedSources, into: [], excluding: target)
        migrated.knownChapterCount = chapterCount
        migrated.seenChapterCount = chapterCount
        // A separate entry for the target series would duplicate this one.
        var updated = entries.filter { $0.id != target.id }
        if let idx = updated.firstIndex(where: { $0.id == entryId }) {
            updated[idx] = migrated
        }
        entries = updated
        persistEntries()
    }

    private static func merging(_ sources: [MangaSummary], into linked: [MangaSummary], excluding main: MangaSummary) -> [MangaSummary] {
        var result = linked
        for source in sources where source.sourceKey != main.sourceKey && !result.contains(where: { $0.sourceKey == source.sourceKey }) {
            result.append(source)
        }
        return result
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

    public func updateMetadata(for manga: MangaSummary, chapterCount: Int? = nil, markSeen: Bool = false) {
        guard let idx = indexById[manga.id] else { return }
        entries[idx].manga = manga
        if let chapterCount {
            entries[idx].knownChapterCount = chapterCount
            if markSeen || entries[idx].seenChapterCount == nil {
                entries[idx].seenChapterCount = chapterCount
            }
        }
        persistEntries()
    }

    public func markChaptersSeen(for mangaId: String) {
        guard let idx = indexById[mangaId], entries[idx].newChapterCount > 0 else { return }
        entries[idx].seenChapterCount = entries[idx].knownChapterCount
        persistEntries()
    }

    public func count(in category: LibraryCategory) -> Int {
        entries.reduce(0) { $0 + ($1.category == category ? 1 : 0) }
    }

    /// Saved series with chapters the user hasn't seen yet.
    public var newChapterEntryCount: Int {
        entries.reduce(0) { $0 + (LibraryFilter.newChapters.matches($1) ? 1 : 0) }
    }

    public func markReadActivity(for mangaId: String) {
        guard let idx = indexById[mangaId] else { return }
        entries[idx].lastReadAt = Date()
        if entries[idx].category == .planToRead {
            entries[idx].category = .reading
        }
        persistEntries()
    }

    public func filteredEntries(filter: LibraryFilter, query: String, keeping keptId: String? = nil) -> [LibraryEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let filtered = entries.filter { entry in
            // Opening a series marks it seen; it stays listed under the inspector until it is closed.
            guard filter.matches(entry) || (filter == .newChapters && entry.id == keptId) else { return false }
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
        var linked: [String: Int] = [:]
        map.reserveCapacity(entries.count)
        for (idx, item) in entries.enumerated() {
            map[item.id] = idx
            for source in item.linkedSources {
                linked[source.id] = idx
            }
        }
        indexById = map
        linkedIndexById = linked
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

public enum SourceMigrationError: Error, Equatable, LocalizedError {
    /// The source didn't answer or its script failed.
    case chaptersUnavailable(sourceName: String)
    /// The source answered with an empty chapter list.
    case noChapters(sourceName: String)

    public var errorDescription: String? {
        switch self {
        case .chaptersUnavailable(let sourceName):
            return L10n.text("Couldn't load the chapters of \(sourceName).")
        case .noChapters(let sourceName):
            return L10n.text("\(sourceName) has no chapters for this series.")
        }
    }
}
