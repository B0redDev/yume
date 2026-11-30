import AppKit
import SwiftUI
import YumeCore

struct DownloadedLibraryView: View {
    @Bindable var store: YumeStore

    private var groupedSeries: [(title: String, records: [LocalDownloadRecord])] {
        let grouped = Dictionary(grouping: store.downloadManager.localRecords, by: \.mangaTitle)
        return grouped.keys.sorted().map { key in
            (title: key, records: grouped[key] ?? [])
        }
    }

    var body: some View {
        Group {
            if store.downloadManager.localRecords.isEmpty {
                ContentUnavailableView {
                    Label("Nessun capitolo scaricato", systemImage: "checkmark.circle")
                } description: {
                    Text("I capitoli salvati in CBZ, PDF o Cartella compariranno qui pronti per essere aperti o mostrati nel Finder.")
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
                                HStack(spacing: 12) {
                                    Image(systemName: iconName(for: rec.format))
                                        .font(.system(size: 16))
                                        .foregroundStyle(Color.accentColor)
                                        .frame(width: 24)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(rec.chapterName)
                                            .font(.system(size: 13, weight: .medium))

                                        HStack(spacing: 6) {
                                            Text(rec.sourceName)
                                            Text("·")
                                            Text(rec.format.displayName)
                                            Text("·")
                                            Text("\(rec.pageCount) pp")
                                                .monospacedDigit()
                                            Text("·")
                                            Text(rec.formattedSize)
                                                .monospacedDigit()
                                        }
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }

                                    Spacer()

                                    Button("Apri") {
                                        NSWorkspace.shared.open(URL(fileURLWithPath: rec.outputPath))
                                    }
                                    .buttonStyle(.bordered)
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
