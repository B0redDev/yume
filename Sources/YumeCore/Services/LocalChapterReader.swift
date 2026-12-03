import AppKit
import Foundation
import PDFKit
import zlib

public enum ChapterReaderError: LocalizedError, Sendable {
    case fileNotFound(String)
    case invalidArchive(String)
    case unsupportedCompression(UInt16)
    case decompressionFailed
    case noReadablePages

    public var errorDescription: String? {
        switch self {
        case .fileNotFound(let path):
            return L10n.text("Chapter file not found: \(path).")
        case .invalidArchive(let detail):
            return L10n.text("Invalid or damaged CBZ archive (\(detail)).")
        case .unsupportedCompression(let method):
            return L10n.text("Unsupported compression method (ZIP \(Int(method))).")
        case .decompressionFailed:
            return L10n.text("Could not decompress a page from the archive.")
        case .noReadablePages:
            return L10n.text("This chapter contains no readable pages.")
        }
    }
}

public struct CBZEntryDescriptor: Hashable, Sendable {
    public let name: String
    public let compressionMethod: UInt16
    public let compressedSize: Int
    public let uncompressedSize: Int
    public let localHeaderOffset: Int

    public init(
        name: String,
        compressionMethod: UInt16,
        compressedSize: Int,
        uncompressedSize: Int,
        localHeaderOffset: Int
    ) {
        self.name = name
        self.compressionMethod = compressionMethod
        self.compressedSize = compressedSize
        self.uncompressedSize = uncompressedSize
        self.localHeaderOffset = localHeaderOffset
    }
}

public enum LocalImageFormat {
    public static let supportedExtensions: Set<String> = [
        "jpg", "jpeg", "png", "webp", "gif", "bmp", "tif", "tiff", "heic", "avif"
    ]

    public static func isSupportedImagePath(_ path: String) -> Bool {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        return supportedExtensions.contains(ext)
    }
}

/// Pure Swift ZIP/CBZ reader supporting STORE (0) and DEFLATE (8 via `zlib`) via Central Directory parsing.
public enum CBZReader {
    private static let eocdSignature: UInt32 = 0x06054B50
    private static let centralDirSignature: UInt32 = 0x02014B50
    private static let localHeaderSignature: UInt32 = 0x04034B50

    public static func listImageEntries(at url: URL) throws -> [CBZEntryDescriptor] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ChapterReaderError.fileNotFound(url.path)
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 22 else {
            throw ChapterReaderError.invalidArchive(L10n.text("file too small"))
        }

        let eocdOffset = try findEndOfCentralDirectory(in: data)
        let entryCount = Int(data.readUInt16LE(at: eocdOffset + 10))
        let centralDirSize = Int(data.readUInt32LE(at: eocdOffset + 12))
        let centralDirOffset = Int(data.readUInt32LE(at: eocdOffset + 16))

        guard centralDirOffset >= 0,
              centralDirSize >= 0,
              centralDirOffset + centralDirSize <= eocdOffset else {
            throw ChapterReaderError.invalidArchive(L10n.text("invalid central directory"))
        }

        var descriptors: [CBZEntryDescriptor] = []
        descriptors.reserveCapacity(entryCount)

        var cursor = centralDirOffset
        let limit = centralDirOffset + centralDirSize
        for _ in 0..<entryCount {
            guard cursor + 46 <= limit else { break }
            let sig = data.readUInt32LE(at: cursor)
            guard sig == centralDirSignature else {
                throw ChapterReaderError.invalidArchive(L10n.text("unrecognized central directory entry"))
            }

            let method = data.readUInt16LE(at: cursor + 10)
            let compressedSize = Int(data.readUInt32LE(at: cursor + 20))
            let uncompressedSize = Int(data.readUInt32LE(at: cursor + 24))
            let nameLen = Int(data.readUInt16LE(at: cursor + 28))
            let extraLen = Int(data.readUInt16LE(at: cursor + 30))
            let commentLen = Int(data.readUInt16LE(at: cursor + 32))
            let localHeaderOffset = Int(data.readUInt32LE(at: cursor + 42))

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            let nextCursor = nameEnd + extraLen + commentLen
            guard nextCursor <= limit else {
                throw ChapterReaderError.invalidArchive(L10n.text("truncated central directory entry"))
            }

            let nameData = data[nameStart..<nameEnd]
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? ""

            cursor = nextCursor

            if shouldIncludeImageEntry(named: name) {
                descriptors.append(CBZEntryDescriptor(
                    name: name,
                    compressionMethod: method,
                    compressedSize: compressedSize,
                    uncompressedSize: uncompressedSize,
                    localHeaderOffset: localHeaderOffset
                ))
            }
        }

