import AppKit
import SwiftUI
import YumeCore

struct MangaReaderView: View {
    let store: YumeStore
    @State private var viewModel: ReaderViewModel
    @State private var keyMonitor: Any?
    @State private var hostWindow: NSWindow?
    @State private var isWindowFullScreen: Bool = false

    init(store: YumeStore, session: ReaderSession) {
        self.store = store
        self._viewModel = State(initialValue: ReaderViewModel(store: store, session: session))
    }

    var body: some View {
        ZStack {
            ReaderPageCanvasView(viewModel: viewModel)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()

            if viewModel.isLoadingChapter {
                loadingChapterOverlay
            } else if let error = viewModel.chapterError {
                chapterErrorOverlay(error)
            }

            if viewModel.showEndOfChapterOverlay {
                endOfChapterOverlay
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            ReaderEdgeHoverMonitor {
                viewModel.revealHUDAndResetTimer()
            }
            .ignoresSafeArea()

            hudLayer

            if let toast = viewModel.toastMessage {
                toastPill(toast)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .zIndex(20)
            }

            if !viewModel.hudVisible && !viewModel.pages.isEmpty {
                bottomWhisperProgressBar
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            ReaderWindowStyleBridge(
                hostWindow: $hostWindow,
                isFullScreen: $isWindowFullScreen
            )
            .frame(width: 0, height: 0)
        )
        .preferredColorScheme(.dark)
        .onAppear {
            viewModel.start()
            installKeyboardMonitor()
        }
        .onChange(of: store.readingProgress.preferences) { previous, current in
            viewModel.preferencesDidChange(from: previous, to: current)
        }
        .onDisappear {
            removeKeyboardMonitor()
            viewModel.shutdown()
        }
    }

    // MARK: - HUD Layer

    private var hudLayer: some View {
        VStack(spacing: 0) {
            topFloatingPill
                .padding(.top, 12)
                .padding(.horizontal, 92)

            Spacer(minLength: 0)

            bottomFloatingPill
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
        }
        .opacity(viewModel.hudVisible ? 1 : 0)
        .allowsHitTesting(viewModel.hudVisible)
        .animation(.easeOut(duration: 0.18), value: viewModel.hudVisible)
    }

    private var topFloatingPill: some View {
        HStack(spacing: 10) {
            Button {
                store.closeReader()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text(L10n.text("Back"))
                        .font(.system(size: 12.5, weight: .medium))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.92))
            .help(L10n.text("Back to Library (Esc)"))

            hudDivider

            Button {
                viewModel.activePopover = (viewModel.activePopover == .chapters) ? nil : .chapters
            } label: {
                HStack(spacing: 6) {
                    Text(viewModel.session.seriesTitle)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)

                    Text("·")
                        .foregroundStyle(.white.opacity(0.4))

                    Text(viewModel.currentChapter?.chapterName ?? L10n.text("Chapter"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    if viewModel.currentChapter?.isDownloaded == true {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.green)
                    }

                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.62))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.text("Choose chapter"))
            .popover(
                isPresented: Binding(
                    get: { viewModel.activePopover == .chapters },
                    set: { isOpen in
                        viewModel.activePopover = isOpen ? .chapters : nil
                    }
                ),
                arrowEdge: .top
            ) {
                chaptersPopoverContent
            }

            if abs(viewModel.zoomScale - 1.0) > 0.01 {
                hudDivider

                Button {
                    viewModel.resetZoom()
                } label: {
                    Text("\(Int((viewModel.zoomScale * 100).rounded()))%")
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(L10n.text("Reset zoom (⌘0)"))
            }

            hudDivider

            Button {
                viewModel.activePopover = (viewModel.activePopover == .settings) ? nil : .settings
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 28, height: 26)
                    .background(
                        viewModel.activePopover == .settings ? Color.white.opacity(0.16) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.92))
            .help(L10n.text("Reading settings"))
            .popover(
                isPresented: Binding(
                    get: { viewModel.activePopover == .settings },
                    set: { isOpen in
                        viewModel.activePopover = isOpen ? .settings : nil
                    }
                ),
                arrowEdge: .top
            ) {
                settingsPopoverContent
            }

            Button {
                viewModel.toggleHUD()
            } label: {
                Image(systemName: "eye.slash")
                    .font(.system(size: 12.5, weight: .medium))
                    .frame(width: 28, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.85))
            .help(L10n.text("Hide controls (H)"))

            Button {
                toggleFullScreen()
            } label: {
                Image(systemName: isWindowFullScreen
                      ? "arrow.down.right.and.arrow.up.left"
                      : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 28, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.85))
            .help(isWindowFullScreen ? L10n.text("Exit full screen (F)") : L10n.text("Enter full screen (F)"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(glassPillBackground)
        .onHover { hovering in
            viewModel.isHoveringHUD = hovering
        }
    }

    private var bottomFloatingPill: some View {
        let isRightToLeft = viewModel.layoutMode != .webtoon && viewModel.direction == .rtl
        return HStack(spacing: 12) {
            chapterButton(next: isRightToLeft, onLeadingEdge: true)

            if viewModel.layoutMode != .webtoon {
                Button {
                    viewModel.toggleDirection()
                } label: {
                    Text(viewModel.direction.shortLabel)
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.24), in: Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 0.75)
                        )
                        .foregroundStyle(Color(red: 0.45, green: 0.74, blue: 1.0))
                }
                .buttonStyle(.plain)
                .help(L10n.text("Change reading direction"))
            }

            ReaderScrubberView(viewModel: viewModel)
                .frame(maxWidth: .infinity)

            Text(viewModel.pageCounterLabel)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.84))
                .fixedSize()

