import Foundation
import Observation

public enum SidebarSelection: Hashable, Sendable {
    case library
    case allSources
    case downloads
    case downloaded
    case extensions
    case source(String)
}

public enum BrowseMode: String, CaseIterable, Identifiable, Sendable {
    case popular = "Popolari"
    case latest = "Recenti"

    public var id: String { rawValue }
}

public enum LanguageFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "Tutte"
    case it = "IT"
    case en = "EN"

    public var id: String { rawValue }

    public func matches(_ lang: String) -> Bool {
        let lower = lang.lowercased()
        switch self {
        case .all: return true
        case .it: return lower == "it" || lower == "all" || lower == "multi"
        case .en: return lower == "en" || lower == "all" || lower == "multi"
        }
    }
}

@MainActor
@Observable
public final class YumeStore {
    public let repositoryService: ExtensionRepositoryService
    public let downloadManager: DownloadManager
    public let readingProgress: ReadingProgressStore
    public let library: LibraryStore

    // Navigation & Filters
    public var selection: SidebarSelection = .library
    public var browseMode: BrowseMode = .popular
    public var languageFilter: LanguageFilter = .all
    public var searchQuery: String = ""
    public var libraryFilter: LibraryFilter = .all
    public var librarySearchQuery: String = ""
    public var extensionSearchQuery: String = ""
    public var extensionLanguageFilter: LanguageFilter = .all

    // Repositories & Extensions
    public var repositories: [ExtensionRepository] = []
    public var remoteCatalog: [RemoteExtensionManifest] = []
    public var installedExtensions: [InstalledExtension] = []
    public var isSyncingRepos: Bool = false
    public var repoSyncError: String?
    public var installingKeys: Set<String> = []
    public var extensionActionError: String?

    // Manga Catalog
    public var catalogItems: [MangaSummary] = []
    public var isLoadingCatalog: Bool = false
    public var catalogError: String?
    public var currentPage: Int = 1
    public var hasNextPage: Bool = false
    public private(set) var lastRemoteSearchQuery: String = ""

    // Selected Manga & Inspector Detail
    public var selectedManga: MangaSummary?
    public var selectedDetail: MangaDetail?
    public var isLoadingDetail: Bool = false
    public var detailError: String?

    // Active Cinema Reader Session
    public var activeReaderSession: ReaderSession?
    public private(set) var resumingMangaId: String? = nil

    private let metadataCache: MetadataDiskCache
    private var runtimeCache: [String: JSExtensionRuntime] = [:]
    private var headerCache: [String: (headers: [String: String], baseUrl: String, fetchedAt: Date)] = [:]
    private var detailCache: [String: MangaDetail] = [:]
    private var catalogTask: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?
    private var hasStarted = false
    private var suppressAutoReload = false

    public init(
        repositoryService: ExtensionRepositoryService = ExtensionRepositoryService(),
        downloadManager: DownloadManager? = nil,
        readingProgress: ReadingProgressStore? = nil,
        library: LibraryStore? = nil,
        metadataCache: MetadataDiskCache? = nil
    ) {
        self.repositoryService = repositoryService
        self.downloadManager = downloadManager ?? DownloadManager()
        self.readingProgress = readingProgress ?? ReadingProgressStore()
        self.library = library ?? LibraryStore()
        self.metadataCache = metadataCache ?? MetadataDiskCache()
        self.repositories = repositoryService.loadRepositories()
        self.installedExtensions = repositoryService.upgradeBuiltInExtensionsIfNeeded()
        recomputeUpdatesAvailable()
    }

    // MARK: - Derived State

