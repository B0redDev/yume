import AppKit
import SwiftUI
import YumeCore

struct ExtensionIconView: View {
    let iconUrl: String?
    let baseUrl: String?
    let uniqueKey: String
    let monogram: String
    var size: CGFloat = 20
    var cornerRadius: CGFloat = 5
    var fallbackTint: Color? = nil

    @State private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.white.opacity(0.92))

                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .transition(.opacity.animation(.easeOut(duration: 0.14)))
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(fallbackTint ?? Self.badgeColor(for: uniqueKey))

                Text(monogram)
                    .font(.system(size: max(9, size * 0.44), weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
        )
        .task(id: "\(uniqueKey)::\(iconUrl ?? "")") {
            if let cached = ImageLoaderService.shared.cachedExtensionIcon(for: uniqueKey) {
                self.image = cached
                return
            }
            let loaded = await ImageLoaderService.shared.loadExtensionIcon(
                iconUrl: iconUrl,
                baseUrl: baseUrl,
                cacheKey: uniqueKey
            )
            if !Task.isCancelled, let loaded {
                self.image = loaded
            }
        }
    }

    static func badgeColor(for key: String) -> Color {
        let palette: [Color] = [
            Color(red: 0.92, green: 0.35, blue: 0.05),
            Color(red: 0.15, green: 0.39, blue: 0.92),
            Color(red: 0.31, green: 0.27, blue: 0.90),
            Color(red: 0.86, green: 0.15, blue: 0.15),
            Color(red: 0.49, green: 0.23, blue: 0.93),
            Color(red: 0.05, green: 0.58, blue: 0.53)
        ]
        let idx = abs(key.hashValue) % palette.count
        return palette[idx]
    }
}
