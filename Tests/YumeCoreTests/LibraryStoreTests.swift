import Foundation
import XCTest
@testable import YumeCore

@MainActor
final class LibraryStoreTests: XCTestCase {
    private func makeManga(
        idSuffix: String,
        sourceKey: String = "mangadex_it",
        sourceName: String = "MangaDex",
        name: String,
        author: String? = nil
    ) -> MangaSummary {
        MangaSummary(
            sourceKey: sourceKey,
            sourceName: sourceName,
            sourceLang: "IT",
            name: name,
            link: "https://example.com/\(idSuffix)",
            imageUrl: "https://example.com/\(idSuffix).jpg",
            author: author
        )
    }

    func testAddToggleCategoryAndPersistence() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yume_lib_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "yume.library.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = LibraryStore(baseDirectory: tempDir, userDefaults: defaults)
        let frieren = makeManga(idSuffix: "frieren", name: "Frieren", author: "Yamada")
        let vagabond = makeManga(idSuffix: "vagabond", name: "Vagabond", author: "Inoue")

        store.add(frieren, category: .planToRead)
        XCTAssertTrue(store.contains(mangaId: frieren.id))
        let originalAddedAt = store.entry(for: frieren.id)?.addedAt

        let updatedFrieren = makeManga(idSuffix: "frieren", name: "Frieren", author: "Kanehito Yamada")
        store.add(updatedFrieren, category: .reading)
        XCTAssertEqual(store.entry(for: frieren.id)?.addedAt, originalAddedAt)
        XCTAssertEqual(store.entry(for: frieren.id)?.manga.author, "Kanehito Yamada")
        XCTAssertEqual(store.entry(for: frieren.id)?.category, .planToRead)

        store.setCategory(.completed, for: frieren.id)
        XCTAssertEqual(store.entry(for: frieren.id)?.category, .completed)

        XCTAssertTrue(store.toggle(vagabond))
        XCTAssertTrue(store.contains(mangaId: vagabond.id))
        XCTAssertFalse(store.toggle(vagabond))
        XCTAssertFalse(store.contains(mangaId: vagabond.id))

        store.sortOrder = .title
        store.flushSync()

        let reloaded = LibraryStore(baseDirectory: tempDir, userDefaults: defaults)
        XCTAssertEqual(reloaded.sortOrder, .title)
        XCTAssertEqual(reloaded.entries.count, 1)
        XCTAssertEqual(reloaded.entry(for: frieren.id)?.category, .completed)
        XCTAssertEqual(reloaded.entry(for: frieren.id)?.manga.author, "Kanehito Yamada")
    }

    func testFilteringAndSorting() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yume_lib_sort_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "yume.library.sort.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = LibraryStore(baseDirectory: tempDir, userDefaults: defaults)
        let alpha = makeManga(idSuffix: "alpha", sourceName: "MangaWorld", name: "Berserk", author: "Kentaro Miura")
        let beta = makeManga(idSuffix: "beta", sourceName: "MangaDex", name: "Atelier", author: "Shirahama")
        let gamma = makeManga(idSuffix: "gamma", sourceName: "Weeb Central", name: "Monster", author: "Urasawa")

        store.add(alpha, category: .reading)
        Thread.sleep(forTimeInterval: 0.02)
        store.add(beta, category: .planToRead)
        Thread.sleep(forTimeInterval: 0.02)
        store.add(gamma, category: .completed)
        Thread.sleep(forTimeInterval: 0.02)

        // Read alpha most recently so recentActivity puts Berserk first even though gamma was added last.
        store.markReadActivity(for: alpha.id)

        XCTAssertEqual(store.filteredEntries(filter: .all, query: "").count, 3)
        XCTAssertEqual(store.filteredEntries(filter: .reading, query: "").map(\.manga.name), ["Berserk"])
        XCTAssertEqual(store.filteredEntries(filter: .planToRead, query: "").map(\.manga.name), ["Atelier"])
        XCTAssertEqual(store.filteredEntries(filter: .completed, query: "").map(\.manga.name), ["Monster"])

        // Search by title, author, source
        XCTAssertEqual(store.filteredEntries(filter: .all, query: "urasawa").map(\.manga.name), ["Monster"])
        XCTAssertEqual(store.filteredEntries(filter: .all, query: "mangadex").map(\.manga.name), ["Atelier"])

        store.sortOrder = .recentActivity
        XCTAssertEqual(store.filteredEntries(filter: .all, query: "").map(\.manga.name), ["Berserk", "Monster", "Atelier"])

        store.sortOrder = .dateAdded
        XCTAssertEqual(store.filteredEntries(filter: .all, query: "").map(\.manga.name), ["Monster", "Atelier", "Berserk"])

        store.sortOrder = .title
        XCTAssertEqual(store.filteredEntries(filter: .all, query: "").map(\.manga.name), ["Atelier", "Berserk", "Monster"])
    }

    func testMarkReadActivityPromotesPlanToReadAndOrdersResumeEntries() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yume_lib_resume_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "yume.library.resume.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let library = LibraryStore(baseDirectory: tempDir, userDefaults: defaults)
        let progressStore = ReadingProgressStore(baseDirectory: tempDir, userDefaults: defaults)

        let seriesA = makeManga(idSuffix: "a", name: "Chainsaw Man")
        let seriesB = makeManga(idSuffix: "b", name: "Vagabond")
        let seriesC = makeManga(idSuffix: "c", name: "Monster")
        let seriesUnstarted = makeManga(idSuffix: "d", name: "Dandadan")

        library.add(seriesA, category: .planToRead)
        library.add(seriesB, category: .reading)
        library.add(seriesC, category: .completed)
        library.add(seriesUnstarted, category: .planToRead)

        // Progress on seriesB earlier
        progressStore.saveProgress(
            chapterId: "mangadex_it::ch10",
            seriesKey: seriesB.id,
            chapterName: "Capitolo 10",
            pageIndex: 4,
            totalPages: 20
        )
        Thread.sleep(forTimeInterval: 0.02)

        // Read seriesA -> promotes .planToRead to .reading & sets newer lastReadAt
        library.markReadActivity(for: seriesA.id)
        XCTAssertEqual(library.entry(for: seriesA.id)?.category, .reading)
        XCTAssertNotNil(library.entry(for: seriesA.id)?.lastReadAt)

        // Even if seriesC (.completed) has progress, it must not appear in resumeEntries; unstarted D must not either.
        progressStore.saveProgress(
            chapterId: "mangadex_it::ch162",
            seriesKey: seriesC.id,
            chapterName: "Capitolo 162",
            pageIndex: 18,
            totalPages: 20
        )

        let resume = library.resumeEntries(readingProgress: progressStore, limit: 3)
        XCTAssertEqual(resume.map(\.id), [seriesA.id, seriesB.id])
    }
}
