import AppKit
import SwiftUI
import YumeCore

struct DownloadsView: View {
    @Bindable var store: YumeStore

    var body: some View {
        let dm = store.downloadManager
        VStack(spacing: 0) {
            headerControls(dm: dm)
            Divider()

            if dm.tasks.isEmpty {
                ContentUnavailableView {
                    Label("Nessun download in coda", systemImage: "arrow.down.circle")
                } description: {
                    Text("Seleziona una serie dal catalogo e scegli i capitoli da scaricare dall'ispettore a destra.")
                } actions: {
                    Button("Sfoglia catalogo") {
                        store.selection = .allSources
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(dm.tasks) { item in
                    DownloadTaskRow(item: item, store: store)
                }
                .listStyle(.inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func headerControls(dm: DownloadManager) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(dm.downloadingCount > 0 ? "\(dm.downloadingCount) attivi · \(dm.formattedAggregateSpeed)" : "Coda in attesa")
                        .font(.subheadline.weight(.semibold).monospacedDigit())

                    Text("·")
                        .foregroundStyle(.secondary)

                    Text(dm.destinationURL.path)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer()

            Picker("Formato", selection: Binding(
                get: { dm.exportFormat },
                set: { dm.exportFormat = $0 }
            )) {
                ForEach(ExportFormat.allCases) { fmt in
                    Text(fmt.displayName).tag(fmt)
                }
            }
            .labelsHidden()
            .frame(width: 96)

            Picker("Worker", selection: Binding(
                get: { dm.maxConcurrentDownloads },
                set: { dm.maxConcurrentDownloads = $0 }
            )) {
                ForEach(1...4, id: \.self) { count in
                    Text("\(count) thread").tag(count)
                }
            }
            .labelsHidden()
            .frame(width: 98)

            Button("Scegli cartella…") {
                chooseDestinationFolder(dm: dm)
            }
            .buttonStyle(.bordered)

            Button("Apri cartella") {
                try? FileManager.default.createDirectory(at: dm.destinationURL, withIntermediateDirectories: true)
                NSWorkspace.shared.open(dm.destinationURL)
            }
            .buttonStyle(.bordered)

            Button(dm.isGloballyPaused ? "Riprendi tutti" : "Pausa tutti") {
                dm.toggleGlobalPause()
            }
            .buttonStyle(.bordered)
            .disabled(dm.activeCount == 0)

            Button("Pulisci completati") {
                dm.clearCompleted()
            }
            .buttonStyle(.bordered)
            .disabled(!dm.tasks.contains { $0.state.isTerminalCompleted })
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func chooseDestinationFolder(dm: DownloadManager) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Seleziona cartella"
        panel.directoryURL = dm.destinationURL
        if panel.runModal() == .OK, let url = panel.url {
            dm.destinationURL = url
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
                        Text("\(item.pagesDone)/\(item.totalPages) pp · \(Int(item.progress * 100))%")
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
                    Button("Pausa") {
                        dm.pause(taskId: item.id)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                case .paused:
                    Button("Riprendi") {
                        dm.resume(taskId: item.id)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                case .failed:
                    Button("Riprova") {
                        dm.retry(taskId: item.id) { key in
                            try await MainActor.run { try store.runtime(for: key) }
                        }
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
                .help("Rimuovi dalla coda")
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
