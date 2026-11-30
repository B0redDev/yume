import SwiftUI

/// Subtle native macOS shimmer/pulse placeholder block that respects Reduce Motion.
struct SkeletonBlock: View {
    var cornerRadius: CGFloat = 6

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPulsing = false

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.primary.opacity(reduceMotion ? 0.10 : (isPulsing ? 0.15 : 0.08)))
            .onAppear {
                guard !reduceMotion, !isPulsing else { return }
                withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) {
                    isPulsing = true
                }
            }
    }
}
