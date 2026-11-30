import SwiftUI
import YumeCore

struct MainSplitView: View {
    @Bindable var store: YumeStore
    @State private var inspectorVisible: Bool = true

    private var showsInspector: Bool {
        switch store.selection {
        case .allSources, .source:
            return inspectorVisible
        case .downloads, .downloaded, .extensions:
            return false
        }
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(store: store)
                .navigationSplitViewColumnWidth(min: 208, ideal: 228, max: 268)
        } detail: {
            detailContent
                .navigationTitle(store.currentSourceTitle)
                .toolbar {
                    if case .allSources = store.selection {
                        catalogToolbarItems
                    } else if case .source = store.selection {
                        catalogToolbarItems
                    }
                }
        }
        .inspector(isPresented: Binding(
            get: { showsInspector },
            set: { inspectorVisible = $0 }
        )) {
            MangaInspectorView(store: store)
                .inspectorColumnWidth(min: 310, ideal: 348, max: 420)
        }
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

            Button {
                inspectorVisible.toggle()
            } label: {
                Label("Ispettore", systemImage: "sidebar.right")
            }
            .help("Mostra o nascondi ispettore capitoli")
        }
    }
}
