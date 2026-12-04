import AppKit
import Foundation
import Observation
import SwiftUI
import YumeCore

enum ReaderPopover: Equatable {
    case chapters
    case settings
}

@MainActor
@Observable
final class ReaderViewModel {
    let store: YumeStore
    var session: ReaderSession

    private let pageCache = ReaderPageCache()

    var pages: [ReaderPageItem] = []
    var loadedImages: [Int: NSImage] = [:]
    var failedPages: Set<Int> = []
    var isLoadingChapter: Bool = true
    var chapterError: String? = nil

    var currentPageIndex: Int = 0
    var zoomScale: CGFloat = 1.0
    var hudVisible: Bool = true
    var isHoveringHUD: Bool = false {
        didSet { updateAutoHideTimer() }
    }
    var isScrubbing: Bool = false {
        didSet { updateAutoHideTimer() }
    }
    var activePopover: ReaderPopover? = nil {
        didSet { updateAutoHideTimer() }
    }
    var showEndOfChapterOverlay: Bool = false {
        didSet { updateAutoHideTimer() }
    }
    var toastMessage: String? = nil
    var webtoonScrollTarget: Int? = nil

    private var chapterLoadTask: Task<Void, Never>?
    private var pageTasks: [Int: Task<Void, Never>] = [:]
    private var hudHideTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var didStart = false
    private var pendingTarget: ReaderPageTarget?

    init(store: YumeStore, session: ReaderSession) {
        self.store = store
        self.pendingTarget = session.initialTarget
        var cleared = session
        cleared.initialTarget = nil     // the session in `store.activeReaderSession` must not replay it
        self.session = cleared
    }

    // MARK: - Preferences

    var layoutMode: ReaderLayoutMode {
        get { store.readingProgress.preferences.layoutMode }
        set { store.readingProgress.preferences.layoutMode = newValue }
    }

    var direction: ReadingDirection {
        get { store.readingProgress.preferences.direction }
        set { store.readingProgress.preferences.direction = newValue }
    }

    var fitMode: ReaderFitMode {
        get { store.readingProgress.preferences.fitMode }
        set { store.readingProgress.preferences.fitMode = newValue }
    }

    var backdrop: ReaderBackdrop {
        get { store.readingProgress.preferences.backdrop }
        set { store.readingProgress.preferences.backdrop = newValue }
    }

    var paperTone: ReaderPaperTone {
        get { store.readingProgress.preferences.paperTone }
        set { store.readingProgress.preferences.paperTone = newValue }
    }

    var singleFirstPageInSpread: Bool {
        get { store.readingProgress.preferences.singleFirstPageInSpread }
        set { store.readingProgress.preferences.singleFirstPageInSpread = newValue }
    }

    func preferencesDidChange(from previous: ReaderPreferences, to current: ReaderPreferences) {
        let layoutChanged = previous.layoutMode != current.layoutMode
        if layoutChanged || previous.fitMode != current.fitMode {
            zoomScale = 1.0
        }
        if layoutChanged {
            showEndOfChapterOverlay = false
            if current.layoutMode == .webtoon {
                webtoonScrollTarget = currentPageIndex
            }
        }
        if layoutChanged || previous.singleFirstPageInSpread != current.singleFirstPageInSpread {
            ensurePagesLoadedAround(currentPageIndex)
        }
        resetAutoHideTimer()
    }

    // MARK: - Derived State

    var currentChapter: ReaderChapterEntry? {
        session.activeChapter
    }

    func isAvailableOffline(_ entry: ReaderChapterEntry) -> Bool {
        entry.localRecord.map(store.downloadManager.isAvailable) ?? false
    }

    var hasPreviousChapter: Bool {
        session.activeChapterIndex > 0
    }

    var hasNextChapter: Bool {
        session.activeChapterIndex + 1 < session.chapters.count
    }

