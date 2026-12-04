import Combine
import Sparkle
import SwiftUI
import YumeCore

extension Bundle {
    var hasUpdateFeed: Bool {
        object(forInfoDictionaryKey: "SUFeedURL") != nil
    }
}

final class CheckForUpdatesViewModel: ObservableObject {
    @Published var canCheckForUpdates = false

    init(updater: SPUUpdater) {
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheckForUpdates)
    }
}

struct CheckForUpdatesView: View {
    @StateObject private var model: CheckForUpdatesViewModel
    private let updater: SPUUpdater

    init(updater: SPUUpdater) {
        self.updater = updater
        _model = StateObject(wrappedValue: CheckForUpdatesViewModel(updater: updater))
    }

    var body: some View {
        Button(L10n.text("Check for Updates…")) {
            updater.checkForUpdates()
        }
        .disabled(!model.canCheckForUpdates)
    }
}
