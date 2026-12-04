import Foundation
import Observation

public enum ReaderLayoutMode: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case single
    case spread
    case webtoon

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .single: return L10n.text("Single page")
        case .spread: return L10n.text("Two pages")
        case .webtoon: return L10n.text("Continuous")
        }
    }

    public var systemImage: String {
        switch self {
        case .single: return "doc"
        case .spread: return "book.pages"
        case .webtoon: return "arrow.up.and.down.text.horizontal"
        }
    }
}

public enum ReadingDirection: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case rtl
    case ltr

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .rtl: return L10n.text("Right to left")
        case .ltr: return L10n.text("Left to right")
        }
    }

    public var shortLabel: String {
        switch self {
        case .rtl: return L10n.text("RTL")
        case .ltr: return L10n.text("LTR")
        }
    }
}

public enum ReaderFitMode: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case height
    case width

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .height: return L10n.text("Height")
        case .width: return L10n.text("Width")
        }
    }
}

public enum ReaderBackdrop: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case black
    case graphite

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .black: return L10n.text("Black")
        case .graphite: return L10n.text("Graphite")
        }
    }
}

public enum ReaderPaperTone: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case standard
    case warm

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .standard: return L10n.text("White")
        case .warm: return L10n.text("Warm")
        }
    }
}

public struct ReaderPreferences: Codable, Equatable, Sendable {
    public var layoutMode: ReaderLayoutMode
    public var direction: ReadingDirection
    public var fitMode: ReaderFitMode
    public var backdrop: ReaderBackdrop
    public var paperTone: ReaderPaperTone
    public var singleFirstPageInSpread: Bool

    public init(
        layoutMode: ReaderLayoutMode = .single,
        direction: ReadingDirection = .rtl,
        fitMode: ReaderFitMode = .height,
        backdrop: ReaderBackdrop = .black,
        paperTone: ReaderPaperTone = .standard,
        singleFirstPageInSpread: Bool = true
    ) {
        self.layoutMode = layoutMode
        self.direction = direction
        self.fitMode = fitMode
        self.backdrop = backdrop
        self.paperTone = paperTone
        self.singleFirstPageInSpread = singleFirstPageInSpread
    }
}

public struct ReaderChapterEntry: Identifiable, Hashable, Sendable {
    public var id: String { "\(sourceKey)::\(chapterUrl)" }
    public let sourceKey: String
    public let sourceName: String
    public let chapterName: String
    public let chapterUrl: String
    public let chapterNumber: Double?
    public let dateLabel: String?
    public let scanlator: String?
    public let localRecord: LocalDownloadRecord?

    public init(
        sourceKey: String,
        sourceName: String,
        chapterName: String,
        chapterUrl: String,
        chapterNumber: Double? = nil,
        dateLabel: String? = nil,
        scanlator: String? = nil,
        localRecord: LocalDownloadRecord? = nil
    ) {
        self.sourceKey = sourceKey
        self.sourceName = sourceName
        self.chapterName = chapterName
        self.chapterUrl = chapterUrl
        self.chapterNumber = chapterNumber ?? ChapterInfo.parseChapterNumber(from: chapterName)
        self.dateLabel = dateLabel
        self.scanlator = scanlator
        self.localRecord = localRecord
    }
}

public enum ReaderChapterOrdering {
    /// Normalizes chapters into ascending story order (oldest -> newest) so `activeIndex + 1`
    /// always points to the next chapter and `activeIndex - 1` points to the previous chapter.
    public static func normalizeReadingOrder(_ entries: [ReaderChapterEntry]) -> [ReaderChapterEntry] {
        guard entries.count > 1 else { return entries }

        let numbered = entries.compactMap { entry -> Double? in entry.chapterNumber }
        if let firstNum = numbered.first, let lastNum = numbered.last {
            if firstNum > lastNum {
                return Array(entries.reversed())
            }
            if firstNum < lastNum {
                return entries
            }
        }

        // Fallback: inspect the first pair of distinct chapter numbers.
        var previous: Double?
        for num in numbered {
            if let prev = previous, prev != num {
                return prev > num ? Array(entries.reversed()) : entries
            }
            previous = num
        }

        return entries
    }