        return descriptors.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    public static func extractData(for entry: CBZEntryDescriptor, from url: URL) throws -> Data {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ChapterReaderError.fileNotFound(url.path)
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let offset = entry.localHeaderOffset
        guard offset >= 0, offset + 30 <= data.count else {
            throw ChapterReaderError.invalidArchive(L10n.text("local header out of bounds"))
        }
        guard data.readUInt32LE(at: offset) == localHeaderSignature else {
            throw ChapterReaderError.invalidArchive(L10n.text("invalid local header signature"))
        }

        let localNameLen = Int(data.readUInt16LE(at: offset + 26))
        let localExtraLen = Int(data.readUInt16LE(at: offset + 28))
        let payloadStart = offset + 30 + localNameLen + localExtraLen
        let payloadEnd = payloadStart + entry.compressedSize

        guard payloadStart >= 0, payloadEnd <= data.count, payloadStart <= payloadEnd else {
            throw ChapterReaderError.invalidArchive(L10n.text("compressed data out of bounds"))
        }

        let payload = data[payloadStart..<payloadEnd]
        switch entry.compressionMethod {
        case 0:
            return Data(payload)
        case 8:
            return try inflateRawDeflate(Data(payload), expectedSize: entry.uncompressedSize)
        default:
            throw ChapterReaderError.unsupportedCompression(entry.compressionMethod)
        }
    }

    private static func findEndOfCentralDirectory(in data: Data) throws -> Int {
        let minOffset = max(0, data.count - 65_557)
        let start = data.count - 22
        guard start >= minOffset else {
            throw ChapterReaderError.invalidArchive(L10n.text("missing end-of-archive signature"))
        }

        for pos in stride(from: start, through: minOffset, by: -1) {
            if data.readUInt32LE(at: pos) == eocdSignature {
                let commentLen = Int(data.readUInt16LE(at: pos + 20))
                let cdSize = Int(data.readUInt32LE(at: pos + 12))
                let cdOffset = Int(data.readUInt32LE(at: pos + 16))
                if pos + 22 + commentLen <= data.count && cdOffset + cdSize <= pos {
                    return pos
                }
            }
        }
        throw ChapterReaderError.invalidArchive(L10n.text("missing end-of-archive signature"))
    }

    private static func shouldIncludeImageEntry(named name: String) -> Bool {
        guard !name.isEmpty, !name.hasSuffix("/") else { return false }
        if name.hasPrefix("__MACOSX/") || name.contains("/__MACOSX/") { return false }
        let lastComponent = (name as NSString).lastPathComponent
        if lastComponent.hasPrefix("._") || lastComponent.hasPrefix(".") { return false }
        return LocalImageFormat.isSupportedImagePath(name)
    }

    private static func inflateRawDeflate(_ compressed: Data, expectedSize: Int) throws -> Data {
        if compressed.isEmpty {
            return Data()
        }

        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, Int32(-15), zlibVersion(), Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else {
            throw ChapterReaderError.decompressionFailed
        }
        defer { inflateEnd(&stream) }

        let chunkSize = max(32_768, min(expectedSize > 0 ? expectedSize : 65_536, 1_048_576))
        var output = Data()
        if expectedSize > 0 {
            output.reserveCapacity(expectedSize)
        }
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        let inflateResult: Int32 = compressed.withUnsafeBytes { srcRaw in
            guard let srcBase = srcRaw.bindMemory(to: Bytef.self).baseAddress else {
                return Z_DATA_ERROR
            }
            stream.next_in = UnsafeMutablePointer(mutating: srcBase)
            stream.avail_in = uInt(compressed.count)

            while true {
                let status: Int32 = buffer.withUnsafeMutableBytes { dstRaw in
                    guard let dstBase = dstRaw.bindMemory(to: Bytef.self).baseAddress else {
                        return Z_MEM_ERROR
                    }
                    stream.next_out = dstBase
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }

                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(buffer, count: produced)
                }

                if status == Z_STREAM_END {
                    return Z_STREAM_END
                }
                if status == Z_OK {
                    continue
                }
                if status == Z_BUF_ERROR && stream.avail_out == 0 {
                    continue
                }
                return status
            }
        }

        guard inflateResult == Z_STREAM_END else {
            throw ChapterReaderError.decompressionFailed
        }
        return output
    }
}

