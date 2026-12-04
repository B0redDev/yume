import AppKit
import Foundation
import PDFKit
import Testing
@testable import YumeCore

/// Answers `https://queue.yume.test/<tag>/<n>.png`; the first path component picks the behavior, so parallel tests never share state.
private final class QueueStubProtocol: URLProtocol {
    enum Behavior {
        case image(Data)
        case garbage
        case hang
    }

    private static let lock = NSLock()
    private static var behaviors: [String: Behavior] = [:]
    private static var hitCounts: [String: Int] = [:]

    static func set(_ behavior: Behavior, for tag: String) {
        lock.lock()
        defer { lock.unlock() }
        behaviors[tag] = behavior
    }

    static func hits(_ tag: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return hitCounts[tag] ?? 0
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "queue.yume.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.pathComponents.count > 1 else { return }
        let tag = url.pathComponents[1]
        Self.lock.lock()
        let behavior = Self.behaviors[tag]
        Self.hitCounts[tag, default: 0] += 1
        Self.lock.unlock()

        let body: Data
        switch behavior {
        case .image(let data): body = data
        case .garbage: body = Data(repeating: 0x41, count: 16)
        case .hang, nil: return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "image/png"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// One fake source: counts how often the manager asked for its runtime and how many page requests reached the network stub.
private final class QueueSource {
    let tag = UUID().uuidString
    var runtimeRequests = 0
    var pageRequests: Int { QueueStubProtocol.hits(tag) }
}

/// Holds a runner at a suspension point that ignores cancellation (like a source script mid-request) until `open()`.
@MainActor
private final class Gate {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

@MainActor
struct DownloadQueueTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let suite = "yume.queue.test.\(UUID().uuidString)"
    var output: URL { directory.appendingPathComponent("out", isDirectory: true) }

    let manga = MangaSummary(sourceKey: "queue_en", sourceName: "QueueSource", sourceLang: "EN", name: "Berserk", link: "/s")
    let chapter1 = ChapterInfo(name: "Capitolo 1", url: "/c/1")
    let chapter2 = ChapterInfo(name: "Capitolo 2", url: "/c/2")
    let chapter3 = ChapterInfo(name: "Capitolo 3", url: "/c/3")

    // MARK: - Queue persistence

    @Test func queueSurvivesRestartInOrderWithPauseStates() throws {
        defer { cleanUp() }
        let first = manager()
        first.enqueue(chapters: [chapter1, chapter2, chapter3], manga: manga, author: "Autore")
        first.pause(taskId: "queue_en::/c/2")
        first.flushSync()

        let restored = manager()
        #expect(restored.tasks.map(\.chapterUrl) == ["/c/1", "/c/2", "/c/3"])
        #expect(restored.tasks.map(\.state) == [.queued, .paused, .queued])
        #expect(restored.tasks.allSatisfy { $0.pagesDone == 0 && $0.author == "Autore" })
    }

    @Test func interruptedDownloadRestartsFromTheFirstPage() async throws {
        defer { cleanUp() }
        let png = try Self.pngData()
        let first = manager()
        _ = try attach(first, .hang)
        first.enqueue(chapters: [chapter1], manga: manga)
        #expect(await waitUntil { first.tasks.first?.state == .downloading })
        first.flushSync()

        let restored = manager()
        #expect(restored.tasks.map(\.state) == [.queued], "an interrupted chapter comes back as queued, never half done")
        let source = try attach(restored, .image(png))
        first.cancel(taskId: "queue_en::/c/1")
        restored.startRestoredQueue()

        #expect(await waitUntil { restored.tasks.first?.state == .completed })
        let record = try #require(restored.recordForChapter(sourceKey: "queue_en", chapterUrl: "/c/1"))
        #expect(record.pageCount == 2)
        #expect(FileManager.default.fileExists(atPath: record.outputPath))
        #expect(source.pageRequests == 2, "both pages were fetched again from the start")
    }

    @Test func pausesSurviveARestart() async throws {
        defer { cleanUp() }
        let png = try Self.pngData()

        // Global pause with tasks: nothing may start by itself after the relaunch.
        let globalDir = directory.appendingPathComponent("global")
        let first = manager(in: globalDir)
        first.enqueue(chapters: [chapter1, chapter2], manga: manga)
        first.pause(taskId: "queue_en::/c/2")
        first.toggleGlobalPause()
        #expect(first.isGloballyPaused)
        first.flushSync()

        let restored = manager(in: globalDir)
        let idle = try attach(restored, .image(png))
        #expect(restored.isGloballyPaused)
        restored.startRestoredQueue()
        try await Task.sleep(for: .milliseconds(150))
        #expect(idle.runtimeRequests == 0)
        #expect(restored.tasks.map(\.state) == [.queued, .paused])

        restored.toggleGlobalPause()
        #expect(await waitUntil { restored.tasks.first?.state == .completed })
        #expect(restored.tasks.last?.state == .paused, "resuming everything does not resume what the user paused by hand")
        #expect(!restored.isGloballyPaused)

        // A pause flag with nothing left to pause could never be cleared from the UI.
        let emptyDir = directory.appendingPathComponent("empty")
        let drained = manager(in: emptyDir)
        drained.enqueue(chapters: [chapter1], manga: manga)
        drained.toggleGlobalPause()
        drained.cancel(taskId: "queue_en::/c/1")
        drained.flushSync()
        #expect(!manager(in: emptyDir).isGloballyPaused)

        // A manual pause alone: the sibling starts, the paused chapter stays put.
        let manualDir = directory.appendingPathComponent("manual")
        let manual = manager(in: manualDir)
        manual.enqueue(chapters: [chapter1, chapter2], manga: manga)
        manual.pause(taskId: "queue_en::/c/2")
        manual.flushSync()

        let relaunched = manager(in: manualDir)
        let running = try attach(relaunched, .image(png))
        relaunched.startRestoredQueue()
        #expect(await waitUntil { relaunched.tasks.first?.state == .completed })
        #expect(relaunched.tasks.last?.state == .paused)
        #expect(running.runtimeRequests == 1)
    }

    @Test func emptyQueueStartsNothing() async throws {
        defer { cleanUp() }
        let dm = manager()
        let source = try attach(dm, .image(try Self.pngData()))
        dm.startRestoredQueue()
        try await Task.sleep(for: .milliseconds(150))
        #expect(source.runtimeRequests == 0)
        #expect(dm.tasks.isEmpty)
    }

    // MARK: - No duplicate work

    @Test func completedChapterIsNeverDownloadedTwice() async throws {
        defer { cleanUp() }
        let png = try Self.pngData()
        let first = manager()
        _ = try attach(first, .image(png))
        first.enqueue(chapters: [chapter1], manga: manga)
        #expect(await waitUntil { first.tasks.first?.state == .completed })
        first.flushSync()

        let restored = manager()
        let source = try attach(restored, .image(png))
        #expect(restored.tasks.isEmpty, "a completed task is never persisted")
        #expect(restored.recordForChapter(sourceKey: "queue_en", chapterUrl: "/c/1") != nil)
        restored.enqueue(chapters: [chapter1], manga: manga)
        try await Task.sleep(for: .milliseconds(150))
        #expect(restored.tasks.isEmpty, "'Download all' skips what is already on disk")
        #expect(source.pageRequests == 0)

        // Another format is another artifact, so it is allowed.
        let other = manager()
        other.enqueue(chapters: [chapter1], manga: manga, format: .pdf)
        #expect(other.tasks.map(\.format) == [.pdf])

        // The record was written but the process died before the queue file caught up.
        let crashDir = directory.appendingPathComponent("crash")
        let stale = manager(in: crashDir)
        stale.enqueue(chapters: [chapter1], manga: manga)
        stale.flushSync()
        try JSONEncoder().encode(first.localRecords).write(to: crashDir.appendingPathComponent("downloads.json"))
        #expect(manager(in: crashDir).tasks.isEmpty)
    }

    // MARK: - Output safety

    @Test func chaptersWithTheSameNameNeverOverwriteEachOther() async throws {
        defer { cleanUp() }
        let png = try Self.pngData()
        let dm = manager()
        _ = try attach(dm, .image(png))
        let twin = ChapterInfo(name: "Capitolo 1", url: "/c/other")

        dm.enqueue(chapters: [chapter1, twin], manga: manga)
        #expect(await waitUntil { dm.tasks.allSatisfy { $0.state == .completed } })
        let series = output.appendingPathComponent("Berserk")
        #expect(Set(dm.localRecords.map(\.outputPath)).count == 2)
        #expect(FileManager.default.fileExists(atPath: series.appendingPathComponent("Capitolo 1.cbz").path))
        #expect(FileManager.default.fileExists(atPath: series.appendingPathComponent("Capitolo 1 (2).cbz").path))

        // A file nobody owns (for example "Remove from list" without the Trash) is not overwritten either.
        let orphanManga = MangaSummary(sourceKey: "queue_en", sourceName: "QueueSource", sourceLang: "EN", name: "Orfano", link: "/o")
        let orphan = output.appendingPathComponent("Orfano/Capitolo 1.cbz")
        let sentinel = Data("not mine".utf8)
        try FileManager.default.createDirectory(at: orphan.deletingLastPathComponent(), withIntermediateDirectories: true)
        try sentinel.write(to: orphan)
        dm.enqueue(chapters: [ChapterInfo(name: "Capitolo 1", url: "/c/orphan")], manga: orphanManga)
        #expect(await waitUntil { dm.recordForChapter(sourceKey: "queue_en", chapterUrl: "/c/orphan") != nil })
        #expect(try Data(contentsOf: orphan) == sentinel)
        #expect(dm.recordForChapter(sourceKey: "queue_en", chapterUrl: "/c/orphan")?.outputPath.hasSuffix("Orfano/Capitolo 1 (2).cbz") == true)

        // Image folders collide the same way.
        let folderManga = MangaSummary(sourceKey: "queue_en", sourceName: "QueueSource", sourceLang: "EN", name: "Cartelle", link: "/f")
        let folderChapters = [ChapterInfo(name: "Capitolo 1", url: "/f/1"), ChapterInfo(name: "Capitolo 1", url: "/f/2")]
        dm.enqueue(chapters: folderChapters, manga: folderManga, format: .folder)
        #expect(await waitUntil { dm.localRecords.filter { $0.mangaTitle == "Cartelle" }.count == 2 })
        for name in ["Capitolo 1", "Capitolo 1 (2)"] {
            let folder = output.appendingPathComponent("Cartelle/\(name)")
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["001.png", "002.png"])
        }
    }

    @Test func failedWriteLeavesNoPartialOutput() async throws {
        defer { cleanUp() }
        let failing = manager()
        _ = try attach(failing, .garbage)
        failing.enqueue(chapters: [chapter1], manga: manga, format: .pdf)
        #expect(await waitUntil { failing.tasks.first.map { if case .failed = $0.state { true } else { false } } ?? false })
        #expect(failing.localRecords.isEmpty)
        let series = output.appendingPathComponent("Berserk")
        #expect(try FileManager.default.contentsOfDirectory(atPath: series.path).isEmpty, "no final file and no staging debris")

        let working = manager()
        _ = try attach(working, .image(try Self.pngData()))
        working.enqueue(chapters: [chapter1], manga: manga, format: .pdf)
        #expect(await waitUntil { working.tasks.first?.state == .completed })
        let pdf = series.appendingPathComponent("Capitolo 1.pdf")
        #expect(PDFDocument(url: pdf)?.pageCount == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: series.path) == ["Capitolo 1.pdf"])
    }

    @Test func dotOnlyTitlesStayInsideTheDestination() async throws {
        defer { cleanUp() }
        let dm = manager()
        _ = try attach(dm, .image(try Self.pngData()))
        let dotted = MangaSummary(sourceKey: "queue_en", sourceName: "QueueSource", sourceLang: "EN", name: "..", link: "/d")
        dm.enqueue(chapters: [ChapterInfo(name: "..", url: "/c/dots")], manga: dotted, format: .folder)
        #expect(await waitUntil { dm.tasks.first?.state == .completed })

        let record = try #require(dm.localRecords.first)
        let destination = output.standardizedFileURL.path
        #expect(URL(fileURLWithPath: record.outputPath).standardizedFileURL.path == destination + "/Untitled/Untitled")
        #expect(FileManager.default.fileExists(atPath: record.outputPath))
    }

    @Test func authorSurvivesLaterPumps() async throws {
        defer { cleanUp() }
        let dm = manager()
        dm.maxConcurrentDownloads = 1
        _ = try attach(dm, .image(try Self.pngData()))
        dm.enqueue(chapters: [chapter1, chapter2], manga: manga, author: "Autore Test")
        #expect(await waitUntil { dm.tasks.count == 2 && dm.tasks.allSatisfy { $0.state == .completed } })

        let second = try #require(dm.recordForChapter(sourceKey: "queue_en", chapterUrl: "/c/2"))
        let archive = try Data(contentsOf: URL(fileURLWithPath: second.outputPath))
        #expect(archive.range(of: Data("<Writer>Autore Test</Writer>".utf8)) != nil)
    }

    // MARK: - Pause and ownership

    @Test func globalPauseCycleKeepsManualPauseAndRunningChaptersRestart() async throws {
        defer { cleanUp() }
        let png = try Self.pngData()
        let dm = manager()
        let source = try attach(dm, .hang)
        let chapters = [chapter1, chapter2, chapter3]
        dm.enqueue(chapters: chapters, manga: manga)
        func state(_ chapter: ChapterInfo) -> DownloadState? {
            dm.taskForChapter(sourceKey: "queue_en", chapterUrl: chapter.url)?.state
        }
        #expect(await waitUntil { state(chapter1) == .downloading && state(chapter2) == .downloading })
        dm.pause(taskId: "queue_en::/c/2")
        #expect(await waitUntil { state(chapter3) == .downloading }, "the paused chapter frees its slot once it has stopped")

        dm.toggleGlobalPause()
        #expect(dm.tasks.map(\.state) == [.queued, .paused, .queued], "running chapters wait in the queue; the manual pause stays")
        dm.flushSync()
        let relaunched = manager()
        #expect(relaunched.tasks.map(\.state) == [.queued, .paused, .queued])
        #expect(relaunched.isGloballyPaused)

        QueueStubProtocol.set(.image(png), for: source.tag)
        dm.toggleGlobalPause()
        #expect(await waitUntil { state(chapter1) == .completed && state(chapter3) == .completed })
        #expect(state(chapter2) == .paused)
        #expect(dm.recordForChapter(sourceKey: "queue_en", chapterUrl: "/c/2") == nil)
    }

    @Test func sameChapterIsNeverScheduledTwice() async throws {
        defer { cleanUp() }
        let dm = manager()
        let source = try attach(dm, .image(try Self.pngData()))
        // No suspension point between the calls, so no runner has started yet when the later pumps run.
        dm.enqueue(chapters: [chapter1], manga: manga)
        dm.enqueue(chapters: [chapter1, chapter2], manga: manga)
        dm.startRestoredQueue()

        #expect(await waitUntil { dm.tasks.count == 2 && dm.tasks.allSatisfy { $0.state == .completed } })
        try await Task.sleep(for: .milliseconds(100))
        #expect(source.runtimeRequests == 2)
        #expect(source.pageRequests == 4)
        let files = try FileManager.default.contentsOfDirectory(atPath: output.appendingPathComponent("Berserk").path)
        #expect(files.sorted() == ["Capitolo 1.cbz", "Capitolo 2.cbz"])
    }

    @Test func pauseAndResumeWithADelayedRuntimeKeepOneRunner() async throws {
        defer { cleanUp() }
        let png = try Self.pngData()
        let dm = manager()
        let gate = Gate()
        let delayed = try attach(dm, .image(png), gate: gate)
        dm.enqueue(chapters: [chapter1], manga: manga)
        #expect(await waitUntil { delayed.runtimeRequests == 1 })

        dm.pause(taskId: "queue_en::/c/1")
        dm.resume(taskId: "queue_en::/c/1")
        dm.enqueue(chapters: [chapter1], manga: manga)
        #expect(dm.tasks.map(\.state) == [.queued], "the first runner is still unwinding, so no second one starts")
        #expect(delayed.runtimeRequests == 1)

        gate.open()
        #expect(await waitUntil { dm.tasks.first?.state == .completed })
        try await Task.sleep(for: .milliseconds(100))
        #expect(delayed.runtimeRequests == 2, "the cancelled runner stopped; the resumed one ran once")
        #expect(delayed.pageRequests == 2)
        #expect(dm.localRecords.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: output.appendingPathComponent("Berserk").path) == ["Capitolo 1.cbz"])

        // A runner released after its chapter was paused must not touch it.
        let paused = Gate()
        let late = try attach(dm, .image(png), gate: paused)
        dm.enqueue(chapters: [chapter2], manga: manga)
        #expect(await waitUntil { late.runtimeRequests == 1 })
        dm.pause(taskId: "queue_en::/c/2")
        paused.open()
        try await Task.sleep(for: .milliseconds(100))
        #expect(dm.taskForChapter(sourceKey: "queue_en", chapterUrl: "/c/2")?.state == .paused)
        #expect(late.pageRequests == 0)
        #expect(dm.recordForChapter(sourceKey: "queue_en", chapterUrl: "/c/2") == nil)
    }

    @Test func quickPauseResumeDuringDownloadCompletesOnce() async throws {
        defer { cleanUp() }
        let dm = manager()
        let source = try attach(dm, .hang)
        dm.enqueue(chapters: [chapter1], manga: manga)
        #expect(await waitUntil { dm.tasks.first?.state == .downloading })

        // The hung requests end as cancelled errors; they must not mark the resumed chapter as failed.
        QueueStubProtocol.set(.image(try Self.pngData()), for: source.tag)
        dm.pause(taskId: "queue_en::/c/1")
        dm.resume(taskId: "queue_en::/c/1")
        #expect(await waitUntil { dm.tasks.first?.state == .completed })
        try await Task.sleep(for: .milliseconds(100))
        #expect(dm.tasks.first?.state == .completed)
        #expect(dm.localRecords.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: output.appendingPathComponent("Berserk").path) == ["Capitolo 1.cbz"])
    }

    @Test func anotherFormatInTheSameSessionMakesANewArtifact() async throws {
        defer { cleanUp() }
        let dm = manager()
        let source = try attach(dm, .image(try Self.pngData()))
        dm.enqueue(chapters: [chapter1], manga: manga)
        #expect(await waitUntil { dm.tasks.first?.state == .completed })
        let series = output.appendingPathComponent("Berserk")
        let cbz = series.appendingPathComponent("Capitolo 1.cbz")
        let before = try Data(contentsOf: cbz)

        dm.enqueue(chapters: [chapter1], manga: manga, format: .cbz)
        try await Task.sleep(for: .milliseconds(100))
        #expect(source.pageRequests == 2, "the same format is still skipped")

        dm.enqueue(chapters: [chapter1], manga: manga, format: .pdf)
        #expect(await waitUntil { dm.recordForChapter(sourceKey: "queue_en", chapterUrl: "/c/1")?.format == .pdf })
        #expect(dm.tasks.count == 1)
        #expect(try Data(contentsOf: cbz) == before, "the existing file is left alone")
        #expect(PDFDocument(url: series.appendingPathComponent("Capitolo 1.pdf"))?.pageCount == 2)
    }

    // MARK: - Helpers

    private func manager(in dir: URL? = nil) -> DownloadManager {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [QueueStubProtocol.self]
        let dm = DownloadManager(
            baseDirectory: dir ?? directory,
            session: URLSession(configuration: config),
            userDefaults: UserDefaults(suiteName: suite)!
        )
        dm.destinationURL = output
        dm.exportFormat = .cbz
        return dm
    }

    private func attach(_ dm: DownloadManager, _ behavior: QueueStubProtocol.Behavior, gate: Gate? = nil) throws -> QueueSource {
        let source = QueueSource()
        QueueStubProtocol.set(behavior, for: source.tag)
        let manifest = RemoteExtensionManifest(name: "QueueSource", baseUrl: "https://queue.yume.test", lang: "en", version: "1.0.0")
        let installed = InstalledExtension(manifest: manifest, localScriptFilename: "queuesource_en.js")
        let runtime = try JSExtensionRuntime(installedExtension: installed, scriptSource: """
        class DefaultExtension extends MProvider {
            getHeaders(url) { return {}; }
            async getPageList(url) {
                return ["https://queue.yume.test/\(source.tag)/1.png", "https://queue.yume.test/\(source.tag)/2.png"];
            }
        }
        """)
        dm.runtimeProvider = { _ in
            source.runtimeRequests += 1
            if let gate { await gate.wait() }
            return runtime
        }
        return source
    }

    private func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
        UserDefaults().removePersistentDomain(forName: suite)
    }

    private static func pngData() throws -> Data {
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        return try #require(rep.representation(using: .png, properties: [:]))
    }
}
