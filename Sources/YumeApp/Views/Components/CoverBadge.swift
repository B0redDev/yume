import SwiftUI

struct CoverBadge: View {
    var systemImage: String? = nil
    var text: String? = nil
    let tint: Color
    let label: String

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 9, weight: .bold))
            }
            if let text {
                Text(text)
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 6.5)
        .padding(.vertical, 3)
        .background(tint, in: Capsule())
        .foregroundStyle(.white)
        .help(label)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}
