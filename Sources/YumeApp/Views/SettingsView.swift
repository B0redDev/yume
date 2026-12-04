import Sparkle
import SwiftUI
import YumeCore

struct SettingsView: View {
    @Bindable var readingProgress: ReadingProgressStore
    @Bindable var downloads: DownloadManager
    let updater: SPUUpdater
    @State private var automaticallyChecksForUpdates: Bool

    init(readingProgress: ReadingProgressStore, downloads: DownloadManager, updater: SPUUpdater) {
        self.readingProgress = readingProgress
        self.downloads = downloads
        self.updater = updater
        _automaticallyChecksForUpdates = State(initialValue: updater.automaticallyChecksForUpdates)
    }

    var body: some View {
        TabView {
            pane(restoreDisabled: readingProgress.preferences == ReaderPreferences()) {
                readingProgress.preferences = ReaderPreferences()
            } content: {
                HStack(alignment: .top, spacing: 24) {
                    readingControls
                        .frame(width: 360, alignment: .leading)
                    ReaderSettingsPreview(preferences: readingProgress.preferences)
                        .frame(width: 308)
                }
            }
            .tabItem { Label(L10n.text("Reader"), systemImage: "book") }

            pane(restoreDisabled: false) {
                downloads.resetPreferences()
            } content: {
                downloadControls
                    .frame(width: 470, alignment: .leading)
            }
            .tabItem { Label(L10n.text("Downloads"), systemImage: "arrow.down.to.line") }

            updateControls
                .frame(width: 470, alignment: .leading)
                .padding(20)
                .fixedSize()
                .tabItem { Label(L10n.text("Updates"), systemImage: "arrow.triangle.2.circlepath") }
        }
    }

    private func pane<Content: View>(
        restoreDisabled: Bool,
        restore: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .trailing, spacing: 16) {
            content()
            Button(L10n.text("Restore defaults"), action: restore)
                .disabled(restoreDisabled)
        }
        .padding(20)
        .fixedSize()
    }

    private var readingControls: some View {
        controlGrid {
            groupTitle(L10n.text("Pages"))
            segmented(L10n.text("Layout"), selection: $readingProgress.preferences.layoutMode,
                      options: ReaderLayoutMode.allCases, name: \.displayName)
            if readingProgress.preferences.layoutMode != .webtoon {
                segmented(L10n.text("Direction"), selection: $readingProgress.preferences.direction,
                          options: ReadingDirection.allCases, name: \.displayName)
            }
            segmented(L10n.text("Fit"), selection: $readingProgress.preferences.fitMode,
                      options: ReaderFitMode.allCases, name: \.displayName)
            if readingProgress.preferences.layoutMode == .spread {
                row(L10n.text("First page")) {
                    Toggle(L10n.text("Show first page alone"), isOn: $readingProgress.preferences.singleFirstPageInSpread)
                        .toggleStyle(.checkbox)
                }
            }

            groupTitle(L10n.text("Appearance"))
                .padding(.top, 18)
            segmented(L10n.text("Backdrop"), selection: $readingProgress.preferences.backdrop,
                      options: ReaderBackdrop.allCases, name: \.displayName)
            segmented(L10n.text("Page tone"), selection: $readingProgress.preferences.paperTone,
                      options: ReaderPaperTone.allCases, name: \.displayName)
        }
    }

    private var downloadControls: some View {
        controlGrid {
            row(L10n.text("Format")) {
                Picker(L10n.text("Format"), selection: $downloads.exportFormat) {
                    ForEach(ExportFormat.allCases) { format in
                        Text(format.displayName).tag(format)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            row(L10n.text("Folder")) {
                HStack {
                    Text(downloads.destinationURL.path(percentEncoded: false))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(downloads.destinationURL.path(percentEncoded: false))
                    DownloadFolderButton(manager: downloads)
                        .fixedSize()
                }
            }
            row(L10n.text("Simultaneous downloads")) {
                Picker(L10n.text("Simultaneous downloads"), selection: $downloads.maxConcurrentDownloads) {
                    ForEach(1...4, id: \.self) { count in
                        Text(count, format: .number).tag(count)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    private var updateControls: some View {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return controlGrid {
            row(L10n.text("Updates")) {
                Toggle(L10n.text("Automatically check for updates"), isOn: $automaticallyChecksForUpdates)
                    .toggleStyle(.checkbox)
                    .disabled(!Bundle.main.hasUpdateFeed)
                    .onChange(of: automaticallyChecksForUpdates) { _, newValue in
                        updater.automaticallyChecksForUpdates = newValue
                    }
            }
            row(L10n.text("Version \(version) (\(build))")) {
                CheckForUpdatesView(updater: updater)
                    .fixedSize()
            }
        }
    }

    /// One grid per pane so every control starts at the same x, whatever the label length.
    private func controlGrid<Content: View>(@ViewBuilder rows: () -> Content) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 0) {
            rows()
        }
    }

    private func groupTitle(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
            .padding(.bottom, 8)
    }

    @ViewBuilder
    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        Divider()
        GridRow {
            Text(title)
                .frame(minHeight: 40)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func segmented<Option: Hashable & Identifiable>(
        _ title: String, selection: Binding<Option>, options: [Option], name: KeyPath<Option, String>
    ) -> some View {
        row(title) {
            Picker(title, selection: selection) {
                ForEach(options) { option in
                    Text(option[keyPath: name]).tag(option)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.small)
        }
    }
}