    public static func sortLocalRecordsForReading(_ records: [LocalDownloadRecord]) -> [LocalDownloadRecord] {
        records.sorted { lhs, rhs in
            let lNum = ChapterInfo.parseChapterNumber(from: lhs.chapterName)
            let rNum = ChapterInfo.parseChapterNumber(from: rhs.chapterName)
            switch (lNum, rNum) {
            case let (l?, r?) where l != r:
                return l < r
            default:
                return lhs.chapterName.localizedStandardCompare(rhs.chapterName) == .orderedAscending
            }
        }
    }
}

/// One-shot request to open a chapter on a page; never persisted.
public struct ReaderPageTarget: Hashable, Sendable {
    public let chapterId: String
    public let pageIndex: Int

    public init(chapterId: String, pageIndex: Int) {
        self.chapterId = chapterId
        self.pageIndex = pageIndex
    }
}

/// Target wins over everything for its own chapter, completed ones included.
public enum ReaderStartPage {
    public struct Resolution: Equatable, Sendable {
        public let pageIndex: Int
        public let targetApplied: Bool
        public let targetWasClamped: Bool
    }

    public static func resolve(
        pageCount: Int,
        chapterId: String,
        startAtEnd: Bool,
        target: ReaderPageTarget?,
        saved: ChapterReadingProgress?
    ) -> Resolution {
        let last = max(0, pageCount - 1)
        if let target, target.chapterId == chapterId, pageCount > 0 {
            let page = min(max(0, target.pageIndex), last)
            return Resolution(pageIndex: page, targetApplied: true, targetWasClamped: page != target.pageIndex)
        }
        if startAtEnd {
            return Resolution(pageIndex: last, targetApplied: false, targetWasClamped: false)
        }
        if let saved, !saved.isCompleted, saved.lastPageIndex < pageCount {
            return Resolution(pageIndex: max(0, saved.lastPageIndex), targetApplied: false, targetWasClamped: false)
        }
        return Resolution(pageIndex: 0, targetApplied: false, targetWasClamped: false)
    }
}

public struct ReaderSession: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let seriesTitle: String
    public let seriesKey: String
    public let manga: MangaSummary?
    public let chapters: [ReaderChapterEntry]
    public var activeChapterIndex: Int
    /// Consumed once by the reader.
    public var initialTarget: ReaderPageTarget?

    public init(
        id: UUID = UUID(),
        seriesTitle: String,
        seriesKey: String,
        manga: MangaSummary? = nil,
        chapters: [ReaderChapterEntry],
        activeChapterIndex: Int,
        initialTarget: ReaderPageTarget? = nil
    ) {
        self.id = id
        self.seriesTitle = seriesTitle
        self.seriesKey = seriesKey
        self.manga = manga
        self.chapters = chapters
        self.activeChapterIndex = chapters.isEmpty ? 0 : min(max(0, activeChapterIndex), chapters.count - 1)
        self.initialTarget = initialTarget
    }

    public var activeChapter: ReaderChapterEntry? {
        guard chapters.indices.contains(activeChapterIndex) else { return nil }
        return chapters[activeChapterIndex]
    }
}

public struct ChapterReadingProgress: Codable, Hashable, Sendable {
    public let chapterId: String
    public let seriesKey: String
    public let chapterName: String
    public var lastPageIndex: Int
    public var totalPages: Int
    public var isCompleted: Bool
    public var bookmarkedPages: [Int]
    public var updatedAt: Date

    public init(
        chapterId: String,
        seriesKey: String,
        chapterName: String,
        lastPageIndex: Int,
        totalPages: Int,
        isCompleted: Bool,
        bookmarkedPages: [Int] = [],
        updatedAt: Date = Date()
    ) {
        self.chapterId = chapterId
        self.seriesKey = seriesKey
        self.chapterName = chapterName
        self.lastPageIndex = lastPageIndex
        self.totalPages = totalPages
        self.isCompleted = isCompleted
        self.bookmarkedPages = bookmarkedPages
        self.updatedAt = updatedAt
    }
}

