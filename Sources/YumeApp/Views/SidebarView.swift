import SwiftUI
import YumeCore

struct SidebarView: View {
    @Bindable var store: YumeStore

    var body: some View {
        List(selection: $store.selection) {
            Section(L10n.text("Library")) {
                row(.library(.all), title: L10n.text("All manga"), icon: "books.vertical", count: store.library.entries.count)
                row(
                    .library(.newChapters),
                    title: LibraryFilter.newChapters.displayName,
                    icon: "sparkles",
                    count: store.library.newChapterEntryCount,
                    emphasized: true
                )
                ForEach(LibraryCategory.allCases) { category in
                    row(
                        .library(LibraryFilter(category)),
                        title: category.displayName,
                        icon: category.systemImage,
                        count: store.library.count(in: category)
                    )
                }

                NavigationLink(value: SidebarSelection.downloads) {
                    Label {
                        HStack {
                            Text(L10n.text("Downloads"))
                            Spacer()
                            if store.downloadManager.activeCount > 0 {
                                countBadge(store.downloadManager.activeCount)
                            } else if !store.downloadManager.localRecords.isEmpty {
                                countText(store.downloadManager.localRecords.count)
                            }
                        }
                    } icon: {
                        Image(systemName: "arrow.down.circle")
                    }
                }
            }

            Section(L10n.text("Browse")) {
                NavigationLink(value: SidebarSelection.allSources) {
                    Label(L10n.text("All sources"), systemImage: "globe")
                }

                if store.installedExtensions.isEmpty {
                    Text(L10n.text("No sources installed"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.installedExtensions) { ext in
                        NavigationLink(value: SidebarSelection.source(ext.uniqueKey)) {
                            Label {
                                HStack {
                                    Text(ext.name)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(ext.displayLang)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                ExtensionIconView(
                                    iconUrl: ext.iconUrl,
                                    baseUrl: ext.baseUrl,
                                    uniqueKey: ext.uniqueKey,
                                    monogram: ext.monogram,
                                    size: 18,
                                    cornerRadius: 4.5
                                )
                            }
                        }
                    }
                }
            }

            Section(L10n.text("System")) {
                NavigationLink(value: SidebarSelection.extensions) {
                    Label {
                        HStack {
                            Text(L10n.text("Extensions"))
                            Spacer()
                            if store.hasExtensionUpdates {
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 7, height: 7)
                            }
                            countText(store.installedExtensions.count)
                        }
                    } icon: {
                        Image(systemName: "puzzlepiece.extension")
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 6) {
                if store.downloadManager.activeCount > 0 {
                    transferStatusStrip
                }
                HStack {
                    SettingsLink {
                        Label(L10n.text("Settings"), systemImage: "gearshape")
                            .labelStyle(.iconOnly)
                            .font(.system(size: 14))
                            .frame(width: 28, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help(L10n.text("Settings (⌘,)"))
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
        }
    }

    private func row(_ selection: SidebarSelection, title: String, icon: String, count: Int, emphasized: Bool = false) -> some View {
        NavigationLink(value: selection) {
            Label {
                HStack {
                    Text(title)
                    Spacer()
                    if count > 0 {
                        if emphasized {
                            countBadge(count)
                        } else {
                            countText(count)
                        }
                    }
                }
            } icon: {
                Image(systemName: icon)
            }
        }
    }

    private func countText(_ count: Int) -> some View {
        Text("\(count)")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
    }

    private func countBadge(_ count: Int) -> some View {
        Text("\(count)")
            .font(.caption2.weight(.semibold).monospacedDigit())
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Color.accentColor, in: Capsule())
            .foregroundStyle(.white)
    }

    private var transferStatusStrip: some View {
        let dm = store.downloadManager
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Button {
                    store.selection = .downloads
                } label: {
                    Group {
                        if dm.downloadingCount > 0 {
                            Text(verbatim: "\(L10n.text("\(dm.downloadingCount) active")) · \(dm.formattedAggregateSpeed)")
                        } else {
                            Text(L10n.text("\(dm.activeCount) queued · Paused"))
                        }
                    }
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    dm.toggleGlobalPause()
                } label: {
                    Image(systemName: dm.isGloballyPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .frame(width: 22, height: 20)
                }
                .buttonStyle(.borderless)
                .help(dm.isGloballyPaused ? L10n.text("Resume queue") : L10n.text("Pause queue"))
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
    }
}
