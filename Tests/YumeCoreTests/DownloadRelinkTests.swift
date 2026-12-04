import AppKit
import Foundation
import Testing
@testable import YumeCore

@MainActor
struct DownloadRelinkTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var media: URL { directory.appendingPathComponent("media", isDirectory: true) }

    @Test func unavailableRecordsSurviveFlushAndRestart() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let present = media.appendingPathComponent("present.cbz")
        let gone = media.appendingPathComponent("gone.cbz")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try Data([0x50, 0x4B]).write(to: present)
        try seed([Self.record("c1", at: present), Self.record("c2", at: gone)])

        let manager = DownloadManager(baseDirectory: directory)
        #expect(manager.localRecords.count == 2, "a missing file no longer drops the record")
        let missing = try #require(manager.unavailableRecordForChapter(sourceKey: "src", chapterUrl: "c2"))
        #expect(!manager.isAvailable(missing))
        #expect(manager.recordForChapter(sourceKey: "src", chapterUrl: "c2") == nil)
        #expect(manager.recordForChapter(sourceKey: "src", chapterUrl: "c1") != nil)
        #expect(manager.downloadedCount(sourceKey: "src", mangaTitle: "Berserk") == 1)

        manager.flushSync()
        #expect(DownloadManager(baseDirectory: directory).localRecords.count == 2)

        try Data([0x50, 0x4B]).write(to: gone)
        await manager.refreshAvailability()
        #expect(manager.isAvailable(missing), "the volume is back")
        #expect(manager.downloadedCount(sourceKey: "src", mangaTitle: "Berserk") == 2)

        try FileManager.default.removeItem(at: present)
        await manager.refreshAvailability()
        #expect(manager.recordForChapter(sourceKey: "src", chapterUrl: "c1") == nil)
        #expect(manager.downloadedCount(sourceKey: "src", mangaTitle: "Berserk") == 1)
    }

    @Test func relinkKeepsIdentityAndProgress() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "yume.relink.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let png = try Self.pngData()
        let target = media.appendingPathComponent("new place/Capitolo_1.cbz")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try CBZWriter.write(
            pages: (0..<2).map { DownloadedPagePayload(index: $0, fileExtension: "png", data: png) },
            metadata: nil,
            to: target
        )
        let bytesBefore = try Data(contentsOf: target)
        let folderBefore = try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)

        let old = Self.record("ch1", at: media.appendingPathComponent("old/Capitolo_1.cbz"), cover: "https://img/cover.jpg")
        try seed([old])
        let progress = ReadingProgressStore(baseDirectory: directory, userDefaults: defaults)
        progress.saveProgress(chapterId: old.id, seriesKey: "src::Berserk", chapterName: "Capitolo 1", pageIndex: 1, totalPages: 3)
        _ = progress.toggleBookmark(chapterId: old.id, seriesKey: "src::Berserk", chapterName: "Capitolo 1", pageIndex: 1, totalPages: 3)

        let manager = DownloadManager(baseDirectory: directory)
        try await manager.relink(recordId: old.id, to: target)

        let relinked = try #require(manager.localRecords.first)
        #expect(manager.localRecords.count == 1)
        #expect(relinked.id == old.id && relinked.downloadedAt == old.downloadedAt && relinked.coverUrl == old.coverUrl)
        #expect(relinked.outputPath == target.standardizedFileURL.path)
        #expect(relinked.format == .cbz && relinked.pageCount == 2 && relinked.fileSizeBytes > 0)
        #expect(manager.isAvailable(relinked))
        #expect(manager.recordForChapter(sourceKey: "src", chapterUrl: "ch1") == relinked)

        let kept = try #require(progress.progress(for: old.id))
        #expect(kept.lastPageIndex == 1 && kept.bookmarkedPages == [1])
        #expect(try Data(contentsOf: target) == bytesBefore, "the chosen file is never modified")
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path) == folderBefore)

        manager.flushSync()
        #expect(DownloadManager(baseDirectory: directory).localRecords.first?.outputPath == relinked.outputPath)
    }

    @Test func relinkAcceptsFoldersPDFsAndZips() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = try Self.pngData()
        let pages = (0..<3).map { DownloadedPagePayload(index: $0, fileExtension: "png", data: png) }
        let folder = media.appendingPathComponent("Capitolo_2", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try png.write(to: folder.appendingPathComponent("002.png"))
        try png.write(to: folder.appendingPathComponent("001.png"))
        let pdf = media.appendingPathComponent("Capitolo_3.pdf")
        try PDFWriter.write(pages: pages, to: pdf)
        let zip = media.appendingPathComponent("Capitolo_4.zip")
        try CBZWriter.write(pages: pages, metadata: nil, to: zip)

        try seed(["a", "b", "c"].map { Self.record($0, at: media.appendingPathComponent("gone-\($0)")) })
        let manager = DownloadManager(baseDirectory: directory)
        try await manager.relink(recordId: "src::a", to: folder)
        try await manager.relink(recordId: "src::b", to: pdf)
        try await manager.relink(recordId: "src::c", to: zip)

        func record(_ id: String) throws -> LocalDownloadRecord {
            try #require(manager.localRecords.first { $0.id == "src::\(id)" })
        }
        #expect(try record("a").format == .folder && record("a").pageCount == 2)
        #expect(try record("b").format == .pdf && record("b").pageCount == 3)
        #expect(try record("c").format == .cbz && record("c").pageCount == 3)
    }

    @Test func relinkRejectsInvalidTargetsAndChangesNothing() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = try Self.pngData()
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        let notes = media.appendingPathComponent("notes.txt")
        try Data("hi".utf8).write(to: notes)
        let corrupt = media.appendingPathComponent("corrupt.cbz")
        try Data(repeating: 7, count: 64).write(to: corrupt)
        let emptyFolder = media.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyFolder, withIntermediateDirectories: true)
        let taken = media.appendingPathComponent("taken.cbz")
        try CBZWriter.write(pages: [DownloadedPagePayload(index: 0, fileExtension: "png", data: png)], metadata: nil, to: taken)

        let gone = media.appendingPathComponent("gone.cbz")
        let other = Self.record("other", at: taken)
        try seed([Self.record("a", at: gone), other])
        let manager = DownloadManager(baseDirectory: directory)

        let nothing = media.appendingPathComponent("nothing.cbz")
        #expect(await relinkError(manager, "src::a", nothing) == .targetNotFound(path: nothing.standardizedFileURL.path))
        #expect(await relinkError(manager, "src::a", notes) == .unsupportedItem(name: "notes.txt"))
        #expect(await relinkError(manager, "src::a", taken) == .alreadyLinked(chapterName: other.chapterName))
        #expect(await relinkError(manager, "nope", taken) == .recordNotFound)
        for bad in [corrupt, emptyFolder] {
            guard case .unreadable(let name, _) = await relinkError(manager, "src::a", bad) else {
                Issue.record("\(bad.lastPathComponent) should be unreadable")
                continue
            }
            #expect(name == bad.lastPathComponent)
        }

        let untouched = try #require(manager.localRecords.first { $0.id == "src::a" })
        #expect(untouched.outputPath == gone.path && !manager.isAvailable(untouched))
    }

    @Test func readerNeverTreatsAnUnavailableRecordAsReadable() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "yume.relink.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let png = try Self.pngData()
        let present = media.appendingPathComponent("present.cbz")
        let vanishing = media.appendingPathComponent("vanishing.cbz")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        for url in [present, vanishing] {
            try CBZWriter.write(pages: [DownloadedPagePayload(index: 0, fileExtension: "png", data: png)], metadata: nil, to: url)
        }
        try seed([
            Self.record("c1", at: present),
            Self.record("c2", at: media.appendingPathComponent("gone.cbz")),
            Self.record("c3", at: vanishing)
        ])
        let store = YumeStore(
            repositoryService: ExtensionRepositoryService(baseDirectory: directory),
            downloadManager: DownloadManager(baseDirectory: directory),
            readingProgress: ReadingProgressStore(baseDirectory: directory, userDefaults: defaults),
            library: LibraryStore(baseDirectory: directory),
            metadataCache: MetadataDiskCache(directory: directory.appendingPathComponent("metadata"))
        )
        let manga = MangaMatchingTests.manga("Berserk", source: "src")
        let chapters = ["c1", "c2", "c3"].map { ChapterInfo(name: "Capitolo \($0.dropFirst())", url: $0) }

        store.openChapterInReader(chapters[1], manga: manga, allChapters: chapters)
        let session = try #require(store.activeReaderSession)
        #expect(session.chapters.first { $0.chapterUrl == "c2" }?.localRecord == nil)
        #expect(session.chapters.first { $0.chapterUrl == "c1" }?.localRecord != nil)

        let availableRecord = try #require(store.downloadManager.recordForChapter(sourceKey: "src", chapterUrl: "c1"))
        store.openLocalRecordInReader(availableRecord)
        #expect(store.activeReaderSession?.chapters.map(\.chapterUrl) == ["c1", "c3"], "the missing chapter is not offered")

        let entry = try #require(store.activeReaderSession?.chapters.first { $0.chapterUrl == "c3" })
        try FileManager.default.removeItem(at: vanishing)
        do {
            _ = try await store.loadReaderPages(for: entry)
            Issue.record("a vanished file must not load")
        } catch ChapterReaderError.fileNotFound {
        } catch {
            Issue.record("unexpected error: \(error)")
        }
        let vanished = try #require(entry.localRecord)
        #expect(!store.downloadManager.isAvailable(vanished), "the reader corrects the availability by itself")
    }

    /// The scan's stat results are stale by design (the files here never change), so only the ordering is under test.
    @Test func aScanNeverOverwritesANewerObservation() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let present = media.appendingPathComponent("present.cbz")
        let neverCreated = media.appendingPathComponent("never-created.cbz")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try Data([0x50, 0x4B]).write(to: present)
        try seed([Self.record("c1", at: present), Self.record("c2", at: neverCreated)])
        let manager = DownloadManager(baseDirectory: directory)
        #expect(manager.unavailableRecordIds == ["src::c2"])

        // The reader fails on c1 while a scan that is about to report the file as present is pending.
        var scan = Task { await manager.refreshAvailability() }
        await Task.yield()
        manager.markUnavailable(recordId: "src::c1")
        await scan.value
        #expect(manager.recordForChapter(sourceKey: "src", chapterUrl: "c1") == nil)

        // A download of c2 completes while a scan that is about to report it as missing is pending.
        scan = Task { await manager.refreshAvailability() }
        await Task.yield()
        manager.completeDownload(taskId: "src::c2", record: Self.record("c2", at: neverCreated))
        await scan.value
        #expect(manager.recordForChapter(sourceKey: "src", chapterUrl: "c2") != nil)

        // The next scan is newer than both and settles on what is on disk.
        await manager.refreshAvailability()
        #expect(manager.unavailableRecordIds == ["src::c2"])
    }

    @Test func aFinishedDownloadWhoseFileVanishesCanBeRequestedAgain() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = media.appendingPathComponent("c1.cbz")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try Data([0x50, 0x4B]).write(to: file)
        let manager = DownloadManager(baseDirectory: directory)
        manager.isGloballyPaused = true // enqueue without running a source script
        let manga = MangaMatchingTests.manga("Berserk", source: "src")
        let chapter = ChapterInfo(name: "Capitolo 1", url: "c1")

        manager.enqueue(chapters: [chapter], manga: manga)
        manager.completeDownload(taskId: "src::c1", record: Self.record("c1", at: file))
        #expect(manager.taskForChapter(sourceKey: "src", chapterUrl: "c1")?.state.isTerminalCompleted == true)

        try FileManager.default.removeItem(at: file)
        await manager.refreshAvailability()
        #expect(manager.taskForChapter(sourceKey: "src", chapterUrl: "c1") == nil, "a finished task must not hide the missing file")
        #expect(manager.unavailableRecordForChapter(sourceKey: "src", chapterUrl: "c1") != nil)

        manager.enqueue(chapters: [chapter], manga: manga)
        #expect(manager.taskForChapter(sourceKey: "src", chapterUrl: "c1")?.state == .queued, "the requested download is queued again")
    }

    private func relinkError(_ manager: DownloadManager, _ id: String, _ url: URL) async -> DownloadRelinkError? {
        do {
            try await manager.relink(recordId: id, to: url)
            return nil
        } catch {
            return error as? DownloadRelinkError
        }
    }

    private func seed(_ records: [LocalDownloadRecord]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(records).write(to: directory.appendingPathComponent("downloads.json"))
    }

    private static func record(_ chapterUrl: String, at url: URL, cover: String? = nil) -> LocalDownloadRecord {
        LocalDownloadRecord(
            id: "src::\(chapterUrl)", sourceKey: "src", sourceName: "Source", mangaTitle: "Berserk",
            chapterName: "Capitolo \(chapterUrl.dropFirst())", chapterUrl: chapterUrl, format: .cbz,
            outputPath: url.path, fileSizeBytes: 100, pageCount: 3,
            downloadedAt: Date(timeIntervalSinceReferenceDate: 800_000_000), coverUrl: cover
        )
    }

    private static func pngData() throws -> Data {
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        return try #require(rep.representation(using: .png, properties: [:]))
    }
}
