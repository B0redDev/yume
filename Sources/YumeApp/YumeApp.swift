import AppKit
import SwiftUI
import YumeCore

final class YumeAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let iconImage = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = iconImage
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
        }
        .defaultSize(width: 1280, height: 780)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Sincronizza repository") {
                    Task { await store.syncRepositories() }
                }
                .keyboardShortcut("r", modifiers: .command)

                Button("Apri cartella download") {
                    try? FileManager.default.createDirectory(
                        at: store.downloadManager.destinationURL,
                        withIntermediateDirectories: true
                    )
                    NSWorkspace.shared.open(store.downloadManager.destinationURL)
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            }
        }
    }
}
