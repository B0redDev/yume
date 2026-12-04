import AppKit
import YumeCore

@MainActor
enum RelinkAction {
    static func run(_ record: LocalDownloadRecord, store: YumeStore) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = L10n.text("Relink")
        panel.message = L10n.text("Choose the file or folder for \(record.chapterName)")
        let previous = URL(fileURLWithPath: record.outputPath).deletingLastPathComponent()
        panel.directoryURL = FileManager.default.fileExists(atPath: previous.path)
            ? previous
            : store.downloadManager.destinationURL
        if panel.runModal() == .OK, let url = panel.url {
            Task { await store.relinkDownload(record, to: url) }
        }
    }
}