public struct SeriesBookmark: Identifiable, Hashable, Sendable {
    public let chapterId: String
    public let chapterName: String      // from the record: the chapter may no longer be listed
    public let pageIndex: Int           // 0-based
    public let totalPages: Int          // 0 when unknown
    public let isChapterListed: Bool
    public var id: String { "\(chapterId)#\(pageIndex)" }
}

@MainActor
@Observable
public final class ReadingProgressStore {
    public private(set) var progressByChapterId: [String: ChapterReadingProgress] = [:]

    public var preferences: ReaderPreferences {
        didSet { savePreferences() }
    }

    private let storageFile: URL
    private let userDefaults: UserDefaults
    private let ioQueue = DispatchQueue(label: "dev.yume.readingprogress.io", qos: .utility)
    private var persistTask: Task<Void, Never>?
    private static let preferencesKey = "yume.readerPreferences"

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
        self.storageFile = dir.appendingPathComponent("reading_progress.json")
        self.userDefaults = userDefaults

        if let prefData = userDefaults.data(forKey: Self.preferencesKey),
           let decoded = try? JSONDecoder().decode(ReaderPreferences.self, from: prefData) {
            self.preferences = decoded
        } else {
            self.preferences = ReaderPreferences()
        }

        loadProgress()
    }

    public func progress(for chapterId: String) -> ChapterReadingProgress? {
        progressByChapterId[chapterId]
    }

    public func saveProgress(
        chapterId: String,
        seriesKey: String,
        chapterName: String,
        pageIndex: Int,
        totalPages: Int
    ) {
        let clampedPage = min(max(0, pageIndex), max(1, totalPages) - 1)
        let existing = progressByChapterId[chapterId]
        let reachedEnd = totalPages > 0 && clampedPage >= totalPages - 1
        let updated = ChapterReadingProgress(
            chapterId: chapterId,
            seriesKey: seriesKey,
            chapterName: chapterName,
            lastPageIndex: clampedPage,
            totalPages: max(totalPages, existing?.totalPages ?? 0),
            isCompleted: (existing?.isCompleted ?? false) || reachedEnd,
            bookmarkedPages: existing?.bookmarkedPages ?? [],
            updatedAt: Date()
        )
        progressByChapterId[chapterId] = updated
        persistProgress()
    }

    @discardableResult
    public func toggleBookmark(
        chapterId: String,
        seriesKey: String,
        chapterName: String,
        pageIndex: Int,
        totalPages: Int
    ) -> Bool {
        let clampedPage = min(max(0, pageIndex), max(1, totalPages) - 1)
        var record = progressByChapterId[chapterId] ?? ChapterReadingProgress(
            chapterId: chapterId,
            seriesKey: seriesKey,
            chapterName: chapterName,
            lastPageIndex: clampedPage,
            totalPages: max(0, totalPages),
            isCompleted: false,
            bookmarkedPages: [],
            updatedAt: Date()
        )

        var bookmarks = Set(record.bookmarkedPages)
        let added: Bool
        if bookmarks.contains(clampedPage) {
            bookmarks.remove(clampedPage)
            added = false
        } else {
            bookmarks.insert(clampedPage)
            added = true
        }
        record.bookmarkedPages = bookmarks.sorted()
        record.totalPages = max(record.totalPages, totalPages)
        record.updatedAt = Date()
        progressByChapterId[chapterId] = record
        persistProgress()
        return added
    }

    /// Marking unread drops the record unless it still holds bookmarks.
    public func setCompleted(
        _ completed: Bool,
        chapterId: String,
        seriesKey: String,
        chapterName: String,
        at date: Date = Date()
    ) {
        var record = progressByChapterId[chapterId] ?? ChapterReadingProgress(
            chapterId: chapterId,
            seriesKey: seriesKey,
            chapterName: chapterName,
            lastPageIndex: 0,
            totalPages: 0,
            isCompleted: false
        )
        if !completed && record.bookmarkedPages.isEmpty {
            progressByChapterId[chapterId] = nil
        } else {
            record.isCompleted = completed
            record.lastPageIndex = completed ? max(0, record.totalPages - 1) : 0
            record.updatedAt = date
            progressByChapterId[chapterId] = record
        }
        persistProgress()
    }

    /// Carries reading state to the same chapter on another source. Bookmarks stay behind:
    /// page numbers differ between scans.
    public func copyProgress(_ record: ChapterReadingProgress, toChapterId chapterId: String, seriesKey: String, chapterName: String) {
        guard progressByChapterId[chapterId] == nil else { return }
        progressByChapterId[chapterId] = ChapterReadingProgress(
            chapterId: chapterId,
            seriesKey: seriesKey,
            chapterName: chapterName,
            lastPageIndex: record.lastPageIndex,
            totalPages: record.totalPages,
            isCompleted: record.isCompleted,
            updatedAt: record.updatedAt
        )
        persistProgress()
    }

    public func isBookmarked(chapterId: String, pageIndex: Int) -> Bool {
        progressByChapterId[chapterId]?.bookmarkedPages.contains(pageIndex) ?? false
    }

    public func bookmarkedPages(for chapterId: String) -> [Int] {
        progressByChapterId[chapterId]?.bookmarkedPages ?? []
    }

    /// `chapterId` is `sourceKey::chapterUrl` for remote and downloaded sessions alike, but `seriesKey` differs
    /// between them, so a record belongs by chapter id or, for chapters no longer listed, by `seriesKeys`.
    public func bookmarks(inChapters listedChapterIds: [String], seriesKeys: Set<String>) -> [SeriesBookmark] {
        let position = Dictionary(
            listedChapterIds.enumerated().map { ($1, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return progressByChapterId.values
            .filter { !$0.bookmarkedPages.isEmpty && (position[$0.chapterId] != nil || seriesKeys.contains($0.seriesKey)) }
            .sorted { lhs, rhs in
                switch (position[lhs.chapterId], position[rhs.chapterId]) {
                case let (l?, r?): return l < r
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil):
                    // chapterId breaks ties: ISO 8601 storage drops sub-seconds after a reload.
                    return lhs.updatedAt != rhs.updatedAt ? lhs.updatedAt > rhs.updatedAt : lhs.chapterId < rhs.chapterId
                }
            }
            .flatMap { record in
                record.bookmarkedPages.sorted().map {
                    SeriesBookmark(
                        chapterId: record.chapterId,
                        chapterName: record.chapterName,
                        pageIndex: $0,
                        totalPages: record.totalPages,
                        isChapterListed: position[record.chapterId] != nil
                    )
                }
            }
    }

    public func latestProgress(forSeriesKey seriesKey: String) -> ChapterReadingProgress? {
        progressByChapterId.values
            .filter { $0.seriesKey == seriesKey }
            .max(by: { $0.updatedAt < $1.updatedAt })
    }

    public func flushSync() {
        persistTask?.cancel()
        persistTask = nil
        let snapshot = progressByChapterId
        let target = storageFile
        ioQueue.sync {
            Self.writeProgress(snapshot, to: target)
        }
    }

    private func loadProgress() {
        guard let data = try? Data(contentsOf: storageFile) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([String: ChapterReadingProgress].self, from: data) {
            progressByChapterId = decoded
        }
    }

    private func persistProgress() {
        persistTask?.cancel()
        persistTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            if Task.isCancelled { return }
            await MainActor.run {
                guard let self else { return }
                let snapshot = self.progressByChapterId
                let target = self.storageFile
                self.ioQueue.async {
                    Self.writeProgress(snapshot, to: target)
                }
            }
        }
    }

    nonisolated private static func writeProgress(_ snapshot: [String: ChapterReadingProgress], to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(snapshot) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func savePreferences() {
        if let data = try? JSONEncoder().encode(preferences) {
            userDefaults.set(data, forKey: Self.preferencesKey)
        }
    }
}
