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
                    Label("Nessuna estensione attiva", systemImage: "puzzlepiece.extension")
                } description: {
                    Text("Installa almeno una fonte Mangayomi dalla sezione Estensioni per iniziare a sfogliare e scaricare manga.")
                } actions: {
                    Button("Apri Estensioni") {
                        store.selection = .extensions
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if store.isLoadingCatalog && store.catalogItems.isEmpty {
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
                    Label("Impossibile caricare la fonte", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(err)
                } actions: {
                    HStack(spacing: 10) {
                        Button("Riprova") {
                            Task { await store.reloadCatalog() }
                        }
                        .buttonStyle(.borderedProminent)

                        if let ext = activeSourceExtension,
                           let url = URL(string: ext.baseUrl), !ext.baseUrl.isEmpty {
                            Button("Apri nel browser integrato") {
                                browserTarget = (ext.name, url)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            } else if store.filteredCatalogItems.isEmpty {
                ContentUnavailableView(
                    "Nessun manga trovato",
                    systemImage: "magnifyingglass",
                    description: Text("Premi Invio nella barra di ricerca per interrogare direttamente le fonti attive o modifica il filtro lingua.")
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        LazyVGrid(columns: columns, spacing: 20) {
                            ForEach(store.filteredCatalogItems) { manga in
                                let inLibrary = store.library.contains(mangaId: manga.id)
                                MangaGridCard(
                                    manga: manga,
                                    isSelected: store.selectedManga?.id == manga.id,
                                    isInLibrary: inLibrary,
                                    downloadedCount: downloadedCount(for: manga),
                                    store: store
                                )
                                .onTapGesture {
                                    if store.selectedManga?.id == manga.id {
                                        store.clearSelection()
                                    } else {
                                        store.selectManga(manga)
                                    }
                                }
                                .contextMenu {
                                    Button {
                                        store.library.toggle(manga)
                                    } label: {
                                        Label(
                                            inLibrary ? "Rimuovi dalla libreria" : "Aggiungi alla libreria",
                                            systemImage: inLibrary ? "bookmark.slash" : "bookmark"
                                        )
                                    }
                                }
                            }
                        }

                        if store.hasNextPage {
                            HStack {
                                Spacer()
                                Button {
                                    Task { await store.loadMoreCatalog() }
                                } label: {
                                    if store.isLoadingCatalog {
                                        ProgressView()
                                            .controlSize(.small)
                                            .padding(.horizontal, 12)
                                    } else {
                                        Text("Carica altri titoli")
                                    }
                                }
                                .buttonStyle(.bordered)
                                .disabled(store.isLoadingCatalog)
                                Spacer()
                            }
                            .padding(.top, 6)
                        }
                    }
                    .padding(20)
                }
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
        .searchable(text: $store.searchQuery, placement: .toolbar, prompt: "Cerca manga…")
        .onSubmit(of: .search) {
            Task { await store.reloadCatalog() }
        }
        .onChange(of: store.searchQuery) { oldVal, newVal in
            if !oldVal.isEmpty && newVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !store.lastRemoteSearchQuery.isEmpty {
                Task { await store.reloadCatalog() }
            }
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
    let manga: MangaSummary
    let isSelected: Bool
    let isInLibrary: Bool
    let downloadedCount: Int
    let store: YumeStore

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
            .overlay(alignment: .top) {
                if isInLibrary || downloadedCount > 0 {
                    HStack(spacing: 4) {
                        if isInLibrary {
                            Label("In libreria", systemImage: "bookmark.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .lineLimit(1)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Color.accentColor.opacity(0.92), in: Capsule())
                                .foregroundStyle(.white)
                        }

                        Spacer(minLength: 4)

                        if downloadedCount > 0 {
                            Text("\(downloadedCount) scaricati")
                                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                .lineLimit(1)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(.black.opacity(0.75), in: Capsule())
                                .foregroundStyle(.white)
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

            Text("\(manga.sourceName) · \(manga.sourceLang)")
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
