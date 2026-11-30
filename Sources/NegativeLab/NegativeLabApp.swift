import SwiftUI

@main
struct NegativeLabApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("NegativeLab") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 960, minHeight: 620)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Scans…") { model.openPanel() }
                    .keyboardShortcut("o")
            }
        }
    }
}