    var previousChapter: ReaderChapterEntry? {
        hasPreviousChapter ? session.chapters[session.activeChapterIndex - 1] : nil
    }

    var nextChapter: ReaderChapterEntry? {
        hasNextChapter ? session.chapters[session.activeChapterIndex + 1] : nil
    }

    var bookmarkedPages: [Int] {
        guard let chapter = currentChapter else { return [] }
        return store.readingProgress.bookmarkedPages(for: chapter.id)
    }

    var isCurrentPageBookmarked: Bool {
        guard let chapter = currentChapter else { return false }
        return visiblePageIndices.contains { idx in
            store.readingProgress.isBookmarked(chapterId: chapter.id, pageIndex: idx)
        }
    }

    var spreadSlots: [[Int]] {
        guard !pages.isEmpty else { return [] }
        var slots: [[Int]] = []
        var idx = 0

        while idx < pages.count {
            if idx == 0 && singleFirstPageInSpread {
                slots.append([0])
                idx += 1
                continue
            }
            if isWidePage(at: idx) {
                slots.append([idx])
                idx += 1
                continue
            }
            if idx + 1 < pages.count && !isWidePage(at: idx + 1) {
                slots.append([idx, idx + 1])
                idx += 2
            } else {
                slots.append([idx])
                idx += 1
            }
        }
        return slots
    }

    var activeSpreadSlot: [Int] {
        for slot in spreadSlots where slot.contains(currentPageIndex) {
            return slot
        }
        return pages.indices.contains(currentPageIndex) ? [currentPageIndex] : []
    }

    var visiblePageIndices: [Int] {
        guard pages.indices.contains(currentPageIndex) else { return [] }
        switch layoutMode {
        case .single, .webtoon:
            return [currentPageIndex]
        case .spread:
            return activeSpreadSlot
        }
    }

    var displayOrderSpreadIndices: [Int] {
        let slot = activeSpreadSlot
        if slot.count == 2 && direction == .rtl {
            return [slot[1], slot[0]]
        }
        return slot
    }

    var pageCounterLabel: String {
        guard !pages.isEmpty else { return "—" }
        if layoutMode == .spread {
            let slot = activeSpreadSlot
            if slot.count == 2 {
                return L10n.text("Pages \(slot[0] + 1)–\(slot[1] + 1) of \(pages.count)")
            }
            if let solo = slot.first {
                return L10n.text("Page \(solo + 1) of \(pages.count)")
            }
        }
        return L10n.text("Page \(currentPageIndex + 1) of \(pages.count)")
    }

    var progressFraction: Double {
        guard pages.count > 1 else {
            return pages.isEmpty ? 0 : 1
        }
        let maxVisible = visiblePageIndices.max() ?? currentPageIndex
        return min(1, max(0, Double(maxVisible) / Double(pages.count - 1)))
    }

    // MARK: - Lifecycle

    func start() {
        guard !didStart else { return }
        didStart = true
        openChapter(at: session.activeChapterIndex, startAtEnd: false)
    }

    func shutdown() {
        chapterLoadTask?.cancel()
        pageTasks.values.forEach { $0.cancel() }
        pageTasks.removeAll()
        hudHideTask?.cancel()
        toastTask?.cancel()
    }

    func reloadCurrentChapter() {
        openChapter(at: session.activeChapterIndex, startAtEnd: false)
    }

