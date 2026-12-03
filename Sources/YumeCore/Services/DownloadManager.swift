import Foundation
import Observation

@MainActor
@Observable
public final class DownloadManager {
    public private(set) var tasks: [DownloadTaskItem] = [] {
        didSet { rebuildTasksIndex() }
    }
    public private(set) var localRecords: [LocalDownloadRecord] = [] {
        didSet { rebuildRecordsIndex() }
    }

    public var exportFormat: ExportFormat {
        didSet { UserDefaults.standard.set(exportFormat.rawValue, forKey: "yume.exportFormat") }
    }

    public var destinationURL: URL {
        didSet { UserDefaults.standard.set(destinationURL.path, forKey: "yume.destinationPath") }
    }

    public var maxConcurrentDownloads: Int {
        didSet {
            UserDefaults.standard.set(maxConcurrentDownloads, forKey: "yume.maxConcurrent")
            pumpQueue()
        }
    }

    public var isGloballyPaused: Bool = false

    private let recordsFile: URL
    private let session: URLSession
    private let ioQueue = DispatchQueue(label: "dev.yume.downloads.io", qos: .utility)
    private var tasksById: [String: DownloadTaskItem] = [:]
    private var recordsById: [String: LocalDownloadRecord] = [:]
    private var downloadedCountByMangaKey: [String: Int] = [:]
    private var runningSwiftTasks: [String: Task<Void, Never>] = [:]
    private var runtimeProvider: ((String) async throws -> JSExtensionRuntime)?

    private static let defaultUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    private static let defaultExportFormat: ExportFormat = .cbz
    private static let defaultDestinationURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Manga", isDirectory: true)
    private static let defaultConcurrency = 2

