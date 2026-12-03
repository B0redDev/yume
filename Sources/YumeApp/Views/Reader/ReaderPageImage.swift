import SwiftUI
import YumeCore

struct ReaderPageImage: View {
    let image: Image
    let paperTone: ReaderPaperTone

    var body: some View {
        image
            .resizable()
            .interpolation(.high)
            .brightness(paperTone == .warm ? -0.03 : 0)
            .overlay {
                if paperTone == .warm {
                    Rectangle()
                        .fill(Color(red: 0.96, green: 0.89, blue: 0.74))
                        .blendMode(.multiply)
                        .opacity(0.22)
                        .allowsHitTesting(false)
                }
            }
            .clipShape(.rect(cornerRadius: 3))
    }
}

extension ReaderBackdrop {
    var color: Color {
        switch self {
        case .black: Color(red: 0.039, green: 0.039, blue: 0.047)
        case .graphite: Color(red: 0.090, green: 0.090, blue: 0.102)
        }
    }
}
