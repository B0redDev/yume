import SwiftUI
import YumeCore

struct MainSplitView: View {
    @Bindable var store: YumeStore

    private var shouldShowInspector: Bool {
        guard store.selectedManga != nil else { return false }
        switch store.selection {
        case .library, .allSources, .source:
            return true
        case .downloads, .extensions:
            return false
        }
    }

    var body: some View {
        ZStack {
            NavigationSplitView {
                SidebarView(store: store)
                    .navigationSplitViewColumnWidth(min: 208, ideal: 228, max: 268)
            } detail: {
                detailContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .inspector(isPresented: Binding(
                        get: { shouldShowInspector },
                        set: { if !$0 { store.clearSelection() } }
                    )) {
                        MangaInspectorView(store: store)
                            .inspectorColumnWidth(min: 320, ideal: 364, max: 460)
                    }
                    // Opened tens of times a day: animating it would re-lay out the whole grid every frame,
                    // with covers jumping between column counts. It snaps open and closed instead.
                    .transaction(value: shouldShowInspector) { transaction in
                        transaction.animation = nil
                        transaction.disablesAnimations = true
                    }
                    // SwiftUI redraws the title over the page whenever it refreshes the window,
                    // whatever AppKit's titleVisibility says, so the reader blanks it here.
                    .navigationTitle(store.activeReaderSession == nil ? store.currentSourceTitle : "")
                    .toolbar {
                        switch store.selection {
                        case .library:
                            libraryToolbarItems
                        case .allSources, .source:
                            catalogToolbarItems
                        case .downloads, .extensions:
                            ToolbarItemGroup(placement: .automatic) {}
                        }
                    }
                    .toolbar(store.activeReaderSession == nil ? .automatic : .hidden, for: .windowToolbar)
            }
            // Stays visible under the opaque reader, so the reader fades over it instead of both
            // full-window layers blending (and the window background showing through mid-fade).
            .allowsHitTesting(store.activeReaderSession == nil)
            .accessibilityHidden(store.activeReaderSession != nil)
            .onExitCommand {
                if store.activeReaderSession == nil && store.selectedManga != nil {
                    store.clearSelection()
                }
            }

            if let session = store.activeReaderSession {
                ReaderHost(store: store, session: session)
                    .ignoresSafeArea()
                    .id(session.id)
                    .transition(.asymmetric(
                        insertion: .opacity.animation(.easeOut(duration: 0.2)),
                        removal: .opacity.animation(.easeOut(duration: 0.15))
                    ))
            }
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
        .alert(
            L10n.text("Couldn't relink the chapter"),
            isPresented: Binding(
                get: { store.downloadRelinkError != nil },
                set: { if !$0 { store.downloadRelinkError = nil } }
            )
        ) {
        } message: {
            Text(store.downloadRelinkError ?? "")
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
        case .extensions:
            ExtensionsView(store: store)
        }
    }

    @ToolbarContentBuilder
    private var libraryToolbarItems: some ToolbarContent {
        ToolbarItemGroup(placement: .automatic) {
            Menu {
                Picker(L10n.text("Sort by"), selection: Binding(
                    get: { store.library.sortOrder },
                    set: { store.library.sortOrder = $0 }
                )) {
                    ForEach(LibrarySortOrder.allCases) { order in
                        Text(order.displayName).tag(order)
                    }
                }
            } label: {
                Label(L10n.text("Sort"), systemImage: "arrow.up.arrow.down")
            }
            .help(L10n.text("Sort library"))
        }
    }

    @ToolbarContentBuilder
    private var catalogToolbarItems: some ToolbarContent {
        ToolbarItemGroup(placement: .automatic) {
            Picker(L10n.text("Mode"), selection: $store.browseMode) {
                ForEach(BrowseMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .fixedSize()

            Picker(L10n.text("Language"), selection: $store.languageFilter) {
                ForEach(LanguageFilter.allCases) { lang in
                    Text(lang.displayName).tag(lang)
                }
            }
            .pickerStyle(.menu)
            .fixedSize()

            Button {
                Task { await store.reloadCatalog() }
            } label: {
                Label(L10n.text("Refresh catalog"), systemImage: "arrow.clockwise")
            }
            .help(L10n.text("Reload catalog"))
        }
    }
}

/// The reader in its own `NSView`, stacked above the split view's AppKit views. Drawn by the root
/// hosting view instead, AppKit hit-tested the split view first and the HUD's top row ignored clicks.
private struct ReaderHost: NSViewRepresentable {
    let store: YumeStore
    let session: ReaderSession

    func makeNSView(context: Context) -> NSHostingView<MangaReaderView> {
        let host = NSHostingView(rootView: MangaReaderView(store: store, session: session))
        host.sizingOptions = []
        host.appearance = NSAppearance(named: .darkAqua)
        return host
    }

    // The reader observes the store itself; `.id(session.id)` rebuilds it for a new session.
    func updateNSView(_ host: NSHostingView<MangaReaderView>, context: Context) {}
}