    public var filteredCatalogItems: [MangaSummary] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isRemoteMatch = !q.isEmpty && q == lastRemoteSearchQuery.lowercased()
        return catalogItems.filter { item in
            guard languageFilter.matches(item.sourceLang) else { return false }
            if case .source(let key) = selection, item.sourceKey != key {
                return false
            }
            if !q.isEmpty && !isRemoteMatch {
                return item.name.lowercased().contains(q)
                    || item.sourceName.lowercased().contains(q)
                    || (item.author?.lowercased().contains(q) ?? false)
            }
            return true
        }
    }

    public private(set) var updatesAvailable: [String: RemoteExtensionManifest] = [:]

    private func recomputeUpdatesAvailable() {
        var map: [String: RemoteExtensionManifest] = [:]
        let remoteByKey = Dictionary(grouping: remoteCatalog, by: \.uniqueKey)
        for ext in installedExtensions {
            if let candidates = remoteByKey[ext.uniqueKey] {
                for cand in candidates {
                    if compareSemanticVersions(cand.version, ext.version) == .orderedDescending {
                        map[ext.uniqueKey] = cand
                        break
                    }
                }
            }
        }
        updatesAvailable = map
    }

    public var hasExtensionUpdates: Bool {
        !updatesAvailable.isEmpty
    }

    public var filteredLibraryEntries: [LibraryEntry] {
        library.filteredEntries(filter: libraryFilter, query: librarySearchQuery)
    }

    public var resumeLibraryEntries: [LibraryEntry] {
        library.resumeEntries(readingProgress: readingProgress, limit: 3)
    }

    public var currentSourceTitle: String {
        switch selection {
        case .library: return "Libreria"
        case .allSources: return "Tutte le fonti"
        case .downloads: return "In download"
        case .downloaded: return "Scaricati"
        case .extensions: return "Estensioni"
        case .source(let key):
            if let ext = installedExtensions.first(where: { $0.uniqueKey == key }) {
                return "\(ext.name) (\(ext.displayLang))"
            }
            return "Fonte"
        }
    }

    // MARK: - Startup & Repositories

    public func startup() async {
        guard !hasStarted else { return }
        hasStarted = true

        await syncRepositories()

        // First-launch onboarding: automatically install starter Italian & English Mangayomi JS extensions.
        let onboardingKey = "yume.didBootstrapStarterExtensions"
        if installedExtensions.isEmpty && !UserDefaults.standard.bool(forKey: onboardingKey) {
            let starterKeys = ["mangaworld_it", "mangadex_it", "mangadex_en", "mangapill_en"]
            for key in starterKeys {
                if let manifest = remoteCatalog.first(where: { $0.uniqueKey == key }) {
                    _ = try? await installExtension(manifest)
                }
            }
            UserDefaults.standard.set(true, forKey: onboardingKey)
        }

        switch selection {
        case .allSources, .source:
            await reloadCatalog()
        case .library, .downloads, .downloaded, .extensions:
            break
        }
    }

    public func syncRepositories() async {
        isSyncingRepos = true
        repoSyncError = nil
        defer { isSyncingRepos = false }

        var aggregated: [RemoteExtensionManifest] = BuiltInExtensions.all.map(\.manifest)
        var updatedRepos = repositories
        var errors: [String] = []
        let service = self.repositoryService

        let results = await withTaskGroup(
            of: (Int, Result<[RemoteExtensionManifest], Error>).self
        ) { group in
            for (idx, repo) in updatedRepos.enumerated() {
                group.addTask {
                    do {
                        let manifests = try await service.fetchRepository(repo)
                        return (idx, .success(manifests))
                    } catch {
                        return (idx, .failure(error))
                    }
                }
            }

            var collected: [(Int, Result<[RemoteExtensionManifest], Error>)] = []
            for await item in group {
                collected.append(item)
            }
            return collected
        }

        let now = Date()
        for (idx, result) in results.sorted(by: { $0.0 < $1.0 }) {
            switch result {
            case .success(let manifests):
                updatedRepos[idx].lastSyncedAt = now
                updatedRepos[idx].extensionCount = manifests.count
                aggregated.append(contentsOf: manifests)
            case .failure(let error):
                errors.append("\(updatedRepos[idx].name): \(error.localizedDescription)")
            }
        }

        // Deduplicate by uniqueKey, keeping highest version
        var bestByKey: [String: RemoteExtensionManifest] = [:]
        for item in aggregated {
            if let existing = bestByKey[item.uniqueKey] {
                if compareSemanticVersions(item.version, existing.version) == .orderedDescending {
                    bestByKey[item.uniqueKey] = item
                }
            } else {
                bestByKey[item.uniqueKey] = item
            }
        }

        remoteCatalog = bestByKey.values.sorted {
            if $0.name != $1.name {
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
            return $0.lang < $1.lang
        }

        repositories = updatedRepos
        repositoryService.saveRepositories(updatedRepos)
        recomputeUpdatesAvailable()

        if aggregated.isEmpty && !errors.isEmpty {
            repoSyncError = errors.joined(separator: "\n")
        }
    }

    public func addRepository(urlString: String) async {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !repositories.contains(where: { $0.url == trimmed }) else { return }
        let host = URL(string: trimmed)?.host ?? "Repository"
        let label = trimmed.contains("github") ? (URL(string: trimmed)?.pathComponents.dropFirst().first ?? host) : host
        let repo = ExtensionRepository(name: String(label), url: trimmed)
        repositories.append(repo)
        repositoryService.saveRepositories(repositories)
        await syncRepositories()
    }

    public func removeRepository(_ repo: ExtensionRepository) {
        repositories.removeAll { $0.url == repo.url }
        repositoryService.saveRepositories(repositories)
    }

    // MARK: - Extension Management

    @discardableResult
    public func installExtension(_ manifest: RemoteExtensionManifest) async throws -> InstalledExtension {
        installingKeys.insert(manifest.uniqueKey)
        extensionActionError = nil
        defer { installingKeys.remove(manifest.uniqueKey) }

        do {
            let installed = try await repositoryService.installExtension(manifest)
            runtimeCache.removeValue(forKey: installed.uniqueKey)
            invalidateHeaderCache(for: installed.uniqueKey)
            installedExtensions = repositoryService.loadInstalledExtensions()
            recomputeUpdatesAvailable()
            return installed
        } catch {
            extensionActionError = "Installazione di \(manifest.name) fallita: \(error.localizedDescription)"
            throw error
        }
    }

    public func updateExtension(uniqueKey: String) async {
        guard let manifest = updatesAvailable[uniqueKey] else { return }
        _ = try? await installExtension(manifest)
    }

    public func removeExtension(uniqueKey: String) {
        runtimeCache.removeValue(forKey: uniqueKey)
        invalidateHeaderCache(for: uniqueKey)
        repositoryService.removeExtension(uniqueKey: uniqueKey)
        installedExtensions = repositoryService.loadInstalledExtensions()
        recomputeUpdatesAvailable()
        if case .source(let key) = selection, key == uniqueKey {
            selection = .allSources
        }
        catalogItems.removeAll { $0.sourceKey == uniqueKey }
        if selectedManga?.sourceKey == uniqueKey {
            clearSelection()
        }
    }

    public func runtime(for sourceKey: String) throws -> JSExtensionRuntime {
        if let cached = runtimeCache[sourceKey] {
            return cached
        }
        guard let ext = installedExtensions.first(where: { $0.uniqueKey == sourceKey }) else {
            throw JSExtensionError.missingResult(source: sourceKey, method: "init")
        }
        let script = try repositoryService.loadScript(for: ext)
        let rt = try JSExtensionRuntime(installedExtension: ext, scriptSource: script)
        runtimeCache[sourceKey] = rt
        return rt
    }

    public func cachedHeaders(for sourceKey: String) async -> (headers: [String: String], baseUrl: String) {
        let now = Date()
        if let entry = headerCache[sourceKey],
           now.timeIntervalSince(entry.fetchedAt) < 30 * 60 {
            return (entry.headers, entry.baseUrl)
        }
        guard let rt = try? runtime(for: sourceKey) else {
            return ([:], "")
        }
        let baseUrl = rt.installedExtension.baseUrl
        let headers = await rt.getHeaders()
        headerCache[sourceKey] = (headers, baseUrl, Date())
        return (headers, baseUrl)
    }

    public func invalidateHeaderCache(for sourceKey: String? = nil) {
        if let sourceKey {
            headerCache.removeValue(forKey: sourceKey)
        } else {
            headerCache.removeAll()
        }
    }

    // MARK: - Catalog & Search

    public func reloadCatalog() async {
        catalogTask?.cancel()
        catalogTask = Task { [weak self] in
            await self?.loadCatalog(page: 1, append: false)
        }
        await catalogTask?.value
    }

    public func loadMoreCatalog() async {
        guard hasNextPage, !isLoadingCatalog else { return }
        await loadCatalog(page: currentPage + 1, append: true)
    }

    private func loadCatalog(page: Int, append: Bool) async {
        let targets: [InstalledExtension]
        switch selection {
        case .source(let key):
            targets = installedExtensions.filter { $0.uniqueKey == key }
        case .allSources:
            targets = installedExtensions.filter { languageFilter.matches($0.lang) }
        case .library, .downloads, .downloaded, .extensions:
            return
        }

        guard !targets.isEmpty else {
            catalogItems = []
            hasNextPage = false
            catalogError = nil
            return
        }

        isLoadingCatalog = true
        catalogError = nil
        if !append {
            currentPage = 1
        }

        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        lastRemoteSearchQuery = query
        let mode = browseMode

        var collected: [MangaSummary] = []
        var anyNext = false
        var errors: [String] = []

        await withTaskGroup(of: (String, Result<MangaPageResult, Error>).self) { group in
            for ext in targets {
                group.addTask { [weak self] in
                    guard let self else { return (ext.name, .success(MangaPageResult(list: [], hasNextPage: false))) }
                    do {
                        let rt = try await MainActor.run { try self.runtime(for: ext.uniqueKey) }
                        let res: MangaPageResult
                        if !query.isEmpty {
                            res = try await rt.search(query: query, page: page)
                        } else if mode == .latest {
                            res = try await rt.getLatestUpdates(page: page)
                        } else {
                            res = try await rt.getPopular(page: page)
                        }
                        return (ext.name, .success(res))
                    } catch {
                        return (ext.name, .failure(error))
                    }
                }
            }

            for await (name, result) in group {
                switch result {
                case .success(let pageRes):
                    collected.append(contentsOf: pageRes.list)
                    if pageRes.hasNextPage { anyNext = true }
                case .failure(let err):
                    errors.append("\(name): \(err.localizedDescription)")
                }
            }
        }

        if Task.isCancelled { return }

        if append {
            var seen = Set(catalogItems.map(\.id))
            for item in collected where seen.insert(item.id).inserted {
                catalogItems.append(item)
            }
            currentPage = page
        } else {
            var seen = Set<String>()
            catalogItems = collected.filter { seen.insert($0.id).inserted }
            if let current = selectedManga, !catalogItems.contains(where: { $0.id == current.id }) {
                clearSelection()
            }
        }

        hasNextPage = anyNext
        isLoadingCatalog = false

        if catalogItems.isEmpty && !errors.isEmpty {
            catalogError = errors.joined(separator: "\n")
        }
    }

    // MARK: - Detail & Downloads

    public func clearSelection() {
        detailTask?.cancel()
        detailTask = nil
        selectedManga = nil
        selectedDetail = nil
        isLoadingDetail = false
        detailError = nil
    }

    public func selectManga(_ manga: MangaSummary) {
        selectedManga = manga
        detailError = nil

        if let cached = detailCache[manga.id] {
            selectedDetail = cached
            isLoadingDetail = false
            return
        }

        selectedDetail = nil
        detailTask?.cancel()
        detailTask = Task { [weak self] in
            guard let self else { return }

            if let diskCached = await self.metadataCache.loadDetail(for: manga.id) {
                if Task.isCancelled || self.selectedManga?.id != manga.id { return }
                self.detailCache[manga.id] = diskCached.detail
                self.selectedDetail = diskCached.detail
                self.isLoadingDetail = false
                self.syncLibraryMetadataIfSaved(manga: manga, detail: diskCached.detail)

                guard diskCached.isStale else { return }
                await self.fetchDetail(for: manga, silent: true)
                return
            }

            if Task.isCancelled { return }
            await self.fetchDetail(for: manga, silent: false)
        }
    }

    private func fetchDetail(for manga: MangaSummary, silent: Bool) async {
        if !silent {
            isLoadingDetail = true
            detailError = nil
        }
        defer {
            if !silent && selectedManga?.id == manga.id {
                isLoadingDetail = false
            }
        }

        do {
            let rt = try runtime(for: manga.sourceKey)
            let detail = try await rt.getDetail(url: manga.link)
            if Task.isCancelled { return }
            detailCache[manga.id] = detail
            await metadataCache.saveDetail(detail, for: manga.id)
            syncLibraryMetadataIfSaved(manga: manga, detail: detail)
            if selectedManga?.id == manga.id {
                selectedDetail = detail
                detailError = nil
            }
        } catch is CancellationError {
            return
        } catch {
            if !silent && selectedManga?.id == manga.id {
                detailError = error.localizedDescription
            }
        }
    }

    private func syncLibraryMetadataIfSaved(manga: MangaSummary, detail: MangaDetail) {
        guard library.contains(mangaId: manga.id) else { return }
        let enriched = MangaSummary(
            sourceKey: manga.sourceKey,
            sourceName: manga.sourceName,
            sourceLang: manga.sourceLang,
            name: detail.name.isEmpty ? manga.name : detail.name,
            link: manga.link,
            imageUrl: detail.imageUrl.isEmpty ? manga.imageUrl : detail.imageUrl,
            author: detail.author.isEmpty ? manga.author : detail.author,
            description: detail.description.isEmpty ? manga.description : detail.description,
            status: detail.status == .unknown ? manga.status : detail.status,
            genres: detail.genres.isEmpty ? manga.genres : detail.genres
        )
        library.updateMetadata(for: enriched, chapterCount: detail.chapters.count)
    }

    public func handleSelectionChange(_ newValue: SidebarSelection) {
        guard !suppressAutoReload else { return }
        clearSelection()
        switch newValue {
        case .allSources, .source:
            Task { await reloadCatalog() }
        case .library, .downloads, .downloaded, .extensions:
            break
        }
    }

    public func handleLanguageFilterChange() {
        guard !suppressAutoReload else { return }
        if case .allSources = selection {
            Task { await reloadCatalog() }
        }
    }

    /// Searches for the given manga title across all installed sources, prioritizing alternatives to `excludingSourceKey`.
    public func searchAcrossOtherSources(title: String, excludingSourceKey: String) async {
        suppressAutoReload = true
        selection = .allSources
        languageFilter = .all
        searchQuery = title

        await reloadCatalog()

        let alternatives = catalogItems.filter { $0.sourceKey != excludingSourceKey }
        let sameSource = catalogItems.filter { $0.sourceKey == excludingSourceKey }
        catalogItems = alternatives + sameSource

        if let firstAlt = alternatives.first {
            selectManga(firstAlt)
        }

        Task { @MainActor [weak self] in
            self?.suppressAutoReload = false
        }
    }

    public func enqueueChapters(_ chapters: [ChapterInfo], for manga: MangaSummary) {
        let author = selectedDetail?.author ?? manga.author ?? ""
        downloadManager.enqueue(
            chapters: chapters,
            manga: manga,
            author: author,
            format: downloadManager.exportFormat
        ) { [weak self] sourceKey in
            guard let self else { throw JSExtensionError.missingResult(source: sourceKey, method: "runtime") }
            return try await MainActor.run { try self.runtime(for: sourceKey) }
        }
    }

    // MARK: - Chapter Reader

    public func openChapterInReader(
        _ chapter: ChapterInfo,
        manga: MangaSummary,
        allChapters: [ChapterInfo]
    ) {
        let sourceChapters = allChapters.isEmpty ? [chapter] : allChapters
        let entries = sourceChapters.map { ch in
            ReaderChapterEntry(
                sourceKey: manga.sourceKey,
                sourceName: manga.sourceName,
                chapterName: ch.name,
                chapterUrl: ch.url,
                chapterNumber: ch.chapterNumber,
                dateLabel: ch.formattedDate,
                scanlator: ch.scanlator,
                localRecord: downloadManager.recordForChapter(sourceKey: manga.sourceKey, chapterUrl: ch.url)
            )
        }
        let ordered = ReaderChapterOrdering.normalizeReadingOrder(entries)
        let activeIndex = ordered.firstIndex(where: { $0.chapterUrl == chapter.url }) ?? 0
        library.markReadActivity(for: manga.id)
        activeReaderSession = ReaderSession(
            seriesTitle: manga.name,
            seriesKey: manga.id,
            manga: manga,
            chapters: ordered,
            activeChapterIndex: activeIndex
        )
    }

    public func resumeReadingInReader(for manga: MangaSummary) async {
        guard resumingMangaId == nil else { return }
        resumingMangaId = manga.id
        defer { resumingMangaId = nil }

        if let cached = detailCache[manga.id], !cached.chapters.isEmpty,
           let target = recommendedChapterToRead(for: manga, chapters: cached.chapters) {
            openChapterInReader(target.chapter, manga: manga, allChapters: cached.chapters)
            return
        }

        if let diskCached = await metadataCache.loadDetail(for: manga.id),
           !diskCached.detail.chapters.isEmpty,
           let target = recommendedChapterToRead(for: manga, chapters: diskCached.detail.chapters) {
            detailCache[manga.id] = diskCached.detail
            syncLibraryMetadataIfSaved(manga: manga, detail: diskCached.detail)
            openChapterInReader(target.chapter, manga: manga, allChapters: diskCached.detail.chapters)
            if diskCached.isStale {
                Task { [weak self] in
                    await self?.fetchDetail(for: manga, silent: true)
                }
            }
            return
        }

        do {
            let rt = try runtime(for: manga.sourceKey)
            let detail = try await rt.getDetail(url: manga.link)
            detailCache[manga.id] = detail
            await metadataCache.saveDetail(detail, for: manga.id)
            syncLibraryMetadataIfSaved(manga: manga, detail: detail)
            if selectedManga?.id == manga.id {
                selectedDetail = detail
                detailError = nil
            }
            if !detail.chapters.isEmpty,
               let target = recommendedChapterToRead(for: manga, chapters: detail.chapters) {
                openChapterInReader(target.chapter, manga: manga, allChapters: detail.chapters)
                return
            }
        } catch {
            // Fall through to local offline downloads before showing inspector error.
        }

        let localRecords = downloadManager.localRecords.filter {
            $0.sourceKey == manga.sourceKey
                && $0.mangaTitle == manga.name
                && FileManager.default.fileExists(atPath: $0.outputPath)
        }
        if !localRecords.isEmpty {
            let sorted = ReaderChapterOrdering.sortLocalRecordsForReading(localRecords)
            if let latest = readingProgress.latestProgress(forSeriesKey: manga.id),
               let matchIdx = sorted.firstIndex(where: { $0.id == latest.chapterId }) {
                let targetIdx = latest.isCompleted && sorted.indices.contains(matchIdx + 1) ? matchIdx + 1 : matchIdx
                openLocalRecordInReader(sorted[targetIdx])
            } else {
                openLocalRecordInReader(sorted[0])
            }
            return
        }

        selectManga(manga)
    }

    public func openLocalRecordInReader(_ record: LocalDownloadRecord) {
        let seriesRecords = downloadManager.localRecords.filter {
            $0.mangaTitle == record.mangaTitle
                && (FileManager.default.fileExists(atPath: $0.outputPath) || $0.id == record.id)
        }
        let sorted = ReaderChapterOrdering.sortLocalRecordsForReading(
            seriesRecords.isEmpty ? [record] : seriesRecords
        )
        let entries = sorted.map { rec in
            ReaderChapterEntry(
                sourceKey: rec.sourceKey,
                sourceName: rec.sourceName,
                chapterName: rec.chapterName,
                chapterUrl: rec.chapterUrl,
                chapterNumber: ChapterInfo.parseChapterNumber(from: rec.chapterName),
                dateLabel: nil,
                scanlator: nil,
                localRecord: rec
            )
        }
        let activeIndex = sorted.firstIndex(where: { $0.id == record.id }) ?? 0
        activeReaderSession = ReaderSession(
            seriesTitle: record.mangaTitle,
            seriesKey: "\(record.sourceKey)::\(record.mangaTitle)",
            manga: nil,
            chapters: entries,
            activeChapterIndex: activeIndex
        )
    }

    public func closeReader() {
        readingProgress.flushSync()
        activeReaderSession = nil
    }

    public func loadReaderPages(for entry: ReaderChapterEntry) async throws -> [ReaderPageItem] {
        let items: [ReaderPageItem]

        if let record = entry.localRecord {
            let url = URL(fileURLWithPath: record.outputPath)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw ChapterReaderError.fileNotFound(url.path)
            }
            switch record.format {
            case .cbz:
                let descriptors = try await Task.detached(priority: .userInitiated) {
                    try CBZReader.listImageEntries(at: url)
                }.value
                items = descriptors.enumerated().map { idx, desc in
                    ReaderPageItem.cbz(index: idx, url: url, entry: desc)
                }
            case .pdf:
                let count = try await Task.detached(priority: .userInitiated) {
                    try PDFChapterReader.pageCount(at: url)
                }.value
                items = (0..<count).map { idx in
                    ReaderPageItem.pdf(index: idx, url: url, pdfPageIndex: idx)
                }
            case .folder:
                let fileURLs = try await Task.detached(priority: .userInitiated) {
                    try FolderChapterReader.listImageURLs(at: url)
                }.value
                items = fileURLs.enumerated().map { idx, fileURL in
                    ReaderPageItem.file(index: idx, url: fileURL)
                }
            }
        } else {
            let rt = try runtime(for: entry.sourceKey)
            let remotePages = try await rt.getPageList(url: entry.chapterUrl)
            let sourceHeaders = await rt.getHeaders()
            let baseUrl = rt.installedExtension.baseUrl

            items = remotePages.enumerated().map { idx, page in
                let mergedHeaders = sourceHeaders.merging(page.headers) { _, pageValue in pageValue }
                let normalizedPage = PageItem(index: idx, url: page.url, headers: mergedHeaders)
                return ReaderPageItem.remote(
                    index: idx,
                    page: normalizedPage,
                    headers: mergedHeaders,
                    baseUrl: baseUrl
                )
            }
        }

        guard !items.isEmpty else {
            throw ChapterReaderError.noReadablePages
        }
        return items
    }

    public func recommendedChapterToRead(
        for manga: MangaSummary,
        chapters: [ChapterInfo]
    ) -> (chapter: ChapterInfo, isResume: Bool)? {
        guard !chapters.isEmpty else { return nil }

        let entries = chapters.map {
            ReaderChapterEntry(
                sourceKey: manga.sourceKey,
                sourceName: manga.sourceName,
                chapterName: $0.name,
                chapterUrl: $0.url,
                chapterNumber: $0.chapterNumber
            )
        }
        let orderedEntries = ReaderChapterOrdering.normalizeReadingOrder(entries)
        let byUrl = Dictionary(chapters.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        let orderedChapters = orderedEntries.compactMap { byUrl[$0.chapterUrl] }
        guard !orderedChapters.isEmpty else { return nil }

        let seriesLatest = readingProgress.latestProgress(forSeriesKey: manga.id)
            ?? orderedChapters
                .compactMap { readingProgress.progress(for: "\(manga.sourceKey)::\($0.url)") }
                .max(by: { $0.updatedAt < $1.updatedAt })

        if let latest = seriesLatest,
           let matchIndex = orderedChapters.firstIndex(where: { "\(manga.sourceKey)::\($0.url)" == latest.chapterId }) {
            if !latest.isCompleted {
                return (orderedChapters[matchIndex], true)
            }
            let nextIndex = matchIndex + 1
            if orderedChapters.indices.contains(nextIndex) {
                return (orderedChapters[nextIndex], true)
            }
            return (orderedChapters[matchIndex], true)
        }

        return (orderedChapters[0], false)
    }
}
