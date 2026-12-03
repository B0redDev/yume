import AppKit
import SwiftUI
import YumeCore

struct ReaderSettingsPreview: View {
    let preferences: ReaderPreferences
    @State private var page: Int? = 1

    private static let resources = Bundle.main.url(forResource: "Yume_YumeApp", withExtension: "bundle")
        .flatMap(Bundle.init(url:)) ?? .module
    private static let pages = (1...2).map { number in
        resources.url(forResource: "ReaderPreview\(number)", withExtension: "jpg")
            .flatMap(NSImage.init(contentsOf:))
    }
    private var pageNumbers: ClosedRange<Int> { 1...Self.pages.count }
    private let spacing: CGFloat = 5
    private let aspectRatio: CGFloat = 3.0 / 4.0
    private var displayedPage: Int { page ?? pageNumbers.lowerBound }

    private var showsSpread: Bool {
        preferences.layoutMode == .spread && !preferences.singleFirstPageInSpread
    }

    private var isContinuous: Bool { preferences.layoutMode == .webtoon }
    private var isRightToLeft: Bool { !isContinuous && preferences.direction == .rtl }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("The Last Local").fontWeight(.semibold)
                Text(L10n.text("Chapter \(8)"))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(L10n.text("Sample pages"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
            .padding(12)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            GeometryReader { geometry in
                let area = CGSize(width: geometry.size.width - 20, height: geometry.size.height - 20)
                let columns = showsSpread ? 2 : 1
                let slotWidth = (area.width - CGFloat(columns - 1) * spacing) / CGFloat(columns)
                let width = preferences.fitMode == .width ? slotWidth : min(slotWidth, area.height * aspectRatio)

                ZStack {
                    preferences.backdrop.color
                    if isContinuous {
                        ScrollView {
                            VStack(spacing: spacing) {
                                ForEach(pageNumbers, id: \.self) { number in
                                    samplePage(number, width: width)
                                }
                            }
                            .scrollTargetLayout()
                            .frame(maxWidth: .infinity)
                            .padding(10)
                        }
                        .scrollPosition(id: $page, anchor: .center)
                    } else if preferences.fitMode == .width {
                        ScrollView {
                            pageRow(width: width)
                                .frame(maxWidth: .infinity, minHeight: area.height)
                                .padding(10)
                        }
                        .id(displayedPage)
                    } else {
                        pageRow(width: width)
                    }
                }
            }
            .frame(height: 296)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.text("Reader preview"))

            HStack {
                pageButton(forward: isRightToLeft)
                Spacer()
                Text(showsSpread ? L10n.text("Pages \(1)–\(pageNumbers.upperBound) of \(pageNumbers.count)")
                     : L10n.text("Page \(displayedPage) of \(pageNumbers.count)"))
                    .font(.caption.monospacedDigit())
                Spacer()
                pageButton(forward: !isRightToLeft)
            }
            .padding(8)
        }
        .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 11))
        .overlay {
            RoundedRectangle(cornerRadius: 11)
                .strokeBorder(.quaternary)
                .allowsHitTesting(false)
        }
        .clipShape(.rect(cornerRadius: 11))
        .onChange(of: preferences.layoutMode) { _, _ in page = 1 }
        .onChange(of: showsSpread) { _, spread in
            if spread { page = 1 }
        }
    }

    private func pageRow(width: CGFloat) -> some View {
        HStack(spacing: spacing) {
            if showsSpread {
                samplePage(isRightToLeft ? 2 : 1, width: width)
                samplePage(isRightToLeft ? 1 : 2, width: width)
            } else {
                samplePage(displayedPage, width: width)
            }
        }
    }

    @ViewBuilder
    private func samplePage(_ number: Int, width: CGFloat) -> some View {
        if let image = Self.pages[number - 1] {
            ReaderPageImage(image: Image(nsImage: image), paperTone: preferences.paperTone)
                .frame(width: width, height: width / aspectRatio)
                .overlay(alignment: .bottomTrailing) {
                    Text(number, format: .number)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.black)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(.white, in: .rect(cornerRadius: 2))
                        .padding(5)
                        .accessibilityHidden(true)
                }
                .accessibilityLabel(L10n.text("Page \(number)"))
        }
    }

    private func pageButton(forward: Bool) -> some View {
        let title = forward ? L10n.text("Next page") : L10n.text("Previous page")
        let icon = forward == isRightToLeft ? "chevron.left" : "chevron.right"
        let target = displayedPage + (forward ? 1 : -1)
        return Button {
            page = target
        } label: {
            Label(title, systemImage: icon)
                .labelStyle(.iconOnly)
                .frame(width: 20)
        }
        .disabled(showsSpread || !pageNumbers.contains(target))
        .help(title)
    }
}
