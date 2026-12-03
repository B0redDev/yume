import AppKit
import SwiftUI
import YumeCore

struct ReaderScrubberView: View {
    @Bindable var viewModel: ReaderViewModel

    @State private var hoveredPageIndex: Int?
    @State private var hoverLocationX: CGFloat = 0
    @State private var trackWidth: CGFloat = 1

    private var totalPages: Int {
        viewModel.pages.count
    }

    private var currentRatio: CGFloat {
        guard totalPages > 1 else { return totalPages == 1 ? 1 : 0 }
        return min(1, max(0, CGFloat(viewModel.currentPageIndex) / CGFloat(totalPages - 1)))
    }

    private var isRTL: Bool {
        viewModel.layoutMode != .webtoon && viewModel.direction == .rtl
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let thumbX = xPosition(forRatio: currentRatio, inWidth: width)

            ZStack(alignment: .leading) {
                // Track groove
                Capsule()
                    .fill(Color.white.opacity(0.16))
                    .frame(height: 4)

                // Filled progress segment
                if totalPages > 0 {
                    let fillWidth = max(4, width * currentRatio)
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: fillWidth, height: 4)
                        .offset(x: isRTL ? (width - fillWidth) : 0)
                }

                // Bookmark pips
                if totalPages > 1 {
                    ForEach(viewModel.bookmarkedPages, id: \.self) { pageIdx in
                        let ratio = min(1, max(0, CGFloat(pageIdx) / CGFloat(totalPages - 1)))
                        let pipX = xPosition(forRatio: ratio, inWidth: width)
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Color.orange)
                            .frame(width: 3, height: 8)
                            .position(x: pipX, y: geo.size.height / 2)
                    }
                }

                // Active thumb
                if totalPages > 0 {
                    Circle()
                        .fill(Color.white)
                        .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
                        .frame(width: viewModel.isScrubbing || hoveredPageIndex != nil ? 13 : 10,
                               height: viewModel.isScrubbing || hoveredPageIndex != nil ? 13 : 10)
                        .position(x: min(max(6, thumbX), max(6, width - 6)), y: geo.size.height / 2)
                        .animation(.easeOut(duration: 0.12), value: viewModel.isScrubbing)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onAppear { trackWidth = width }
            .onChange(of: width) { _, newWidth in trackWidth = newWidth }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard totalPages > 0 else { return }
                        viewModel.isScrubbing = true
                        let page = pageIndex(forX: value.location.x, inWidth: width)
                        hoverLocationX = min(max(0, value.location.x), width)
                        hoveredPageIndex = page
                        if viewModel.currentPageIndex != page {
                            viewModel.goToPage(page)
                        }
                    }
                    .onEnded { _ in
                        viewModel.isScrubbing = false
                        hoveredPageIndex = nil
                    }
            )
            .onContinuousHover { phase in
                guard totalPages > 0 else {
                    hoveredPageIndex = nil
                    return
                }
                switch phase {
                case .active(let location):
                    let page = pageIndex(forX: location.x, inWidth: width)
                    hoverLocationX = min(max(0, location.x), width)
                    hoveredPageIndex = page
                    if viewModel.currentChapter?.isDownloaded == true {
                        viewModel.ensurePageLoaded(page)
                    }
                case .ended:
                    if !viewModel.isScrubbing {
                        hoveredPageIndex = nil
                    }
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let previewPage = hoveredPageIndex {
                    scrubberPreviewBubble(for: previewPage, trackWidth: width)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(height: 22)
        .disabled(totalPages == 0)
    }

    @ViewBuilder
    private func scrubberPreviewBubble(for pageIdx: Int, trackWidth: CGFloat) -> some View {
        let bubbleWidth: CGFloat = 86
        let clampedX = min(max(bubbleWidth / 2, hoverLocationX), max(bubbleWidth / 2, trackWidth - bubbleWidth / 2))
        let isBookmarked = viewModel.currentChapter.map {
            viewModel.store.readingProgress.isBookmarked(chapterId: $0.id, pageIndex: pageIdx)
        } ?? false

        VStack(spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.black.opacity(0.65))

                if let image = viewModel.loadedImages[pageIdx] {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.medium)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .padding(2)
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: "doc.plaintext")
                            .font(.system(size: 16))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                }
            }
            .frame(width: 70, height: 96)

            HStack(spacing: 4) {
                if isBookmarked {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.orange)
                }
                Text(L10n.text("Page \(pageIdx + 1)"))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
            }
        }
        .padding(7)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .background(Color.black.opacity(0.48), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.48), radius: 14, y: 6)
        .offset(x: clampedX - bubbleWidth / 2, y: -34)
        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
    }

    private func xPosition(forRatio ratio: CGFloat, inWidth width: CGFloat) -> CGFloat {
        let visualRatio = isRTL ? (1 - ratio) : ratio
        return width * visualRatio
    }

    private func pageIndex(forX x: CGFloat, inWidth width: CGFloat) -> Int {
        guard totalPages > 1 else { return 0 }
        let clampedRatio = min(1, max(0, x / width))
        let logicalRatio = isRTL ? (1 - clampedRatio) : clampedRatio
        return min(totalPages - 1, max(0, Int((logicalRatio * CGFloat(totalPages - 1)).rounded())))
    }
}