            Button {
                viewModel.toggleBookmark()
            } label: {
                Image(systemName: viewModel.isCurrentPageBookmarked ? "bookmark.fill" : "bookmark")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 28, height: 26)
                    .background(
                        viewModel.isCurrentPageBookmarked ? Color.orange.opacity(0.20) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(viewModel.isCurrentPageBookmarked ? .orange : .white.opacity(0.85))
            .disabled(viewModel.pages.isEmpty)
            .help(viewModel.isCurrentPageBookmarked ? L10n.text("Remove bookmark (B)") : L10n.text("Add bookmark (B)"))

            chapterButton(next: !isRightToLeft, onLeadingEdge: false)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(maxWidth: 780)
        .background(glassPillBackground)
        .onHover { hovering in
            viewModel.isHoveringHUD = hovering
        }
    }

    /// In right-to-left reading the next chapter sits on the left, like the next page.
    private func chapterButton(next: Bool, onLeadingEdge: Bool) -> some View {
        let isEnabled = next ? viewModel.hasNextChapter : viewModel.hasPreviousChapter
        let chevron = Image(systemName: onLeadingEdge ? "chevron.left" : "chevron.right")
            .font(.system(size: 11, weight: .semibold))
        let title = Text(next ? L10n.text("Next") : L10n.text("Previous"))
            .font(.system(size: 12, weight: .medium))

        return Button {
            if next {
                viewModel.goToNextChapter()
            } else {
                viewModel.goToPreviousChapter()
            }
        } label: {
            HStack(spacing: 4) {
                if onLeadingEdge {
                    chevron
                    title
                } else {
                    title
                    chevron
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isEnabled ? .white.opacity(0.92) : .white.opacity(0.32))
        .disabled(!isEnabled)
        .help(next ? L10n.text("Next chapter (])") : L10n.text("Previous chapter ([)"))
    }

    // MARK: - Popovers

    private var chaptersPopoverContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L10n.text("Chapters"))
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Text("\(viewModel.session.chapters.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(viewModel.session.chapters.enumerated()), id: \.element.id) { idx, entry in
                            chapterPopoverRow(index: idx, entry: entry)
                                .id(idx)
                        }
                    }
                    .padding(8)
                }
                .frame(width: 320, height: 340)
                .onAppear {
                    proxy.scrollTo(viewModel.session.activeChapterIndex, anchor: .center)
                }
            }
        }
    }

    @ViewBuilder
    private func chapterPopoverRow(index: Int, entry: ReaderChapterEntry) -> some View {
        let isActive = index == viewModel.session.activeChapterIndex
        let saved = viewModel.store.readingProgress.progress(for: entry.id)

        Button {
            viewModel.openChapter(at: index, startAtEnd: false)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.chapterName)
                        .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(isActive ? .primary : (saved?.isCompleted == true ? .secondary : .primary))
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        if entry.isDownloaded {
                            Label(L10n.text("Available offline"), systemImage: "arrow.down.circle.fill")
                                .foregroundStyle(.green)
                        }
                        if let saved {
                            if saved.isCompleted {
                                Text(L10n.text("Read"))
                                    .foregroundStyle(.secondary)
                            } else if saved.totalPages > 0 {
                                Text(L10n.text("Page \(saved.lastPageIndex + 1) of \(saved.totalPages)"))
                                    .foregroundStyle(.secondary)
                            }
                        } else if let date = entry.dateLabel {
                            Text(date)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption2)
                }

                Spacer(minLength: 4)

                if isActive {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isActive ? Color.accentColor.opacity(0.16) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var settingsPopoverContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.text("Reading settings"))
                .font(.system(size: 13.5, weight: .semibold))

            settingRow(L10n.text("Layout")) {
                Picker(L10n.text("Layout"), selection: $viewModel.layoutMode) {
                    ForEach(ReaderLayoutMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            if viewModel.layoutMode != .webtoon {
                settingRow(L10n.text("Direction")) {
                    Picker(L10n.text("Direction"), selection: $viewModel.direction) {
                        Text(L10n.text("Right → Left")).tag(ReadingDirection.rtl)
                        Text(L10n.text("Left → Right")).tag(ReadingDirection.ltr)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }
            }

            settingRow(L10n.text("Fit")) {
                Picker(L10n.text("Fit"), selection: $viewModel.fitMode) {
                    ForEach(ReaderFitMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            if viewModel.layoutMode == .spread {
                Toggle(L10n.text("Show first page alone"), isOn: $viewModel.singleFirstPageInSpread)
                    .font(.system(size: 12.5))
            }

            Divider()

            settingRow(L10n.text("Backdrop")) {
                Picker(L10n.text("Backdrop"), selection: $viewModel.backdrop) {
                    ForEach(ReaderBackdrop.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            settingRow(L10n.text("Page tone")) {
                Picker(L10n.text("Page tone"), selection: $viewModel.paperTone) {
                    ForEach(ReaderPaperTone.allCases) { tone in
                        Text(tone.displayName).tag(tone)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            Divider()

            Text(L10n.text("Arrow keys to turn pages · Space to advance · H for controls · Esc to exit"))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 300)
    }

    private func settingRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            content()
        }
    }

    // MARK: - States & Overlays

    private var loadingChapterOverlay: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.large)
                .tint(.white)

            Text(L10n.text("Loading chapter…"))
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.84))
        }
        .padding(24)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func chapterErrorOverlay(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 30))
                .foregroundStyle(.orange)

            Text(L10n.text("Couldn't open chapter"))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)

            Text(message)
                .font(.system(size: 12.5))
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .lineLimit(4)

            HStack(spacing: 10) {
                Button(L10n.text("Try again")) {
                    viewModel.reloadCurrentChapter()
                }
                .buttonStyle(.borderedProminent)

                Button(L10n.text("Back to Library")) {
                    store.closeReader()
                }
                .buttonStyle(.bordered)
                .tint(.white.opacity(0.25))
            }
        }
        .padding(26)
        .frame(maxWidth: 400)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    private var endOfChapterOverlay: some View {
        ZStack {
            Color.black.opacity(0.48)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    viewModel.dismissEndOfChapterOverlay()
                }

            VStack(spacing: 14) {
                Text(L10n.text("End of chapter"))
                    .font(.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.white.opacity(0.6))

                if let next = viewModel.nextChapter {
                    Text(next.chapterName)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)

                    HStack(spacing: 10) {
                        Button {
                            viewModel.goToNextChapter()
                        } label: {
                            Label(L10n.text("Next chapter"), systemImage: "arrow.right")
                                .font(.system(size: 13, weight: .semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)

                        Button(L10n.text("Back to Library")) {
                            store.closeReader()
                        }
                        .buttonStyle(.bordered)
                        .tint(.white.opacity(0.25))
                    }
                } else {
                    Text(L10n.text("You've finished the last available chapter."))
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.84))
                        .multilineTextAlignment(.center)

                    Button(L10n.text("Back to Library")) {
                        store.closeReader()
                    }
                    .buttonStyle(.borderedProminent)
                }

                Button(L10n.text("Stay on this page")) {
                    viewModel.dismissEndOfChapterOverlay()
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.6))
                .padding(.top, 2)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: 420)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.55), radius: 28, y: 12)
        }
    }

    private func toastPill(_ message: String) -> some View {
        VStack {
            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(.ultraThinMaterial, in: Capsule())
                .background(Color.black.opacity(0.52), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                )
                .padding(.top, viewModel.hudVisible ? 64 : 18)

            Spacer()
        }
        .allowsHitTesting(false)
    }

    private var bottomWhisperProgressBar: some View {
        VStack {
            Spacer()
            GeometryReader { geo in
                let totalW = geo.size.width
                let fillW = max(2, totalW * viewModel.progressFraction)
                let isRTL = viewModel.layoutMode != .webtoon && viewModel.direction == .rtl

                ZStack(alignment: .leading) {
                    Color.white.opacity(0.08)
                    Rectangle()
                        .fill(Color.accentColor.opacity(0.75))
                        .frame(width: fillW)
                        .offset(x: isRTL ? (totalW - fillW) : 0)
                }
            }
            .frame(height: 2)
        }
        .ignoresSafeArea(.all, edges: .bottom)
        .allowsHitTesting(false)
    }

    private var glassPillBackground: some View {
        RoundedRectangle(cornerRadius: 13, style: .continuous)
            .fill(.ultraThinMaterial)
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color.black.opacity(0.36))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
    }

    private var hudDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.14))
            .frame(width: 1, height: 16)
    }

    // MARK: - Keyboard & Window Helpers

    private func toggleFullScreen() {
        (hostWindow ?? NSApp.keyWindow)?.toggleFullScreen(nil)
    }

    private func installKeyboardMonitor() {
        removeKeyboardMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handleKeyEvent(event) ? nil : event
        }
    }

    private func removeKeyboardMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        guard let hostWindow, event.window === hostWindow,
              !(hostWindow.firstResponder is NSTextView) else { return false }

        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])

        // Command zoom shortcuts: Cmd+, Cmd-, Cmd+0
        if mods == .command || mods == [.command, .shift] {
            let chars = event.charactersIgnoringModifiers ?? ""
            if chars == "+" || chars == "=" {
                viewModel.zoomIn()
                return true
            }
            if chars == "-" {
                viewModel.zoomOut()
                return true
            }
            if chars == "0" {
                viewModel.resetZoom()
                return true
            }
            return false
        }

        if mods.contains(.command) || mods.contains(.control) || mods.contains(.option) {
            return false
        }

        switch event.keyCode {
        case 53: // Escape
            if viewModel.activePopover != nil {
                viewModel.activePopover = nil
            } else if viewModel.showEndOfChapterOverlay {
                viewModel.dismissEndOfChapterOverlay()
            } else {
                store.closeReader()
            }
            return true

        case 123: // Left arrow
            viewModel.handleHorizontalNavigation(isLeft: true)
            return true

        case 124: // Right arrow
            viewModel.handleHorizontalNavigation(isLeft: false)
            return true

        case 49: // Space
            if mods.contains(.shift) {
                viewModel.goPrevious()
            } else {
                viewModel.goNext()
            }
            return true

        case 36, 76: // Return / Enter
            if viewModel.showEndOfChapterOverlay {
                viewModel.goNext()
                return true
            }
            return false

        default:
            break
        }

        let chars = (event.charactersIgnoringModifiers ?? "").lowercased()
        switch chars {
        case "a":
            viewModel.handleHorizontalNavigation(isLeft: true)
            return true
        case "d":
            viewModel.handleHorizontalNavigation(isLeft: false)
            return true
        case "h":
            viewModel.toggleHUD()
            return true
        case "b":
            viewModel.toggleBookmark()
            return true
        case "f":
            toggleFullScreen()
            return true
        case "[":
            viewModel.goToPreviousChapter()
            return true
        case "]":
            viewModel.goToNextChapter()
            return true
        default:
            return false
        }
    }
}

