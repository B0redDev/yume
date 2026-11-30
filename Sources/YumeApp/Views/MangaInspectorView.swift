import AppKit
import SwiftUI
import YumeCore

struct MangaInspectorView: View {
    @Bindable var store: YumeStore

    var body: some View {
        Group {
            if let manga = store.selectedManga {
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
                    description: Text("Scegli una serie dal catalogo per ispezionare trama e capitoli disponibili.")
                )
            }
        }
    }

    @ViewBuilder
    private func inspectorHeader(for manga: MangaSummary) -> some View {
        let detail = store.selectedDetail
        let displayAuthor = (detail?.author.isEmpty == false ? detail?.author : manga.author) ?? ""
        let displayDesc = (detail?.description.isEmpty == false ? detail?.description : manga.description) ?? ""
        let status = (detail?.status != .unknown ? detail?.status : manga.status) ?? .unknown

        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 12) {
                AuthenticatedCoverImage(
                    urlString: detail?.imageUrl.isEmpty == false ? (detail?.imageUrl ?? manga.imageUrl) : manga.imageUrl,
                    sourceKey: manga.sourceKey,
                    title: manga.name,
                    store: store
                )
                .frame(width: 70, height: 100)

                VStack(alignment: .leading, spacing: 5) {
                    Text(manga.name)
                        .font(.system(size: 14.5, weight: .semibold))
                        .lineLimit(2)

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
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func batchActionBar(for manga: MangaSummary) -> some View {
        let chapters = store.selectedDetail?.chapters ?? []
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
            .buttonStyle(.borderedProminent)
            .disabled(chapters.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    @ViewBuilder
    private func chaptersList(for manga: MangaSummary) -> some View {
        if store.isLoadingDetail && store.selectedDetail == nil {
            List(0..<12, id: \.self) { index in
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
                .padding(.vertical, 3)
            }
            .listStyle(.plain)
            .scrollDisabled(true)
        } else if let err = store.detailError, store.selectedDetail == nil {
            ContentUnavailableView {
                Label("Errore caricamento", systemImage: "exclamationmark.triangle")
            } description: {
                Text(err)
            } actions: {
                Button("Riprova") {
                    store.selectManga(manga)
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let chapters = store.selectedDetail?.chapters {
            if chapters.isEmpty {
                ContentUnavailableView {
                    Label("Nessun capitolo scaricabile", systemImage: "doc.text.magnifyingglass")
                } description: {
                    Text("Nessun capitolo in \(manga.sourceLang) ospitato su \(manga.sourceName) (potrebbero essere stati rimossi per DMCA o presenti solo come link esterni).")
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
                List(chapters) { chapter in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2.5) {
                            Text(chapter.name)
                                .font(.system(size: 12.5, weight: .medium))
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
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }

                        Spacer()

                        chapterActionView(chapter: chapter, manga: manga)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.plain)
            }
        } else {
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func chapterActionView(chapter: ChapterInfo, manga: MangaSummary) -> some View {
        let task = store.downloadManager.taskForChapter(sourceKey: manga.sourceKey, chapterUrl: chapter.url)
        let record = store.downloadManager.recordForChapter(sourceKey: manga.sourceKey, chapterUrl: chapter.url)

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