    public init(baseDirectory: URL? = nil, session: URLSession? = nil) {
        let dir: URL
        if let baseDirectory {
            dir = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            dir = appSupport.appendingPathComponent("Yume", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.recordsFile = dir.appendingPathComponent("downloads.json")

        if let rawFmt = UserDefaults.standard.string(forKey: "yume.exportFormat"),
           let fmt = ExportFormat(rawValue: rawFmt) {
            self.exportFormat = fmt
        } else {
            self.exportFormat = Self.defaultExportFormat
        }

        if let savedPath = UserDefaults.standard.string(forKey: "yume.destinationPath"), !savedPath.isEmpty {
            self.destinationURL = URL(fileURLWithPath: savedPath, isDirectory: true)
        } else {
            self.destinationURL = Self.defaultDestinationURL
        }

        let savedConcurrency = UserDefaults.standard.integer(forKey: "yume.maxConcurrent")
        self.maxConcurrentDownloads = (1...4).contains(savedConcurrency) ? savedConcurrency : Self.defaultConcurrency

        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 30
            cfg.timeoutIntervalForResource = 120
            cfg.httpCookieStorage = HTTPCookieStorage.shared
            cfg.httpShouldSetCookies = true
            self.session = URLSession(configuration: cfg)
        }

        loadLocalRecords()
    }

    public func resetPreferences() {
        exportFormat = Self.defaultExportFormat
        destinationURL = Self.defaultDestinationURL
        if maxConcurrentDownloads != Self.defaultConcurrency {
            maxConcurrentDownloads = Self.defaultConcurrency
        }
    }

    // MARK: - Derived Counters

    public var activeCount: Int {
        tasks.filter { $0.state.isActive || $0.state == .paused }.count
    }

    public var downloadingCount: Int {
        tasks.filter {
            switch $0.state {
            case .fetchingPages, .downloading, .packaging: return true
            default: return false
            }
        }.count
    }

    public var aggregateBytesPerSecond: Double {
        guard !isGloballyPaused else { return 0 }
        return tasks.reduce(0) { acc, item in
            if case .downloading = item.state { return acc + item.bytesPerSecond }
            return acc
        }
    }

    public var formattedAggregateSpeed: String {
        let bps = aggregateBytesPerSecond
        guard bps > 0 else { return L10n.text("Ready") }
        let mb = bps / (1024.0 * 1024.0)
        if mb >= 1.0 { return String(format: "%.1f MB/s", locale: Locale.current, mb) }
        return String(format: "%.0f KB/s", locale: Locale.current, bps / 1024.0)
    }

    public var overallActiveProgress: Double {
        let active = tasks.filter { $0.state.isActive }
        guard !active.isEmpty else { return 0 }
        let sum = active.reduce(0.0) { $0 + $1.progress }
        return sum / Double(active.count)
    }

    public func taskForChapter(sourceKey: String, chapterUrl: String) -> DownloadTaskItem? {
        tasksById["\(sourceKey)::\(chapterUrl)"]
    }

    public func recordForChapter(sourceKey: String, chapterUrl: String) -> LocalDownloadRecord? {
        recordsById["\(sourceKey)::\(chapterUrl)"]
    }

    public func downloadedCount(sourceKey: String, mangaTitle: String) -> Int {
        downloadedCountByMangaKey["\(sourceKey)::\(mangaTitle)"] ?? 0
    }

    private func rebuildTasksIndex() {
        var map: [String: DownloadTaskItem] = [:]
        map.reserveCapacity(tasks.count)
        for item in tasks {
            map[item.id] = item
        }
        tasksById = map
    }

    private func rebuildRecordsIndex() {
        var byId: [String: LocalDownloadRecord] = [:]
        var counts: [String: Int] = [:]
        byId.reserveCapacity(localRecords.count)
        for rec in localRecords {
            byId[rec.id] = rec
            counts["\(rec.sourceKey)::\(rec.mangaTitle)", default: 0] += 1
        }
        recordsById = byId
        downloadedCountByMangaKey = counts
    }

    // MARK: - Queue Controls

    public func enqueue(
        chapters: [ChapterInfo],
        manga: MangaSummary,
        author: String = "",
        format: ExportFormat? = nil,
        runtimeProvider: @escaping (String) async throws -> JSExtensionRuntime
    ) {
        self.runtimeProvider = runtimeProvider
        let fmt = format ?? exportFormat

        for ch in chapters {
            let id = "\(manga.sourceKey)::\(ch.url)"
            if let idx = tasks.firstIndex(where: { $0.id == id }) {
                if case .failed = tasks[idx].state {
                    tasks[idx].state = .queued
                    tasks[idx].pagesDone = 0
                    tasks[idx].totalPages = 0
                    tasks[idx].bytesPerSecond = 0
                    tasks[idx].format = fmt
                } else if tasks[idx].state == .paused {
                    tasks[idx].state = .queued
                }
                continue
            }

            let item = DownloadTaskItem(
                sourceKey: manga.sourceKey,
                sourceName: manga.sourceName,
                mangaTitle: manga.name,
                mangaLink: manga.link,
                coverUrl: manga.imageUrl,
                chapterName: ch.name,
                chapterUrl: ch.url,
                format: fmt
            )
            tasks.append(item)
        }

        pumpQueue(author: author)
    }

    public func pause(taskId: String) {
        runningSwiftTasks[taskId]?.cancel()
        runningSwiftTasks.removeValue(forKey: taskId)
        if let idx = tasks.firstIndex(where: { $0.id == taskId }) {
            if tasks[idx].state.isActive {
                tasks[idx].state = .paused
                tasks[idx].bytesPerSecond = 0
            }
        }
        pumpQueue()
    }

    public func resume(taskId: String) {
        if let idx = tasks.firstIndex(where: { $0.id == taskId }), tasks[idx].state == .paused {
            tasks[idx].state = .queued
            isGloballyPaused = false
        }
        pumpQueue()
    }

    public func retry(taskId: String, runtimeProvider: ((String) async throws -> JSExtensionRuntime)? = nil) {
        if let runtimeProvider {
            self.runtimeProvider = runtimeProvider
        }
        if let idx = tasks.firstIndex(where: { $0.id == taskId }) {
            tasks[idx].state = .queued
            tasks[idx].pagesDone = 0
            tasks[idx].totalPages = 0
            tasks[idx].bytesPerSecond = 0
        }
        pumpQueue()
    }

    public func cancel(taskId: String) {
        runningSwiftTasks[taskId]?.cancel()
        runningSwiftTasks.removeValue(forKey: taskId)
        tasks.removeAll { $0.id == taskId }
        pumpQueue()
    }

    public func toggleGlobalPause() {
        isGloballyPaused.toggle()
        if isGloballyPaused {
            for item in tasks where item.state.isActive {
                runningSwiftTasks[item.id]?.cancel()
                runningSwiftTasks.removeValue(forKey: item.id)
                if let idx = tasks.firstIndex(where: { $0.id == item.id }),
                   tasks[idx].state != .queued {
                    tasks[idx].state = .paused
                    tasks[idx].bytesPerSecond = 0
                }
            }
        } else {
            for idx in tasks.indices where tasks[idx].state == .paused {
                tasks[idx].state = .queued
            }
            pumpQueue()
        }
    }

    public func clearCompleted() {
        tasks.removeAll { $0.state.isTerminalCompleted }
    }

    public func removeLocalRecord(id: String, trashFile: Bool = false) {
        if trashFile, let rec = localRecords.first(where: { $0.id == id }) {
            try? FileManager.default.trashItem(at: URL(fileURLWithPath: rec.outputPath), resultingItemURL: nil)
        }
        localRecords.removeAll { $0.id == id }
        saveLocalRecords()
    }

    // MARK: - Execution

    private func pumpQueue(author: String = "") {
        guard !isGloballyPaused, let runtimeProvider else { return }

        let currentlyRunning = runningSwiftTasks.count
        let slots = max(0, maxConcurrentDownloads - currentlyRunning)
        guard slots > 0 else { return }

        let queuedIds = tasks.filter { $0.state == .queued }.prefix(slots).map(\.id)
        for taskId in queuedIds {
            guard let item = tasks.first(where: { $0.id == taskId }) else { continue }
            let swiftTask = Task { [weak self] in
                guard let self else { return }
                await self.executeDownload(taskId: item.id, author: author, runtimeProvider: runtimeProvider)
            }
            runningSwiftTasks[taskId] = swiftTask
        }
    }

    private func executeDownload(
        taskId: String,
        author: String,
        runtimeProvider: (String) async throws -> JSExtensionRuntime
    ) async {
        defer {
            runningSwiftTasks.removeValue(forKey: taskId)
            pumpQueue()
        }

        guard let task = tasks.first(where: { $0.id == taskId }) else { return }
        updateTask(taskId) { $0.state = .fetchingPages }

        do {
            let runtime = try await runtimeProvider(task.sourceKey)
            try Task.checkCancellation()

            let pages = try await runtime.getPageList(url: task.chapterUrl)
            guard !pages.isEmpty else {
                updateTask(taskId) {
                    $0.state = .failed(L10n.text("No pages found."))
                    $0.bytesPerSecond = 0
                }
                return
            }

            let sourceHeaders = await runtime.getHeaders()
            let baseUrl = runtime.installedExtension.baseUrl

            updateTask(taskId) {
                $0.state = .downloading
                $0.totalPages = pages.count
                $0.pagesDone = 0
                $0.totalBytesDownloaded = 0
            }

            var payloads: [DownloadedPagePayload] = []
            payloads.reserveCapacity(pages.count)
            let startedAt = Date()
            var totalBytes: Int64 = 0

            // Download pages concurrently in groups of 4 for fast throughput without flooding CDNs.
            var index = 0
            let batchSize = 4
            while index < pages.count {
                try Task.checkCancellation()
                let upper = min(pages.count, index + batchSize)
                let slice = Array(pages[index..<upper])

                let batchResults = try await withThrowingTaskGroup(of: DownloadedPagePayload.self) { group in
                    for page in slice {
                        group.addTask { [session] in
                            try await Self.downloadPageWithRetry(
                                page: page,
                                sourceHeaders: sourceHeaders,
                                baseUrl: baseUrl,
                                session: session
                            )
                        }
                    }
                    var out: [DownloadedPagePayload] = []
                    for try await res in group {
                        out.append(res)
                    }
                    return out
                }

                for payload in batchResults {
                    payloads.append(payload)
                    totalBytes += Int64(payload.data.count)
                }

                let elapsed = max(0.25, Date().timeIntervalSince(startedAt))
                let speed = Double(totalBytes) / elapsed
                let doneCount = payloads.count
                let capturedBytes = totalBytes

                updateTask(taskId) {
                    $0.pagesDone = doneCount
                    $0.totalBytesDownloaded = capturedBytes
                    $0.bytesPerSecond = speed
                }

                index = upper
            }

            try Task.checkCancellation()
            updateTask(taskId) {
                $0.state = .packaging
                $0.bytesPerSecond = 0
            }

            let outputURL = buildOutputURL(for: task)
            let metadata = ComicMetadata(
                series: task.mangaTitle,
                chapter: task.chapterName,
                writer: author,
                sourceName: task.sourceName
            )

            let sortedPayloads = payloads.sorted { $0.index < $1.index }

            switch task.format {
            case .cbz:
                try CBZWriter.write(pages: sortedPayloads, metadata: metadata, to: outputURL)
            case .pdf:
                try PDFWriter.write(pages: sortedPayloads, to: outputURL)
            case .folder:
                try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)
                for (idx, p) in sortedPayloads.enumerated() {
                    let ext = p.fileExtension.isEmpty ? "jpg" : p.fileExtension
                    let fileURL = outputURL.appendingPathComponent(String(format: "%03d.%@", idx + 1, ext))
                    try p.data.write(to: fileURL, options: .atomic)
                }
            }

            let finalSize = fileSizeBytes(at: outputURL)
            let record = LocalDownloadRecord(
                id: task.id,
                sourceKey: task.sourceKey,
                sourceName: task.sourceName,
                mangaTitle: task.mangaTitle,
                chapterName: task.chapterName,
                chapterUrl: task.chapterUrl,
                format: task.format,
                outputPath: outputURL.path,
                fileSizeBytes: finalSize,
                pageCount: sortedPayloads.count,
                coverUrl: task.coverUrl
            )

            localRecords.removeAll { $0.id == record.id }
            localRecords.insert(record, at: 0)
            saveLocalRecords()

            updateTask(taskId) {
                $0.state = .completed
                $0.outputPath = outputURL.path
                $0.bytesPerSecond = 0
            }
        } catch is CancellationError {
            // Leave state as `.paused` or removed as set by pause()/cancel().
        } catch {
            updateTask(taskId) {
                $0.state = .failed(error.localizedDescription)
                $0.bytesPerSecond = 0
            }
        }
    }

