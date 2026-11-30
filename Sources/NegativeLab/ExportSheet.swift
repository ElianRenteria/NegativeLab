import AppKit
import NegativeLabCore
import SwiftUI

struct ExportSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var format: ExportFormat = .tiff16
    @State private var quality = 0.95

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Export \(model.frames.count) \(model.frames.count == 1 ? "image" : "images")")
                .font(.title3.weight(.semibold))
            Picker("Format", selection: $format) {
                ForEach(ExportFormat.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.radioGroup)
            if format == .jpeg {
                HStack {
                    Text("Quality")
                    Slider(value: $quality, in: 0.6...1)
                    Text(quality, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
            }
            Text("Full resolution. Existing files are never overwritten.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Choose Folder & Export") { chooseFolder() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 420)
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        let options = ExportOptions(format: format, jpegQuality: quality)
        dismiss()
        Task { await model.exportAll(to: directory, options: options) }
    }
}
