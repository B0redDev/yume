import AppKit
import SwiftUI
import YumeCore

private struct ChapterDrawerRow<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var isHovered: Bool = false

    var body: some View {
        content()
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isHovered ? Color.primary.opacity(0.045) : Color.clear)
            .contentShape(Rectangle())
            .onHover { hovering in
                isHovered = hovering
            }
    }
}

struct MangaInspectorView: View {
    @Bindable var store: YumeStore
    @State private var cachedManga: MangaSummary?
    @State private var cachedDetail: MangaDetail?

    private var activeDetail: MangaDetail? {
        store.selectedDetail ?? (store.selectedManga == nil ? cachedDetail : nil)
    }

    private var detailSyncToken: String? {
        guard let detail = store.selectedDetail else { return nil }
        return "\(detail.link)|\(detail.name)|\(detail.author)|\(detail.description.count)|\(detail.chapters.count)|\(detail.chapters.first?.id ?? "")|\(detail.chapters.last?.id ?? "")"
    }

    var body: some View {
        Group {
            if let manga = store.selectedManga ?? cachedManga {
                VStack(spacing: 0) {
                    inspectorHeader(for: manga)
                    Divider()
                    batchActionBar(for: manga)
                    Divider()
                    chaptersList(for: manga)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Color(nsColor: .windowBackgroundColor))
                .animation(.easeOut(duration: 0.16), value: store.isLoadingDetail)
            } else {
                ContentUnavailableView(
                    "Seleziona un manga",
                    systemImage: "sidebar.right",
                    description: Text("Scegli una serie dal catalogo per vedere la trama e i capitoli disponibili.")
                )
            }
        }
        .onAppear {
            if let selected = store.selectedManga {
                cachedManga = selected
                cachedDetail = store.selectedDetail
            }
        }
        .onChange(of: store.selectedManga) { _, newValue in
            if let newValue {
                cachedManga = newValue
                cachedDetail = store.selectedDetail
            }
        }
        .onChange(of: detailSyncToken) { _, _ in
            if let detail = store.selectedDetail {
                cachedDetail = detail
            }
        }
    }

