import SwiftUI

/// Neutral grays (no color tint, so they do not skew color judgment) and a film-amber accent.
enum Theme {
    static let canvas = Color(white: 0.10)
    static let panel = Color(white: 0.14)
    static let card = Color(white: 0.18)
    static let cardHover = Color(white: 0.22)
    static let hairline = Color.white.opacity(0.08)
    static let accent = Color(red: 1.0, green: 0.60, blue: 0.18)
    /// Tint for ordinary buttons, so the accent is kept for the primary action and live values.
    static let neutralTint = Color(white: 0.86)
}

/// Small all-caps heading used for groups of controls.
struct SectionLabel: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.caption2.weight(.semibold))
            .kerning(0.8)
            .foregroundStyle(.secondary)
    }
}

/// A titled, rounded group of controls.
struct Panel<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: title)
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 8))
    }
}

/// A caption above a control.
struct Field<Content: View>: View {
    let label: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            content
        }
    }
}

/// Full-width dropdown that matches the panels (system pop-up buttons size to their content).
struct MenuField<Value: Hashable>: View {
    let options: [(value: Value, label: String)]
    @Binding var selection: Value
    /// Draw a divider after the first option (used for a "Batch setting" entry).
    var separatesFirst = false

    private var currentLabel: String {
        options.first { $0.value == selection }?.label ?? ""
    }

    var body: some View {
        Menu {
            ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                Button {
                    selection = option.value
                } label: {
                    if option.value == selection {
                        Label(option.label, systemImage: "checkmark")
                    } else {
                        Text(option.label)
                    }
                }
                if separatesFirst && index == 0 { Divider() }
            }
        } label: {
            HStack(spacing: 6) {
                Text(currentLabel)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .frame(maxWidth: .infinity)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.hairline, lineWidth: 1) }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }
}
