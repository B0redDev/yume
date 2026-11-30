import SwiftUI

struct CircularProgressRing: View {
    let progress: Double
    var isPaused: Bool = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.22), lineWidth: 2.2)

            Circle()
                .trim(from: 0, to: CGFloat(max(0.04, min(1.0, progress))))
                .stroke(
                    isPaused ? Color.secondary : Color.accentColor,
                    style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.18), value: progress)

            Image(systemName: isPaused ? "play.fill" : "pause.fill")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(isPaused ? Color.secondary : Color.accentColor)
        }
        .frame(width: 24, height: 24)
    }
}
