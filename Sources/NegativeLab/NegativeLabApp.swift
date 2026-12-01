import AppKit
import NegativeLabCore
import SwiftUI

/// Owns the model so files opened from Finder or dropped on the Dock icon reach it.
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor lazy var model = AppModel()

    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in model.add(urls: urls) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// Undo / redo and per-frame actions in the menu bar.
struct EditCommands: Commands {
    @ObservedObject var model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { model.undo() }
                .keyboardShortcut("z")
                .disabled(!model.canUndo)
            Button("Redo") { model.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!model.canRedo)
        }
        CommandMenu("Frame") {
            let id = model.selection
            Button("Rotate Left") {
                if let id { model.update(id) { $0.geometry.quarterTurns = ($0.geometry.quarterTurns + 3) % 4 } }
            }
            .keyboardShortcut("[")
            Button("Rotate Right") {
                if let id { model.update(id) { $0.geometry.quarterTurns = ($0.geometry.quarterTurns + 1) % 4 } }
            }
            .keyboardShortcut("]")
            Divider()
            Button("Reset Tone & Color") {
                if let id { model.update(id) { $0.adjustments = Adjustments() } }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("Apply Tone, Look & Dust to All") {
                if let id { model.applyAdjustmentsToAll(from: id) }
            }
            Divider()
            Button("Reject or Restore Frame") {
                if let id { model.toggleRejected(id) }
            }
            .keyboardShortcut(.delete)
        }
    }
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
            EditCommands(model: delegate.model)
        }
    }
}