private struct ReaderWindowStyleBridge: NSViewRepresentable {
    @Binding var hostWindow: NSWindow?
    @Binding var isFullScreen: Bool

    final class Coordinator {
        weak var window: NSWindow?
        var originalToolbarVisible: Bool?
        var originalTitlebarTransparent: Bool?
        var originalTitleVisibility: NSWindow.TitleVisibility?
        var fullScreenObserver: NSObjectProtocol?
        var exitFullScreenObserver: NSObjectProtocol?
        var didConfigure = false

        func configure(window: NSWindow, onUpdate: @escaping (NSWindow, Bool) -> Void) {
            guard !didConfigure else { return }
            didConfigure = true
            self.window = window
            self.originalToolbarVisible = window.toolbar?.isVisible
            self.originalTitlebarTransparent = window.titlebarAppearsTransparent
            self.originalTitleVisibility = window.titleVisibility

            window.toolbar?.isVisible = false
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.makeFirstResponder(nil)

            onUpdate(window, window.styleMask.contains(.fullScreen))

            fullScreenObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didEnterFullScreenNotification,
                object: window,
                queue: .main
            ) { _ in
                onUpdate(window, true)
            }
            exitFullScreenObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didExitFullScreenNotification,
                object: window,
                queue: .main
            ) { _ in
                onUpdate(window, false)
            }
        }

        func restore() {
            if let obs = fullScreenObserver {
                NotificationCenter.default.removeObserver(obs)
                fullScreenObserver = nil
            }
            if let obs = exitFullScreenObserver {
                NotificationCenter.default.removeObserver(obs)
                exitFullScreenObserver = nil
            }
            guard let window else { return }
            if let origToolbar = originalToolbarVisible {
                window.toolbar?.isVisible = origToolbar
            }
            if let origTransparent = originalTitlebarTransparent {
                window.titlebarAppearsTransparent = origTransparent
            }
            if let origVisibility = originalTitleVisibility {
                window.titleVisibility = origVisibility
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            if let window = view.window {
                context.coordinator.configure(window: window) { win, full in
                    self.hostWindow = win
                    self.isFullScreen = full
                }
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window, !context.coordinator.didConfigure {
            DispatchQueue.main.async {
                context.coordinator.configure(window: window) { win, full in
                    self.hostWindow = win
                    self.isFullScreen = full
                }
            }
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.restore()
    }
}

private struct ReaderEdgeHoverMonitor: NSViewRepresentable {
    let onEdgeReveal: () -> Void

    final class TrackingView: NSView {
        var onEdgeReveal: () -> Void
        private var trackingArea: NSTrackingArea?

        init(onEdgeReveal: @escaping () -> Void) {
            self.onEdgeReveal = onEdgeReveal
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let existing = trackingArea {
                removeTrackingArea(existing)
            }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseMoved(with event: NSEvent) {
            let loc = convert(event.locationInWindow, from: nil)
            let h = bounds.height
            guard h > 0 else { return }
            let inTopStrip = loc.y >= h - 56 && loc.x > 84
            let inBottomStrip = loc.y <= 64
            if inTopStrip || inBottomStrip {
                onEdgeReveal()
            }
        }
    }

    func makeNSView(context: Context) -> TrackingView {
        TrackingView(onEdgeReveal: onEdgeReveal)
    }

    func updateNSView(_ nsView: TrackingView, context: Context) {
        nsView.onEdgeReveal = onEdgeReveal
    }
}
