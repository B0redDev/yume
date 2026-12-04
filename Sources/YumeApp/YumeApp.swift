import AppKit
import Sparkle
import SwiftUI
import YumeCore

final class YumeAppDelegate: NSObject, NSApplicationDelegate {
    let updaterController = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        // Only apply a static icns fallback when launched outside an .app bundle (e.g. `swift run`),
        // so Yume.app lets macOS render the adaptive Liquid Glass icon from Assets.car.
        if Bundle.main.bundleURL.pathExtension != "app",
           let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let iconImage = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = iconImage
        }
        // `swift run` has no Info.plist, so there is no feed to check.
        if Bundle.main.hasUpdateFeed {
            updaterController.startUpdater()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct YumeApp: App {
    @NSApplicationDelegateAdaptor(YumeAppDelegate.self) private var appDelegate
    @State private var store = YumeStore()

    var body: some Scene {
        WindowGroup("Yume") {
            MainSplitView(store: store)
                .frame(minWidth: 980, minHeight: 620)
                .task {
                    await store.startup()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    store.readingProgress.flushSync()
                    store.library.flushSync()
                    store.downloadManager.flushSync()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    Task { await store.downloadManager.refreshAvailability() }
                }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
                    Task { await store.downloadManager.refreshAvailability() }
                }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
                    Task { await store.downloadManager.refreshAvailability() }
                }
        }
        .defaultSize(width: 1280, height: 780)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesView(updater: appDelegate.updaterController.updater)
            }

            CommandGroup(after: .newItem) {
                Button(L10n.text("Sync catalogs")) {
                    Task { await store.syncRepositories() }
                }
                .keyboardShortcut("r", modifiers: .command)

                Button(L10n.text("Open downloads folder")) {
                    try? FileManager.default.createDirectory(
                        at: store.downloadManager.destinationURL,
                        withIntermediateDirectories: true
                    )
                    NSWorkspace.shared.open(store.downloadManager.destinationURL)
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            }

            CommandGroup(after: .pasteboard) {
                Divider()
                Button(L10n.text("Find…")) {
                    NSApp.keyWindow?.toolbar?.items
                        .lazy
                        .compactMap { $0 as? NSSearchToolbarItem }
                        .first?
                        .beginSearchInteraction()
                }
                .keyboardShortcut("f", modifiers: .command)
            }
        }

        Settings {
            SettingsView(
                readingProgress: store.readingProgress,
                downloads: store.downloadManager,
                updater: appDelegate.updaterController.updater
            )
        }
    }
}