    private func updateTask(_ taskId: String, mutate: (inout DownloadTaskItem) -> Void) {
        if let idx = tasks.firstIndex(where: { $0.id == taskId }) {
            mutate(&tasks[idx])
        }
    }

    private func buildOutputURL(for task: DownloadTaskItem) -> URL {
        let mangaFolder = Self.sanitizeFilename(task.mangaTitle)
        let chapterBase = Self.sanitizeFilename(task.chapterName)
        let seriesDir = destinationURL.appendingPathComponent(mangaFolder, isDirectory: true)
        switch task.format {
        case .cbz:
            return seriesDir.appendingPathComponent("\(chapterBase).cbz")
        case .pdf:
            return seriesDir.appendingPathComponent("\(chapterBase).pdf")
        case .folder:
            return seriesDir.appendingPathComponent(chapterBase, isDirectory: true)
        }
    }

    private static func sanitizeFilename(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Untitled" : cleaned
    }

    private func fileSizeBytes(at url: URL) -> Int64 {
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? Int64,
           !(attrs[.type] as? FileAttributeType == .typeDirectory) {
            return size
        }
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
               let sz = values.fileSize {
                total += Int64(sz)
            }
        }
        return total
    }

    private static func downloadPageWithRetry(
        page: PageItem,
        sourceHeaders: [String: String],
        baseUrl: String,
        session: URLSession
    ) async throws -> DownloadedPagePayload {
        guard let url = URL(string: page.url) else {
            throw URLError(.badURL)
        }

        var req = URLRequest(url: url)
        for (k, v) in sourceHeaders where !v.isEmpty {
            req.setValue(v, forHTTPHeaderField: k)
        }
        for (k, v) in page.headers where !v.isEmpty {
            req.setValue(v, forHTTPHeaderField: k)
        }
        if req.value(forHTTPHeaderField: "User-Agent") == nil {
            req.setValue(Self.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        }
        if req.value(forHTTPHeaderField: "Referer") == nil && !baseUrl.isEmpty {
            req.setValue(baseUrl, forHTTPHeaderField: "Referer")
        }

        var lastError: Error = URLError(.cannotLoadFromNetwork)
        for attempt in 0..<3 {
            try Task.checkCancellation()
            do {
                let (data, response) = try await session.data(for: req)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw RepositoryError.httpStatus(http.statusCode, page.url)
                }
                guard !data.isEmpty else {
                    throw URLError(.zeroByteResource)
                }
                let ext = inferImageExtension(from: data, url: url, mimeType: (response as? HTTPURLResponse)?.mimeType)
                return DownloadedPagePayload(index: page.index, fileExtension: ext, data: data)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                if attempt < 2 {
                    try? await Task.sleep(nanoseconds: UInt64(350_000_000 * (attempt + 1)))
                }
            }
        }
        throw lastError
    }

    private static func inferImageExtension(from data: Data, url: URL, mimeType: String?) -> String {
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if data.count >= 12,
           data.prefix(4) == Data("RIFF".utf8),
           data.subdata(in: 8..<12) == Data("WEBP".utf8) {
            return "webp"
        }
        if let mime = mimeType?.lowercased() {
            if mime.contains("webp") { return "webp" }
            if mime.contains("png") { return "png" }
            if mime.contains("jpeg") || mime.contains("jpg") { return "jpg" }
        }
        let pathExt = url.pathExtension.lowercased()
        if ["jpg", "jpeg", "png", "webp", "avif"].contains(pathExt) {
            return pathExt == "jpeg" ? "jpg" : pathExt
        }
        return "jpg"
    }

    // MARK: - Local Records Persistence

    public func flushSync() {
        let snapshot = localRecords
        let target = recordsFile
        ioQueue.sync {
            Self.writeRecords(snapshot, to: target)
        }
    }

    private func loadLocalRecords() {
        guard let data = try? Data(contentsOf: recordsFile),
              let decoded = try? JSONDecoder().decode([LocalDownloadRecord].self, from: data) else {
            return
        }
        localRecords = decoded.filter { FileManager.default.fileExists(atPath: $0.outputPath) }
        rebuildRecordsIndex()
    }

    private func saveLocalRecords() {
        let snapshot = localRecords
        let target = recordsFile
        ioQueue.async {
            Self.writeRecords(snapshot, to: target)
        }
    }

    nonisolated private static func writeRecords(_ records: [LocalDownloadRecord], to url: URL) {
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
