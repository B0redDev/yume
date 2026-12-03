import SwiftUI

/// Subtle native macOS shimmer/pulse placeholder block that respects Reduce Motion.
struct SkeletonBlock: View {
    var cornerRadius: CGFloat = 6

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPulsing = false

    var body: some View {
        // Pulses through `opacity` (composited) instead of the fill colour, which repaints every frame.
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.primary.opacity(0.15))
            .opacity(reduceMotion ? 0.67 : (isPulsing ? 1 : 0.53))
            .onAppear {
                guard !reduceMotion, !isPulsing else { return }
                withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) {
                    isPulsing = true
                }
            }
    }
}