    func openChapter(at index: Int, startAtEnd: Bool = false) {
        guard session.chapters.indices.contains(index) else { return }

        if pendingTarget?.chapterId != session.chapters[index].id { pendingTarget = nil }

        chapterLoadTask?.cancel()
        pageTasks.values.forEach { $0.cancel() }
        pageTasks.removeAll()

        session.activeChapterIndex = index
        store.activeReaderSession = session

        let entry = session.chapters[index]
        pages = []
        loadedImages = [:]
        failedPages = []
        isLoadingChapter = true
        chapterError = nil
        showEndOfChapterOverlay = false
        activePopover = nil
        zoomScale = 1.0
        hudVisible = true
        updateAutoHideTimer()

        let previousChapterId = currentChapter?.id
        chapterLoadTask = Task { [weak self] in
            guard let self else { return }
            if let prev = previousChapterId, prev != entry.id {
                await pageCache.clear(chapterId: prev)
            }

            do {
                let loaded = try await store.loadReaderPages(for: entry)
                if Task.isCancelled { return }

                self.pages = loaded
                self.isLoadingChapter = false

                let resolution = ReaderStartPage.resolve(
                    pageCount: loaded.count,
                    chapterId: entry.id,
                    startAtEnd: startAtEnd,
                    target: self.pendingTarget,
                    saved: store.readingProgress.progress(for: entry.id)
                )
                if resolution.targetApplied { self.pendingTarget = nil }

                self.currentPageIndex = resolution.pageIndex
                if self.layoutMode == .webtoon {
                    self.webtoonScrollTarget = resolution.pageIndex
                }

                self.ensurePagesLoadedAround(resolution.pageIndex)
                // Opening a bookmark is a visit: saving here would move "Continue reading" and could mark the chapter read.
                if !resolution.targetApplied { self.persistProgress() }
                self.resetAutoHideTimer()
                if resolution.targetWasClamped { self.showToast(L10n.text("That page is no longer in this chapter.")) }
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }
                self.isLoadingChapter = false
                self.chapterError = error.localizedDescription
                self.hudVisible = true
                self.updateAutoHideTimer()
            }
        }
    }

    // MARK: - Navigation

    func goNext() {
        if activePopover != nil {
            activePopover = nil
            return
        }
        if showEndOfChapterOverlay {
            if hasNextChapter {
                goToNextChapter()
            } else {
                store.closeReader()
            }
            return
        }
        guard !pages.isEmpty else { return }

        switch layoutMode {
        case .single:
            if currentPageIndex + 1 < pages.count {
                goToPage(currentPageIndex + 1)
            } else {
                presentEndOfChapter()
            }

        case .spread:
            let slots = spreadSlots
            if let slotIndex = slots.firstIndex(where: { $0.contains(currentPageIndex) }),
               slotIndex + 1 < slots.count {
                goToPage(slots[slotIndex + 1][0])
            } else {
                presentEndOfChapter()
            }

        case .webtoon:
            if currentPageIndex + 1 < pages.count {
                goToPage(currentPageIndex + 1, triggerWebtoonScroll: true)
            } else {
                presentEndOfChapter()
            }
        }
    }

    func goPrevious() {
        if activePopover != nil {
            activePopover = nil
            return
        }
        if showEndOfChapterOverlay {
            showEndOfChapterOverlay = false
            return
        }
        guard !pages.isEmpty else { return }

        switch layoutMode {
        case .single:
            if currentPageIndex > 0 {
                goToPage(currentPageIndex - 1)
            } else if hasPreviousChapter {
                openChapter(at: session.activeChapterIndex - 1, startAtEnd: true)
            } else {
                showToast(L10n.text("You're already on the first page"))
            }

        case .spread:
            let slots = spreadSlots
            if let slotIndex = slots.firstIndex(where: { $0.contains(currentPageIndex) }),
               slotIndex > 0 {
                goToPage(slots[slotIndex - 1][0])
            } else if hasPreviousChapter {
                openChapter(at: session.activeChapterIndex - 1, startAtEnd: true)
            } else {
                showToast(L10n.text("You're already on the first page"))
            }

        case .webtoon:
            if currentPageIndex > 0 {
                goToPage(currentPageIndex - 1, triggerWebtoonScroll: true)
            } else if hasPreviousChapter {
                openChapter(at: session.activeChapterIndex - 1, startAtEnd: true)
            } else {
                showToast(L10n.text("You're already on the first page"))
            }
        }
    }

    /// Continuous mode scrolls vertically and hides the direction setting, so it always reads left to right.
    var isRightToLeft: Bool {
        layoutMode != .webtoon && direction == .rtl
    }

    func handleHorizontalNavigation(isLeft: Bool) {
        if isLeft == isRightToLeft { goNext() } else { goPrevious() }
    }

    func goToPage(
        _ index: Int,
        fromWebtoonScroll: Bool = false,
        triggerWebtoonScroll: Bool = false
    ) {
        guard !pages.isEmpty else { return }
        let clamped = min(max(0, index), pages.count - 1)
        showEndOfChapterOverlay = false
        currentPageIndex = clamped

        if triggerWebtoonScroll || (!fromWebtoonScroll && layoutMode == .webtoon) {
            webtoonScrollTarget = clamped
        }

        ensurePagesLoadedAround(clamped)
        evictDistantLoadedImages(around: clamped)
        persistProgress()
        if !fromWebtoonScroll {
            resetAutoHideTimerIfVisible()
        }
    }

    func goToNextChapter() {
        guard hasNextChapter else {
            store.closeReader()
            return
        }
        openChapter(at: session.activeChapterIndex + 1, startAtEnd: false)
    }

    func goToPreviousChapter() {
        guard hasPreviousChapter else { return }
        openChapter(at: session.activeChapterIndex - 1, startAtEnd: false)
    }

    func toggleDirection() {
        direction = (direction == .rtl) ? .ltr : .rtl
        showToast(L10n.text("Direction: \(direction.displayName)"))
    }

    func toggleBookmark() {
        guard let chapter = currentChapter, !pages.isEmpty else { return }
        let added = store.readingProgress.toggleBookmark(
            chapterId: chapter.id,
            seriesKey: session.seriesKey,
            chapterName: chapter.chapterName,
            pageIndex: currentPageIndex,
            totalPages: pages.count
        )
        showToast(added ? L10n.text("Bookmark added") : L10n.text("Bookmark removed"))
        revealHUDAndResetTimer()
    }

    func zoomIn() {
        zoomScale = min(3.0, (zoomScale + 0.25).rounded(toPlaces: 2))
        resetAutoHideTimerIfVisible()
    }

    func zoomOut() {
        zoomScale = max(1.0, (zoomScale - 0.25).rounded(toPlaces: 2))
        resetAutoHideTimerIfVisible()
    }

    func resetZoom() {
        zoomScale = 1.0
        resetAutoHideTimerIfVisible()
    }

    // MARK: - HUD & Overlay

    /// User-driven show/hide is instant: it happens dozens of times per chapter, and fading the
    /// material pills drops a frame on every step of the fade. Only the idle auto-hide fades.
    func toggleHUD() {
        hudVisible.toggle()
        if !hudVisible {
            activePopover = nil
        }
        updateAutoHideTimer()
    }

    func revealHUDAndResetTimer() {
        if !hudVisible {
            hudVisible = true
        }
        resetAutoHideTimer()
    }

    func resetAutoHideTimerIfVisible() {
        if hudVisible {
            resetAutoHideTimer()
        }
    }

    func dismissEndOfChapterOverlay() {
        withAnimation(.easeOut(duration: 0.16)) {
            showEndOfChapterOverlay = false
        }
    }

    func retryPage(at index: Int) {
        failedPages.remove(index)
        pageTasks[index]?.cancel()
        pageTasks.removeValue(forKey: index)
        loadPage(at: index, forceReload: true)
    }

    func ensurePageLoaded(_ index: Int) {
        guard pages.indices.contains(index) else { return }
        if loadedImages[index] != nil || pageTasks[index] != nil { return }
        loadPage(at: index, forceReload: false)
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) {
            toastMessage = message
        }
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            if Task.isCancelled { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.15)) {
                    self?.toastMessage = nil
                }
            }
        }
    }

    // MARK: - Private Helpers

    private func presentEndOfChapter() {
        persistProgress(markCompletedPage: true)
        withAnimation(.easeOut(duration: 0.18)) {
            showEndOfChapterOverlay = true
            hudVisible = true
        }
    }

    private func persistProgress(markCompletedPage: Bool = false) {
        guard let chapter = currentChapter, !pages.isEmpty else { return }
        let highestVisible: Int
        if markCompletedPage {
            highestVisible = pages.count - 1
        } else {
            highestVisible = visiblePageIndices.max() ?? currentPageIndex
        }
        store.readingProgress.saveProgress(
            chapterId: chapter.id,
            seriesKey: session.seriesKey,
            chapterName: chapter.chapterName,
            pageIndex: highestVisible,
            totalPages: pages.count
        )
    }

    private func ensurePagesLoadedAround(_ center: Int) {
        guard !pages.isEmpty else { return }
        let radiusBefore = layoutMode == .webtoon ? 2 : 1
        let radiusAfter = layoutMode == .webtoon ? 5 : 4
        let start = max(0, center - radiusBefore)
        let end = min(pages.count - 1, center + radiusAfter)

        // Load visible pages first, then prefetch neighbors.
        for idx in visiblePageIndices {
            ensurePageLoaded(idx)
        }
        if start <= end {
            for idx in start...end where !visiblePageIndices.contains(idx) {
                ensurePageLoaded(idx)
            }
        }
    }

    private func evictDistantLoadedImages(around center: Int) {
        guard loadedImages.count > 28 else { return }
        let keepLower = max(0, center - 10)
        let keepUpper = center + 15
        let visible = Set(visiblePageIndices)
        for key in loadedImages.keys {
            if !visible.contains(key) && (key < keepLower || key > keepUpper) {
                loadedImages.removeValue(forKey: key)
            }
        }
    }

    private func loadPage(at index: Int, forceReload: Bool) {
        guard pages.indices.contains(index), let chapter = currentChapter else { return }
        let item = pages[index]
        let chapterId = chapter.id

        pageTasks[index] = Task { [weak self] in
            guard let self else { return }
            let image = await self.pageCache.loadImage(for: item, chapterId: chapterId, forceReload: forceReload)
            if Task.isCancelled { return }

            self.pageTasks.removeValue(forKey: index)
            if let image {
                self.failedPages.remove(index)
                self.loadedImages[index] = image
            } else {
                self.failedPages.insert(index)
            }
        }
    }

    private func isWidePage(at index: Int) -> Bool {
        guard let img = loadedImages[index], img.size.height > 0 else { return false }
        return img.size.width > img.size.height * 1.15
    }

    private func resetAutoHideTimer() {
        updateAutoHideTimer(forceRestart: true)
    }

    private func updateAutoHideTimer(forceRestart: Bool = false) {
        hudHideTask?.cancel()
        hudHideTask = nil

        let shouldPause = isHoveringHUD
            || activePopover != nil
            || isScrubbing
            || isLoadingChapter
            || chapterError != nil
            || showEndOfChapterOverlay
            || !hudVisible

        guard !shouldPause else { return }
        if !forceRestart && !hudVisible { return }

        hudHideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            if Task.isCancelled { return }
            await MainActor.run {
                guard let self else { return }
                let stillPaused = self.isHoveringHUD
                    || self.activePopover != nil
                    || self.isScrubbing
                    || self.isLoadingChapter
                    || self.chapterError != nil
                    || self.showEndOfChapterOverlay
                if !stillPaused {
                    withAnimation(.easeOut(duration: 0.24)) {
                        self.hudVisible = false
                    }
                }
            }
        }
    }
}

private extension CGFloat {
    func rounded(toPlaces places: Int) -> CGFloat {
        let divisor = pow(10.0, CGFloat(places))
        return (self * divisor).rounded() / divisor
    }
}
