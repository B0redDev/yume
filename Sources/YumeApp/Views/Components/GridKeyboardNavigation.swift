import SwiftUI

/// Arrow keys move the selection through an adaptive grid; Return activates the selected item.
struct GridKeyboardNavigation<ID: Hashable>: ViewModifier {
    let ids: [ID]
    let selectedID: ID?
    let minimumItemWidth: CGFloat
    let spacing: CGFloat
    let horizontalPadding: CGFloat
    let onSelect: (ID) -> Void
    let onActivate: (ID) -> Void

    @FocusState private var isFocused: Bool
    /// A reference, not a value: the width changes every frame while the inspector resizes the grid,
    /// and only a key press reads it, so writing it must not re-render the view.
    @State private var layout = GridLayoutBox()

    private var columnCount: Int {
        max(1, Int((layout.width - horizontalPadding * 2 + spacing) / (minimumItemWidth + spacing)))
    }

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .background {
                    GeometryReader { geometry in
                        Color.clear
                            .onAppear { layout.width = geometry.size.width }
                            .onChange(of: geometry.size.width) { _, newWidth in layout.width = newWidth }
                    }
                }
                .focusable()
                .focused($isFocused)
                .focusEffectDisabled()
                .onMoveCommand { direction in
                    move(direction, proxy: proxy)
                }
                .onKeyPress(.return) {
                    guard let selectedID else { return .ignored }
                    onActivate(selectedID)
                    return .handled
                }
                .onChange(of: selectedID) { _, newValue in
                    if newValue != nil { isFocused = true }
                }
        }
    }

    /// Keyboard-driven, so it scrolls instantly: animating an action repeated this often makes it feel slow.
    private func move(_ direction: MoveCommandDirection, proxy: ScrollViewProxy) {
        guard let current = selectedID.flatMap({ ids.firstIndex(of: $0) }) else {
            if let first = ids.first { onSelect(first) }
            return
        }
        let next: Int
        switch direction {
        case .left: next = current - 1
        case .right: next = current + 1
        case .up: next = current - columnCount
        case .down: next = current + columnCount
        @unknown default: return
        }
        guard ids.indices.contains(next) else { return }
        onSelect(ids[next])
        proxy.scrollTo(ids[next])
    }
}

private final class GridLayoutBox {
    var width: CGFloat = 0
}

extension View {
    func gridKeyboardNavigation<ID: Hashable>(
        ids: [ID],
        selectedID: ID?,
        minimumItemWidth: CGFloat,
        spacing: CGFloat,
        horizontalPadding: CGFloat,
        onSelect: @escaping (ID) -> Void,
        onActivate: @escaping (ID) -> Void
    ) -> some View {
        modifier(GridKeyboardNavigation(
            ids: ids,
            selectedID: selectedID,
            minimumItemWidth: minimumItemWidth,
            spacing: spacing,
            horizontalPadding: horizontalPadding,
            onSelect: onSelect,
            onActivate: onActivate
        ))
    }
}
