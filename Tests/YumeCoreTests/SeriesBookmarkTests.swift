import Foundation
import Testing
@testable import YumeCore

@MainActor
struct SeriesBookmarkTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("yume_bookmarks_\(UUID().uuidString)")
    let suiteName = "yume.bookmarks.test.\(UUID().uuidString)"
    let remoteKey = "s::https://s.example/Title"
    let localKey = "s::Title"

    private func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    private func makeProgress() -> ReadingProgressStore {
        ReadingProgressStore(baseDirectory: directory, userDefaults: UserDefaults(suiteName: suiteName)!)
    }

    private func bookmark(_ store: ReadingProgressStore, _ chapterId: String, seriesKey: String, pages: [Int], name: String = "Chapter") {
        for page in pages {
            store.toggleBookmark(chapterId: chapterId, seriesKey: seriesKey, chapterName: name, pageIndex: page, totalPages: 20)
        }
    }

    // MARK: Projection

    @Test func listedChaptersKeepTheDisplayedOrder() {
        defer { cleanUp() }
        let store = makeProgress()
        bookmark(store, "s::c1", seriesKey: remoteKey, pages: [4, 1])
        bookmark(store, "s::c3", seriesKey: remoteKey, pages: [2])

        let rows = store.bookmarks(inChapters: ["s::c3", "s::c2", "s::c1"], seriesKeys: [remoteKey])

        #expect(rows.map(\.id) == ["s::c3#2", "s::c1#1", "s::c1#4"])
        #expect(rows.allSatisfy { $0.isChapterListed })
    }

    @Test func downloadedSessionBookmarksMatchByChapterId() {
        defer { cleanUp() }
        let store = makeProgress()
        bookmark(store, "s::c1", seriesKey: localKey, pages: [3])

        let rows = store.bookmarks(inChapters: ["s::c1"], seriesKeys: [remoteKey])

        #expect(rows.map(\.id) == ["s::c1#3"])
        #expect(rows.first?.isChapterListed == true)
    }

    @Test func unlistedChaptersStayVisibleAfterListedOnes() {
        defer { cleanUp() }
        let store = makeProgress()
        bookmark(store, "s::gone", seriesKey: remoteKey, pages: [1], name: "Gone")
        bookmark(store, "s::gone-local", seriesKey: localKey, pages: [2], name: "Gone local")
        bookmark(store, "s::c1", seriesKey: remoteKey, pages: [0], name: "One")

        let rows = store.bookmarks(inChapters: ["s::c1"], seriesKeys: [remoteKey, localKey])

        #expect(rows.first?.chapterId == "s::c1")
        let unlisted = rows.dropFirst()
        #expect(Set(unlisted.map(\.chapterId)) == ["s::gone", "s::gone-local"])
        #expect(unlisted.allSatisfy { !$0.isChapterListed })
        #expect(Set(unlisted.map(\.chapterName)) == ["Gone", "Gone local"])
    }

    @Test func otherSeriesAndSourcesAreExcluded() {
        defer { cleanUp() }
        let store = makeProgress()
        bookmark(store, "other::c1", seriesKey: "other::https://other.example/Title", pages: [1])
        bookmark(store, "s::zzz", seriesKey: "s::Other", pages: [1])

        #expect(store.bookmarks(inChapters: ["s::c1"], seriesKeys: [remoteKey, localKey]).isEmpty)
    }

    @Test func recordsWithoutBookmarksAddNoRows() {
        defer { cleanUp() }
        let store = makeProgress()
        store.setCompleted(true, chapterId: "s::c1", seriesKey: remoteKey, chapterName: "One")
        store.saveProgress(chapterId: "s::c2", seriesKey: remoteKey, chapterName: "Two", pageIndex: 3, totalPages: 10)

        #expect(store.bookmarks(inChapters: ["s::c1", "s::c2"], seriesKeys: [remoteKey]).isEmpty)
    }

    @Test func duplicateListedIdsDoNotDuplicateRows() {
        defer { cleanUp() }
        let store = makeProgress()
        bookmark(store, "s::c1", seriesKey: remoteKey, pages: [1, 5])

        let rows = store.bookmarks(inChapters: ["s::c1", "s::c2", "s::c1"], seriesKeys: [remoteKey])

        #expect(rows.map(\.id) == ["s::c1#1", "s::c1#5"])
    }

    @Test func idsAreUniqueAndSurviveReload() {
        defer { cleanUp() }
        let store = makeProgress()
        bookmark(store, "s::c#1", seriesKey: remoteKey, pages: [1])
        bookmark(store, "s::c", seriesKey: remoteKey, pages: [1])
        let listed = ["s::c#1", "s::c"]

        let ids = store.bookmarks(inChapters: listed, seriesKeys: [remoteKey]).map(\.id)
        #expect(ids.count == 2 && Set(ids).count == 2)

        store.flushSync()
        let reloaded = makeProgress().bookmarks(inChapters: listed, seriesKeys: [remoteKey]).map(\.id)
        #expect(reloaded == ids)
    }

    // MARK: Start page

    private func saved(page: Int, completed: Bool, chapterId: String = "s::c1") -> ChapterReadingProgress {
        ChapterReadingProgress(
            chapterId: chapterId, seriesKey: remoteKey, chapterName: "One",
            lastPageIndex: page, totalPages: 20, isCompleted: completed
        )
    }

    private func resolve(
        pages: Int = 20,
        startAtEnd: Bool = false,
        target: ReaderPageTarget? = nil,
        saved: ChapterReadingProgress? = nil
    ) -> ReaderStartPage.Resolution {
        ReaderStartPage.resolve(pageCount: pages, chapterId: "s::c1", startAtEnd: startAtEnd, target: target, saved: saved)
    }

    @Test func resumesASavedPartialChapter() {
        let result = resolve(saved: saved(page: 7, completed: false))
        #expect(result == .init(pageIndex: 7, targetApplied: false, targetWasClamped: false))
    }

    @Test func completedChapterRestartsAtZeroWithoutTarget() {
        #expect(resolve(saved: saved(page: 19, completed: true)).pageIndex == 0)
    }

    @Test func targetBeatsCompletedAndSavedPage() {
        let target = ReaderPageTarget(chapterId: "s::c1", pageIndex: 3)
        for progress in [saved(page: 19, completed: true), saved(page: 7, completed: false)] {
            #expect(resolve(target: target, saved: progress) == .init(pageIndex: 3, targetApplied: true, targetWasClamped: false))
        }
    }

    @Test func targetBeyondThePagesIsClamped() {
        let result = resolve(target: ReaderPageTarget(chapterId: "s::c1", pageIndex: 31))
        #expect(result == .init(pageIndex: 19, targetApplied: true, targetWasClamped: true))
    }

    @Test func targetForAnotherChapterIsIgnored() {
        let result = resolve(
            target: ReaderPageTarget(chapterId: "s::c2", pageIndex: 3),
            saved: saved(page: 7, completed: false)
        )
        #expect(result == .init(pageIndex: 7, targetApplied: false, targetWasClamped: false))
    }

    @Test func startAtEndStillWorksAndTargetWinsOverIt() {
        #expect(resolve(startAtEnd: true).pageIndex == 19)
        let target = ReaderPageTarget(chapterId: "s::c1", pageIndex: 2)
        #expect(resolve(startAtEnd: true, target: target).pageIndex == 2)
    }

    // MARK: Store

    private func makeStore() -> YumeStore {
        YumeStore(
            repositoryService: ExtensionRepositoryService(baseDirectory: directory),
            downloadManager: DownloadManager(baseDirectory: directory),
            readingProgress: makeProgress(),
            library: LibraryStore(baseDirectory: directory, userDefaults: UserDefaults(suiteName: suiteName)!),
            metadataCache: MetadataDiskCache(directory: directory.appendingPathComponent("metadata"))
        )
    }

    @Test func startPageTargetsTheOpenedChapterOnly() {
        defer { cleanUp() }
        let store = makeStore()
        let manga = MangaMatchingTests.manga("One Piece", source: "mangaworld_it")
        let chapters = [
            ChapterInfo(name: "Capitolo 1", url: "it-1"),
            ChapterInfo(name: "Capitolo 2", url: "it-2"),
            ChapterInfo(name: "Capitolo 3", url: "it-3")
        ]

        store.openChapterInReader(chapters[1], manga: manga, allChapters: chapters, startPage: 6)
        #expect(store.activeReaderSession?.activeChapter?.id == "mangaworld_it::it-2")
        #expect(store.activeReaderSession?.initialTarget == ReaderPageTarget(chapterId: "mangaworld_it::it-2", pageIndex: 6))

        store.openChapterInReader(chapters[1], manga: manga, allChapters: chapters)
        #expect(store.activeReaderSession?.initialTarget == nil)
    }

    @Test func bookmarkVisitLeavesLibraryActivityAndCategoryAlone() throws {
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let manga = MangaMatchingTests.manga("One Piece", source: "mangaworld_it")
        let known = Date(timeIntervalSince1970: 1_700_000_000)
        let seeded = LibraryEntry(manga: manga, category: .planToRead, addedAt: known.addingTimeInterval(-86_400), lastReadAt: known)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([seeded]).write(to: directory.appendingPathComponent("library.json"))
        let store = makeStore()
        let chapters = [ChapterInfo(name: "Capitolo 1", url: "it-1"), ChapterInfo(name: "Capitolo 2", url: "it-2")]
        #expect(store.library.entry(for: manga.id)?.category == .planToRead)
        #expect(store.library.entry(for: manga.id)?.lastReadAt == known)

        store.openChapterInReader(chapters[0], manga: manga, allChapters: chapters, startPage: 3)

        #expect(store.activeReaderSession?.initialTarget != nil)
        #expect(store.library.entry(for: manga.id)?.category == .planToRead)
        #expect(store.library.entry(for: manga.id)?.lastReadAt == known)

        store.openChapterInReader(chapters[0], manga: manga, allChapters: chapters)

        #expect(store.activeReaderSession?.initialTarget == nil)
        #expect(store.library.entry(for: manga.id)?.category == .reading)
        let after = try #require(store.library.entry(for: manga.id)?.lastReadAt)
        #expect(after > known)
    }

    @Test func localSessionTargetsTheRecordChapter() throws {
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("ch1.cbz")
        try Data([0x50, 0x4B, 0x05, 0x06]).write(to: file)
        let record = LocalDownloadRecord(
            id: "src::ch1",
            sourceKey: "src",
            sourceName: "MangaDex",
            mangaTitle: "Berserk",
            chapterName: "Capitolo 1",
            chapterUrl: "ch1",
            format: .cbz,
            outputPath: file.path,
            fileSizeBytes: 4,
            pageCount: 1
        )
        try JSONEncoder().encode([record]).write(to: directory.appendingPathComponent("downloads.json"))
        let store = makeStore()

        store.openLocalRecordInReader(record, startPage: 2)

        #expect(store.activeReaderSession?.initialTarget == ReaderPageTarget(chapterId: record.id, pageIndex: 2))
    }

    @Test func unlistedBookmarkIsOpenableOnlyWhileItsFileIsAvailable() async throws {
        defer { cleanUp() }
        let media = directory.appendingPathComponent("media", isDirectory: true)
        let moved = media.appendingPathComponent("moved", isDirectory: true)
        try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: true)
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="))
        try png.write(to: moved.appendingPathComponent("001.png"))
        let original = media.appendingPathComponent("ch1.cbz")
        try Data([0x50, 0x4B, 0x05, 0x06]).write(to: original)
        let record = LocalDownloadRecord(
            id: "src::ch1", sourceKey: "src", sourceName: "MangaDex", mangaTitle: "Berserk",
            chapterName: "Capitolo 1", chapterUrl: "ch1", format: .cbz,
            outputPath: original.path, fileSizeBytes: 4, pageCount: 1
        )
        try JSONEncoder().encode([record]).write(to: directory.appendingPathComponent("downloads.json"))
        let store = makeStore()
        store.readingProgress.toggleBookmark(chapterId: record.id, seriesKey: "src::Berserk", chapterName: "Capitolo 1", pageIndex: 3, totalPages: 20)
        func rows() -> [SeriesBookmark] { store.readingProgress.bookmarks(inChapters: [], seriesKeys: ["src::Berserk"]) }

        // The row asks this lookup by the bookmark's chapter id.
        let bookmarkedId = try #require(rows().first).chapterId
        let first = try #require(store.downloadManager.availableRecord(id: bookmarkedId))
        store.openLocalRecordInReader(first, startPage: 3)
        #expect(store.activeReaderSession?.initialTarget == ReaderPageTarget(chapterId: record.id, pageIndex: 3))

        try FileManager.default.removeItem(at: original)
        await store.downloadManager.refreshAvailability()
        #expect(store.downloadManager.availableRecord(id: record.id) == nil)
        #expect(rows().map(\.id) == ["src::ch1#3"], "the bookmark stays listed while its file is missing")

        try await store.downloadManager.relink(recordId: record.id, to: moved)
        let relinked = try #require(store.downloadManager.availableRecord(id: record.id))
        #expect(relinked.id == record.id)
        store.closeReader()
        store.openLocalRecordInReader(relinked, startPage: rows()[0].pageIndex)
        #expect(store.activeReaderSession?.initialTarget == ReaderPageTarget(chapterId: record.id, pageIndex: 3))
    }
}
