import AppKit
import SwiftUI
import YumeCore

struct AuthenticatedCoverImage: View {
    let urlString: String
    let sourceKey: String
    let title: String
    let store: YumeStore

    @State private var image: NSImage?
    @State private var isLoading = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.secondary.opacity(0.08))

            if let image {
                Image(nsImage: image)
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
        .task(id: urlString) {
            guard !urlString.isEmpty else {
                self.image = nil
                self.isLoading = false
                return
            }
            if let cached = ImageLoaderService.shared.cachedImage(for: urlString) {
                self.image = cached
                self.isLoading = false
                return
            }
            self.image = nil
            self.isLoading = true
            var headers: [String: String] = [:]
            var baseUrl: String?
            if let rt = try? store.runtime(for: sourceKey) {
                baseUrl = rt.installedExtension.baseUrl
                headers = await rt.getHeaders()
            }
            let loaded = await ImageLoaderService.shared.loadImage(
                from: urlString,
                headers: headers,
                baseUrl: baseUrl
            )
            if !Task.isCancelled {
                self.image = loaded
                self.isLoading = false
            }
        }
    }
}
