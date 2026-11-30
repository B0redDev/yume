import SwiftUI
import YumeCore

struct SidebarView: View {
    @Bindable var store: YumeStore

    var body: some View {
        List(selection: $store.selection) {
            Section("Libreria") {
                NavigationLink(value: SidebarSelection.library) {
                    Label {
                        HStack {
                            Text("I miei manga")
                            Spacer()
                            if !store.library.entries.isEmpty {
                                Text("\(store.library.entries.count)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: "books.vertical")
                    }
                }

                NavigationLink(value: SidebarSelection.downloads) {
                    Label {
                        HStack {
                            Text("In download")
                            Spacer()
                            if store.downloadManager.activeCount > 0 {
                                Text("\(store.downloadManager.activeCount)")
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Color.accentColor, in: Capsule())
                                    .foregroundStyle(.white)
                            }
                        }
                    } icon: {
                        Image(systemName: "arrow.down.circle")
                    }
                }

                NavigationLink(value: SidebarSelection.downloaded) {
                    Label {
                        HStack {
                            Text("Scaricati")
                            Spacer()
                            Text("\(store.downloadManager.localRecords.count)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "checkmark.circle")
                    }
                }
            }

            Section("Esplora") {
                NavigationLink(value: SidebarSelection.allSources) {
                    Label {
                        HStack {
                            Text("Tutte le fonti")
                            Spacer()
                            if !store.catalogItems.isEmpty {
                                Text("\(store.filteredCatalogItems.count)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: "globe")
                    }
                }

                if store.installedExtensions.isEmpty {
                    Text("Nessuna fonte installata")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.installedExtensions) { ext in
                        NavigationLink(value: SidebarSelection.source(ext.uniqueKey)) {
                            HStack(spacing: 8) {
                                ExtensionIconView(
                                    iconUrl: ext.iconUrl,
                                    baseUrl: ext.baseUrl,
                                    uniqueKey: ext.uniqueKey,
                                    monogram: ext.monogram,
                                    size: 20,
                                    cornerRadius: 5
                                )

                                Text(ext.name)
                                    .lineLimit(1)

                                Spacer()

                                Text(ext.displayLang)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            Section("Sistema") {
                NavigationLink(value: SidebarSelection.extensions) {
                    Label {
                        HStack {
                            Text("Estensioni")
                            Spacer()
                            if store.hasExtensionUpdates {
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 7, height: 7)
                            }
                            Text("\(store.installedExtensions.count)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "puzzlepiece.extension")
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            transferStatusStrip
        }
    }

    private var transferStatusStrip: some View {
        let dm = store.downloadManager
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Button {
                    store.selection = .downloads
                } label: {
                    HStack(spacing: 5) {
                        if dm.downloadingCount > 0 {
                            Text("\(dm.downloadingCount) attivi · \(dm.formattedAggregateSpeed)")
                        } else if dm.activeCount > 0 {
                            Text("\(dm.activeCount) in coda · In pausa")
                        } else {
                            Text("\(dm.localRecords.count) scaricati · Pronta")
                        }
                    }
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if dm.activeCount > 0 {
                    Button {
                        dm.toggleGlobalPause()
                    } label: {
                        Image(systemName: dm.isGloballyPaused ? "play.fill" : "pause.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(width: 22, height: 20)
                    }
                    .buttonStyle(.borderless)
                    .help(dm.isGloballyPaused ? "Riprendi coda" : "Metti in pausa coda")
                }
            }

            ProgressView(value: dm.overallActiveProgress)
                .progressViewStyle(.linear)
                .controlSize(.small)
                .tint(dm.isGloballyPaused ? .secondary : .accentColor)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(.background)
                .shadow(color: .black.opacity(0.05), radius: 2, y: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }
}
