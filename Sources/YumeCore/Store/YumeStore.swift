import Foundation
import Observation

public enum SidebarSelection: Hashable, Sendable {
    case library(LibraryFilter)
    case allSources
    case downloads
    case extensions
    case source(String)
}

public enum BrowseMode: String, CaseIterable, Identifiable, Sendable {
    case popular = "Popolari"
    case latest = "Recenti"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .popular: return L10n.text("Popular")
        case .latest: return L10n.text("Latest")
        }
    }
}

public enum LanguageFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "Tutte"
    case it = "IT"
    case en = "EN"

    public var id: String { rawValue }

    public var displayName: String {
        self == .all ? L10n.text("All languages") : rawValue
    }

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
    public var selection: SidebarSelection = .library(.all)
    public var browseMode: BrowseMode = .popular
    public var languageFilter: LanguageFilter = .all
    public var searchQuery: String = ""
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
    public var downloadRelinkError: String?

    // Manga Catalog
    public var catalogItems: [MangaSummary] = []
    public var isLoadingCatalog: Bool = false
    public var catalogError: String?
    public var currentPage: Int = 1
    public var hasNextPage: Bool = false
    /// The query of the latest catalog load, set when it starts.
    public private(set) var lastRemoteSearchQuery: String = ""
    /// The query the shown `catalogItems` came from; until a search lands, the field filters them locally.
    private var shownSearchQuery = ""

    // Selected Manga & Inspector Detail
    public var selectedManga: MangaSummary?
    public var selectedDetail: MangaDetail?
    public var isLoadingDetail: Bool = false
    public var detailError: String?
    /// Set when the selected series is offered by several sources (catalog) or has linked sources (library).
    public private(set) var selectedGroup: MangaGroup?
    public private(set) var migratingEntryId: String?
    public private(set) var searchingSourcesForEntryId: String?
    private var didPickSource = false
    private var groupTask: Task<Void, Never>?

    // Active Cinema Reader Session
    public var activeReaderSession: ReaderSession?
    public private(set) var resumingMangaId: String? = nil

    public let sourcePreferences: SourcePreferenceStore
    private let metadataCache: MetadataDiskCache
    private var runtimeCache: [String: JSExtensionRuntime] = [:]
    private var headerCache: [String: (headers: [String: String], baseUrl: String, fetchedAt: Date)] = [:]
    private var detailCache: [String: MangaDetail] = [:]
    private var detailFetches: [String: Task<MangaDetail, Error>] = [:]
    private var catalogLoadID: UUID?
    private var catalogTask: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?
    private var hasStarted = false
    private var suppressAutoReload = false

    public init(
        repositoryService: ExtensionRepositoryService = ExtensionRepositoryService(),
        downloadManager: DownloadManager? = nil,
        readingProgress: ReadingProgressStore? = nil,
        library: LibraryStore? = nil,
        metadataCache: MetadataDiskCache? = nil,
        sourcePreferences: SourcePreferenceStore? = nil
    ) {
        self.repositoryService = repositoryService
        self.downloadManager = downloadManager ?? DownloadManager()
        self.readingProgress = readingProgress ?? ReadingProgressStore()
        self.library = library ?? LibraryStore()
        self.metadataCache = metadataCache ?? MetadataDiskCache()
        self.sourcePreferences = sourcePreferences ?? SourcePreferenceStore()
        self.repositories = repositoryService.loadRepositories()
        self.installedExtensions = repositoryService.loadInstalledExtensions()
        recomputeUpdatesAvailable()
        self.downloadManager.runtimeProvider = { [weak self] sourceKey in
            guard let self else { throw JSExtensionError.missingResult(source: sourceKey, method: "runtime") }
            return try await MainActor.run { try self.runtime(for: sourceKey) }
        }
    }

    // MARK: - Derived State

    public var filteredCatalogItems: [MangaSummary] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isRemoteMatch = !q.isEmpty && q == shownSearchQuery.lowercased()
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

    /// "All sources" merges the same series across sources (and languages, when all are shown);
    /// a single source lists its titles as they are.
    public var catalogGroups: [MangaGroup] {
        let items = filteredCatalogItems
        guard case .allSources = selection else { return items.map { MangaGroup(members: [$0]) } }
        return MangaMatching.group(items, preferredLanguage: preferredSourceLanguage)
    }

    public private(set) var updatesAvailable: [String: RemoteExtensionManifest] = [:]

    private func recomputeUpdatesAvailable() {
        var map: [String: RemoteExtensionManifest] = [:]
        let remoteByKey = Dictionary(grouping: remoteCatalog, by: \.uniqueKey)
        let libraryURL = ExtensionRepository.yumeLibrary.url
        for ext in installedExtensions {
            for candidate in remoteByKey[ext.uniqueKey] ?? [] {
                let version = compareSemanticVersions(candidate.version, ext.version)
                if ext.repoURL == "builtin://yume" {
                    guard candidate.repoURL == libraryURL, version != .orderedAscending else { continue }
                } else {
                    guard version == .orderedDescending,
                          ext.repoURL != libraryURL || candidate.repoURL == libraryURL else { continue }
                }
                map[ext.uniqueKey] = candidate
                break
            }
        }
        updatesAvailable = map
    }

    public var hasExtensionUpdates: Bool {
        !updatesAvailable.isEmpty
    }

    /// The library entry shown in the inspector, also while it shows one of the entry's linked sources.
    public var selectedLibraryEntryId: String? {
        selectedManga.flatMap { library.entry(containing: $0.id)?.id }
    }

    public var filteredLibraryEntries: [LibraryEntry] {
        guard case .library(let filter) = selection else { return [] }
        return library.filteredEntries(filter: filter, query: librarySearchQuery, keeping: selectedLibraryEntryId)
    }

    public var resumeLibraryEntries: [LibraryEntry] {
        library.resumeEntries(readingProgress: readingProgress, limit: 3)
    }

    public var currentSourceTitle: String {
        switch selection {
        case .library(let filter):
            return filter == .all ? L10n.text("All manga") : filter.displayName
        case .allSources: return L10n.text("All sources")
        case .downloads: return L10n.text("Downloads")
        case .extensions: return L10n.text("Extensions")
        case .source(let key):
            if let ext = installedExtensions.first(where: { $0.uniqueKey == key }) {
                return "\(ext.name) (\(ext.displayLang))"
            }
            return L10n.text("Source")
        }
    }

    // MARK: - Startup & Repositories

    public func startup() async {
        guard !hasStarted else { return }
        hasStarted = true

        // Runtimes are loaded by `init`, so the restored queue can start now; the network sync below can be slow.
        downloadManager.startRestoredQueue()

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
        case .library, .downloads, .extensions:
            break
        }

        await refreshLibraryChapterCounts()
    }

    public func syncRepositories() async {
        isSyncingRepos = true
        repoSyncError = nil
        defer { isSyncingRepos = false }

        var aggregated: [RemoteExtensionManifest] = []
        let libraryURL = ExtensionRepository.yumeLibrary.url
        var libraryFailed = false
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
                libraryFailed = libraryFailed || updatedRepos[idx].url == libraryURL
                errors.append("\(updatedRepos[idx].name): \(error.localizedDescription)")
            }
        }

        // Prefer maintained library sources, then the newest community version.
        var bestByKey: [String: RemoteExtensionManifest] = [:]
        for item in aggregated {
            if let existing = bestByKey[item.uniqueKey] {
                let isLibrary = item.repoURL == libraryURL
                let existingIsLibrary = existing.repoURL == libraryURL
                let preferred = if isLibrary != existingIsLibrary {
                    isLibrary
                } else {
                    compareSemanticVersions(item.version, existing.version) == .orderedDescending
                }
                if preferred {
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

        if (libraryFailed || aggregated.isEmpty) && !errors.isEmpty {
            repoSyncError = errors.joined(separator: "\n")
        }

        for ext in installedExtensions where ext.repoURL == "builtin://yume" {
            await updateExtension(uniqueKey: ext.uniqueKey)
        }
    }

    public func addRepository(urlString: String) async {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !repositories.contains(where: { $0.url == trimmed }) else { return }
        let host = URL(string: trimmed)?.host ?? L10n.text("Catalog")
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
            extensionActionError = L10n.text("Could not install \(manifest.name): \(error.localizedDescription)")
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
        let rt = try JSExtensionRuntime(installedExtension: ext, scriptSource: script, preferences: sourcePreferences)
        runtimeCache[sourceKey] = rt
        return rt
    }

    public func sourcePreferenceList(for sourceKey: String) throws -> SourcePreferenceList {
        try runtime(for: sourceKey).preferenceList
    }

    public func setSourcePreference(
        _ value: SourcePreferenceValue,
        for descriptor: SourcePreferenceDescriptor,
        source sourceKey: String
    ) {
        guard sourcePreferences.set(value, for: descriptor, source: sourceKey) else { return }
        sourcePreferencesDidChange(sourceKey)
    }

    public func resetSourcePreferences(_ descriptors: [SourcePreferenceDescriptor], source sourceKey: String) {
        sourcePreferences.reset(descriptors, source: sourceKey)
        sourcePreferencesDidChange(sourceKey)
    }

    /// Headers are cached for 30 minutes and an adapter may read preferences at construction: drop both.
    private func sourcePreferencesDidChange(_ sourceKey: String) {
        invalidateHeaderCache(for: sourceKey)
        runtimeCache.removeValue(forKey: sourceKey)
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
        // A preference change, update or removal during the await replaced the runtime: don't cache the stale result.
        if runtimeCache[sourceKey] === rt {
            headerCache[sourceKey] = (headers, baseUrl, Date())
        }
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
        case .library, .downloads, .extensions:
            return
        }

        guard !targets.isEmpty else {
            catalogItems = []
            hasNextPage = false
            catalogError = nil
            return
        }

        let loadID = UUID()
        catalogLoadID = loadID
        isLoadingCatalog = true
        catalogError = nil
        if !append {
            currentPage = 1
        }

        // More pages continue the shown results, even if the field changed since.
        let query = append ? shownSearchQuery : searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        lastRemoteSearchQuery = query
        let mode = browseMode

        var pages: [[MangaSummary]] = Array(repeating: [], count: targets.count)
        var anyNext = false
        var errors: [String] = []

        await withTaskGroup(of: (Int, String, Result<MangaPageResult, Error>).self) { group in
            for (index, ext) in targets.enumerated() {
                group.addTask { [weak self] in
                    guard let self else { return (index, ext.name, .success(MangaPageResult(list: [], hasNextPage: false))) }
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
                        return (index, ext.name, .success(res))
                    } catch {
                        return (index, ext.name, .failure(error))
                    }
                }
            }

            for await (index, name, result) in group {
                switch result {
                case .success(let pageRes):
                    pages[index] = pageRes.list
                    if pageRes.hasNextPage { anyNext = true }
                case .failure(let err):
                    errors.append("\(name): \(err.localizedDescription)")
                }
            }
        }
        // Arrival order would reshuffle the grid on every load.
        let collected = MangaMatching.interleavedByRank(pages)

        // A newer load (a reload during "load more") owns the list and the loading flag.
        guard catalogLoadID == loadID else { return }
        if Task.isCancelled {
            isLoadingCatalog = false
            return
        }

        shownSearchQuery = query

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
        groupTask?.cancel()
        groupTask = nil
        selectedGroup = nil
        selectedManga = nil
        selectedDetail = nil
        isLoadingDetail = false
        detailError = nil
    }

    public func selectManga(_ manga: MangaSummary) {
        groupTask?.cancel()
        selectedGroup = nil
        showManga(manga)
    }

    /// Shows the group's first source, then loads every member's chapters. With `pickBestSource`,
    /// it switches to the best one unless the user picked a source meanwhile.
    public func selectGroup(_ group: MangaGroup, pickBestSource: Bool = true) {
        guard group.isMerged else {
            selectManga(group.primary)
            return
        }
        groupTask?.cancel()
        selectedGroup = group
        didPickSource = false
        showManga(group.primary)
        if let entry = group.members.lazy.compactMap({ self.library.entry(for: $0.id) }).first {
            library.link(group.members, to: entry.id)
        }
        let primaryLoad = detailTask
        groupTask = Task { [weak self] in
            await self?.loadChapterCounts(of: group, waitingFor: primaryLoad, pickBestSource: pickBestSource)
        }
    }

    public func selectLibraryEntry(_ entry: LibraryEntry) {
        selectGroup(entry.group, pickBestSource: false)
    }

    /// Switches the inspector to another member of the selected group.
    public func switchSource(to manga: MangaSummary) {
        didPickSource = true
        showManga(manga)
    }

    /// Chapters known for a source, once its detail has been loaded.
    public func chapterCount(for mangaId: String) -> Int? {
        detailCache[mangaId]?.chapters.count
    }

    /// When every language is shown, the app language's sources come first.
    public var preferredSourceLanguage: String? {
        guard languageFilter == .all else { return nil }
        return Locale.preferredLanguages.first.flatMap { Locale(identifier: $0).language.languageCode?.identifier }
    }

    private func loadChapterCounts(of group: MangaGroup, waitingFor primaryLoad: Task<Void, Never>?, pickBestSource: Bool) async {
        await withDiscardingTaskGroup { tasks in
            for member in group.members.dropFirst() {
                tasks.addTask { [weak self] in
                    _ = await self?.detail(for: member, allowStale: true)
                }
            }
        }
        await primaryLoad?.value
        guard pickBestSource, !Task.isCancelled, !didPickSource, selectedGroup?.id == group.id,
              let best = bestSource(in: group), best.id != selectedManga?.id else { return }
        showManga(best)
    }

    /// Among sources with chapters: the preferred language first, then the most chapters.
    private func bestSource(in group: MangaGroup) -> MangaSummary? {
        let language = (preferredSourceLanguage ?? group.primary.sourceLang).lowercased()
        let withChapters = group.members.filter { (chapterCount(for: $0.id) ?? 0) > 0 }
        let inLanguage = withChapters.filter { $0.sourceLang.lowercased() == language }
        return (inLanguage.isEmpty ? withChapters : inLanguage)
            .max { (chapterCount(for: $0.id) ?? 0) < (chapterCount(for: $1.id) ?? 0) }
    }

    /// Memory cache, then disk cache, then the source.
    private func detail(for manga: MangaSummary, allowStale: Bool) async -> MangaDetail? {
        if let cached = detailCache[manga.id] { return cached }
        if let disk = await metadataCache.loadDetail(for: manga.id), allowStale || !disk.isStale {
            detailCache[manga.id] = disk.detail
            return disk.detail
        }
        return try? await fetchFromSource(manga)
    }

    /// One request per manga at a time: concurrent callers share it instead of fetching twice.
    private func fetchFromSource(_ manga: MangaSummary) async throws -> MangaDetail {
        if let running = detailFetches[manga.id] {
            return try await running.value
        }
        let fetch = Task { () async throws -> MangaDetail in
            let detail = try await self.runtime(for: manga.sourceKey).getDetail(url: manga.link)
            self.detailCache[manga.id] = detail
            await self.metadataCache.saveDetail(detail, for: manga.id)
            return detail
        }
        detailFetches[manga.id] = fetch
        defer { detailFetches[manga.id] = nil }
        return try await fetch.value
    }

    private func showManga(_ manga: MangaSummary) {
        selectedManga = manga
        library.markChaptersSeen(for: manga.id)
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
            let detail = try await fetchFromSource(manga)
            if Task.isCancelled { return }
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
        let isOnScreen = selectedManga?.id == manga.id || activeReaderSession?.seriesKey == manga.id
        library.updateMetadata(for: enriched, chapterCount: detail.chapters.count, markSeen: isOnScreen)
    }

    public func handleSelectionChange(_ newValue: SidebarSelection) {
        guard !suppressAutoReload else { return }
        clearSelection()
        switch newValue {
        case .allSources, .source:
            Task { await reloadCatalog() }
        case .library, .downloads, .extensions:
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
            if let group = catalogGroups.first(where: { $0.contains(mangaId: firstAlt.id) }) {
                selectGroup(group)
            } else {
                selectManga(firstAlt)
            }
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
        )
    }

    public func relinkDownload(_ record: LocalDownloadRecord, to url: URL) async {
        do {
            try await downloadManager.relink(recordId: record.id, to: url)
            downloadRelinkError = nil
        } catch {
            downloadRelinkError = error.localizedDescription
        }
    }

    /// Timestamps follow reading order so the furthest chapter marked becomes the series' latest progress.
    /// Steps are whole seconds ending now: progress is saved as ISO 8601, which drops fractions.
    public func markChapters(_ chapters: [ChapterInfo], read: Bool, for manga: MangaSummary) {
        let entries = chapters.map {
            ReaderChapterEntry(
                sourceKey: manga.sourceKey,
                sourceName: manga.sourceName,
                chapterName: $0.name,
                chapterUrl: $0.url,
                chapterNumber: $0.chapterNumber
            )
        }
        let start = Date().addingTimeInterval(-Double(entries.count))
        for (offset, entry) in ReaderChapterOrdering.normalizeReadingOrder(entries).enumerated() {
            readingProgress.setCompleted(
                read,
                chapterId: entry.id,
                seriesKey: manga.id,
                chapterName: entry.chapterName,
                at: start.addingTimeInterval(Double(offset + 1))
            )
        }
    }

    /// Refreshes chapter counts of saved series so the library can badge new chapters.
    public func refreshLibraryChapterCounts() async {
        let mangas = library.entries.map(\.manga)
        await withTaskGroup(of: Void.self) { group in
            for (index, manga) in mangas.enumerated() {
                if index >= 3 { await group.next() }
                group.addTask { [weak self] in
                    await self?.refreshChapterCount(for: manga)
                }
            }
        }
    }

    private func refreshChapterCount(for manga: MangaSummary) async {
        if let detail = await detail(for: manga, allowStale: false) {
            syncLibraryMetadataIfSaved(manga: manga, detail: detail)
        }
    }

    /// Makes `target` the library entry's main source and carries reading progress over by chapter number.
    /// Nothing changes when it throws.
    public func migrateLibraryEntry(_ entryId: String, to target: MangaSummary) async throws(SourceMigrationError) {
        guard migratingEntryId == nil, let entry = library.entry(for: entryId) else { return }
        migratingEntryId = entryId
        defer { migratingEntryId = nil }

        guard let targetDetail = await detail(for: target, allowStale: true) else {
            throw .chaptersUnavailable(sourceName: target.sourceName)
        }
        guard !targetDetail.chapters.isEmpty else {
            throw .noChapters(sourceName: target.sourceName)
        }
        let oldChapters = await detail(for: entry.manga, allowStale: true)?.chapters ?? []
        let oldNumbers = Dictionary(
            oldChapters.compactMap { chapter in chapter.chapterNumber.map { ("\(entry.manga.sourceKey)::\(chapter.url)", $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        let targetByNumber = Dictionary(
            targetDetail.chapters.compactMap { chapter in chapter.chapterNumber.map { ($0, chapter) } },
            uniquingKeysWith: { first, _ in first }
        )

        for record in readingProgress.progressByChapterId.values where record.seriesKey == entry.id {
            guard let number = oldNumbers[record.chapterId] ?? ChapterInfo.parseChapterNumber(from: record.chapterName),
                  let chapter = targetByNumber[number] else { continue }
            readingProgress.copyProgress(
                record,
                toChapterId: "\(target.sourceKey)::\(chapter.url)",
                seriesKey: target.id,
                chapterName: chapter.name
            )
        }
        library.migrate(entryId: entry.id, to: target, chapterCount: targetDetail.chapters.count)
    }

    /// Searches the other installed sources for the entry's title and links exact matches.
    @discardableResult
    public func findOtherSources(for entryId: String) async -> Int {
        guard searchingSourcesForEntryId == nil, let entry = library.entry(for: entryId) else { return 0 }
        searchingSourcesForEntryId = entryId
        defer { searchingSourcesForEntryId = nil }

        let others = installedExtensions.filter { $0.uniqueKey != entry.manga.sourceKey }
        let found = await withTaskGroup(of: MangaSummary?.self) { tasks in
            for ext in others {
                tasks.addTask { [weak self] in
                    guard let self,
                          let rt = try? await MainActor.run(body: { try self.runtime(for: ext.uniqueKey) }),
                          let page = try? await rt.search(query: entry.manga.name, page: 1) else { return nil }
                    return page.list.first { MangaMatching.isSameSeries(entry.manga, $0) }
                }
            }
            var matches: [MangaSummary] = []
            for await match in tasks {
                if let match { matches.append(match) }
            }
            return matches
        }

        library.link(found, to: entryId)
        if let updated = library.entry(for: entryId), selectedManga.map({ updated.group.contains(mangaId: $0.id) }) == true {
            selectedGroup = updated.group.isMerged ? updated.group : nil
        }
        return found.count
    }

    // MARK: - Chapter Reader

    public func openChapterInReader(
        _ chapter: ChapterInfo,
        manga: MangaSummary,
        allChapters: [ChapterInfo],
        startPage: Int? = nil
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
        let found = ordered.firstIndex(where: { $0.chapterUrl == chapter.url })
        let activeIndex = found ?? 0
        // Not found: no target, since the fallback index would be the wrong chapter.
        let target = found.flatMap { index in startPage.map { ReaderPageTarget(chapterId: ordered[index].id, pageIndex: $0) } }
        // A bookmark visit must not reorder "Continue reading" or promote a plan-to-read entry.
        if startPage == nil { library.markReadActivity(for: manga.id) }
        library.markChaptersSeen(for: manga.id)
        activeReaderSession = ReaderSession(
            seriesTitle: manga.name,
            seriesKey: manga.id,
            manga: manga,
            chapters: ordered,
            activeChapterIndex: activeIndex,
            initialTarget: target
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
            let detail = try await fetchFromSource(manga)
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
                && downloadManager.isAvailable($0)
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

    public func openLocalRecordInReader(_ record: LocalDownloadRecord, startPage: Int? = nil) {
        let seriesRecords = downloadManager.localRecords.filter {
            $0.mangaTitle == record.mangaTitle
                && (downloadManager.isAvailable($0) || $0.id == record.id)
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
        let found = sorted.firstIndex(where: { $0.id == record.id })
        let activeIndex = found ?? 0
        let target = found.flatMap { index in startPage.map { ReaderPageTarget(chapterId: entries[index].id, pageIndex: $0) } }
        activeReaderSession = ReaderSession(
            seriesTitle: record.mangaTitle,
            seriesKey: "\(record.sourceKey)::\(record.mangaTitle)",
            manga: nil,
            chapters: entries,
            activeChapterIndex: activeIndex,
            initialTarget: target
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
                downloadManager.markUnavailable(recordId: record.id)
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
