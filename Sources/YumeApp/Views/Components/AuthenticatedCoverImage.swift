import AppKit
import SwiftUI
import YumeCore

struct AuthenticatedCoverImage: View {
    let urlString: String
    let sourceKey: String
    let title: String
    let store: YumeStore
    var maxPixelSize: CGFloat = 400

    @State private var image: NSImage?
    @State private var isLoading = false

    var body: some View {
        let displayedImage = image ?? (
            urlString.isEmpty
                ? nil
                : ImageLoaderService.shared.cachedImage(for: urlString, maxPixelSize: maxPixelSize)
        )

        // Overlay, not ZStack: a filled image must not size the cover, or wide covers overflow the cell.
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(Color.secondary.opacity(0.08))
            .overlay {
                if let displayedImage {
                    Image(nsImage: displayedImage)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity.animation(.easeOut(duration: 0.16)))
                } else if isLoading && !urlString.isEmpty {
                    SkeletonBlock(cornerRadius: 7)
                        .transition(.opacity.animation(.easeOut(duration: 0.12)))
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "book.closed")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(String(title.prefix(2)).uppercased())
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .task(id: "\(urlString)#\(Int(maxPixelSize))") {
                guard !urlString.isEmpty else {
                    self.image = nil
                    self.isLoading = false
                    return
                }
                if let cached = ImageLoaderService.shared.cachedImage(for: urlString, maxPixelSize: maxPixelSize) {
                    self.image = cached
                    self.isLoading = false
                    return
                }
                self.image = nil
                self.isLoading = true
                let (headers, baseUrl) = await store.cachedHeaders(for: sourceKey)
                let resolvedBase: String? = baseUrl.isEmpty ? nil : baseUrl
                let loaded = await ImageLoaderService.shared.loadImage(
                    from: urlString,
                    headers: headers,
                    baseUrl: resolvedBase,
                    maxPixelSize: maxPixelSize
                )
                if !Task.isCancelled {
                    self.image = loaded
                    self.isLoading = false
                }
            }
    }
}
