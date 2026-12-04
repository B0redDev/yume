import SwiftUI
import YumeCore

struct LibraryView: View {
    @Bindable var store: YumeStore

    private let gridColumns = [
        GridItem(.adaptive(minimum: 142, maximum: 175), spacing: 18, alignment: .top)
    ]

    private let resumeColumns = [
        GridItem(.adaptive(minimum: 260, maximum: 380), spacing: 12, alignment: .top)
    ]

    private var isSearching: Bool {
        !store.librarySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var showsResumeStrip: Bool {
        store.selection == .library(.all)
            && !isSearching
            && !store.resumeLibraryEntries.isEmpty
    }

    var body: some View {
        Group {
            if store.library.entries.isEmpty {
                ContentUnavailableView {
                    Label(L10n.text("Your library is empty"), systemImage: "books.vertical")
                } description: {
                    Text(L10n.text("Add the manga you want to follow from the sources in Browse to find them here quickly."))
                } actions: {
                    Button(L10n.text("Browse sources")) {
                        store.selection = .allSources
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if store.filteredLibraryEntries.isEmpty {
                if store.selection == .library(.newChapters) && !isSearching {
                    ContentUnavailableView {
                        Label(L10n.text("No new chapters"), systemImage: "sparkles")
                    } description: {
                        Text(L10n.text("New chapters of the series in your library will show up here."))
                    }
                } else {
                    ContentUnavailableView {
                        Label(L10n.text("No manga found"), systemImage: "magnifyingglass")
                    } description: {
                        Text(L10n.text("No titles match the current filters."))
                    } actions: {
                        Button(L10n.text("Show all")) {
                            store.selection = .library(.all)
                            store.librarySearchQuery = ""
                        }
                        .buttonStyle(.bordered)
                    }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        if showsResumeStrip {
                            resumeSection
                        }

                        libraryGridSection
                    }
                    .padding(20)
                }
                .gridKeyboardNavigation(
                    ids: store.filteredLibraryEntries.map(\.id),
                    selectedID: selectedEntryId,
                    minimumItemWidth: 142,
                    spacing: 18,
                    horizontalPadding: 20,
                    onSelect: { id in
                        if let entry = store.library.entry(for: id) {
                            store.selectLibraryEntry(entry)
                        }
                    },
                    onActivate: { id in
                        if let entry = store.library.entry(for: id) {
                            Task { await store.resumeReadingInReader(for: entry.manga) }
                        }
                    }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .searchable(text: $store.librarySearchQuery, placement: .toolbar, prompt: L10n.text("Search library…"))
    }

    private var resumeSection: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(L10n.text("Continue reading"))
                .font(.system(size: 14, weight: .semibold))

            LazyVGrid(columns: resumeColumns, spacing: 12) {
                ForEach(store.resumeLibraryEntries) { entry in
                    ResumeReadingCard(
                        entry: entry,
                        latestProgress: store.readingProgress.latestProgress(forSeriesKey: entry.id),
                        isSelected: selectedEntryId == entry.id,
                        isResuming: store.resumingMangaId == entry.id,
                        store: store,
                        onSelect: { toggleSelection(for: entry) },
                        onResume: { Task { await store.resumeReadingInReader(for: entry.manga) } }
                    )
                }
            }
        }
    }

    private var libraryGridSection: some View {
        VStack(alignment: .leading, spacing: 11) {
            if showsResumeStrip {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(L10n.text("Your library"))
                        .font(.system(size: 14, weight: .semibold))
                    Text("(\(store.filteredLibraryEntries.count))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            LazyVGrid(columns: gridColumns, spacing: 20) {
                ForEach(store.filteredLibraryEntries) { entry in
                    let latest = store.readingProgress.latestProgress(forSeriesKey: entry.id)
                    LibraryGridCard(
                        entry: entry,
                        latestProgress: latest,
                        isSelected: selectedEntryId == entry.id,
                        downloadedCount: downloadedCount(for: entry.manga),
                        store: store
                    )
                    .id(entry.id)
                    .onTapGesture {
                        toggleSelection(for: entry)
                    }
                    .contextMenu {
                        Button(latest == nil ? L10n.text("Start reading") : L10n.text("Resume reading")) {
                            Task { await store.resumeReadingInReader(for: entry.manga) }
                        }

                        Button(L10n.text("Open details")) {
                            store.selectLibraryEntry(entry)
                        }

                        Menu(L10n.text("Status")) {
                            ForEach(LibraryCategory.allCases) { category in
                                Button {
                                    store.library.setCategory(category, for: entry.id)
                                } label: {
                                    if entry.category == category {
                                        Label(category.displayName, systemImage: "checkmark")
                                    } else {
                                        Text(category.displayName)
                                    }
                                }
                            }
                        }

                        Divider()

                        Button(L10n.text("Remove from library"), role: .destructive) {
                            if store.selectedManga?.id == entry.id {
                                store.clearSelection()
                            }
                            store.library.remove(mangaId: entry.id)
                        }
                    }
                }
            }
        }
    }

    private var selectedEntryId: String? { store.selectedLibraryEntryId }

    private func toggleSelection(for entry: LibraryEntry) {
        if selectedEntryId == entry.id {
            store.clearSelection()
        } else {
            store.selectLibraryEntry(entry)
        }
    }

    private func downloadedCount(for manga: MangaSummary) -> Int {
        store.downloadManager.downloadedCount(sourceKey: manga.sourceKey, mangaTitle: manga.name)
    }
}

private struct ResumeReadingCard: View {
    let entry: LibraryEntry
    let latestProgress: ChapterReadingProgress?
    let isSelected: Bool
    let isResuming: Bool
    let store: YumeStore
    let onSelect: () -> Void
    let onResume: () -> Void

    private var pageFraction: Double {
        guard let latestProgress else { return 0 }
        if latestProgress.isCompleted { return 1.0 }
        guard latestProgress.totalPages > 0 else { return 0 }
        return min(1.0, max(0.05, Double(latestProgress.lastPageIndex + 1) / Double(latestProgress.totalPages)))
    }

    private var footerLabel: String {
        guard let latestProgress else { return entry.manga.sourceName }
        if latestProgress.isCompleted {
            return L10n.text("Completed")
        }
        if latestProgress.totalPages > 0 {
            return L10n.text("Page \(latestProgress.lastPageIndex + 1) of \(latestProgress.totalPages)")
        }
        return entry.manga.sourceName
    }

    var body: some View {
        HStack(spacing: 12) {
            AuthenticatedCoverImage(
                urlString: entry.manga.imageUrl,
                sourceKey: entry.manga.sourceKey,
                title: entry.manga.name,
                store: store,
                maxPixelSize: 180
            )
            .frame(width: 56, height: 80)

            VStack(alignment: .leading, spacing: 5) {
                Text(entry.manga.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)

                Text(latestProgress?.chapterName ?? entry.category.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                ProgressView(value: pageFraction)
                    .progressViewStyle(.linear)
                    .controlSize(.small)
                    .tint(Color.accentColor)

                HStack(spacing: 8) {
                    Text(footerLabel)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Button {
                        onResume()
                    } label: {
                        if isResuming {
                            ProgressView()
                                .controlSize(.mini)
                                .padding(.horizontal, 10)
                        } else {
                            Text(L10n.text("Resume"))
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isResuming)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.accentColor : Color.primary.opacity(0.09),
                    lineWidth: isSelected ? 2 : 1
                )
        )
        .contentShape(Rectangle())
        .onTapGesture {
            onSelect()
        }
    }
}

private struct LibraryGridCard: View {
    let entry: LibraryEntry
    let latestProgress: ChapterReadingProgress?
    let isSelected: Bool
    let downloadedCount: Int
    let store: YumeStore

    private var progressFraction: Double? {
        guard let latestProgress else { return nil }
        if latestProgress.isCompleted { return 1.0 }
        guard latestProgress.totalPages > 0, latestProgress.lastPageIndex > 0 else { return nil }
        return min(1.0, max(0.06, Double(latestProgress.lastPageIndex + 1) / Double(latestProgress.totalPages)))
    }

    private var subtitle: String {
        if let latestProgress {
            return "\(latestProgress.chapterName) · \(entry.manga.sourceName)"
        }
        return "\(entry.manga.sourceName) · \(entry.manga.sourceLang)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .bottom) {
                AuthenticatedCoverImage(
                    urlString: entry.manga.imageUrl,
                    sourceKey: entry.manga.sourceKey,
                    title: entry.manga.name,
                    store: store,
                    maxPixelSize: 400
                )
                .aspectRatio(180.0 / 256.0, contentMode: .fit)

                if let progressFraction {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Color.black.opacity(0.45)
                            Rectangle()
                                .fill(Color.accentColor)
                                .frame(width: max(4, geo.size.width * progressFraction))
                        }
                    }
                    .frame(height: 3)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(alignment: .top) {
                if entry.category == .completed || entry.newChapterCount > 0 || downloadedCount > 0 {
                    HStack(spacing: 4) {
                        if entry.category == .completed {
                            CoverBadge(systemImage: "checkmark", tint: Color.green.opacity(0.9), label: L10n.text("Finished reading"))
                        }

                        if entry.newChapterCount > 0 {
                            CoverBadge(
                                text: L10n.text("\(entry.newChapterCount) new"),
                                tint: Color.accentColor,
                                label: L10n.text("\(entry.newChapterCount) new chapters")
                            )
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

            Text(entry.manga.name)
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
