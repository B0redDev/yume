import AppKit
import Foundation
import XCTest
@testable import YumeCore

final class ReaderCoreTests: XCTestCase {
    private func makeSolidPNGData(width: Int, height: Int, color: NSColor) throws -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let rep else {
            throw NSError(domain: "ReaderCoreTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Impossibile creare bitmap"])
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "ReaderCoreTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Impossibile codificare PNG"])
        }
        return pngData
    }

    func testCBZReaderRoundTripWithCBZWriter() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yume_cbz_read_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cbzURL = tempDir.appendingPathComponent("Cap_001.cbz")
        let page1 = try makeSolidPNGData(width: 24, height: 32, color: .systemRed)
        let page2 = try makeSolidPNGData(width: 24, height: 32, color: .systemBlue)

        try CBZWriter.write(
            pages: [
                DownloadedPagePayload(index: 0, fileExtension: "png", data: page1),
                DownloadedPagePayload(index: 1, fileExtension: "png", data: page2)
            ],
            metadata: ComicMetadata(series: "Berserk", chapter: "Capitolo 1", writer: "Kentaro Miura", sourceName: "MangaWorld"),
            to: cbzURL
        )

        let entries = try CBZReader.listImageEntries(at: cbzURL)
        XCTAssertEqual(entries.map(\.name), ["001.png", "002.png"])

        let extracted1 = try CBZReader.extractData(for: entries[0], from: cbzURL)
        let extracted2 = try CBZReader.extractData(for: entries[1], from: cbzURL)
        XCTAssertEqual(extracted1, page1)
        XCTAssertEqual(extracted2, page2)
    }

    func testCBZReaderSupportsDeflateAndNaturalSorting() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yume_cbz_deflate_test_\(UUID().uuidString)", isDirectory: true)
        let contentDir = tempDir.appendingPathComponent("src", isDirectory: true)
        let macOSMetaDir = contentDir.appendingPathComponent("__MACOSX", isDirectory: true)
        try FileManager.default.createDirectory(at: macOSMetaDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Large repeatable image payloads ensure `/usr/bin/zip` picks DEFLATE (method 8).
        let img1 = try makeSolidPNGData(width: 120, height: 180, color: .white)
        let img2 = try makeSolidPNGData(width: 120, height: 180, color: .lightGray)
        let img10 = try makeSolidPNGData(width: 120, height: 180, color: .black)

        try img1.write(to: contentDir.appendingPathComponent("1.png"))
        try img2.write(to: contentDir.appendingPathComponent("2.png"))
        try img10.write(to: contentDir.appendingPathComponent("10.png"))
        try Data("appledouble".utf8).write(to: macOSMetaDir.appendingPathComponent("._1.png"))

        let zipURL = tempDir.appendingPathComponent("deflated.cbz")
        let proc = Process()
        proc.currentDirectoryURL = contentDir
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.arguments = ["-9", "-r", zipURL.path, "1.png", "2.png", "10.png", "__MACOSX"]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)

        let entries = try CBZReader.listImageEntries(at: zipURL)
        XCTAssertEqual(entries.map(\.name), ["1.png", "2.png", "10.png"])
        XCTAssertEqual(entries[0].compressionMethod, 8)

        XCTAssertEqual(try CBZReader.extractData(for: entries[0], from: zipURL), img1)
        XCTAssertEqual(try CBZReader.extractData(for: entries[1], from: zipURL), img2)
        XCTAssertEqual(try CBZReader.extractData(for: entries[2], from: zipURL), img10)
    }

    func testPDFChapterReaderRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yume_pdf_read_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pdfURL = tempDir.appendingPathComponent("Cap_001.pdf")
        let page1 = try makeSolidPNGData(width: 200, height: 300, color: .systemIndigo)
        let page2 = try makeSolidPNGData(width: 400, height: 280, color: .systemTeal)

        try PDFWriter.write(
            pages: [
                DownloadedPagePayload(index: 0, fileExtension: "png", data: page1),
                DownloadedPagePayload(index: 1, fileExtension: "png", data: page2)
            ],
            to: pdfURL
        )

        let count = try PDFChapterReader.pageCount(at: pdfURL)
        XCTAssertEqual(count, 2)

        let rendered1 = PDFChapterReader.renderPage(at: 0, from: pdfURL)
        let rendered2 = PDFChapterReader.renderPage(at: 1, from: pdfURL)
        XCTAssertNotNil(rendered1)
        XCTAssertNotNil(rendered2)
        XCTAssertGreaterThan(rendered1?.size.height ?? 0, rendered1?.size.width ?? 0)
        XCTAssertGreaterThan(rendered2?.size.width ?? 0, rendered2?.size.height ?? 0)
    }

    func testFolderChapterReaderNaturalSorting() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yume_folder_read_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dummy = try makeSolidPNGData(width: 8, height: 8, color: .white)
        try dummy.write(to: tempDir.appendingPathComponent("page_10.png"))
        try dummy.write(to: tempDir.appendingPathComponent("page_2.png"))
        try dummy.write(to: tempDir.appendingPathComponent("page_1.png"))
        try Data("info".utf8).write(to: tempDir.appendingPathComponent("readme.txt"))

        let sorted = try FolderChapterReader.listImageURLs(at: tempDir)
        XCTAssertEqual(sorted.map(\.lastPathComponent), ["page_1.png", "page_2.png", "page_10.png"])
    }

    func testChapterOrderingNormalization() {
        func entry(_ name: String) -> ReaderChapterEntry {
            ReaderChapterEntry(
                sourceKey: "test",
                sourceName: "Test",
                chapterName: name,
                chapterUrl: "https://example.com/\(name)"
            )
        }

        let descending = [entry("Capitolo 271"), entry("Capitolo 270"), entry("Capitolo 269")]
        XCTAssertEqual(
            ReaderChapterOrdering.normalizeReadingOrder(descending).map(\.chapterName),
            ["Capitolo 269", "Capitolo 270", "Capitolo 271"]
        )

        let ascending = [entry("Capitolo 1"), entry("Capitolo 2"), entry("Capitolo 3")]
        XCTAssertEqual(
            ReaderChapterOrdering.normalizeReadingOrder(ascending).map(\.chapterName),
            ["Capitolo 1", "Capitolo 2", "Capitolo 3"]
        )

        let fractionalDesc = [entry("Cap. 12.5"), entry("Cap. 12"), entry("Cap. 11")]
        XCTAssertEqual(
            ReaderChapterOrdering.normalizeReadingOrder(fractionalDesc).map(\.chapterName),
            ["Cap. 11", "Cap. 12", "Cap. 12.5"]
        )
    }

    @MainActor
    func testReadingProgressStorePersistenceAndBookmarks() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yume_progress_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "yume.reader.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ReadingProgressStore(baseDirectory: tempDir, userDefaults: defaults)
        store.preferences = ReaderPreferences(
            layoutMode: .spread,
            direction: .ltr,
            fitMode: .width,
            backdrop: .graphite,
            paperTone: .warm,
            singleFirstPageInSpread: false
        )

        store.saveProgress(
            chapterId: "src::ch1",
            seriesKey: "src::series",
            chapterName: "Capitolo 1",
            pageIndex: 4,
            totalPages: 20
        )
        XCTAssertEqual(store.progress(for: "src::ch1")?.isCompleted, false)

        let added = store.toggleBookmark(
            chapterId: "src::ch1",
            seriesKey: "src::series",
            chapterName: "Capitolo 1",
            pageIndex: 4,
            totalPages: 20
        )
        XCTAssertTrue(added)
        _ = store.toggleBookmark(
            chapterId: "src::ch1",
            seriesKey: "src::series",
            chapterName: "Capitolo 1",
            pageIndex: 1,
            totalPages: 20
        )
        XCTAssertEqual(store.bookmarkedPages(for: "src::ch1"), [1, 4])
        XCTAssertTrue(store.isBookmarked(chapterId: "src::ch1", pageIndex: 4))

        // Reach final page -> auto completes chapter
        store.saveProgress(
            chapterId: "src::ch1",
            seriesKey: "src::series",
            chapterName: "Capitolo 1",
            pageIndex: 19,
            totalPages: 20
        )
        XCTAssertEqual(store.progress(for: "src::ch1")?.isCompleted, true)

        // Newer chapter becomes latest progress for series
        store.saveProgress(
            chapterId: "src::ch2",
            seriesKey: "src::series",
            chapterName: "Capitolo 2",
            pageIndex: 2,
            totalPages: 18
        )
        XCTAssertEqual(store.latestProgress(forSeriesKey: "src::series")?.chapterId, "src::ch2")

        // Flush debounced writes before reloading from disk & defaults
        store.flushSync()
        let reloaded = ReadingProgressStore(baseDirectory: tempDir, userDefaults: defaults)
        XCTAssertEqual(reloaded.preferences.paperTone, .warm)
        XCTAssertEqual(reloaded.preferences.layoutMode, .spread)
        XCTAssertEqual(reloaded.preferences.direction, .ltr)
        XCTAssertEqual(reloaded.preferences.singleFirstPageInSpread, false)
        XCTAssertEqual(reloaded.progress(for: "src::ch1")?.isCompleted, true)
        XCTAssertEqual(reloaded.bookmarkedPages(for: "src::ch1"), [1, 4])
        XCTAssertEqual(reloaded.progress(for: "src::ch2")?.lastPageIndex, 2)
    }
}
