import Foundation

/// A named rendering look approximating a film stock. Hand-tuned, not a measured profile.
public struct FilmPreset: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var film: FilmType
    public var look: Look
}

public enum FilmPresets {
    public static let neutralID = "neutral"

    /// Preset definitions as data: edit values here to tune or add a stock.
    /// Omitted look fields keep their neutral defaults.
    static let json = """
    [
      {"id": "portra160", "name": "Portra 160", "film": "colorNegative",
       "look": {"contrast": 0.92, "saturation": 0.92, "fade": 0.01, "shadowTint": [0.0, 0.004, 0.008], "highlightTint": [0.012, 0.004, -0.010]}},
      {"id": "portra400", "name": "Portra 400", "film": "colorNegative",
       "look": {"contrast": 0.96, "saturation": 0.96, "fade": 0.01, "shadowTint": [0.0, 0.004, 0.006], "highlightTint": [0.014, 0.005, -0.012]}},
      {"id": "ektar100", "name": "Ektar 100", "film": "colorNegative",
       "look": {"contrast": 1.12, "saturation": 1.22, "shadowTint": [-0.004, 0.0, 0.010], "highlightTint": [0.006, 0.0, -0.004]}},
      {"id": "gold200", "name": "Gold 200", "film": "colorNegative",
       "look": {"contrast": 1.04, "saturation": 1.08, "shadowTint": [0.004, 0.002, -0.004], "highlightTint": [0.022, 0.010, -0.018]}},
      {"id": "ultramax400", "name": "Ultramax 400", "film": "colorNegative",
       "look": {"contrast": 1.08, "saturation": 1.14, "shadowTint": [0.0, 0.0, 0.006], "highlightTint": [0.016, 0.006, -0.012]}},
      {"id": "fuji400h", "name": "Fuji 400H", "film": "colorNegative",
       "look": {"contrast": 0.92, "saturation": 0.90, "fade": 0.015, "shadowTint": [-0.004, 0.008, 0.006], "highlightTint": [-0.004, 0.006, 0.004]}},
      {"id": "superia400", "name": "Superia 400", "film": "colorNegative",
       "look": {"contrast": 1.06, "saturation": 1.08, "shadowTint": [-0.004, 0.010, 0.002], "highlightTint": [0.002, 0.006, -0.004]}},
      {"id": "cinestill800t", "name": "CineStill 800T", "film": "colorNegative",
       "look": {"contrast": 1.00, "saturation": 1.02, "fade": 0.01, "shadowTint": [-0.008, 0.004, 0.016], "highlightTint": [0.010, 0.0, 0.004]}},

      {"id": "trix400", "name": "Tri-X 400", "film": "bwNegative", "look": {"contrast": 1.14}},
      {"id": "hp5", "name": "HP5 Plus", "film": "bwNegative", "look": {"contrast": 0.98, "fade": 0.01}},
      {"id": "tmax100", "name": "T-Max 100", "film": "bwNegative", "look": {"contrast": 1.06}},
      {"id": "delta3200", "name": "Delta 3200", "film": "bwNegative", "look": {"contrast": 0.90, "fade": 0.03}},

      {"id": "velvia50", "name": "Velvia 50", "film": "slide",
       "look": {"contrast": 1.12, "saturation": 1.25, "shadowTint": [-0.004, 0.0, 0.008], "highlightTint": [0.004, 0.0, -0.004]}},
      {"id": "provia100f", "name": "Provia 100F", "film": "slide",
       "look": {"contrast": 1.02, "saturation": 1.05, "shadowTint": [0.0, 0.0, 0.004]}},
      {"id": "ektachrome100", "name": "Ektachrome E100", "film": "slide",
       "look": {"contrast": 1.00, "saturation": 1.02, "shadowTint": [0.0, 0.002, 0.008], "highlightTint": [-0.004, 0.0, 0.006]}}
    ]
    """

    /// Every stock preset. Empty if the embedded definitions fail to decode (caught by tests).
    public static let all: [FilmPreset] = (try? JSONDecoder().decode([FilmPreset].self, from: Data(json.utf8))) ?? []

    /// Presets offered for a film type; "Neutral" is always first.
    public static func presets(for film: FilmType) -> [FilmPreset] {
        [FilmPreset(id: neutralID, name: "Neutral", film: film, look: .neutral)] + all.filter { $0.film == film }
    }

    /// The look for a preset id; unknown ids and ids for another film type are neutral.
    public static func look(id: String?, film: FilmType) -> Look {
        all.first { $0.id == id && $0.film == film }?.look ?? .neutral
    }
}