public enum PDFChapterReader {
    public static func pageCount(at url: URL) throws -> Int {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ChapterReaderError.fileNotFound(url.path)
        }
        guard let doc = PDFDocument(url: url), doc.pageCount > 0 else {
            throw ChapterReaderError.noReadablePages
        }
        return doc.pageCount
    }

    public static func renderPage(at index: Int, from url: URL, maxDimension: CGFloat = 2400) -> NSImage? {
        guard let doc = PDFDocument(url: url),
              let page = doc.page(at: index) else {
            return nil
        }

        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }

        let rotation = ((page.rotation % 360) + 360) % 360
        let orientedSize = (rotation == 90 || rotation == 270)
            ? CGSize(width: bounds.height, height: bounds.width)
            : bounds.size

        let maxSide = max(orientedSize.width, orientedSize.height)
        guard maxSide > 0 else { return nil }
        let scale = max(0.5, min(2.0, maxDimension / maxSide))

        let pixelWidth = max(1, Int((orientedSize.width * scale).rounded()))
        let pixelHeight = max(1, Int((orientedSize.height * scale).rounded()))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))

        ctx.saveGState()
        ctx.scaleBy(x: scale, y: scale)
        ctx.concatenate(page.transform(for: .mediaBox))
        page.draw(with: .mediaBox, to: ctx)
        ctx.restoreGState()

        guard let cgImage = ctx.makeImage() else { return nil }
        return NSImage(cgImage: cgImage, size: orientedSize)
    }
}

public enum FolderChapterReader {
    public static func listImageURLs(at directoryURL: URL) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directoryURL.path) else {
            throw ChapterReaderError.fileNotFound(directoryURL.path)
        }
        let urls = try FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        let imageURLs = urls.filter { url in
            let isFile = (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? true
            return isFile && LocalImageFormat.isSupportedImagePath(url.lastPathComponent)
        }
        return imageURLs.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }
}

public enum ReaderPageItem: Identifiable, Hashable, Sendable {
    case remote(index: Int, page: PageItem, headers: [String: String], baseUrl: String)
    case cbz(index: Int, url: URL, entry: CBZEntryDescriptor)
    case pdf(index: Int, url: URL, pdfPageIndex: Int)
    case file(index: Int, url: URL)

    public var index: Int {
        switch self {
        case .remote(let index, _, _, _): return index
        case .cbz(let index, _, _): return index
        case .pdf(let index, _, _): return index
        case .file(let index, _): return index
        }
    }

    public var id: String {
        switch self {
        case .remote(let index, let page, _, _): return "remote::\(index)::\(page.url)"
        case .cbz(let index, let url, let entry): return "cbz::\(index)::\(url.path)::\(entry.name)"
        case .pdf(let index, let url, let pageIdx): return "pdf::\(index)::\(url.path)::\(pageIdx)"
        case .file(let index, let url): return "file::\(index)::\(url.path)"
        }
    }
}