    @ViewBuilder
    private func inspectorHeader(for manga: MangaSummary) -> some View {
        let detail = activeDetail
        let displayAuthor = (detail?.author.isEmpty == false ? detail?.author : manga.author) ?? ""
        let displayDesc = (detail?.description.isEmpty == false ? detail?.description : manga.description) ?? ""
        let status = (detail?.status != .unknown ? detail?.status : manga.status) ?? .unknown

        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 12) {
                AuthenticatedCoverImage(
                    urlString: detail?.imageUrl.isEmpty == false ? (detail?.imageUrl ?? manga.imageUrl) : manga.imageUrl,
                    sourceKey: manga.sourceKey,
                    title: manga.name,
                    store: store,
                    maxPixelSize: 220
                )
                .frame(width: 70, height: 100)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .top, spacing: 8) {
                        Text(manga.name)
                            .font(.system(size: 14.5, weight: .semibold))
                            .lineLimit(2)

                        Spacer(minLength: 4)

                        Button {
                            store.clearSelection()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Chiudi dettagli")
                    }

                    if !displayAuthor.isEmpty {
                        Text(displayAuthor)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    HStack(spacing: 5) {
                        pill(manga.sourceName, tint: .secondary)
                        pill(manga.sourceLang, tint: .secondary)
                        if status != .unknown {
                            pill(status.displayLabel, tint: status == .completed ? .green : .accentColor)
                        } else if store.isLoadingDetail && detail == nil {
                            SkeletonBlock(cornerRadius: 9)
                                .frame(width: 66, height: 18)
                        }
                    }
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Group {
                if store.isLoadingDetail && displayDesc.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        SkeletonBlock(cornerRadius: 4)
                            .frame(maxWidth: .infinity)
                            .frame(height: 10)
                        SkeletonBlock(cornerRadius: 4)
                            .frame(maxWidth: .infinity)
                            .padding(.trailing, 24)
                            .frame(height: 10)
                        SkeletonBlock(cornerRadius: 4)
                            .frame(width: 170, height: 10)
                    }
                } else if !displayDesc.isEmpty {
                    Text(displayDesc)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                } else {
                    Text("Nessuna trama disponibile.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 46, maxHeight: 46, alignment: .topLeading)

            HStack(spacing: 8) {
                readPrimaryButton(for: manga)
                libraryActionControl(for: manga)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func readPrimaryButton(for manga: MangaSummary) -> some View {
        let chapters = activeDetail?.chapters ?? []
        let recommended = store.recommendedChapterToRead(for: manga, chapters: chapters)
        let title = (recommended?.isResume == true) ? "Continua lettura" : "Inizia a leggere"

        Button {
            if let target = recommended {
                store.openChapterInReader(target.chapter, manga: manga, allChapters: chapters)
            }
        } label: {
            Label(title, systemImage: "book.fill")
                .font(.system(size: 12.5, weight: .semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 2)
        }
        .buttonStyle(.borderedProminent)
        .disabled(chapters.isEmpty || (store.isLoadingDetail && activeDetail == nil))
        .help(recommended.map { "Apri \($0.chapter.name)" } ?? "Nessun capitolo disponibile")
    }

    @ViewBuilder
    private func libraryActionControl(for manga: MangaSummary) -> some View {
        if let entry = store.library.entry(for: manga.id) {
            Menu {
                ForEach(LibraryCategory.allCases) { category in
                    Button {
                        store.library.setCategory(category, for: manga.id)
                    } label: {
                        if entry.category == category {
                            Label(category.displayName, systemImage: "checkmark")
                        } else {
                            Label(category.displayName, systemImage: category.systemImage)
                        }
                    }
                }

                Divider()

                Button("Rimuovi dalla libreria", role: .destructive) {
                    store.library.remove(mangaId: manga.id)
                    if store.selection == .library && store.selectedManga?.id == manga.id {
                        store.clearSelection()
                    }
                }
            } label: {
                Label(entry.category.displayName, systemImage: "bookmark.fill")
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .padding(.vertical, 2)
            }
            .buttonStyle(.bordered)
            .tint(.accentColor)
            .fixedSize()
            .help("Gestisci stato nella libreria")
        } else {
            Button {
                store.library.add(manga, category: .reading)
            } label: {
                Label("Libreria", systemImage: "bookmark")
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .padding(.vertical, 2)
            }
            .buttonStyle(.bordered)
            .fixedSize()
            .help("Aggiungi alla libreria")
        }
    }

    private func batchActionBar(for manga: MangaSummary) -> some View {
        let chapters = activeDetail?.chapters ?? []
        return HStack(spacing: 8) {
            Picker("Formato", selection: Binding(
                get: { store.downloadManager.exportFormat },
                set: { store.downloadManager.exportFormat = $0 }
            )) {
                ForEach(ExportFormat.allCases) { fmt in
                    Text(fmt.displayName).tag(fmt)
                }
            }
            .labelsHidden()
            .frame(width: 96)

            Spacer()

            Button("Ultimi 5") {
                store.enqueueChapters(Array(chapters.prefix(5)), for: manga)
            }
            .buttonStyle(.bordered)
            .disabled(chapters.isEmpty)

            Button("Scarica tutti") {
                store.enqueueChapters(chapters, for: manga)
            }
            .buttonStyle(.bordered)
            .disabled(chapters.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    @ViewBuilder
    private func chaptersList(for manga: MangaSummary) -> some View {
        if store.isLoadingDetail && activeDetail == nil {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(0..<12, id: \.self) { index in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 5) {
                                SkeletonBlock(cornerRadius: 4)
                                    .frame(width: chapterTitleSkeletonWidth(for: index), height: 12)
                                SkeletonBlock(cornerRadius: 4)
                                    .frame(width: chapterSubtitleSkeletonWidth(for: index), height: 9)
                            }

                            Spacer()

                            SkeletonBlock(cornerRadius: 11)
                                .frame(width: 22, height: 22)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)

                        if index < 11 {
                            Divider()
                                .padding(.leading, 14)
                        }
                    }
                }
            }
            .scrollDisabled(true)
        } else if let err = store.detailError, activeDetail == nil {
            ContentUnavailableView {
                Label("Impossibile caricare i dettagli", systemImage: "exclamationmark.triangle")
            } description: {
                Text(err)
            } actions: {
                Button("Riprova") {
                    store.selectManga(manga)
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let chapters = activeDetail?.chapters {
            if chapters.isEmpty {
                ContentUnavailableView {
                    Label("Nessun capitolo disponibile", systemImage: "doc.text.magnifyingglass")
                } description: {
                    Text("Su \(manga.sourceName) non ci sono capitoli in \(manga.sourceLang) per questa serie.")
                } actions: {
                    HStack(spacing: 8) {
                        Button("Cerca su altre fonti") {
                            Task {
                                await store.searchAcrossOtherSources(
                                    title: manga.name,
                                    excludingSourceKey: manga.sourceKey
                                )
                            }
                        }
                        .buttonStyle(.borderedProminent)

                        if store.installedExtensions.count <= 1 {
                            Button("Apri Estensioni") {
                                store.selection = .extensions
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(chapters) { chapter in
                            ChapterDrawerRow {
                                chapterRow(chapter: chapter, manga: manga, allChapters: chapters)
                            }

                            if chapter.id != chapters.last?.id {
                                Divider()
                                    .padding(.leading, 14)
                            }
                        }
                    }
                }
            }
        } else {
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func chapterRow(
        chapter: ChapterInfo,
        manga: MangaSummary,
        allChapters: [ChapterInfo]
    ) -> some View {
        let chapterId = "\(manga.sourceKey)::\(chapter.url)"
        let progress = store.readingProgress.progress(for: chapterId)
        let isCompleted = progress?.isCompleted ?? false
        let localRecord = store.downloadManager.recordForChapter(sourceKey: manga.sourceKey, chapterUrl: chapter.url)

        HStack(spacing: 10) {
            Button {
                store.openChapterInReader(chapter, manga: manga, allChapters: allChapters)
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2.5) {
                        Text(chapter.name)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(isCompleted ? .secondary : .primary)
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            if let scan = chapter.scanlator {
                                Text(scan)
                                    .lineLimit(1)
                            }
                            if let date = chapter.formattedDate {
                                if chapter.scanlator != nil {
                                    Text("·")
                                }
                                Text(date)
                            }
                            if isCompleted {
                                if chapter.scanlator != nil || chapter.formattedDate != nil {
                                    Text("·")
                                }
                                Text("Letto")
                                    .foregroundStyle(.secondary)
                            } else if let progress, progress.lastPageIndex > 0, progress.totalPages > 0 {
                                if chapter.scanlator != nil || chapter.formattedDate != nil {
                                    Text("·")
                                }
                                Text("Pag. \(progress.lastPageIndex + 1)/\(progress.totalPages)")
                                    .monospacedDigit()
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Leggi \(chapter.name)")

            Button {
                store.openChapterInReader(chapter, manga: manga, allChapters: allChapters)
            } label: {
                Image(systemName: "book")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Leggi capitolo")

            chapterActionView(chapter: chapter, manga: manga, record: localRecord)
        }
        .contextMenu {
            Button("Leggi capitolo") {
                store.openChapterInReader(chapter, manga: manga, allChapters: allChapters)
            }

            if let localRecord {
                Button("Mostra nel Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: localRecord.outputPath)])
                }
            } else {
                Button("Scarica capitolo") {
                    store.enqueueChapters([chapter], for: manga)
                }
            }
        }
    }

    @ViewBuilder
    private func chapterActionView(
        chapter: ChapterInfo,
        manga: MangaSummary,
        record: LocalDownloadRecord?
    ) -> some View {
        let task = store.downloadManager.taskForChapter(sourceKey: manga.sourceKey, chapterUrl: chapter.url)

        if let task {
            switch task.state {
            case .downloading, .fetchingPages, .packaging:
                Button {
                    store.downloadManager.pause(taskId: task.id)
                } label: {
                    CircularProgressRing(progress: task.progress)
                }
                .buttonStyle(.plain)
                .help("Metti in pausa (\(task.pagesDone)/\(task.totalPages) pagine)")

            case .queued:
                Button {
                    store.downloadManager.pause(taskId: task.id)
                } label: {
                    Text("In coda")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)

            case .paused:
                Button {
                    store.downloadManager.resume(taskId: task.id)
                } label: {
                    CircularProgressRing(progress: task.progress, isPaused: true)
                }
                .buttonStyle(.plain)
                .help("Riprendi download")

            case .failed(let msg):
                Button {
                    store.enqueueChapters([chapter], for: manga)
                } label: {
                    Label("Riprova", systemImage: "arrow.clockwise")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.red)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help(msg)

            case .completed:
                completedBadge(path: task.outputPath, format: task.format)
            }
        } else if let record {
            completedBadge(path: record.outputPath, format: record.format)
        } else {
            Button {
                store.enqueueChapters([chapter], for: manga)
            } label: {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Scarica capitolo")
        }
    }

    private func completedBadge(path: String?, format: ExportFormat) -> some View {
        Button {
            if let path {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            }
        } label: {
            Label(format.displayName, systemImage: "checkmark.circle.fill")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.green)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.green.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
        .help("Mostra nel Finder")
    }

    private func pill(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(tint.opacity(0.12), in: Capsule())
            .foregroundStyle(tint == .secondary ? .secondary : tint)
    }

    private func chapterTitleSkeletonWidth(for index: Int) -> CGFloat {
        let widths: [CGFloat] = [148, 122, 164, 134, 112, 156, 128, 142]
        return widths[index % widths.count]
    }

    private func chapterSubtitleSkeletonWidth(for index: Int) -> CGFloat {
        let widths: [CGFloat] = [88, 76, 102, 82, 94, 72, 98, 84]
        return widths[index % widths.count]
    }
}
