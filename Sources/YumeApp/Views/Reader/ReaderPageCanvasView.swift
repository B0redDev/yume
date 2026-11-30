import AppKit
import SwiftUI
import YumeCore

struct ReaderPageCanvasView: View {
    @Bindable var viewModel: ReaderViewModel

    @State private var basePinchScale: CGFloat? = nil
    @State private var isProgrammaticWebtoonScroll: Bool = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                viewModel.backdropColor
                    .ignoresSafeArea()

                switch viewModel.layoutMode {
                case .single:
                    singlePageCanvas(in: geo.size)
                case .spread:
                    spreadPageCanvas(in: geo.size)
                case .webtoon:
                    webtoonCanvas(in: geo.size)
                }
            }
        }
    }

    // MARK: - Singola

    @ViewBuilder
    private func singlePageCanvas(in containerSize: CGSize) -> some View {
        let index = viewModel.currentPageIndex
        let image = viewModel.loadedImages[index]
        let isFailed = viewModel.failedPages.contains(index)

        ZStack {
            navigationTapZones(for: containerSize)

            if let image {
                let targetSize = singlePageTargetSize(for: image.size, in: containerSize)
                let needsScroll = viewModel.zoomScale > 1.01
                    || targetSize.width > containerSize.width - 4
                    || targetSize.height > containerSize.height - 4

                if needsScroll {
                    let canvasSize = CGSize(
                        width: max(containerSize.width, targetSize.width),
                        height: max(containerSize.height, targetSize.height)
                    )
                    ScrollView([.horizontal, .vertical], showsIndicators: true) {
                        ZStack {
                            navigationTapZones(for: canvasSize)
                            renderedPageImage(image)
                                .frame(width: targetSize.width, height: targetSize.height)
                                .shadow(color: .black.opacity(0.55), radius: 22, y: 10)
                                .allowsHitTesting(false)
                        }
                        .frame(width: canvasSize.width, height: canvasSize.height)
                    }
                } else {
                    renderedPageImage(image)
                        .frame(width: targetSize.width, height: targetSize.height)
                        .shadow(color: .black.opacity(0.55), radius: 24, y: 12)
                        .allowsHitTesting(false)
                }
            } else {
                pagePlaceholder(index: index, isFailed: isFailed)
                    .frame(width: min(containerSize.width * 0.62, 540), height: min(containerSize.height * 0.78, 760))
            }
        }
        .frame(width: containerSize.width, height: containerSize.height)
        .gesture(pinchZoomGesture)
    }

    // MARK: - Doppia

    @ViewBuilder
    private func spreadPageCanvas(in containerSize: CGSize) -> some View {
        let displayIndices = viewModel.displayOrderSpreadIndices
        let loadedPair = displayIndices.map { viewModel.loadedImages[$0] }
        let anyFailed = displayIndices.contains { viewModel.failedPages.contains($0) }
        let allLoaded = !displayIndices.isEmpty && loadedPair.allSatisfy { $0 != nil }

        ZStack {
            navigationTapZones(for: containerSize)

            if allLoaded {
                let images = loadedPair.compactMap { $0 }
                let sizes = spreadTargetSizes(for: images.map(\.size), in: containerSize)
                let totalWidth = sizes.reduce(0) { $0 + $1.width }
                let maxHeight = sizes.map(\.height).max() ?? 0
                let needsScroll = viewModel.zoomScale > 1.01
                    || totalWidth > containerSize.width - 4
                    || maxHeight > containerSize.height - 4

                let spreadContent = ZStack {
                    HStack(spacing: 0) {
                        ForEach(Array(zip(images.indices, images)), id: \.0) { pos, img in
                            renderedPageImage(img)
                                .frame(width: sizes[pos].width, height: sizes[pos].height)
                        }
                    }

                    if images.count == 2 {
                        Rectangle()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        .clear,
                                        .black.opacity(0.32),
                                        .black.opacity(0.42),
                                        .black.opacity(0.32),
                                        .clear
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: 20, height: maxHeight)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .shadow(color: .black.opacity(0.58), radius: 26, y: 12)
                .allowsHitTesting(false)

                if needsScroll {
                    let canvasSize = CGSize(
                        width: max(containerSize.width, totalWidth + 24),
                        height: max(containerSize.height, maxHeight + 24)
                    )
                    ScrollView([.horizontal, .vertical], showsIndicators: true) {
                        ZStack {
                            navigationTapZones(for: canvasSize)
                            spreadContent
                        }
                        .frame(width: canvasSize.width, height: canvasSize.height)
                    }
                } else {
                    spreadContent
                }
            } else if let firstIdx = displayIndices.first {
                pagePlaceholder(
                    index: firstIdx,
                    isFailed: anyFailed,
                    failedIndices: displayIndices.filter { viewModel.failedPages.contains($0) }
                )
                .frame(width: min(containerSize.width * 0.72, 760), height: min(containerSize.height * 0.78, 760))
            }
        }
        .frame(width: containerSize.width, height: containerSize.height)
        .gesture(pinchZoomGesture)
    }

    // MARK: - Scorrimento (Webtoon)

    @ViewBuilder
    private func webtoonCanvas(in containerSize: CGSize) -> some View {
        let baseColumnWidth: CGFloat = viewModel.fitMode == .width
            ? max(320, (containerSize.width - 32) * viewModel.zoomScale)
            : max(320, min(containerSize.width - 56, 860) * viewModel.zoomScale)

        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 4) {
                    ForEach(viewModel.pages) { page in
                        let idx = page.index
                        webtoonPageRow(index: idx, columnWidth: baseColumnWidth)
                            .id(idx)
                            .background(
                                GeometryReader { rowGeo in
                                    Color.clear.preference(
                                        key: WebtoonPageFramePreferenceKey.self,
                                        value: [idx: rowGeo.frame(in: .named("webtoonScroll"))]
                                    )
                                }
                            )
                            .onAppear {
                                viewModel.ensurePageLoaded(idx)
                            }
                    }

                    if !viewModel.pages.isEmpty {
                        webtoonChapterHandoffCard
                            .padding(.top, 32)
                            .padding(.bottom, 108)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 24)
            }
            .coordinateSpace(name: "webtoonScroll")
            .contentShape(Rectangle())
            .onTapGesture {
                viewModel.toggleHUD()
            }
            .onPreferenceChange(WebtoonPageFramePreferenceKey.self) { frames in
                guard !isProgrammaticWebtoonScroll, !frames.isEmpty else { return }
                let focusY = containerSize.height * 0.38
                if let closest = frames.min(by: { abs($0.value.midY - focusY) < abs($1.value.midY - focusY) }) {
                    if closest.key != viewModel.currentPageIndex {
                        viewModel.goToPage(closest.key, fromWebtoonScroll: true)
                    }
                }
            }
            .onChange(of: viewModel.webtoonScrollTarget) { _, target in
                guard let target else { return }
                isProgrammaticWebtoonScroll = true
                withAnimation(.easeOut(duration: 0.18)) {
                    proxy.scrollTo(target, anchor: .top)
                }
                viewModel.webtoonScrollTarget = nil
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(240))
                    isProgrammaticWebtoonScroll = false
                }
            }
        }
        .gesture(pinchZoomGesture)
    }

    @ViewBuilder
    private func webtoonPageRow(index: Int, columnWidth: CGFloat) -> some View {
        if let image = viewModel.loadedImages[index] {
            let aspect = image.size.height > 0 && image.size.width > 0
                ? (image.size.height / image.size.width)
                : 1.42
            renderedPageImage(image)
                .frame(width: columnWidth, height: columnWidth * aspect)
        } else {
            pagePlaceholder(index: index, isFailed: viewModel.failedPages.contains(index))
                .frame(width: columnWidth, height: columnWidth * 1.42)
        }
    }

    private var webtoonChapterHandoffCard: some View {
        VStack(spacing: 14) {
            Text("Fine del capitolo")
                .font(.caption.weight(.semibold))
                .textCase(.uppercase)
                .foregroundStyle(.white.opacity(0.55))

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
                        Label("Capitolo successivo", systemImage: "arrow.right")
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)

                    Button("Torna alla libreria") {
                        viewModel.store.closeReader()
                    }
                    .buttonStyle(.bordered)
                    .tint(.white.opacity(0.25))
                }
            } else {
                Text("Hai completato l'ultimo capitolo disponibile.")
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)

                Button("Torna alla libreria") {
                    viewModel.store.closeReader()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
        .frame(maxWidth: 440)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    // MARK: - Shared Rendering Helpers

    @ViewBuilder
    private func renderedPageImage(_ image: NSImage) -> some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .brightness(viewModel.paperTone == .warm ? -0.03 : 0)
            .overlay {
                if viewModel.paperTone == .warm {
                    Rectangle()
                        .fill(Color(red: 0.96, green: 0.89, blue: 0.74))
                        .blendMode(.multiply)
                        .opacity(0.22)
                        .allowsHitTesting(false)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
    }

    @ViewBuilder
    private func pagePlaceholder(
        index: Int,
        isFailed: Bool,
        failedIndices: [Int]? = nil
    ) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )

            if isFailed {
                VStack(spacing: 12) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.system(size: 28))
                        .foregroundStyle(.white.opacity(0.62))

                    Text("Impossibile caricare la pagina")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))

                    Button {
                        if let failedIndices, !failedIndices.isEmpty {
                            failedIndices.forEach { viewModel.retryPage(at: $0) }
                        } else {
                            viewModel.retryPage(at: index)
                        }
                    } label: {
                        Label("Riprova", systemImage: "arrow.clockwise")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(24)
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.regular)
                        .tint(.white.opacity(0.75))

                    Text("Caricamento pagina \(index + 1)…")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
        }
    }

    private func navigationTapZones(for size: CGSize) -> some View {
        let sideWidth = size.width * 0.30
        let centerWidth = size.width * 0.40

        return HStack(spacing: 0) {
            Color.clear
                .frame(width: sideWidth, height: size.height)
                .contentShape(Rectangle())
                .onTapGesture {
                    viewModel.handleHorizontalNavigation(isLeft: true)
                }

            Color.clear
                .frame(width: centerWidth, height: size.height)
                .contentShape(Rectangle())
                .onTapGesture {
                    viewModel.toggleHUD()
                }

            Color.clear
                .frame(width: sideWidth, height: size.height)
                .contentShape(Rectangle())
                .onTapGesture {
                    viewModel.handleHorizontalNavigation(isLeft: false)
                }
        }
        .frame(width: size.width, height: size.height)
    }

    private var pinchZoomGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                let start = basePinchScale ?? viewModel.zoomScale
                if basePinchScale == nil {
                    basePinchScale = start
                }
                viewModel.zoomScale = min(3.0, max(1.0, start * value))
            }
            .onEnded { _ in
                basePinchScale = nil
            }
    }

    private func singlePageTargetSize(for imageSize: CGSize, in containerSize: CGSize) -> CGSize {
        let safeW = max(200, containerSize.width - 48)
        let safeH = max(200, containerSize.height - 28)
        let iw = max(1, imageSize.width)
        let ih = max(1, imageSize.height)

        let baseScale: CGFloat
        switch viewModel.fitMode {
        case .height:
            baseScale = min(safeW / iw, safeH / ih)
        case .width:
            baseScale = safeW / iw
        }
        return CGSize(
            width: iw * baseScale * viewModel.zoomScale,
            height: ih * baseScale * viewModel.zoomScale
        )
    }

    private func spreadTargetSizes(for sizes: [CGSize], in containerSize: CGSize) -> [CGSize] {
        guard !sizes.isEmpty else { return [] }
        let safeW = max(260, containerSize.width - 44)
        let safeH = max(200, containerSize.height - 28)

        // Normalize all pages in a spread to matching height first so the seam aligns naturally.
        let normalizedWidths: [CGFloat] = sizes.map { s in
            let ih = max(1, s.height)
            return max(1, s.width) / ih
        }
        let combinedAspect = normalizedWidths.reduce(0, +)

        let targetHeight: CGFloat
        switch viewModel.fitMode {
        case .height:
            targetHeight = min(safeH, safeW / max(0.2, combinedAspect)) * viewModel.zoomScale
        case .width:
            targetHeight = (safeW / max(0.2, combinedAspect)) * viewModel.zoomScale
        }

        return normalizedWidths.map { aspect in
            CGSize(width: targetHeight * aspect, height: targetHeight)
        }
    }
}

private struct WebtoonPageFramePreferenceKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]

    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}