/// Thread-safe, bounded LRU page image cache and deduplicated loader for remote and local chapters.
public actor ReaderPageCache {
    private let session: URLSession
    private let maxEntries: Int
    private var entries: [String: NSImage] = [:]
    private var lruOrder: [String] = []
    private var inFlight: [String: Task<NSImage?, Never>] = [:]

    private static let defaultUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    public init(maxEntries: Int = 45, session: URLSession? = nil) {
        self.maxEntries = max(12, maxEntries)
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 25
            cfg.timeoutIntervalForResource = 60
            cfg.httpCookieStorage = HTTPCookieStorage.shared
            cfg.httpShouldSetCookies = true

            let cachesBase = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let cacheURL = cachesBase
                .appendingPathComponent("Yume", isDirectory: true)
                .appendingPathComponent("ReaderHTTP", isDirectory: true)
            cfg.urlCache = URLCache(
                memoryCapacity: 30 * 1024 * 1024,
                diskCapacity: 250 * 1024 * 1024,
                directory: cacheURL
            )
            cfg.requestCachePolicy = .useProtocolCachePolicy
            self.session = URLSession(configuration: cfg)
        }
    }

    public func cachedImage(chapterId: String, pageIndex: Int) -> NSImage? {
        let key = cacheKey(chapterId: chapterId, pageIndex: pageIndex)
        guard let hit = entries[key] else { return nil }
        touchKey(key)
        return hit
    }

    public func loadImage(for item: ReaderPageItem, chapterId: String, forceReload: Bool = false) async -> NSImage? {
        let key = cacheKey(chapterId: chapterId, pageIndex: item.index)
        if !forceReload, let hit = entries[key] {
            touchKey(key)
            return hit
        }

        if let existingTask = inFlight[key], !forceReload {
            return await existingTask.value
        }

        let session = self.session
        let task = Task<NSImage?, Never> {
            switch item {
            case .remote(_, let page, let headers, let baseUrl):
                return await Self.fetchRemoteImage(page: page, headers: headers, baseUrl: baseUrl, session: session)
            case .cbz(_, let url, let entry):
                return await Task.detached(priority: .userInitiated) {
                    guard let data = try? CBZReader.extractData(for: entry, from: url) else { return nil }
                    return ImageDecoder.decodeFullPage(data: data)
                }.value
            case .pdf(_, let url, let pdfPageIndex):
                return await Task.detached(priority: .userInitiated) {
                    PDFChapterReader.renderPage(at: pdfPageIndex, from: url)
                }.value
            case .file(_, let url):
                return await Task.detached(priority: .userInitiated) {
                    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
                    return ImageDecoder.decodeFullPage(data: data)
                }.value
            }
        }

        inFlight[key] = task
        let image = await task.value
        inFlight.removeValue(forKey: key)

        if let image {
            store(image, forKey: key)
        }
        return image
    }

    public func clear(chapterId: String) {
        let prefix = "\(chapterId)::"
        entries.keys.filter { $0.hasPrefix(prefix) }.forEach { entries.removeValue(forKey: $0) }
        lruOrder.removeAll { $0.hasPrefix(prefix) }
        for (k, task) in inFlight where k.hasPrefix(prefix) {
            task.cancel()
            inFlight.removeValue(forKey: k)
        }
    }

    public func clearAll() {
        entries.removeAll()
        lruOrder.removeAll()
        inFlight.values.forEach { $0.cancel() }
        inFlight.removeAll()
    }

    private func cacheKey(chapterId: String, pageIndex: Int) -> String {
        "\(chapterId)::\(pageIndex)"
    }

    private func touchKey(_ key: String) {
        if let idx = lruOrder.firstIndex(of: key) {
            lruOrder.remove(at: idx)
        }
        lruOrder.append(key)
    }

    private func store(_ image: NSImage, forKey key: String) {
        entries[key] = image
        touchKey(key)
        while lruOrder.count > maxEntries {
            let evicted = lruOrder.removeFirst()
            entries.removeValue(forKey: evicted)
        }
    }

    private static func fetchRemoteImage(
        page: PageItem,
        headers: [String: String],
        baseUrl: String,
        session: URLSession
    ) async -> NSImage? {
        let trimmed = page.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let resolvedString: String
        if trimmed.hasPrefix("//") {
            resolvedString = "https:" + trimmed
        } else if !trimmed.hasPrefix("http"),
                  let base = URL(string: baseUrl),
                  let resolved = URL(string: trimmed, relativeTo: base) {
            resolvedString = resolved.absoluteString
        } else {
            resolvedString = trimmed
        }

        guard let url = URL(string: resolvedString) else { return nil }
        var req = URLRequest(url: url)
        for (k, v) in headers where !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            req.setValue(v, forHTTPHeaderField: k)
        }
        if req.value(forHTTPHeaderField: "User-Agent") == nil {
            req.setValue(defaultUserAgent, forHTTPHeaderField: "User-Agent")
        }
        if req.value(forHTTPHeaderField: "Referer") == nil, !baseUrl.isEmpty {
            req.setValue(baseUrl, forHTTPHeaderField: "Referer")
        }

        for attempt in 0..<2 {
            if Task.isCancelled { return nil }
            do {
                let (data, response) = try await session.data(for: req)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    if attempt == 0 {
                        try? await Task.sleep(for: .milliseconds(350))
                        continue
                    }
                    return nil
                }
                if let img = ImageDecoder.decodeFullPage(data: data) {
                    return img
                }
                return nil
            } catch {
                if attempt == 0 && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(350))
                    continue
                }
                return nil
            }
        }
        return nil
    }
}

private extension Data {
    func readUInt16LE(at offset: Int) -> UInt16 {
        let b0 = UInt16(self[offset])
        let b1 = UInt16(self[offset + 1]) << 8
        return b0 | b1
    }

    func readUInt32LE(at offset: Int) -> UInt32 {
        let b0 = UInt32(self[offset])
        let b1 = UInt32(self[offset + 1]) << 8
        let b2 = UInt32(self[offset + 2]) << 16
        let b3 = UInt32(self[offset + 3]) << 24
        return b0 | b1 | b2 | b3
    }
}
