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
    /// Derived, never persisted: records whose file is gone stay in `localRecords` so the user can relink them.
    public private(set) var unavailableRecordIds: Set<String> = []
    /// Orders availability observations: a scan applies only to records no newer direct observation touched.
    private var observationClock = 0
    private var observedAt: [String: Int] = [:]

    public var exportFormat: ExportFormat {
        didSet { defaults.set(exportFormat.rawValue, forKey: "yume.exportFormat") }
    }

    public var destinationURL: URL {
        didSet { defaults.set(destinationURL.path, forKey: "yume.destinationPath") }
    }

    public var maxConcurrentDownloads: Int {
        didSet {
            defaults.set(maxConcurrentDownloads, forKey: "yume.maxConcurrent")
            pumpQueue()
        }
    }

    public var isGloballyPaused: Bool = false

    private let recordsFile: URL
    private let queueFile: URL
    private let defaults: UserDefaults
    private let session: URLSession
    private let ioQueue = DispatchQueue(label: "dev.yume.downloads.io", qos: .utility)
    private var tasksById: [String: DownloadTaskItem] = [:]
    private var recordsById: [String: LocalDownloadRecord] = [:]
    private var downloadedCountByMangaKey: [String: Int] = [:]
    /// One entry per chapter that has a runner. Pause and cancel only ask a runner to stop: the entry stays until it has
    /// really returned, so a resumed chapter never gets a second runner while the first one unwinds.
    private var runningSwiftTasks: [String: Task<Void, Never>] = [:]
    /// Set once by the store. A restored queue starts through it without a new `enqueue`.
    public var runtimeProvider: ((String) async throws -> JSExtensionRuntime)?

    private static let defaultUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    private static let defaultExportFormat: ExportFormat = .cbz
    private static let defaultDestinationURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Manga", isDirectory: true)
    private static let defaultConcurrency = 2

    public init(baseDirectory: URL? = nil, session: URLSession? = nil, userDefaults: UserDefaults = .standard) {
        self.defaults = userDefaults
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
        self.queueFile = dir.appendingPathComponent("download_queue.json")

        if let rawFmt = userDefaults.string(forKey: "yume.exportFormat"),
           let fmt = ExportFormat(rawValue: rawFmt) {
            self.exportFormat = fmt
        } else {
            self.exportFormat = Self.defaultExportFormat
        }

        if let savedPath = userDefaults.string(forKey: "yume.destinationPath"), !savedPath.isEmpty {
            self.destinationURL = URL(fileURLWithPath: savedPath, isDirectory: true)
        } else {
            self.destinationURL = Self.defaultDestinationURL
        }

        let savedConcurrency = userDefaults.integer(forKey: "yume.maxConcurrent")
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
        loadQueue()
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

    public func isAvailable(_ record: LocalDownloadRecord) -> Bool {
        !unavailableRecordIds.contains(record.id)
    }

    /// Available records only: callers must not be able to treat a missing file as readable.
    public func recordForChapter(sourceKey: String, chapterUrl: String) -> LocalDownloadRecord? {
        let id = "\(sourceKey)::\(chapterUrl)"
        return unavailableRecordIds.contains(id) ? nil : recordsById[id]
    }

    public func unavailableRecordForChapter(sourceKey: String, chapterUrl: String) -> LocalDownloadRecord? {
        let id = "\(sourceKey)::\(chapterUrl)"
        return unavailableRecordIds.contains(id) ? recordsById[id] : nil
    }

    /// `recordForChapter` by the full record id (`"<sourceKey>::<chapterUrl>"`, also a reading-progress chapter id).
    public func availableRecord(id: String) -> LocalDownloadRecord? {
        unavailableRecordIds.contains(id) ? nil : recordsById[id]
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
            if !unavailableRecordIds.contains(rec.id) {
                counts["\(rec.sourceKey)::\(rec.mangaTitle)", default: 0] += 1
            }
        }
        recordsById = byId
        downloadedCountByMangaKey = counts
        if !unavailableRecordIds.isSubset(of: byId.keys) {
            unavailableRecordIds.formIntersection(byId.keys)
        }
    }

    // MARK: - Queue Controls

    public func enqueue(
        chapters: [ChapterInfo],
        manga: MangaSummary,
        author: String = "",
        format: ExportFormat? = nil
    ) {
        let fmt = format ?? exportFormat

        for ch in chapters {
            let id = "\(manga.sourceKey)::\(ch.url)"
            if let idx = tasks.firstIndex(where: { $0.id == id }) {
                switch tasks[idx].state {
                case .failed:
                    requeue(idx, format: fmt, author: author)
                case .completed where !hasLiveRecord(id: id, format: fmt):
                    // Another format (or the file is gone) is a new artifact, without waiting for "Clear completed".
                    requeue(idx, format: fmt, author: author)
                case .paused:
                    tasks[idx].state = .queued
                default:
                    break
                }
                continue
            }
            if hasLiveRecord(id: id, format: fmt) { continue }

            let item = DownloadTaskItem(
                sourceKey: manga.sourceKey,
                sourceName: manga.sourceName,
                mangaTitle: manga.name,
                mangaLink: manga.link,
                coverUrl: manga.imageUrl,
                chapterName: ch.name,
                chapterUrl: ch.url,
                format: fmt,
                author: author
            )
            tasks.append(item)
        }

        saveQueue()
        pumpQueue()
    }

    public func pause(taskId: String) {
        runningSwiftTasks[taskId]?.cancel()
        if let idx = tasks.firstIndex(where: { $0.id == taskId }) {
            if tasks[idx].state.isActive {
                tasks[idx].state = .paused
                tasks[idx].bytesPerSecond = 0
            }
        }
        saveQueue()
        pumpQueue()
    }

    public func resume(taskId: String) {
        if let idx = tasks.firstIndex(where: { $0.id == taskId }), tasks[idx].state == .paused {
            tasks[idx].state = .queued
        }
        saveQueue()
        pumpQueue()
    }

    public func retry(taskId: String) {
        if let idx = tasks.firstIndex(where: { $0.id == taskId }) {
            requeue(idx)
        }
        saveQueue()
        pumpQueue()
    }

    public func cancel(taskId: String) {
        runningSwiftTasks[taskId]?.cancel()
        tasks.removeAll { $0.id == taskId }
        saveQueue()
        pumpQueue()
    }

    /// A suspension, not a pause: running chapters go back to the queue (they restart from page 1 anyway) and a chapter
    /// the user paused by hand stays paused through the whole cycle.
    public func toggleGlobalPause() {
        isGloballyPaused.toggle()
        if isGloballyPaused {
            for idx in tasks.indices where tasks[idx].state.isActive && tasks[idx].state != .queued {
                runningSwiftTasks[tasks[idx].id]?.cancel()
                requeue(idx)
            }
        } else {
            pumpQueue()
        }
        saveQueue()
    }

    private func requeue(_ idx: Int, format: ExportFormat? = nil, author: String? = nil) {
        tasks[idx].state = .queued
        tasks[idx].pagesDone = 0
        tasks[idx].totalPages = 0
        tasks[idx].totalBytesDownloaded = 0
        tasks[idx].bytesPerSecond = 0
        tasks[idx].outputPath = nil
        if let format { tasks[idx].format = format }
        if let author { tasks[idx].author = author }
    }

    public func clearCompleted() {
        tasks.removeAll { $0.state.isTerminalCompleted }
    }

    public func removeLocalRecord(id: String, trashFile: Bool = false) {
        if trashFile, let rec = localRecords.first(where: { $0.id == id }) {
            try? FileManager.default.trashItem(at: URL(fileURLWithPath: rec.outputPath), resultingItemURL: nil)
        }
        localRecords.removeAll { $0.id == id }
        observedAt[id] = nil
        saveLocalRecords()
    }

    public func markUnavailable(recordId: String) {
        guard recordsById[recordId] != nil, !unavailableRecordIds.contains(recordId) else { return }
        stamp(recordId)
        unavailableRecordIds.insert(recordId)
        rebuildRecordsIndex()
        dropCompletedTasksOfUnavailableRecords()
    }

    /// Runs the stat calls off the main actor. Per record, the newest observation wins: a scan never
    /// overwrites what a reader failure, a completed download or a relink saw after the scan started.
    public func refreshAvailability() async {
        observationClock += 1
        let started = observationClock
        let snapshot = localRecords.map { ($0.id, $0.outputPath) }
        let missing = await Task.detached(priority: .utility) {
            Set(snapshot.filter { !FileManager.default.fileExists(atPath: $0.1) }.map { $0.0 })
        }.value
        var next = unavailableRecordIds
        for (id, path) in snapshot where recordsById[id]?.outputPath == path && observedAt[id, default: 0] < started {
            observedAt[id] = started
            if missing.contains(id) { next.insert(id) } else { next.remove(id) }
        }
        guard next != unavailableRecordIds else { return }
        unavailableRecordIds = next
        rebuildRecordsIndex()
        dropCompletedTasksOfUnavailableRecords()
    }

    public func relink(recordId: String, to url: URL) async throws {
        guard recordsById[recordId] != nil else { throw DownloadRelinkError.recordNotFound }
        let candidate = try await Task.detached(priority: .userInitiated) {
            try DownloadRelinkInspector.inspect(url)
        }.value
        // The list may have changed while the file was being read.
        guard let index = localRecords.firstIndex(where: { $0.id == recordId }) else {
            throw DownloadRelinkError.recordNotFound
        }
        let target = candidate.url.standardizedFileURL.path
        // shortcut: compares standardized paths only, so two symlink aliases of one file are not detected; upgrade if aliases ever matter.
        if let other = localRecords.first(where: {
            $0.id != recordId && URL(fileURLWithPath: $0.outputPath).standardizedFileURL.path == target
        }) {
            throw DownloadRelinkError.alreadyLinked(chapterName: other.chapterName)
        }
        stamp(recordId)
        unavailableRecordIds.remove(recordId)
        localRecords[index] = localRecords[index].relinked(to: candidate)
        saveLocalRecords()
    }

    private func stamp(_ id: String) {
        observationClock += 1
        observedAt[id] = observationClock
    }

    /// A finished task whose file is gone no longer counts as downloaded: dropping it lets the chapter be requested again.
    private func dropCompletedTasksOfUnavailableRecords() {
        let stale = { (task: DownloadTaskItem) in task.state.isTerminalCompleted && self.unavailableRecordIds.contains(task.id) }
        if tasks.contains(where: stale) { tasks.removeAll(where: stale) }
    }

    // MARK: - Execution

    /// Starts what `init` restored from `download_queue.json`; call once `runtimeProvider` is set.
    public func startRestoredQueue() { pumpQueue() }

    private func pumpQueue() {
        guard !isGloballyPaused, let runtimeProvider else { return }

        var slots = maxConcurrentDownloads - runningSwiftTasks.count
        for idx in tasks.indices where slots > 0 && tasks[idx].state == .queued && runningSwiftTasks[tasks[idx].id] == nil {
            slots -= 1
            let taskId = tasks[idx].id
            // Claimed here, not when the runner starts: a second pump can't pick the same chapter in between.
            tasks[idx].state = .fetchingPages
            runningSwiftTasks[taskId] = Task { [weak self] in
                guard let self else { return }
                await self.executeDownload(taskId: taskId, runtimeProvider: runtimeProvider)
            }
        }
    }

    private func executeDownload(
        taskId: String,
        runtimeProvider: (String) async throws -> JSExtensionRuntime
    ) async {
        defer {
            runningSwiftTasks.removeValue(forKey: taskId)
            pumpQueue()
        }

        guard !Task.isCancelled, let task = tasks.first(where: { $0.id == taskId }) else { return }

        do {
            let runtime = try await runtimeProvider(task.sourceKey)
            try Task.checkCancellation()

            let pages = try await runtime.getPageList(url: task.chapterUrl)
            try Task.checkCancellation()
            guard !pages.isEmpty else {
                updateTask(taskId) {
                    $0.state = .failed(L10n.text("No pages found."))
                    $0.bytesPerSecond = 0
                }
                saveQueue()
                return
            }

            let sourceHeaders = await runtime.getHeaders()
            try Task.checkCancellation()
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

            let metadata = ComicMetadata(
                series: task.mangaTitle,
                chapter: task.chapterName,
                writer: task.author,
                sourceName: task.sourceName
            )

            let sortedPayloads = payloads.sorted { $0.index < $1.index }

            let outputURL = try publish(task) { staged in
                switch task.format {
                case .cbz:
                    try CBZWriter.write(pages: sortedPayloads, metadata: metadata, to: staged)
                case .pdf:
                    try PDFWriter.write(pages: sortedPayloads, to: staged)
                case .folder:
                    try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
                    for (idx, p) in sortedPayloads.enumerated() {
                        let ext = p.fileExtension.isEmpty ? "jpg" : p.fileExtension
                        let fileURL = staged.appendingPathComponent(String(format: "%03d.%@", idx + 1, ext))
                        try p.data.write(to: fileURL, options: .atomic)
                    }
                }
            }

            let finalSize = Self.fileSizeBytes(at: outputURL)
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

            completeDownload(taskId: taskId, record: record)
        } catch is CancellationError {
            // pause(), cancel() and the global suspension already set the state.
        } catch where Task.isCancelled {
            // URLSession reports a cancelled request as URLError.cancelled, not CancellationError.
        } catch {
            updateTask(taskId) {
                $0.state = .failed(error.localizedDescription)
                $0.bytesPerSecond = 0
            }
            saveQueue()
        }
    }

    func completeDownload(taskId: String, record: LocalDownloadRecord) {
        stamp(record.id)
        unavailableRecordIds.remove(record.id)
        localRecords.removeAll { $0.id == record.id }
        localRecords.insert(record, at: 0)
        saveLocalRecords()

        updateTask(taskId) {
            $0.state = .completed
            $0.outputPath = record.outputPath
            $0.bytesPerSecond = 0
        }
        saveQueue()
    }

    /// A cancelled runner writes nothing: its chapter was paused, cancelled or suspended and may already be someone else's.
    private func updateTask(_ taskId: String, mutate: (inout DownloadTaskItem) -> Void) {
        guard !Task.isCancelled, let idx = tasks.firstIndex(where: { $0.id == taskId }) else { return }
        mutate(&tasks[idx])
    }

    private func buildOutputURL(for task: DownloadTaskItem, attempt: Int = 1) -> URL {
        let mangaFolder = Self.sanitizeFilename(task.mangaTitle)
        let chapterBase = Self.sanitizeFilename(task.chapterName) + (attempt > 1 ? " (\(attempt))" : "")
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

    /// First name that is neither on disk nor claimed by another chapter's record: nothing is ever overwritten.
    private func freeOutputURL(for task: DownloadTaskItem) throws -> URL {
        let claimed = Set(localRecords.lazy.filter { $0.id != task.id }.map(\.outputPath))
        for attempt in 1...999 {
            let candidate = buildOutputURL(for: task, attempt: attempt)
            if !claimed.contains(candidate.path) && !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// Writes to a staging item next to the destination, then moves it to the first free name, so the final path never
    /// holds a partial file. No `await` between choosing the name and the move: concurrent tasks cannot pick the same name.
    private func publish(_ task: DownloadTaskItem, write: (URL) throws -> Void) throws -> URL {
        let fm = FileManager.default
        let seriesDir = buildOutputURL(for: task).deletingLastPathComponent()
        try fm.createDirectory(at: seriesDir, withIntermediateDirectories: true)
        let staged = seriesDir.appendingPathComponent(".yume-part-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: staged) }
        try write(staged)
        let final = try freeOutputURL(for: task)
        try fm.moveItem(at: staged, to: final)
        return final
    }

    private static func sanitizeFilename(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Titles come from extension scripts: "." and ".." would resolve outside the destination folder.
        return cleaned.isEmpty || cleaned.allSatisfy({ $0 == "." }) ? "Untitled" : cleaned
    }

    nonisolated static func fileSizeBytes(at url: URL) -> Int64 {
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
        let records = localRecords
        let queue = queueSnapshot()
        let recordsTarget = recordsFile
        let queueTarget = queueFile
        ioQueue.sync {
            Self.writeRecords(records, to: recordsTarget)
            Self.writeQueue(queue, to: queueTarget)
        }
    }

    private func loadLocalRecords() {
        guard let data = try? Data(contentsOf: recordsFile),
              let decoded = try? JSONDecoder().decode([LocalDownloadRecord].self, from: data) else {
            return
        }
        unavailableRecordIds = Set(
            decoded.filter { record in !FileManager.default.fileExists(atPath: record.outputPath) }.map(\.id)
        )
        localRecords = decoded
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

    // MARK: - Queue Persistence

    /// Separate from `downloads.json` (a bare array) so older builds keep reading their records.
    private struct QueueFile: Codable {
        var isGloballyPaused: Bool
        var tasks: [DownloadTaskItem]
    }

    private func queueSnapshot() -> QueueFile {
        QueueFile(isGloballyPaused: isGloballyPaused, tasks: tasks.filter { !$0.state.isTerminalCompleted })
    }

    private func saveQueue() {
        let snapshot = queueSnapshot()
        let target = queueFile
        ioQueue.async {
            Self.writeQueue(snapshot, to: target)
        }
    }

    nonisolated private static func writeQueue(_ file: QueueFile, to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(file) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// A finished chapter whose file is still there; the file itself is the proof, so a crash between the
    /// record and the queue update never downloads it again. A different format is a different artifact.
    private func hasLiveRecord(id: String, format: ExportFormat) -> Bool {
        guard let record = recordsById[id], record.format == format, isAvailable(record) else { return false }
        return FileManager.default.fileExists(atPath: record.outputPath)
    }

    /// An interruption restarts the chapter from its first page (no partial pages are kept); a manual pause is a user choice.
    private func loadQueue() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: queueFile),
              let file = try? decoder.decode(QueueFile.self, from: data) else { return }
        tasks = file.tasks.compactMap { item in
            if hasLiveRecord(id: item.id, format: item.format) { return nil }
            var item = item
            switch item.state {
            case .completed: return nil
            case .paused, .failed: break
            case .queued, .fetchingPages, .downloading, .packaging: item.state = .queued
            }
            return item
        }
        // The pause button is disabled with nothing to pause, so a flag without tasks could never be cleared.
        isGloballyPaused = file.isGloballyPaused && activeCount > 0
    }
}
