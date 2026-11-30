import AppKit
import SwiftUI

/// Owns the model so files opened from Finder or dropped on the Dock icon reach it.
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor lazy var model = AppModel()

    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in model.add(urls: urls) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct NegativeLabApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("NegativeLab", id: "main") {
            ContentView()
                .environmentObject(delegate.model)
                .frame(minWidth: 1080, minHeight: 680)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Scans…") { delegate.model.openPanel() }
                    .keyboardShortcut("o")
            }
        }
    }
}
