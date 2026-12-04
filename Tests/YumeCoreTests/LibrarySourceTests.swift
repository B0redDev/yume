import Foundation
import Testing
@testable import YumeCore

@MainActor
struct LibrarySourceTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let italian = MangaMatchingTests.manga("One Piece", source: "mangaworld_it")
    let english = MangaMatchingTests.manga("One Piece", source: "mangadex_en", lang: "EN")

    @Test func newChapterCountTracksWhatTheUserHasSeen() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = LibraryStore(baseDirectory: directory)
        library.add(italian)

        library.updateMetadata(for: italian, chapterCount: 120)
        #expect(library.entry(for: italian.id)?.newChapterCount == 0, "the first count is the baseline")

        library.updateMetadata(for: italian, chapterCount: 123)
        #expect(library.entry(for: italian.id)?.newChapterCount == 3)

        library.flushSync()
        #expect(LibraryStore(baseDirectory: directory).entry(for: italian.id)?.newChapterCount == 3)

        library.markChaptersSeen(for: italian.id)
        #expect(library.entry(for: italian.id)?.newChapterCount == 0)

        library.updateMetadata(for: italian, chapterCount: 125, markSeen: true)
        #expect(library.entry(for: italian.id)?.newChapterCount == 0)
    }

    @Test func openingASeriesKeepsItInTheNewChaptersListUntilTheInspectorCloses() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try await makeStore(details: [:])
        store.library.add(italian)
        store.library.updateMetadata(for: italian, chapterCount: 120)
        store.library.updateMetadata(for: italian, chapterCount: 123)
        store.selection = .library(.newChapters)
        #expect(store.filteredLibraryEntries.map(\.id) == [italian.id])

        store.selectLibraryEntry(try #require(store.library.entry(for: italian.id)))
        #expect(store.library.entry(for: italian.id)?.newChapterCount == 0, "opening a series marks it seen")
        #expect(store.filteredLibraryEntries.map(\.id) == [italian.id], "but it stays listed while it is open")

        store.clearSelection()
        #expect(store.filteredLibraryEntries.isEmpty)
    }

    @Test func migrationKeepsOneEntryAndLinksTheOldSource() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = LibraryStore(baseDirectory: directory)
        library.add(italian, category: .completed, linkedSources: [english, italian])
        #expect(library.entry(for: italian.id)?.linkedSources == [english])
        #expect(library.entry(containing: english.id)?.id == italian.id)

        library.add(english)
        library.migrate(entryId: italian.id, to: english, chapterCount: 1100)

        #expect(library.entries.count == 1, "the separate entry for the target merges into the migrated one")
        let migrated = try #require(library.entry(for: english.id))
        #expect(migrated.category == .completed)
        #expect(migrated.linkedSources == [italian])
        #expect(library.entry(containing: italian.id)?.id == english.id)
    }

    @Test func migrationCarriesProgressByChapterNumber() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try await makeStore(details: [
            italian: [ChapterInfo(name: "Capitolo 2", url: "it-2"), ChapterInfo(name: "Capitolo 1", url: "it-1")],
            english: [ChapterInfo(name: "Ch.3", url: "en-3"), ChapterInfo(name: "Ch.2", url: "en-2"), ChapterInfo(name: "Ch.1", url: "en-1")]
        ])
        store.library.add(italian)
        let progress = store.readingProgress
        progress.setCompleted(true, chapterId: "mangaworld_it::it-1", seriesKey: italian.id, chapterName: "Capitolo 1")
        progress.saveProgress(chapterId: "mangaworld_it::it-2", seriesKey: italian.id, chapterName: "Capitolo 2", pageIndex: 4, totalPages: 10)
        progress.toggleBookmark(chapterId: "mangaworld_it::it-2", seriesKey: italian.id, chapterName: "Capitolo 2", pageIndex: 4, totalPages: 10)

        try await store.migrateLibraryEntry(italian.id, to: english)

        #expect(store.library.entry(for: english.id)?.linkedSources == [italian])
        #expect(progress.progress(for: "mangadex_en::en-1")?.isCompleted == true)
        let partial = try #require(progress.progress(for: "mangadex_en::en-2"))
        #expect(partial.lastPageIndex == 4 && !partial.isCompleted)
        #expect(partial.bookmarkedPages.isEmpty, "pages differ between scans")
        #expect(progress.progress(for: "mangadex_en::en-3") == nil)
    }

    @Test func migrationRefusesASourceWithoutChapters() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let empty = MangaMatchingTests.manga("One Piece", source: "empty_en", lang: "EN")
        let unreachable = MangaMatchingTests.manga("One Piece", source: "missing_en", lang: "EN")
        let store = try await makeStore(details: [italian: [ChapterInfo(name: "Capitolo 1", url: "it-1")], empty: []])
        store.library.add(italian)

        await #expect(throws: SourceMigrationError.noChapters(sourceName: "empty_en")) {
            try await store.migrateLibraryEntry(italian.id, to: empty)
        }
        await #expect(throws: SourceMigrationError.chaptersUnavailable(sourceName: "missing_en")) {
            try await store.migrateLibraryEntry(italian.id, to: unreachable)
        }
        #expect(store.library.entry(for: italian.id) != nil, "a failed migration changes nothing")
        #expect(store.migratingEntryId == nil)
    }

    /// Details come from the disk cache, so no source script runs.
    private func makeStore(details: [MangaSummary: [ChapterInfo]]) async throws -> YumeStore {
        let cache = MetadataDiskCache(directory: directory.appendingPathComponent("metadata"))
        for (manga, chapters) in details {
            await cache.saveDetail(MangaDetail(name: manga.name, link: manga.link, chapters: chapters), for: manga.id)
        }
        return YumeStore(
            repositoryService: ExtensionRepositoryService(baseDirectory: directory),
            downloadManager: DownloadManager(baseDirectory: directory),
            readingProgress: ReadingProgressStore(baseDirectory: directory),
            library: LibraryStore(baseDirectory: directory),
            metadataCache: cache
        )
    }
}
