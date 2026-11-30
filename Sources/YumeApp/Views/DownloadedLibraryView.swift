import AppKit
import SwiftUI
import YumeCore

struct DownloadedLibraryView: View {
    @Bindable var store: YumeStore

    private var groupedSeries: [(title: String, records: [LocalDownloadRecord])] {
        let grouped = Dictionary(grouping: store.downloadManager.localRecords, by: \.mangaTitle)
        return grouped.keys.sorted().map { key in
            (title: key, records: ReaderChapterOrdering.sortLocalRecordsForReading(grouped[key] ?? []))
        }
    }

    var body: some View {
        Group {
            if store.downloadManager.localRecords.isEmpty {
                ContentUnavailableView {
                    Label("Nessun capitolo scaricato", systemImage: "checkmark.circle")
                } description: {
                    Text("I capitoli salvati in CBZ, PDF o cartella compariranno qui, pronti da leggere anche senza connessione.")
                } actions: {
                    Button("Sfoglia catalogo") {
                        store.selection = .allSources
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(groupedSeries, id: \.title) { series in
                        Section(series.title) {
                            ForEach(series.records) { rec in
                                let progress = store.readingProgress.progress(for: rec.id)
                                HStack(spacing: 12) {
                                    Image(systemName: iconName(for: rec.format))
                                        .font(.system(size: 16))
                                        .foregroundStyle(Color.accentColor)
                                        .frame(width: 24)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(rec.chapterName)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(progress?.isCompleted == true ? .secondary : .primary)

                                        HStack(spacing: 6) {
                                            Text(rec.sourceName)
                                            Text("·")
                                            Text(rec.format.displayName)
                                            Text("·")
                                            Text("\(rec.pageCount) \(rec.pageCount == 1 ? "pagina" : "pagine")")
                                                .monospacedDigit()
                                            Text("·")
                                            Text(rec.formattedSize)
                                                .monospacedDigit()
                                            if let progress {
                                                Text("·")
                                                if progress.isCompleted {
                                                    Text("Letto")
                                                } else if progress.totalPages > 0 {
                                                    Text("Pagina \(progress.lastPageIndex + 1) di \(progress.totalPages)")
                                                        .monospacedDigit()
                                                        .foregroundStyle(Color.accentColor)
                                                }
                                            }
                                        }
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }

                                    Spacer()

                                    Button("Leggi") {
                                        store.openLocalRecordInReader(rec)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)

                                    Button("Finder") {
                                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: rec.outputPath)])
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)

                                    Button {
                                        store.downloadManager.removeLocalRecord(id: rec.id, deleteFromDisk: false)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.borderless)
                                    .help("Rimuovi dall'elenco")
                                }
                                .padding(.vertical, 3)
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) {
                                    store.openLocalRecordInReader(rec)
                                }
                                .contextMenu {
                                    Button("Leggi in Yume") {
                                        store.openLocalRecordInReader(rec)
                                    }
                                    Button("Apri con app predefinita") {
                                        NSWorkspace.shared.open(URL(fileURLWithPath: rec.outputPath))
                                    }
                                    Button("Mostra nel Finder") {
                                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: rec.outputPath)])
                                    }
                                    Divider()
                                    Button("Rimuovi dall'elenco", role: .destructive) {
                                        store.downloadManager.removeLocalRecord(id: rec.id, deleteFromDisk: false)
                                    }
                                }
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func iconName(for format: ExportFormat) -> String {
        switch format {
        case .cbz: return "doc.zipper"
        case .pdf: return "doc.richtext"
        case .folder: return "folder"
        }
    }
}
