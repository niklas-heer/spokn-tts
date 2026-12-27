import Foundation

/// Text as Supertonic can read it. Only the voice sees this text: the screen, the marks and the word timer
/// keep the original spelling.
nonisolated enum SupertonicText {
    static func prepared(_ text: String, language: String) -> String {
        plain(text)
    }

    /// Characters the model has no token for, and what to write instead. It would stumble over each of them.
    static let replacements: [Unicode.Scalar: String] = [
        "„": "\"", "“": "\"", "”": "\"", "‟": "\"", "«": "\"", "»": "\"", "″": "\"",
        "‚": "\"", "‹": "\"", "›": "\"", "‘": "'", "’": "'", "‛": "'", "′": "'", "ʼ": "'", "´": "'", "`": "'",
        "‐": "-", "‑": "-", "‒": "-", "–": "-", "—": "-", "―": "-", "−": "-",
        "ẞ": "ß", "\u{2028}": " ", "\u{2029}": " ", "\u{AD}": "", "\u{200B}": "", "\u{200C}": "", "\u{200D}": "", "\u{2060}": "", "\u{FEFF}": ""
    ]
    static func plain(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0.value > 0x7F || $0 == "`" }) else { return text }
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            // FluidAudio swallows the space in front of an apostrophe, so a quote may not open with one.
            if scalar == "‘", result.last.map({ !$0.properties.isAlphabetic }) ?? true { result.append("\""); continue }
            if let other = replacements[scalar] { result.append(contentsOf: other.unicodeScalars) } else { result.append(scalar) }
        }
        return String(result)
    }
}
