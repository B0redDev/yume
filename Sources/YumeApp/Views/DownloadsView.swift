import AppKit
import SwiftUI
import YumeCore

private enum DownloadsTab: String, CaseIterable, Identifiable {
    case queue
    case downloaded

    var id: String { rawValue }

    var title: String {
        switch self {
        case .queue: L10n.text("Queue")
        case .downloaded: L10n.text("Downloaded")
        }
    }
}

struct DownloadsView: View {
    @Bindable var store: YumeStore
    @SceneStorage("downloadsTab") private var tab: DownloadsTab = .queue

    var body: some View {
        let dm = store.downloadManager
        Group {
            switch tab {
            case .queue:
                queue(dm)
            case .downloaded:
                DownloadedSeriesView(store: store)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .navigationSubtitle(subtitle(dm))
        .onAppear {
            if dm.activeCount > 0 { tab = .queue }
        }
        .task { await dm.refreshAvailability() }
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Picker(L10n.text("View"), selection: $tab) {
                    ForEach(DownloadsTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .fixedSize()

                Button {
                    try? FileManager.default.createDirectory(at: dm.destinationURL, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(dm.destinationURL)
                } label: {
                    Label(L10n.text("Open folder"), systemImage: "folder")
                }
                .help(dm.destinationURL.path(percentEncoded: false))

                if tab == .queue {
                    Button {
                        dm.toggleGlobalPause()
                    } label: {
                        Label(
                            dm.isGloballyPaused ? L10n.text("Resume all") : L10n.text("Pause all"),
                            systemImage: dm.isGloballyPaused ? "play.fill" : "pause.fill"
                        )
                    }
                    .help(dm.isGloballyPaused ? L10n.text("Resume all") : L10n.text("Pause all"))
                    .disabled(dm.activeCount == 0)

                    Button {
                        dm.clearCompleted()
                    } label: {
                        Label(L10n.text("Clear completed"), systemImage: "checkmark.circle.badge.xmark")
                    }
                    .help(L10n.text("Clear completed"))
                    .disabled(!dm.tasks.contains { $0.state.isTerminalCompleted })
                }
            }
        }
    }

    @ViewBuilder
    private func queue(_ dm: DownloadManager) -> some View {
        if dm.tasks.isEmpty {
            ContentUnavailableView {
                Label(L10n.text("No downloads in queue"), systemImage: "arrow.down.circle")
            } description: {
                Text(L10n.text("Select a series from the catalog and choose chapters to download from the inspector on the right."))
            } actions: {
                Button(L10n.text("Browse catalog")) {
                    store.selection = .allSources
                }
                .buttonStyle(.borderedProminent)
            }
        } else {
            List(dm.tasks) { item in
                DownloadTaskRow(item: item, store: store)
            }
            .listStyle(.inset)
        }
    }

    private func subtitle(_ dm: DownloadManager) -> String {
        switch tab {
        case .queue:
            return dm.downloadingCount > 0
                ? "\(L10n.text("\(dm.downloadingCount) active")) · \(dm.formattedAggregateSpeed)"
                : L10n.text("Queue idle")
        case .downloaded:
            let available = dm.localRecords.filter(dm.isAvailable)
            let bytes = available.reduce(Int64(0)) { $0 + $1.fileSizeBytes }
            let summary = "\(L10n.text("\(available.count) chapters")) · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
            guard !dm.unavailableRecordIds.isEmpty else { return summary }
            return "\(summary) · \(L10n.text("\(dm.unavailableRecordIds.count) unavailable"))"
        }
    }
}

struct DownloadFolderButton: View {
    let manager: DownloadManager

    var body: some View {
        Button(L10n.text("Choose folder…"), action: chooseFolder)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.text("Select folder")
        panel.directoryURL = manager.destinationURL
        if panel.runModal() == .OK, let url = panel.url {
            manager.destinationURL = url
        }
    }
}

private struct DownloadTaskRow: View {
    let item: DownloadTaskItem
    let store: YumeStore

    var body: some View {
        let dm = store.downloadManager
        HStack(spacing: 12) {
            AuthenticatedCoverImage(
                urlString: item.coverUrl,
                sourceKey: item.sourceKey,
                title: item.mangaTitle,
                store: store
            )
            .frame(width: 38, height: 54)

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("\(item.mangaTitle) · \(item.chapterName)")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)

                    Spacer()

                    Text(item.formattedSpeed)
                        .font(.system(.caption, design: .monospaced).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 6) {
                    Text(item.sourceName)
                    Text("·")
                    Text(item.format.displayName)
                    Text("·")
                    if item.totalPages > 0 {
                        Text(verbatim: "\(L10n.text("\(item.pagesDone)/\(item.totalPages) pages")) · \(Int(item.progress * 100))%")
                            .monospacedDigit()
                    } else {
                        Text(item.state.statusText)
                    }
                }
                .font(.caption)
                .foregroundStyle(isError ? .red : .secondary)

                ProgressView(value: item.state.isTerminalCompleted ? 1.0 : item.progress)
                    .progressViewStyle(.linear)
                    .controlSize(.small)
                    .tint(tintColor)
            }

            HStack(spacing: 6) {
                switch item.state {
                case .downloading, .fetchingPages, .queued:
                    Button(L10n.text("Pause")) {
                        dm.pause(taskId: item.id)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                case .paused:
                    Button(L10n.text("Resume")) {
                        dm.resume(taskId: item.id)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                case .failed:
                    Button(L10n.text("Retry")) {
                        dm.retry(taskId: item.id)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                case .completed:
                    Button("Finder") {
                        if let path = item.outputPath {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                case .packaging:
                    ProgressView()
                        .controlSize(.small)
                }

                Button {
                    dm.cancel(taskId: item.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .help(L10n.text("Remove from queue"))
            }
        }
        .padding(.vertical, 4)
    }

    private var isError: Bool {
        if case .failed = item.state { return true }
        return false
    }

    private var tintColor: Color {
        switch item.state {
        case .completed: return .green
        case .paused: return .secondary
        case .failed: return .red
        default: return .accentColor
        }
    }
}

private struct DownloadedSeries: Identifiable {
    let title: String
    let records: [LocalDownloadRecord]
    let availableBytes: Int64
    let unavailableCount: Int

    var id: String { title }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: availableBytes, countStyle: .file)
    }
}

private struct DownloadedSeriesView: View {
    @Bindable var store: YumeStore
    @State private var path: [String] = []
    @State private var pendingTrash: [LocalDownloadRecord] = []

    private let columns = [
        GridItem(.adaptive(minimum: 142, maximum: 175), spacing: 18, alignment: .top)
    ]

    private var series: [DownloadedSeries] {
        let manager = store.downloadManager
        return Dictionary(grouping: manager.localRecords, by: \.mangaTitle)
            .map { title, records in
                let available = records.filter(manager.isAvailable)
                return DownloadedSeries(
                    title: title,
                    records: ReaderChapterOrdering.sortLocalRecordsForReading(records),
                    availableBytes: available.reduce(0) { $0 + $1.fileSizeBytes },
                    unavailableCount: records.count - available.count
                )
            }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        if store.downloadManager.localRecords.isEmpty {
            ContentUnavailableView {
                Label(L10n.text("No downloaded chapters"), systemImage: "checkmark.circle")
            } description: {
                Text(L10n.text("Chapters saved as CBZ, PDF, or folders will appear here, ready to read offline."))
            } actions: {
                Button(L10n.text("Browse catalog")) {
                    store.selection = .allSources
                }
                .buttonStyle(.borderedProminent)
            }
        } else {
            NavigationStack(path: $path) {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 20) {
                        ForEach(series) { item in
                            NavigationLink(value: item.title) {
                                seriesCard(item)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { fileActions(item.records) }
                        }
                    }
                    .padding(20)
                }
                .trashConfirmation(for: $pendingTrash, when: path.isEmpty, store: store)
                .navigationDestination(for: String.self) { title in
                    if let item = series.first(where: { $0.title == title }) {
                        chapterList(item)
                            .trashConfirmation(for: $pendingTrash, when: !path.isEmpty, store: store)
                    } else {
                        Color.clear.onAppear { path.removeAll() }
                    }
                }
            }
        }
    }

    private func seriesCard(_ item: DownloadedSeries) -> some View {
        let cover = coverSource(for: item)
        return VStack(alignment: .leading, spacing: 7) {
            AuthenticatedCoverImage(
                urlString: cover.url,
                sourceKey: cover.sourceKey,
                title: item.title,
                store: store,
                maxPixelSize: 400
            )
            .aspectRatio(180.0 / 256.0, contentMode: .fit)
            .overlay(alignment: .topTrailing) {
                if item.unavailableCount > 0 {
                    CoverBadge(
                        systemImage: "exclamationmark.triangle.fill",
                        text: "\(item.unavailableCount)",
                        tint: .orange,
                        label: L10n.text("\(item.unavailableCount) unavailable")
                    )
                    .padding(7)
                }
            }

            Text(item.title)
                .font(.system(size: 12.5, weight: .semibold))
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            Text(verbatim: "\(L10n.text("\(item.records.count) chapters")) · \(item.formattedSize)")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(7)
        .contentShape(Rectangle())
    }

    private func chapterList(_ item: DownloadedSeries) -> some View {
        List(item.records) { record in
            DownloadedChapterRow(record: record, store: store)
                .contextMenu {
                    let available = store.downloadManager.isAvailable(record)
                    if !available {
                        Button(L10n.text("Relink file…")) {
                            RelinkAction.run(record, store: store)
                        }
                    }
                    Button(L10n.text("Read in Yume")) {
                        store.openLocalRecordInReader(record)
                    }
                    .disabled(!available)
                    Button(L10n.text("Open with default app")) {
                        NSWorkspace.shared.open(URL(fileURLWithPath: record.outputPath))
                    }
                    .disabled(!available)
                    Divider()
                    fileActions([record])
                }
        }
        .listStyle(.inset)
        .navigationTitle(item.title)
    }

    @ViewBuilder
    private func fileActions(_ records: [LocalDownloadRecord]) -> some View {
        let available = records.filter(store.downloadManager.isAvailable)
        Button(L10n.text("Show in Finder")) {
            NSWorkspace.shared.activateFileViewerSelecting(available.map { URL(fileURLWithPath: $0.outputPath) })
        }
        .disabled(available.isEmpty)
        Divider()
        Button(L10n.text("Remove from list")) {
            for record in records {
                store.downloadManager.removeLocalRecord(id: record.id)
            }
        }
        Button(L10n.text("Move to Trash…"), role: .destructive) {
            pendingTrash = available
        }
        .disabled(available.isEmpty)
    }

    /// Records saved before covers were stored fall back to the library entry of the same series.
    private func coverSource(for item: DownloadedSeries) -> (url: String, sourceKey: String) {
        let sourceKey = item.records.first?.sourceKey ?? ""
        if let url = item.records.lazy.compactMap(\.coverUrl).first {
            return (url, sourceKey)
        }
        let entry = store.library.entries.first { $0.manga.name == item.title && $0.manga.sourceKey == sourceKey }
        return (entry?.manga.imageUrl ?? "", sourceKey)
    }
}

private extension View {
    /// A dialog only presents from the visible navigation level, so each level gets one gated on the path.
    func trashConfirmation(for records: Binding<[LocalDownloadRecord]>, when isVisibleLevel: Bool, store: YumeStore) -> some View {
        confirmationDialog(
            L10n.text("Move \(records.wrappedValue.count) chapters to the Trash?"),
            isPresented: Binding(
                get: { isVisibleLevel && !records.wrappedValue.isEmpty },
                set: { if !$0 { records.wrappedValue = [] } }
            ),
            titleVisibility: .visible
        ) {
            Button(L10n.text("Move to Trash"), role: .destructive) {
                for record in records.wrappedValue {
                    store.downloadManager.removeLocalRecord(id: record.id, trashFile: true)
                }
                records.wrappedValue = []
            }
        }
    }
}

private struct DownloadedChapterRow: View {
    let record: LocalDownloadRecord
    let store: YumeStore

    var body: some View {
        let available = store.downloadManager.isAvailable(record)
        let progress = store.readingProgress.progress(for: record.id)
        HStack(spacing: 12) {
            Image(systemName: available ? iconName : "exclamationmark.triangle.fill")
                .font(.system(size: 16))
                .foregroundStyle(available ? Color.accentColor : .orange)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(record.chapterName)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(progress?.isCompleted == true ? .secondary : .primary)

                HStack(spacing: 6) {
                    Text(record.sourceName)
                    Text("·")
                    Text(record.format.displayName)
                    Text("·")
                    if available {
                        Text(L10n.text("\(record.pageCount) pages"))
                            .monospacedDigit()
                        Text("·")
                        Text(record.formattedSize)
                            .monospacedDigit()
                    } else {
                        Text(L10n.text("File missing"))
                            .foregroundStyle(.orange)
                    }
                    if let progress {
                        Text("·")
                        if progress.isCompleted {
                            Text(L10n.text("Read"))
                        } else if progress.totalPages > 0 {
                            Text(L10n.text("Page \(progress.lastPageIndex + 1) of \(progress.totalPages)"))
                                .monospacedDigit()
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            if available {
                Button(L10n.text("Read now")) {
                    store.openLocalRecordInReader(record)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
                Button(L10n.text("Relink file…")) {
                    RelinkAction.run(record, store: store)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .help(available ? "" : record.outputPath)
        .onTapGesture(count: 2) {
            if available { store.openLocalRecordInReader(record) }
        }
    }

    private var iconName: String {
        switch record.format {
        case .cbz: "doc.zipper"
        case .pdf: "doc.richtext"
        case .folder: "folder"
        }
    }
}
