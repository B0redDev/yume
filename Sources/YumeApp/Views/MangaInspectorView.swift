import AppKit
import SwiftUI
import YumeCore

private enum ListMode { case chapters, bookmarks }

struct MangaInspectorView: View {
    @Bindable var store: YumeStore
    @State private var cachedManga: MangaSummary?
    @State private var cachedDetail: MangaDetail?
    @State private var isSynopsisExpanded = false
    @State private var chapterQuery = ""
    @State private var newestFirst = true
    @State private var selectedChapterIDs: Set<ChapterInfo.ID> = []
    @State private var sourcesMessage: String?
    @State private var listMode: ListMode = .chapters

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
                let bookmarks = seriesBookmarks(for: manga)
                VStack(spacing: 0) {
                    inspectorHeader(for: manga)
                    Divider()
                    if !bookmarks.isEmpty {
                        listModePicker(count: bookmarks.count)
                        Divider()
                    }
                    if listMode == .bookmarks && !bookmarks.isEmpty {
                        bookmarksList(bookmarks, for: manga)
                    } else {
                        if activeDetail?.chapters.isEmpty == false {
                            chapterControls
                            Divider()
                        }
                        chaptersList(for: manga)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Color(nsColor: .windowBackgroundColor))
            } else {
                ContentUnavailableView(
                    L10n.text("Select a manga"),
                    systemImage: "sidebar.right",
                    description: Text(L10n.text("Choose a series from the catalog to see the synopsis and available chapters."))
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
                if newValue.id != cachedManga?.id {
                    isSynopsisExpanded = false
                    chapterQuery = ""
                    selectedChapterIDs = []
                    sourcesMessage = nil
                    listMode = .chapters
                }
                cachedManga = newValue
                cachedDetail = store.selectedDetail
            }
        }
        .onChange(of: detailSyncToken) { _, _ in
            if let detail = store.selectedDetail {
                cachedDetail = detail
            }
        }
        .onChange(of: chapterQuery) { _, _ in
            selectedChapterIDs = []
        }
    }

    // MARK: - Header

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
                        .help(L10n.text("Close details"))
                    }

                    if !displayAuthor.isEmpty {
                        Text(displayAuthor)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    HStack(spacing: 5) {
                        if let group = store.selectedGroup {
                            sourcePicker(group, selected: manga)
                        } else {
                            pill(manga.sourceName, tint: .secondary)
                            pill(manga.sourceLang, tint: .secondary)
                        }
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
                    synopsis(displayDesc)
                } else {
                    Text(L10n.text("No synopsis available."))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .topLeading)

            if let entry = store.library.entry(containing: manga.id), entry.id != manga.id {
                mainSourceBanner(entry: entry, viewing: manga)
            }

            HStack(spacing: 8) {
                readPrimaryButton(for: manga)
                downloadMenu(for: manga)
                libraryActionControl(for: manga)
            }

            if let sourcesMessage {
                Text(sourcesMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func synopsis(_ text: String) -> some View {
        let body = Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)

        return VStack(alignment: .leading, spacing: 3) {
            if isSynopsisExpanded {
                ViewThatFits(in: .vertical) {
                    body.fixedSize(horizontal: false, vertical: true)
                    ScrollView { body }
                }
                .frame(maxHeight: 180)
            } else {
                body.lineLimit(3)
            }

            if text.count > 160 {
                Button(isSynopsisExpanded ? L10n.text("Less") : L10n.text("More")) {
                    isSynopsisExpanded.toggle()
                }
                .buttonStyle(.link)
                .font(.caption)
            }
        }
    }

    @ViewBuilder
    private func readPrimaryButton(for manga: MangaSummary) -> some View {
        let chapters = activeDetail?.chapters ?? []
        let recommended = store.recommendedChapterToRead(for: manga, chapters: chapters)
        let title = (recommended?.isResume == true) ? L10n.text("Continue reading") : L10n.text("Start reading")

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
        .help(recommended.map { L10n.text("Open \($0.chapter.name)") } ?? L10n.text("No chapters available"))
    }

    private func downloadMenu(for manga: MangaSummary) -> some View {
        let chapters = activeDetail?.chapters ?? []
        let unread = chapters.filter { !isRead($0, manga: manga) && !isDownloaded($0, manga: manga) }

        return Menu {
            Button(L10n.text("Latest 5")) {
                store.enqueueChapters(Array(chapters.prefix(5)), for: manga)
            }
            Button(L10n.text("Unread chapters (\(unread.count))")) {
                store.enqueueChapters(unread, for: manga)
            }
            .disabled(unread.isEmpty)
            Button(L10n.text("Download all")) {
                store.enqueueChapters(chapters, for: manga)
            }
        } label: {
            Label(L10n.text("Download"), systemImage: "arrow.down.circle")
                .labelStyle(.iconOnly)
                .font(.system(size: 12, weight: .medium))
                .padding(.vertical, 2)
        }
        .buttonStyle(.bordered)
        .fixedSize()
        .disabled(chapters.isEmpty)
        .help(L10n.text("Download chapters"))
    }

    @ViewBuilder
    private func libraryActionControl(for manga: MangaSummary) -> some View {
        if let entry = store.library.entry(containing: manga.id) {
            Menu {
                ForEach(LibraryCategory.allCases) { category in
                    Button {
                        store.library.setCategory(category, for: entry.id)
                    } label: {
                        if entry.category == category {
                            Label(category.displayName, systemImage: "checkmark")
                        } else {
                            Label(category.displayName, systemImage: category.systemImage)
                        }
                    }
                }

                Divider()

                Button(L10n.text("Find on other sources")) {
                    Task {
                        let found = await store.findOtherSources(for: entry.id)
                        sourcesMessage = found == 0
                            ? L10n.text("Not found on other sources.")
                            : L10n.text("Found on \(found) more sources.")
                    }
                }
                .disabled(store.searchingSourcesForEntryId != nil)

                Button(L10n.text("Remove from library"), role: .destructive) {
                    store.library.remove(mangaId: entry.id)
                    if case .library = store.selection {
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
            .help(L10n.text("Manage library status"))
        } else {
            Button {
                store.library.add(manga, category: .reading, linkedSources: store.selectedGroup?.members ?? [])
            } label: {
                Label(L10n.text("Library"), systemImage: "bookmark")
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .padding(.vertical, 2)
            }
            .buttonStyle(.bordered)
            .fixedSize()
            .help(L10n.text("Add to library"))
        }
    }

    /// The label names only the current source; chapter counts live in the menu, where there's room.
    private func sourcePicker(_ group: MangaGroup, selected manga: MangaSummary) -> some View {
        Menu {
            ForEach(group.members) { member in
                Button {
                    store.switchSource(to: member)
                } label: {
                    if member.id == manga.id {
                        Label(sourceLabel(member, withChapters: true), systemImage: "checkmark")
                    } else {
                        Text(sourceLabel(member, withChapters: true))
                    }
                }
            }
        } label: {
            Text(sourceLabel(manga, withChapters: false))
        }
        .controlSize(.small)
        .fixedSize()
        .help(L10n.text("Available from \(group.members.count) sources"))
    }

    private func sourceLabel(_ manga: MangaSummary, withChapters: Bool) -> String {
        let label = "\(manga.sourceName) · \(manga.sourceLang.uppercased())"
        guard withChapters, let count = store.chapterCount(for: manga.id) else { return label }
        return "\(label) — \(L10n.text("\(count) chapters"))"
    }

    /// Shown while viewing a linked source of a library series: reading here doesn't move the library's progress.
    private func mainSourceBanner(entry: LibraryEntry, viewing manga: MangaSummary) -> some View {
        let isMigrating = store.migratingEntryId == entry.id
        return VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text("Your library follows this series on \(sourceLabel(entry.manga, withChapters: false))."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    Task {
                        do {
                            try await store.migrateLibraryEntry(entry.id, to: manga)
                            sourcesMessage = nil
                        } catch {
                            sourcesMessage = error.localizedDescription
                        }
                    }
                } label: {
                    if isMigrating {
                        ProgressView().controlSize(.mini)
                    } else {
                        Text(L10n.text("Use \(manga.sourceName) instead"))
                    }
                }
                .controlSize(.small)
                .disabled(isMigrating || activeDetail?.chapters.isEmpty == true)
                .help(L10n.text("Read progress moves to matching chapter numbers."))

                Button(L10n.text("Back to \(entry.manga.sourceName)")) {
                    store.switchSource(to: entry.manga)
                }
                .buttonStyle(.link)
                .controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Chapters

    private var chapterControls: some View {
        HStack(spacing: 8) {
            TextField(L10n.text("Filter chapters"), text: $chapterQuery)
                .textFieldStyle(.roundedBorder)

            Button {
                newestFirst.toggle()
            } label: {
                Label(
                    newestFirst ? L10n.text("Newest first") : L10n.text("Oldest first"),
                    systemImage: newestFirst ? "arrow.down" : "arrow.up"
                )
                .labelStyle(.iconOnly)
                .frame(width: 16)
            }
            .help(newestFirst ? L10n.text("Newest first") : L10n.text("Oldest first"))
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func displayedChapters(_ chapters: [ChapterInfo]) -> [ChapterInfo] {
        let query = chapterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = query.isEmpty ? chapters : chapters.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || ($0.scanlator?.localizedCaseInsensitiveContains(query) ?? false)
        }
        return newestFirst ? filtered : filtered.reversed()
    }

    // Empty until chapters load, or every bookmark would read as "no longer listed".
    private func seriesBookmarks(for manga: MangaSummary) -> [SeriesBookmark] {
        guard let chapters = activeDetail?.chapters else { return [] }
        let ordered = newestFirst ? chapters : Array(chapters.reversed())
        return store.readingProgress.bookmarks(
            inChapters: ordered.map { chapterId($0, manga: manga) },
            seriesKeys: [manga.id, "\(manga.sourceKey)::\(manga.name)"]
        )
    }

    private func listModePicker(count: Int) -> some View {
        Picker(L10n.text("Chapters or bookmarks"), selection: $listMode) {
            Text(L10n.text("Chapters")).tag(ListMode.chapters)
            Text(L10n.text("Bookmarks (\(count))")).tag(ListMode.bookmarks)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func bookmarksList(_ bookmarks: [SeriesBookmark], for manga: MangaSummary) -> some View {
        let chapters = activeDetail?.chapters ?? []
        let byId = Dictionary(
            chapters.map { (chapterId($0, manga: manga), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return List(bookmarks) { bookmark in
            bookmarkRow(bookmark, chapter: byId[bookmark.chapterId], manga: manga, chapters: chapters)
        }
        .listStyle(.plain)
    }

    @ViewBuilder
    private func bookmarkRow(
        _ bookmark: SeriesBookmark,
        chapter: ChapterInfo?,
        manga: MangaSummary,
        chapters: [ChapterInfo]
    ) -> some View {
        let record = chapter == nil ? store.downloadManager.availableRecord(id: bookmark.chapterId) : nil
        let isOpenable = chapter != nil || record != nil
        let name = chapter?.name ?? bookmark.chapterName
        let page = bookmark.pageIndex + 1
        let pageLabel = bookmark.totalPages > 0
            ? L10n.text("Page \(page) of \(bookmark.totalPages)")
            : L10n.text("Page \(page)")

        Button {
            if let chapter {
                store.openChapterInReader(chapter, manga: manga, allChapters: chapters, startPage: bookmark.pageIndex)
            } else if let record {
                store.openLocalRecordInReader(record, startPage: bookmark.pageIndex)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "bookmark.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(name)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(isOpenable ? .primary : .secondary)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text(pageLabel)
                            .monospacedDigit()
                        if !bookmark.isChapterListed {
                            Text("·")
                            Text(record != nil ? L10n.text("Available offline") : L10n.text("Chapter no longer listed"))
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer(minLength: 4)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isOpenable)
        .help(isOpenable ? L10n.text("Open \(name) at page \(page)") : "")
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
                Label(L10n.text("Unable to load details"), systemImage: "exclamationmark.triangle")
            } description: {
                Text(err)
            } actions: {
                Button(L10n.text("Retry")) {
                    store.switchSource(to: manga)
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let chapters = activeDetail?.chapters {
            if chapters.isEmpty {
                ContentUnavailableView {
                    Label(L10n.text("No chapters available"), systemImage: "doc.text.magnifyingglass")
                } description: {
                    Text(L10n.text("\(manga.sourceName) has no chapters in \(manga.sourceLang) for this series."))
                } actions: {
                    HStack(spacing: 8) {
                        Button(L10n.text("Search other sources")) {
                            Task {
                                await store.searchAcrossOtherSources(
                                    title: manga.name,
                                    excludingSourceKey: manga.sourceKey
                                )
                            }
                        }
                        .buttonStyle(.borderedProminent)

                        if store.installedExtensions.count <= 1 {
                            Button(L10n.text("Open Extensions")) {
                                store.selection = .extensions
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let displayed = displayedChapters(chapters)
                List(displayed, selection: $selectedChapterIDs) { chapter in
                    chapterRow(chapter: chapter, manga: manga)
                }
                .listStyle(.plain)
                .overlay {
                    if displayed.isEmpty {
                        ContentUnavailableView.search(text: chapterQuery)
                    }
                }
                .contextMenu(forSelectionType: ChapterInfo.ID.self) { ids in
                    chapterMenu(for: chapters.filter { ids.contains($0.id) }, manga: manga, allChapters: chapters)
                } primaryAction: { ids in
                    if let chapter = chapters.first(where: { ids.contains($0.id) }) {
                        store.openChapterInReader(chapter, manga: manga, allChapters: chapters)
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    let selected = chapters.filter { selectedChapterIDs.contains($0.id) }
                    if !selected.isEmpty {
                        selectionBar(selected, manga: manga)
                    }
                }
            }
        } else {
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func chapterMenu(for selected: [ChapterInfo], manga: MangaSummary, allChapters: [ChapterInfo]) -> some View {
        if let chapter = selected.first, selected.count == 1 {
            Button(L10n.text("Read chapter")) {
                store.openChapterInReader(chapter, manga: manga, allChapters: allChapters)
            }
            if let missing = store.downloadManager.unavailableRecordForChapter(sourceKey: manga.sourceKey, chapterUrl: chapter.url) {
                Button(L10n.text("Relink file…")) {
                    RelinkAction.run(missing, store: store)
                }
            }
            if let record = store.downloadManager.recordForChapter(sourceKey: manga.sourceKey, chapterUrl: chapter.url) {
                Button(L10n.text("Show in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.outputPath)])
                }
            }
            Divider()
        }
        if !selected.isEmpty {
            downloadAndMarkButtons(selected, manga: manga)
        }
    }

    @ViewBuilder
    private func downloadAndMarkButtons(_ selected: [ChapterInfo], manga: MangaSummary) -> some View {
        let missing = selected.filter { !isDownloaded($0, manga: manga) }
        Button(L10n.text("Download \(missing.count) chapters")) {
            store.enqueueChapters(missing, for: manga)
        }
        .disabled(missing.isEmpty)
        Button(L10n.text("Mark as read")) {
            store.markChapters(selected, read: true, for: manga)
        }
        Button(L10n.text("Mark as unread")) {
            store.markChapters(selected, read: false, for: manga)
        }
    }

    private func selectionBar(_ selected: [ChapterInfo], manga: MangaSummary) -> some View {
        HStack(spacing: 8) {
            Text(L10n.text("\(selected.count) selected"))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

            Spacer()

            Menu {
                downloadAndMarkButtons(selected, manga: manga)
                Divider()
                Button(L10n.text("Deselect all")) {
                    selectedChapterIDs = []
                }
            } label: {
                Text(L10n.text("Actions"))
            }
            .fixedSize()
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func chapterRow(chapter: ChapterInfo, manga: MangaSummary) -> some View {
        let progress = store.readingProgress.progress(for: chapterId(chapter, manga: manga))
        let isCompleted = progress?.isCompleted ?? false
        let localRecord = store.downloadManager.recordForChapter(sourceKey: manga.sourceKey, chapterUrl: chapter.url)
        let missingRecord = store.downloadManager.unavailableRecordForChapter(sourceKey: manga.sourceKey, chapterUrl: chapter.url)

        return HStack(spacing: 10) {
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
                        Text(L10n.text("Read"))
                            .foregroundStyle(.secondary)
                    } else if let progress, progress.lastPageIndex > 0, progress.totalPages > 0 {
                        if chapter.scanlator != nil || chapter.formattedDate != nil {
                            Text("·")
                        }
                        Text(L10n.text("Page \(progress.lastPageIndex + 1)/\(progress.totalPages)"))
                            .monospacedDigit()
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            chapterActionView(chapter: chapter, manga: manga, record: localRecord, missingRecord: missingRecord)
        }
        .padding(.vertical, 2)
        .help(L10n.text("Double-click to read \(chapter.name)"))
    }

    @ViewBuilder
    private func chapterActionView(
        chapter: ChapterInfo,
        manga: MangaSummary,
        record: LocalDownloadRecord?,
        missingRecord: LocalDownloadRecord?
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
                .help(L10n.text("Pause (\(task.pagesDone)/\(task.totalPages) pages)"))

            case .queued:
                Button {
                    store.downloadManager.pause(taskId: task.id)
                } label: {
                    Text(L10n.text("Queued"))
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
                .help(L10n.text("Resume download"))

            case .failed(let msg):
                Button {
                    store.enqueueChapters([chapter], for: manga)
                } label: {
                    Label(L10n.text("Retry"), systemImage: "arrow.clockwise")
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
        } else if let missingRecord {
            relinkBadge(missingRecord)
        } else {
            Button {
                store.enqueueChapters([chapter], for: manga)
            } label: {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(L10n.text("Download chapter"))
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
        .help(L10n.text("Show in Finder"))
    }

    private func relinkBadge(_ record: LocalDownloadRecord) -> some View {
        Button {
            RelinkAction.run(record, store: store)
        } label: {
            Label(L10n.text("File missing"), systemImage: "exclamationmark.triangle.fill")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.orange)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.orange.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
        .help(L10n.text("Relink file…"))
    }

    // MARK: - Helpers

    private func chapterId(_ chapter: ChapterInfo, manga: MangaSummary) -> String {
        "\(manga.sourceKey)::\(chapter.url)"
    }

    private func isRead(_ chapter: ChapterInfo, manga: MangaSummary) -> Bool {
        store.readingProgress.progress(for: chapterId(chapter, manga: manga))?.isCompleted == true
    }

    private func isDownloaded(_ chapter: ChapterInfo, manga: MangaSummary) -> Bool {
        store.downloadManager.recordForChapter(sourceKey: manga.sourceKey, chapterUrl: chapter.url) != nil
            || store.downloadManager.taskForChapter(sourceKey: manga.sourceKey, chapterUrl: chapter.url) != nil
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
