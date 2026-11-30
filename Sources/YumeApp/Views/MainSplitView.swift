import SwiftUI
import YumeCore

struct MainSplitView: View {
    @Bindable var store: YumeStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shouldShowInspector: Bool {
        guard store.selectedManga != nil else { return false }
        switch store.selection {
        case .library, .allSources, .source:
            return true
        case .downloads, .downloaded, .extensions:
            return false
        }
    }

    var body: some View {
        ZStack {
            NavigationSplitView {
                SidebarView(store: store)
                    .navigationSplitViewColumnWidth(min: 208, ideal: 228, max: 268)
            } detail: {
                ZStack(alignment: .trailing) {
                    detailContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if shouldShowInspector {
                        MangaInspectorView(store: store)
                            .frame(width: 364)
                            .frame(maxHeight: .infinity)
                            .background(Color(nsColor: .windowBackgroundColor))
                            .overlay(alignment: .leading) {
                                Rectangle()
                                    .fill(Color.primary.opacity(0.11))
                                    .frame(width: 1)
                            }
                            .shadow(color: .black.opacity(0.24), radius: 20, x: -6, y: 0)
                            .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                            .zIndex(10)
                    }
                }
                .clipped()
                .animation(
                    reduceMotion
                        ? .easeOut(duration: 0.14)
                        : .timingCurve(0.23, 1, 0.32, 1, duration: 0.24),
                    value: shouldShowInspector
                )
                .navigationTitle(store.currentSourceTitle)
                .toolbar {
                    if store.activeReaderSession == nil {
                        switch store.selection {
                        case .library:
                            libraryToolbarItems
                        case .allSources, .source:
                            catalogToolbarItems
                        case .downloads, .downloaded, .extensions:
                            ToolbarItemGroup(placement: .automatic) {}
                        }
                    }
                }
            }
            .opacity(store.activeReaderSession == nil ? 1 : 0)
            .allowsHitTesting(store.activeReaderSession == nil)
            .onExitCommand {
                if store.activeReaderSession == nil && store.selectedManga != nil {
                    store.clearSelection()
                }
            }

            if let session = store.activeReaderSession {
                MangaReaderView(store: store, session: session)
                    .id(session.id)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: store.activeReaderSession?.id)
        .onChange(of: store.selection) { _, newValue in
            store.handleSelectionChange(newValue)
        }
        .onChange(of: store.browseMode) { _, _ in
            Task { await store.reloadCatalog() }
        }
        .onChange(of: store.languageFilter) { _, _ in
            store.handleLanguageFilterChange()
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch store.selection {
        case .library:
            LibraryView(store: store)
        case .allSources, .source:
            CatalogGridView(store: store)
        case .downloads:
            DownloadsView(store: store)
        case .downloaded:
            DownloadedLibraryView(store: store)
        case .extensions:
            ExtensionsView(store: store)
        }
    }

    @ToolbarContentBuilder
    private var libraryToolbarItems: some ToolbarContent {
        ToolbarItemGroup(placement: .automatic) {
            Picker("Stato", selection: $store.libraryFilter) {
                ForEach(LibraryFilter.allCases) { filter in
                    Text(filter.displayName).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 316)

            Menu {
                Picker("Ordina per", selection: Binding(
                    get: { store.library.sortOrder },
                    set: { store.library.sortOrder = $0 }
                )) {
                    ForEach(LibrarySortOrder.allCases) { order in
                        Text(order.displayName).tag(order)
                    }
                }
            } label: {
                Label("Ordina", systemImage: "arrow.up.arrow.down")
            }
            .help("Ordina libreria")
        }
    }

    @ToolbarContentBuilder
    private var catalogToolbarItems: some ToolbarContent {
        ToolbarItemGroup(placement: .automatic) {
            Picker("Modalità", selection: $store.browseMode) {
                ForEach(BrowseMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 158)

            Picker("Lingua", selection: $store.languageFilter) {
                ForEach(LanguageFilter.allCases) { lang in
                    Text(lang.rawValue).tag(lang)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 146)

            Button {
                Task { await store.reloadCatalog() }
            } label: {
                Label("Aggiorna catalogo", systemImage: "arrow.clockwise")
            }
            .help("Ricarica catalogo")
        }
    }
}
