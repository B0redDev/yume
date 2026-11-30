import Foundation
import Observation

public enum SidebarSelection: Hashable, Sendable {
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

    // Navigation & Filters
    public var selection: SidebarSelection = .allSources
    public var browseMode: BrowseMode = .popular
    public var languageFilter: LanguageFilter = .all
    public var searchQuery: String = ""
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

    private var runtimeCache: [String: JSExtensionRuntime] = [:]
    private var detailCache: [String: MangaDetail] = [:]
    private var catalogTask: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?
    private var hasStarted = false
    private var suppressAutoReload = false

    public init(
        repositoryService: ExtensionRepositoryService = ExtensionRepositoryService(),
        downloadManager: DownloadManager? = nil
    ) {
        self.repositoryService = repositoryService
        self.downloadManager = downloadManager ?? DownloadManager()
        self.repositories = repositoryService.loadRepositories()
        self.installedExtensions = repositoryService.upgradeBuiltInExtensionsIfNeeded()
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

    public var updatesAvailable: [String: RemoteExtensionManifest] {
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
        return map
    }

    public var hasExtensionUpdates: Bool {
        !updatesAvailable.isEmpty
    }

    public var currentSourceTitle: String {
        switch selection {
        case .allSources: return "Tutti i manga"
        case .downloads: return "In download"
        case .downloaded: return "Scaricati"
        case .extensions: return "Estensioni Wotaku / Mangayomi"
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

        await reloadCatalog()
    }

    public func syncRepositories() async {
        isSyncingRepos = true
        repoSyncError = nil
        defer { isSyncingRepos = false }

        var aggregated: [RemoteExtensionManifest] = BuiltInExtensions.all.map(\.manifest)
        var updatedRepos = repositories
        var errors: [String] = []

        for idx in updatedRepos.indices {
            do {
                let manifests = try await repositoryService.fetchRepository(updatedRepos[idx])
                updatedRepos[idx].lastSyncedAt = Date()
                updatedRepos[idx].extensionCount = manifests.count
                aggregated.append(contentsOf: manifests)
            } catch {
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
            installedExtensions = repositoryService.loadInstalledExtensions()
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
        repositoryService.removeExtension(uniqueKey: uniqueKey)
        installedExtensions = repositoryService.loadInstalledExtensions()
        if case .source(let key) = selection, key == uniqueKey {
            selection = .allSources
        }
        catalogItems.removeAll { $0.sourceKey == uniqueKey }
        if selectedManga?.sourceKey == uniqueKey {
            selectedManga = filteredCatalogItems.first
            if let next = selectedManga {
                selectManga(next)
            } else {
                selectedDetail = nil
            }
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
        case .downloads, .downloaded, .extensions:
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
            if selectedManga == nil || !catalogItems.contains(where: { $0.id == selectedManga?.id }) {
                if let first = filteredCatalogItems.first {
                    selectManga(first)
                }
            }
        }

        hasNextPage = anyNext
        isLoadingCatalog = false

        if catalogItems.isEmpty && !errors.isEmpty {
            catalogError = errors.joined(separator: "\n")
        }
    }

    // MARK: - Detail & Downloads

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
            await self?.fetchDetail(for: manga)
        }
    }

    private func fetchDetail(for manga: MangaSummary) async {
        isLoadingDetail = true
        detailError = nil
        defer { isLoadingDetail = false }

        do {
            let rt = try runtime(for: manga.sourceKey)
            let detail = try await rt.getDetail(url: manga.link)
            if Task.isCancelled { return }
            detailCache[manga.id] = detail
            if selectedManga?.id == manga.id {
                selectedDetail = detail
            }
        } catch is CancellationError {
            return
        } catch {
            if selectedManga?.id == manga.id {
                detailError = error.localizedDescription
            }
        }
    }

    public func handleSelectionChange(_ newValue: SidebarSelection) {
        guard !suppressAutoReload else { return }
        switch newValue {
        case .allSources, .source:
            Task { await reloadCatalog() }
        case .downloads, .downloaded, .extensions:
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
}
