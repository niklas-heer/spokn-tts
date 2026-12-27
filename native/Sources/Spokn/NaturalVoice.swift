import FluidAudio
import Foundation

/// A synthesized voice that runs on this Mac.
nonisolated struct NaturalVoice: Sendable, Equatable {
    enum Engine: String, Sendable { case pocket, supertonic }
    let engine: Engine
    let name: String
    let key: String
    let language: String
    /// How the voice sounds, in a word or two.
    let character: String
    var identifier: String { "\(engine.rawValue).\(language).\(key)" }
    /// Megabytes to download before the first word, with and without the shared word timing.
    func downloadSize(timingInstalled: Bool) -> Int {
        let voice = engine == .supertonic ? 210 : language == "fr" ? 720 : 450
        return voice + (timingInstalled ? 0 : 470)
    }

    /// Best voice first: the first one is what Automatic uses.
    static func voices(for language: String) -> [NaturalVoice] {
        let pocket = (pocketVoices[language] ?? []).map { NaturalVoice(engine: .pocket, name: $0.0, key: $0.1, language: language, character: $0.2) }
        let supertonic = supertonicLanguages.contains(language) ? supertonicVoices.map {
            NaturalVoice(engine: .supertonic, name: $0.0, key: $0.1, language: language, character: $0.2)
        } : []
        return language == "en" ? pocket + supertonic : supertonic + pocket
    }
    /// Only voices whose recordings allow commercial use. Kyutai also publishes some that do not.
    private static let pocketVoices: [String: [(String, String, String)]] = [
        "en": [("Alba", "alba", "Warm and lively"), ("Jane", "jane", "Woman’s voice"), ("Michael", "michael", "Man’s voice")],
        "de": [("Jürgen", "juergen", "Calm")],
        "fr": [("Estelle", "estelle", "Clear")],
        "es": [("Lola", "lola", "Clear")],
        "it": [("Giovanni", "giovanni", "Clear")],
        "pt": [("Rafael", "rafael", "Clear")]
    ]
    /// Supertone publishes these as F1 to M5 with a description. The names are Spokn's.
    private static let supertonicVoices = [
        ("Nora", "F3", "Clear, like a newsreader"), ("Lina", "F5", "Soft and calm"), ("Ada", "F1", "Steady, a little low"),
        ("Emil", "M4", "Soft and friendly"), ("Theo", "M5", "Warm storyteller"), ("Jonas", "M3", "Confident")
    ]
    /// The languages both Supertonic and the word timer know.
    private static let supertonicLanguages: Set<String> = [
        "bg", "cs", "da", "de", "el", "en", "es", "et", "fi", "fr", "hr", "hu", "it", "lt", "lv", "nl", "pl", "pt", "ro", "ru", "sk", "sl", "sv", "uk"
    ]
    var pack: PocketTtsLanguage {
        switch language {
        case "de": .german
        case "fr": .french24L
        case "es": .spanish
        case "it": .italian
        case "pt": .portuguese
        default: .english
        }
    }
}

/// How far a voice has come before it can speak.
nonisolated struct SpeechPreparation: Sendable, Equatable {
    enum Stage: Sendable { case voice, timing, loading }
    var stage: Stage
    var fraction: Double?
    func title(for voice: NaturalVoice) -> String {
        switch stage {
        case .voice: "Downloading \(voice.name)"
        case .timing: "Downloading word timing"
        case .loading: "Preparing \(voice.name)"
        }
    }
}
