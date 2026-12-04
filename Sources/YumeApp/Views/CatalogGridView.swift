import SwiftUI
import YumeCore

struct CatalogGridView: View {
    @Bindable var store: YumeStore
    @State private var browserTarget: (title: String, url: URL)?

    private let columns = [
        GridItem(.adaptive(minimum: 142, maximum: 175), spacing: 18, alignment: .top)
    ]

    private var activeSourceExtension: InstalledExtension? {
        if case .source(let key) = store.selection {
            return store.installedExtensions.first { $0.uniqueKey == key }
        }
        return nil
    }

    var body: some View {
        Group {
            if store.installedExtensions.isEmpty && !store.isSyncingRepos {
                ContentUnavailableView {
                    Label(L10n.text("No active extensions"), systemImage: "puzzlepiece.extension")
                } description: {
                    Text(L10n.text("Install at least one Mangayomi source from the Extensions section to start browsing and downloading manga."))
                } actions: {
                    Button(L10n.text("Open Extensions")) {
                        store.selection = .extensions
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if store.isLoadingCatalog && store.filteredCatalogItems.isEmpty {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 20) {
                        ForEach(0..<12, id: \.self) { _ in
                            MangaGridCardSkeleton()
                        }
                    }
                    .padding(20)
                }
                .scrollDisabled(true)
            } else if let err = store.catalogError, store.filteredCatalogItems.isEmpty {
                ContentUnavailableView {
                    Label(L10n.text("Unable to load source"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(err)
                } actions: {
                    HStack(spacing: 10) {
                        Button(L10n.text("Retry")) {
                            Task { await store.reloadCatalog() }
                        }
                        .buttonStyle(.borderedProminent)

                        if let ext = activeSourceExtension,
                           let url = URL(string: ext.baseUrl), !ext.baseUrl.isEmpty {
                            Button(L10n.text("Open in built-in browser")) {
                                browserTarget = (ext.name, url)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            } else if store.filteredCatalogItems.isEmpty {
                ContentUnavailableView(
                    L10n.text("No manga found"),
                    systemImage: "magnifyingglass",
                    description: Text(L10n.text("Try another title, or change the language filter."))
                )
            } else {
                let groups = store.catalogGroups
                let selectedGroupId = store.selectedManga.flatMap { selected in
                    groups.first { $0.contains(mangaId: selected.id) }?.id
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        LazyVGrid(columns: columns, spacing: 20) {
                            ForEach(groups) { group in
                                let libraryEntry = group.members.lazy.compactMap { store.library.entry(containing: $0.id) }.first
                                MangaGridCard(
                                    group: group,
                                    isSelected: selectedGroupId == group.id,
                                    isInLibrary: libraryEntry != nil,
                                    downloadedCount: group.members.reduce(0) { $0 + downloadedCount(for: $1) },
                                    store: store
                                )
                                .id(group.id)
                                .onTapGesture {
                                    if selectedGroupId == group.id {
                                        store.clearSelection()
                                    } else {
                                        store.selectGroup(group)
                                    }
                                }
                                .contextMenu {
                                    if let libraryEntry {
                                        Button {
                                            store.library.remove(mangaId: libraryEntry.id)
                                        } label: {
                                            Label(L10n.text("Remove from library"), systemImage: "bookmark.slash")
                                        }
                                    } else {
                                        Button {
                                            store.library.add(group.primary, linkedSources: group.members)
                                        } label: {
                                            Label(L10n.text("Add to library"), systemImage: "bookmark")
                                        }
                                    }
                                }
                            }
                        }

                        if store.hasNextPage {
                            ProgressView()
                                .controlSize(.small)
                                .frame(maxWidth: .infinity)
                                .padding(.top, 6)
                                // Re-runs after each page, so a short page that leaves this visible keeps loading.
                                .task(id: store.catalogItems.count) {
                                    await store.loadMoreCatalog()
                                }
                        }
                    }
                    .padding(20)
                }
                .gridKeyboardNavigation(
                    ids: groups.map(\.id),
                    selectedID: selectedGroupId,
                    minimumItemWidth: 142,
                    spacing: 18,
                    horizontalPadding: 20,
                    onSelect: { id in
                        if let group = groups.first(where: { $0.id == id }) {
                            store.selectGroup(group)
                        }
                    },
                    onActivate: { _ in
                        if let manga = store.selectedManga {
                            Task { await store.resumeReadingInReader(for: manga) }
                        }
                    }
                )
                .overlay(alignment: .topTrailing) {
                    if store.isLoadingCatalog {
                        ProgressView()
                            .controlSize(.small)
                            .padding(8)
                            .background(.regularMaterial, in: Circle())
                            .padding(14)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .searchable(text: $store.searchQuery, placement: .toolbar, prompt: L10n.text("Search manga…"))
        .onSubmit(of: .search) {
            Task { await store.reloadCatalog() }
        }
        .task(id: store.searchQuery) {
            let query = store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard query != store.lastRemoteSearchQuery else { return }
            // Query the sources once typing pauses; clearing the field reloads at once.
            if !query.isEmpty {
                try? await Task.sleep(for: .milliseconds(500))
            }
            guard !Task.isCancelled, query != store.lastRemoteSearchQuery else { return }
            await store.reloadCatalog()
        }
        .sheet(isPresented: Binding(
            get: { browserTarget != nil },
            set: { if !$0 { browserTarget = nil } }
        )) {
            if let target = browserTarget {
                WebViewCookieSheet(title: target.title, url: target.url) {
                    store.invalidateHeaderCache(for: activeSourceExtension?.uniqueKey)
                    Task { await store.reloadCatalog() }
                }
            }
        }
    }

    private func downloadedCount(for manga: MangaSummary) -> Int {
        store.downloadManager.downloadedCount(sourceKey: manga.sourceKey, mangaTitle: manga.name)
    }
}

private struct MangaGridCard: View {
    let group: MangaGroup
    let isSelected: Bool
    let isInLibrary: Bool
    let downloadedCount: Int
    let store: YumeStore

    private var manga: MangaSummary { group.primary }

    private var subtitle: String {
        guard group.isMerged else { return "\(manga.sourceName) · \(manga.sourceLang)" }
        return "\(L10n.text("\(group.members.count) sources")) · \(group.languages.joined(separator: " · "))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            AuthenticatedCoverImage(
                urlString: manga.imageUrl,
                sourceKey: manga.sourceKey,
                title: manga.name,
                store: store,
                maxPixelSize: 400
            )
            .aspectRatio(180.0 / 256.0, contentMode: .fit)
            .overlay(alignment: .bottomLeading) {
                if group.isMerged {
                    CoverBadge(
                        systemImage: "square.stack.fill",
                        text: "\(group.members.count)",
                        tint: .black.opacity(0.75),
                        label: L10n.text("Available from \(group.members.count) sources")
                    )
                    .padding(7)
                }
            }
            .overlay(alignment: .top) {
                if isInLibrary || downloadedCount > 0 {
                    HStack(spacing: 4) {
                        if isInLibrary {
                            CoverBadge(systemImage: "bookmark.fill", tint: Color.accentColor.opacity(0.92), label: L10n.text("In library"))
                        }

                        Spacer(minLength: 4)

                        if downloadedCount > 0 {
                            CoverBadge(
                                systemImage: "arrow.down",
                                text: "\(downloadedCount)",
                                tint: .black.opacity(0.75),
                                label: L10n.text("\(downloadedCount) downloaded")
                            )
                        }
                    }
                    .padding(7)
                }
            }

            Text(manga.name)
                .font(.system(size: 12.5, weight: .semibold))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .foregroundStyle(.primary)

            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.06) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 2)
        )
        .contentShape(Rectangle())
    }
}

private struct MangaGridCardSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            SkeletonBlock(cornerRadius: 7)
                .aspectRatio(180.0 / 256.0, contentMode: .fit)

            SkeletonBlock(cornerRadius: 4)
                .frame(height: 12)
                .padding(.trailing, 18)

            SkeletonBlock(cornerRadius: 4)
                .frame(width: 92, height: 10)
        }
        .padding(7)
    }
}
