import AppKit
import Foundation
import XCTest
@testable import YumeCore

private final class MockImageURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var handlers: [String: Data] = [:]
    private static var hitCounts: [String: Int] = [:]

    static func register(url: String, data: Data) {
        lock.lock()
        defer { lock.unlock() }
        handlers[url] = data
        hitCounts[url] = 0
    }

    static func unregister(url: String) {
        lock.lock()
        defer { lock.unlock() }
        handlers.removeValue(forKey: url)
        hitCounts.removeValue(forKey: url)
    }

    static func hits(for url: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return hitCounts[url] ?? 0
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "mock.yume.test"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let urlString = request.url?.absoluteString ?? ""
        let payload: Data?
        Self.lock.lock()
        payload = Self.handlers[urlString]
        Self.hitCounts[urlString, default: 0] += 1
        Self.lock.unlock()

        guard let payload, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }

        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "image/png"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class PerformanceCachingTests: XCTestCase {
    private func makePNGData(width: Int, height: Int, color: NSColor) throws -> Data {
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
            throw NSError(domain: "PerformanceCachingTests", code: 1)
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "PerformanceCachingTests", code: 2)
        }
        return pngData
    }

    func testImageDecoderDownsamplesLargeImageAndReducesPixelCost() throws {
        let data = try makePNGData(width: 1200, height: 1600, color: .systemBlue)

        let full = ImageDecoder.decodeFullPage(data: data)
        XCTAssertNotNil(full)
        let fullCost = full.map(ImageDecoder.pixelCost(of:)) ?? 0
        XCTAssertEqual(fullCost, 1200 * 1600 * 4)

        let thumb = ImageDecoder.downsample(data: data, maxPixelSize: 300)
        XCTAssertNotNil(thumb)
        let thumbCost = thumb.map(ImageDecoder.pixelCost(of:)) ?? Int.max
        XCTAssertLessThan(thumbCost, fullCost / 10)

        let maxThumbSide = max(thumb?.size.width ?? 0, thumb?.size.height ?? 0)
        XCTAssertLessThanOrEqual(maxThumbSide, 300)
        XCTAssertGreaterThan(maxThumbSide, 0)
    }

    func testImageLoaderDiskCachePersistsAcrossInstances() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yume_img_cache_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let url = "https://mock.yume.test/\(UUID().uuidString)/cover.png"
        let pngData = try makePNGData(width: 600, height: 900, color: .systemOrange)
        MockImageURLProtocol.register(url: url, data: pngData)
        defer { MockImageURLProtocol.unregister(url: url) }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockImageURLProtocol.self]
        let mockSession = URLSession(configuration: cfg)

        let loader1 = ImageLoaderService(session: mockSession, cacheDirectory: tempDir)
        let first = await loader1.loadImage(from: url, maxPixelSize: 300)
        XCTAssertNotNil(first)
        XCTAssertEqual(MockImageURLProtocol.hits(for: url), 1)
        XCTAssertNotNil(loader1.cachedImage(for: url, maxPixelSize: 300))

        // Wait briefly for detached atomic write to rename final non-hidden file into Covers/
        let coversDir = tempDir.appendingPathComponent("Covers", isDirectory: true)
        for _ in 0..<40 {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: coversDir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []
            if files.contains(where: { !$0.lastPathComponent.hasPrefix(".") && !$0.pathExtension.hasPrefix("sb-") }) {
                // Verify also that ImageDecoder.downsample(url:) reads extensionless SHA-256 disk files cleanly.
                if let file = files.first, ImageDecoder.downsample(url: file, maxPixelSize: 300) != nil {
                    break
                }
            }
            try await Task.sleep(for: .milliseconds(25))
        }

        // Fresh instance has empty RAM NSCache, must hit disk without hitting network again.
        let loader2 = ImageLoaderService(session: mockSession, cacheDirectory: tempDir)
        XCTAssertNil(loader2.cachedImage(for: url, maxPixelSize: 300))
        let second = await loader2.loadImage(from: url, maxPixelSize: 300)
        XCTAssertNotNil(second)
        XCTAssertEqual(MockImageURLProtocol.hits(for: url), 1)
    }

    func testMetadataDiskCacheRoundTripAndStaleness() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yume_meta_cache_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cache = MetadataDiskCache(directory: tempDir)
        let detail = MangaDetail(
            name: "Vagabond",
            link: "https://example.com/vagabond",
            imageUrl: "https://example.com/cover.jpg",
            author: "Takehiko Inoue",
            description: "Descrizione test",
            genres: ["Seinen", "Storico"],
            status: .hiatus,
            chapters: [
                ChapterInfo(
                    name: "Capitolo 327",
                    url: "https://example.com/ch327",
                    dateUpload: "1700000000000",
                    scanlator: "Team IT"
                )
            ]
        )

        let mangaId = "mangadex_it::https://example.com/vagabond"
        await cache.saveDetail(detail, for: mangaId)

        let fresh = await cache.loadDetail(for: mangaId, softTTL: 60, hardTTL: 3600)
        XCTAssertNotNil(fresh)
        XCTAssertEqual(fresh?.isStale, false)
        XCTAssertEqual(fresh?.detail.chapters.count, 1)
        XCTAssertEqual(fresh?.detail.chapters.first?.formattedDate, detail.chapters.first?.formattedDate)

        let stale = await cache.loadDetail(for: mangaId, softTTL: -1, hardTTL: 3600)
        XCTAssertEqual(stale?.isStale, true)

        let expired = await cache.loadDetail(for: mangaId, softTTL: -1, hardTTL: -1)
        XCTAssertNil(expired)
    }

    @MainActor
    func testDownloadManagerO1CountersAndLookup() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yume_dm_o1_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sampleFile = tempDir.appendingPathComponent("ch1.cbz")
        try Data([0x50, 0x4B, 0x05, 0x06]).write(to: sampleFile)

        let initialRecord = LocalDownloadRecord(
            id: "src::ch1",
            sourceKey: "src",
            sourceName: "MangaDex",
            mangaTitle: "Berserk",
            chapterName: "Capitolo 1",
            chapterUrl: "ch1",
            format: .cbz,
            outputPath: sampleFile.path,
            fileSizeBytes: 4,
            pageCount: 1
        )
        let encoded = try JSONEncoder().encode([initialRecord])
        try encoded.write(to: tempDir.appendingPathComponent("downloads.json"))

        let dm = DownloadManager(baseDirectory: tempDir)
        XCTAssertEqual(dm.downloadedCount(sourceKey: "src", mangaTitle: "Berserk"), 1)
        XCTAssertEqual(dm.recordForChapter(sourceKey: "src", chapterUrl: "ch1")?.chapterName, "Capitolo 1")
        XCTAssertEqual(dm.downloadedCount(sourceKey: "src", mangaTitle: "Altro"), 0)

        dm.removeLocalRecord(id: "src::ch1", deleteFromDisk: false)
        dm.flushSync()
        XCTAssertEqual(dm.downloadedCount(sourceKey: "src", mangaTitle: "Berserk"), 0)
        XCTAssertNil(dm.recordForChapter(sourceKey: "src", chapterUrl: "ch1"))

        let reloaded = DownloadManager(baseDirectory: tempDir)
        XCTAssertTrue(reloaded.localRecords.isEmpty)
    }

    @MainActor
    func testReadingProgressDebouncedWriteAndFlushSync() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yume_prog_debounce_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "yume.debounce.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ReadingProgressStore(baseDirectory: tempDir, userDefaults: defaults)
        for p in 0...5 {
            store.saveProgress(
                chapterId: "src::ch1",
                seriesKey: "src::series",
                chapterName: "Capitolo 1",
                pageIndex: p,
                totalPages: 24
            )
        }
        store.flushSync()

        let reloaded = ReadingProgressStore(baseDirectory: tempDir, userDefaults: defaults)
        XCTAssertEqual(reloaded.progress(for: "src::ch1")?.lastPageIndex, 5)
    }
}
