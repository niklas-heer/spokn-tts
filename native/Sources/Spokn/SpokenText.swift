import Foundation
import NaturalLanguage

/// What a voice says for a piece of displayed text, and which displayed characters each spoken word belongs to.
///
/// Neural voices drop or garble symbols, versions and units. This writes them out for the voice alone;
/// the text on screen never changes. Where a reading is a guess, the text stays as it is.
nonisolated struct SpokenText: Sendable, Equatable {
    struct Word: Sendable, Equatable {
        /// UTF-16 range in `text`. Spelled letters ("A P I") are one word, because a recognizer hears "API".
        let spoken: NSRange
        /// UTF-16 range in the source string. Several spoken words may share one source range.
        let source: NSRange
    }
    let text: String
    let words: [Word]
    init(_ source: String, language: String) {
        var writer = SpeechWriter(source, SpeechVocabulary.of(language))
        writer.run()
        words = writer.words
        // Punctuation without a word would make the voice invent something.
        text = writer.words.isEmpty ? "" : String(String.UnicodeScalarView(writer.out))
    }

    /// The text exactly as written, to compare it with the one above.
    init(verbatim text: String) { self.text = text; words = [] }

    /// The words of a displayed text, cut where the voice cuts them: "⌘⇧S" and "$5.50" are one place each.
    ///
    /// `tokens` are the words a tokenizer finds. They stay in ordinary prose. Only around symbols, digits and
    /// abbreviations does the voice's own reading count, so a long article costs no more than its numbers.
    static func words(in source: String, language: String, tokens: [NSRange]) -> [NSRange] {
        let vocabulary = SpeechVocabulary.of(language)
        let text = source as NSString
        var result: [NSRange] = [], next = 0
        for window in SpeechWindows.find(in: Array(source.utf16), vocabulary) {
            while next < tokens.count, NSMaxRange(tokens[next]) <= window.lowerBound { result.append(tokens[next]); next += 1 }
            while next < tokens.count, tokens[next].location < window.upperBound { next += 1 }
            let spoken = SpokenText(text.substring(with: NSRange(window)), language: language)
            for word in spoken.words {
                let place = NSRange(location: window.lowerBound + word.source.location, length: word.source.length)
                if let last = result.last, place.location < NSMaxRange(last) { continue }
                result.append(place)
            }
        }
        return result + tokens[next...]
    }

    /// The text for an engine that cuts long sentences itself. A no-break space holds words together
    /// that stand for one place on screen: "one point five", "Command Shift S".
    var phrased: String {
        var units = Array(text.utf16)
        for (word, next) in zip(words, words.dropFirst()) where word.source == next.source {
            let gap = NSMaxRange(word.spoken)
            if next.spoken.location == gap + 1, units[gap] == 32 { units[gap] = 0xA0 }
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// Joins sentences a tokenizer cut inside something the voice reads as one: "Am 27. | Dezember", "z. | B. Milch".
    static func sentences(in source: String, language: String, tokens: [NSRange]) -> [NSRange] {
        let text = source as NSString
        return tokens.reduce(into: []) { result, sentence in
            if let last = result.last, isSuspicious(text, before: sentence.location), isInsideExpression(text, at: sentence.location, language: language) {
                result[result.count - 1] = NSUnionRange(last, sentence)
            } else { result.append(sentence) }
        }
    }
    /// Only a period or a hyphen at the end of a line can fool the tokenizer.
    private static func isSuspicious(_ text: NSString, before border: Int) -> Bool {
        var end = border
        while end > 0, SpeechWindows.isSpace(text.character(at: end - 1)) { end -= 1 }
        return end > 0 && [46, 45, 0x2010, 0xAD].contains(text.character(at: end - 1))
    }
    /// Whether the voice would say something else if the text were cut here.
    static func isInsideExpression(_ text: NSString, at border: Int, language: String) -> Bool {
        guard border > 0, border < text.length else { return false }
        let reach = SpeechWindows.reach
        var start = max(0, border - reach), end = min(text.length, border + reach)
        // Up to the next space, but text without any may not make every border look at all of it.
        let first = max(0, start - 4 * reach), last = min(text.length, end + 4 * reach)
        while start > first, !SpeechWindows.isSpace(text.character(at: start - 1)) { start -= 1 }
        while end < last, !SpeechWindows.isSpace(text.character(at: end)) { end += 1 }
        let before = text.substring(with: NSRange(location: start, length: border - start)), after = text.substring(with: NSRange(location: border, length: end - border))
        func spoken(_ part: String) -> (words: [String], text: String) {
            let spoken = SpokenText(part, language: language)
            return (spoken.words.map { (spoken.text as NSString).substring(with: $0.spoken) }, spoken.text)
        }
        if isCutWord(text, at: border) { return true }
        let left = spoken(before)
        guard !left.words.isEmpty else { return false }
        if spoken(before + after).words != left.words + spoken(after).words { return true }
        // "ca. | 30 Euro": the voice knows that this period ends no sentence.
        let written = before.trimmingCharacters(in: .whitespacesAndNewlines)
        guard written.hasSuffix(".") else { return false }
        if let end = left.text.last, end.isLetter || end.isNumber { return true }
        return SpeechVocabulary.of(language).isName(written, before: after, isShortLine: endsShortLine(text, before: border))
    }
    /// "Nord-⏎Süd-Strecke", "Vor-⏎und Nachteile"
    private static func isCutWord(_ text: NSString, at border: Int) -> Bool {
        var end = border, breaks = 0
        while end > 0, SpeechWindows.isSpace(text.character(at: end - 1)) {
            end -= 1
            if SpeechWindows.isNewline(text.character(at: end)), !(text.character(at: end) == 13 && text.character(at: end + 1) == 10) { breaks += 1 }
        }
        func isLetter(_ index: Int) -> Bool { index >= 0 && Unicode.Scalar(text.character(at: index)).map { Kind.of($0).isLetter } == true }
        return breaks == 1 && end > 1 && [45, 0x2010, 0xAD].contains(text.character(at: end - 1)) && isLetter(end - 2) && isLetter(border)
    }
    /// "Vitamin C.⏎Vitamin D": a line that wasn't wrapped ends its sentence.
    private static func endsShortLine(_ text: NSString, before border: Int) -> Bool {
        var end = border, breaks = false
        while end > 0, SpeechWindows.isSpace(text.character(at: end - 1)) { end -= 1; if SpeechWindows.isNewline(text.character(at: end)) { breaks = true } }
        guard breaks else { return false }
        var start = end
        while start > 0, end - start < 50, !SpeechWindows.isNewline(text.character(at: start - 1)) { start -= 1 }
        return end - start < 50
    }
    /// The names of the months. The day in front of one belongs to it.
    static let months: Set<String> = Set(["en", "de", "fr", "es", "it", "pt"].flatMap { SpeechVocabulary.of($0).months })
    /// Whether a word often begins a sentence, in English or German.
    static func startsSentence(_ word: String) -> Bool { SpeechVocabulary.isStarter(word) }
}

/// Finds the parts of a text where the voice may say something else than what is written.
nonisolated private enum SpeechWindows {
    /// Every rule of the writer looks less far than this. Longer things, such as addresses, have no spaces.
    static let reach = 48

    static func find(in units: [UInt16], _ vocabulary: SpeechVocabulary) -> [Range<Int>] {
        var windows: [Range<Int>] = [], covered = 0
        // Letters since the last other character, for "usw." and "z. B."
        var run = 0
        for index in units.indices {
            let unit = units[index]
            let isLetter = (97...122).contains(unit | 0x20) || (0xC0...0x24F).contains(unit) || (0x370...0x52F).contains(unit)
            defer { run = isLetter ? run + 1 : 0 }
            guard index >= covered, isTrigger(index, units, run: run, vocabulary) else { continue }
            var start = max(windows.last?.upperBound ?? 0, index - reach), end = min(units.count, index + reach)
            while start > windows.last?.upperBound ?? 0, !isSpace(units[start - 1]) { start -= 1 }
            while end < units.count, !isSpace(units[end]) { end += 1 }
            // Triggers up to here are far enough from the end of this window.
            covered = end == units.count ? end : max(index + 1, end - reach)
            if let last = windows.last, start <= last.upperBound + reach { windows[windows.count - 1] = last.lowerBound..<end } else { windows.append(start..<end) }
        }
        return windows
    }
    static func isSpace(_ unit: UInt16) -> Bool { unit == 32 || unit == 9 || unit == 0xA0 || unit == 0x202F || (0x2000...0x200A).contains(unit) || isNewline(unit) }
    static func isNewline(_ unit: UInt16) -> Bool { (10...13).contains(unit) || unit == 0x85 || unit == 0x2028 || unit == 0x2029 }
    private static let ascii: [Bool] = {
        var table = Array(repeating: false, count: 128)
        for unit in "0123456789$%&@#/+=<>~^".utf16 { table[Int(unit)] = true }
        return table
    }()
    private static func isTrigger(_ index: Int, _ units: [UInt16], run: Int, _ vocabulary: SpeechVocabulary) -> Bool {
        let unit = units[index]
        if run > 0, unit == 45 || unit == 0x2010 {
            // A word cut at the end of a line.
            var next = index + 1
            while next < units.count, isSpace(units[next]), !isNewline(units[next]) { next += 1 }
            if next < units.count, isNewline(units[next]) { return true }
        }
        // The voice writes nothing out in the other languages, but it joins what a line break or a soft hyphen cut.
        guard vocabulary.expands else { return run > 0 && unit == 0xAD }
        func isUpper(_ index: Int) -> Bool { index < units.count && (65...90).contains(units[index]) }
        if unit < 128 {
            if ascii[Int(unit)] { return true }
            // "Cmd-P" and "fooBar"
            if unit == 45 || (97...122).contains(unit) { return isUpper(index + 1) }
            guard unit == 46 else { return false }
            if index + 1 < units.count, (97...122).contains(units[index + 1] | 0x20) { return true }
            return run > 0 && run <= 6 && vocabulary.abbreviationEnds.contains(String(decoding: units[index - run..<index], as: UTF16.self))
        }
        // Soft hyphens and characters without a width split a word for the tokenizer, not for the voice.
        if unit == 0xAD || (0x200B...0x200D).contains(unit) || unit == 0x2060 || unit == 0xFEFF { return true }
        // Letters, quotes, dashes and bullets are said as written, or not at all.
        if (0xC0...0x24F).contains(unit), unit != 0xD7, unit != 0xF7 { return false }
        if (0x2010...0x2027).contains(unit) || (0xD800...0xDFFF).contains(unit) || unit == 0xA0 { return false }
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return scalar == "§" || scalar == "‰" || Kind.of(scalar) == .symbol
    }
}

// MARK: - Characters

nonisolated private enum Kind: UInt8 {
    case space, newline, invisible, upper, lower, letter, mark, digit, punctuation, symbol

    private static let latin: [Kind] = (0..<0x250).map { lookup(Unicode.Scalar($0)!) }
    static func of(_ scalar: Unicode.Scalar) -> Kind {
        scalar.value < 0x250 ? latin[Int(scalar.value)] : lookup(scalar)
    }
    private static func lookup(_ scalar: Unicode.Scalar) -> Kind {
        switch scalar {
        case "\n", "\r", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}": return .newline
        case "\t": return .space
        case "0"..."9": return .digit
        // Variation selectors and the keycap ring count as marks, but belong to emoji.
        case "\u{FE00}"..."\u{FE0F}", "\u{20E3}": return .invisible
        case "²", "³", "¹", "¼", "½", "¾", "\u{2150}"..."\u{215E}", "\u{2070}"..."\u{2089}", "ℹ": return .symbol
        default: break
        }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .titlecaseLetter: return .upper
        case .lowercaseLetter: return .lower
        case .otherLetter, .modifierLetter, .letterNumber, .decimalNumber, .otherNumber: return .letter
        case .nonspacingMark, .spacingMark, .enclosingMark: return .mark
        case .spaceSeparator: return .space
        case .lineSeparator, .paragraphSeparator: return .newline
        case .control, .format, .surrogate, .privateUse, .unassigned: return .invisible
        case .connectorPunctuation, .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol: return .symbol
        default: return .punctuation
        }
    }
    var isLetter: Bool { self == .lower || self == .upper || self == .letter }
    var isWord: Bool { isLetter || self == .digit || self == .mark }
}

// MARK: - Numbers in words

nonisolated private enum NumberWords {
    private static let english = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    private static let englishTens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
    private static let german = ["null", "eins", "zwei", "drei", "vier", "fünf", "sechs", "sieben", "acht", "neun", "zehn", "elf", "zwölf", "dreizehn", "vierzehn", "fünfzehn", "sechzehn", "siebzehn", "achtzehn", "neunzehn"]
    private static let germanTens = ["", "", "zwanzig", "dreißig", "vierzig", "fünfzig", "sechzig", "siebzig", "achtzig", "neunzig"]

    static func english(_ n: Int) -> String {
        switch n {
        case ..<20: return english[max(0, n)]
        case ..<100: return englishTens[n / 10] + (n % 10 == 0 ? "" : "-" + english[n % 10])
        case ..<1_000: return english[n / 100] + " hundred" + (n % 100 == 0 ? "" : " " + english(n % 100))
        default:
            let (size, name) = n < 1_000_000 ? (1_000, "thousand") : n < 1_000_000_000 ? (1_000_000, "million") : (1_000_000_000, "billion")
            return english(n / size) + " " + name + (n % size == 0 ? "" : " " + english(n % size))
        }
    }
    /// "hundertfünfzig" and "tausendacht" are clearer in the small German voice than "einhundertfünfzig".
    static func german(standalone n: Int) -> String {
        let words = german(n)
        return (100..<200).contains(n) || (1_000..<2_000).contains(n) ? String(words.dropFirst(3)) : words
    }
    /// German joins everything below a million into one word. `final` is false inside a longer word: "ein" instead of "eins".
    static func german(_ n: Int, final: Bool = true) -> String {
        switch n {
        case 1: return final ? "eins" : "ein"
        case ..<20: return german[max(0, n)]
        case ..<100: return (n % 10 == 0 ? "" : german(n % 10, final: false) + "und") + germanTens[n / 10]
        case ..<1_000: return german(n / 100, final: false) + "hundert" + (n % 100 == 0 ? "" : german(n % 100, final: final))
        case ..<1_000_000: return german(n / 1_000, final: false) + "tausend" + (n % 1_000 == 0 ? "" : german(n % 1_000, final: final))
        default:
            let (size, one, many) = n < 1_000_000_000 ? (1_000_000, "Million", "Millionen") : (1_000_000_000, "Milliarde", "Milliarden")
            let head = n / size == 1 ? "eine " + one : german(n / size) + " " + many
            return head + (n % size == 0 ? "" : " " + german(n % size))
        }
    }
    static func englishOrdinal(_ n: Int) -> String {
        let special = [1: "first", 2: "second", 3: "third", 5: "fifth", 8: "eighth", 9: "ninth", 12: "twelfth"]
        let last = n % 100 < 20 ? n % 100 : n % 10
        let words = english(n)
        guard last > 0, let ending = special[last] else {
            return words.hasSuffix("y") ? words.dropLast() + "ieth" : words + "th"
        }
        return words.dropLast(english[last].count) + ending
    }
    /// The stem; the caller adds the case ending.
    static func germanOrdinal(_ n: Int) -> String {
        let last = n % 100
        switch last {
        case 1, 3, 7, 8:
            let head = n < 100 ? "" : german(n - last, final: false)
            return head + [1: "erst", 3: "dritt", 7: "siebt", 8: "acht"][last]!
        case 1..<20: return german(n, final: false) + "t"
        default: return german(n, final: false) + "st"
        }
    }
    static func englishDecade(_ year: Int) -> String {
        func plural(_ word: String) -> String { word.hasSuffix("y") ? word.dropLast() + "ies" : word + "s" }
        if year < 100 { return plural(english(year)) }
        if year % 1_000 == 0 { return plural(english(year)) }
        return english(year / 100) + " " + (year % 100 == 0 ? "hundreds" : plural(english(year % 100)))
    }
    // Number formatters are thread safe but slow to create.
    private static let formatters: [String: NumberFormatter] = Dictionary(uniqueKeysWithValues: ["fr", "es", "it", "pt"].map {
        let formatter = NumberFormatter(); formatter.locale = Locale(identifier: $0); formatter.numberStyle = .spellOut
        return ($0, formatter)
    })
    static func romance(_ n: Int, _ language: String) -> String? {
        formatters[language]?.string(from: n as NSNumber)?.replacingOccurrences(of: "\u{AD}", with: "")
    }
}

// MARK: - Vocabulary

nonisolated private struct SpeechVocabulary: Sendable {
    struct Unit: Sendable {
        let one: String, many: String
        /// German: "eine Minute", but "ein Gigabyte".
        var feminine = false
    }
    struct Money: Sendable { let one: String, many: String, cent: String, cents: String }
    struct Abbreviation: Sendable {
        /// A space stands for an optional space.
        let written: [Unicode.Scalar]
        let spoken: String
        /// "No." and "S." mean something else without a number behind them.
        let beforeNumber: Bool
        /// Often the last word of a sentence, so its period may also end the sentence.
        let ends: Bool
    }
    var code = ""
    var expands = true
    /// In listening tests the English voice said "L L M" right every time and "LLM" not always.
    /// The German voice was the other way round: "API" was fine, "A P I" became "Abre". The others are untested and stay as written.
    var spells = false
    /// Thousands separator. The other one of "." and "," marks decimals.
    var group: Unicode.Scalar = "."
    var comma = "", point = "", dot = "", at = "", to = "", times = "", time = "", by = "", per = "", percent = "", permille = ""
    var plus = "", minus = "", equals = "", and = "", or = "", number = "", section = "", sections = "", about = "", power = ""
    var less = "", more = "", atMost = "", atLeast = "", unequal = "", plusMinus = "", divided = "", squared = "", cubed = "", degrees = ""
    var months: [String] = []
    var monthNames: [String: Int] = [:]
    var units: [String: Unit] = [:]
    var money: [String: Money] = [:]
    var magnitudes: [String: String] = [:]
    var abbreviations: [Unicode.Scalar: [Abbreviation]] = [:] {
        didSet {
            abbreviationEnds = Set(abbreviations.values.joined().compactMap {
                String(String.UnicodeScalarView($0.written)).split { $0 == "." || $0 == " " }.last.map(String.init)
            })
        }
    }
    /// The last word of every abbreviation, without its period.
    private(set) var abbreviationEnds: Set<String> = []
    var keys: [Unicode.Scalar: String] = [:]
    var keyNames: [String: String] = [:]
    var fractions: [String: String] = [:]
    var mixed: [String: String] = [:]

    /// "Johann S. | Bach", "J. | R. R. Tolkien", "Prof. | Dr. Meier". But "Plan B. | Dann weiter."
    /// A short line may well end with a letter: "Vitamin C.⏎Vitamin D". But not with a title or before another initial.
    func isName(_ before: String, before after: String, isShortLine: Bool = false) -> Bool {
        let word = before.dropLast().reversed().prefix { $0.isLetter }.reversed().map(String.init).joined()
        let next = after.drop { $0.isWhitespace }.prefix { $0.isLetter || $0 == "." }
        guard let first = next.first, first.isUppercase else { return false }
        let isStarter = starters?.contains(String(next.prefix { $0.isLetter }))
        if Self.titles.contains(word) { return isStarter != true && !(isShortLine && Self.ambiguousTitles.contains(word)) }
        guard word.count == 1, word.first?.isUppercase == true else { return false }
        if next.dropFirst().first == "." { return true }
        if isShortLine { return false }
        let kind = before.split(whereSeparator: \.isWhitespace).dropLast().last.map { $0.lowercased() }
        if let kind, Self.lettered.contains(kind) { return false }
        return isStarter == false
    }
    /// "Mo. bis Fr.⏎Samstag", "Main St.⏎Parking"
    private static let ambiguousTitles: Set<String> = ["Fr", "St"]
    private static let titles: Set<String> = ["Dr", "Prof", "Hr", "Fr", "St", "Mr", "Mrs", "Ms", "Dipl", "Ing", "Sr", "Sra", "Mme"]
    /// "Vitamin C." and "Blutgruppe A." end with a letter, not with a name.
    private static let lettered: Set<String> = Set("vitamin plan type typ group gruppe blutgruppe class klasse option part teil section abschnitt point punkt appendix anhang band team haus gate hepatitis firma firm company".split(separator: " ").map(String.init))
    /// Words that often begin a sentence. Everything else after "S." may be a name.
    private var starters: Set<String>? { code == "de" ? Self.germanStarters : code == "en" ? Self.englishStarters : nil }
    static let germanStarters: Set<String> = Set("Heute Gestern Morgen Leider Vielleicht Natürlich Trotzdem Außerdem Inzwischen Aber Alle Allerdings Als Am An Auch Auf Aus Bei Beim Bis Da Dabei Dadurch Daher Damit Danach Dann Das Dazu Dem Den Denn Der Des Deshalb Die Dies Diese Dieser Dieses Doch Dort Du Durch Ein Eine Einige Er Es Für Hier Ich Ihr Im In Ist Jede Jeder Jetzt Kein Keine Man Mit Nach Nicht Noch Nun Nur Ob Oder Ohne Seit Sie Sind So Sobald Sonst Um Und Unter Viele Vom Von Vor Während Was Weil Wenn Wer Wie Wir Wird Wo Zu Zudem Zum Zur Zwar".split(separator: " ").map(String.init))
    static func isStarter(_ word: String) -> Bool { germanStarters.contains(word) || englishStarters.contains(word) }
    private static let englishStarters: Set<String> = Set("Yesterday Tomorrow Please Perhaps Maybe Unfortunately Finally Meanwhile A After All Also An And Are As At Because Before But By Can Did Do Does For From He Her Here His How However I If In Is It Its Later Let Many Most My No Not Now On Once One Or Our She Since So Some That The Their Then There These They This Those To Today We What When Where While Who Why With You Your".split(separator: " ").map(String.init))

    static func of(_ language: String) -> SpeechVocabulary {
        switch language.prefix(while: { $0 != "-" && $0 != "_" }).lowercased() {
        case "en": english
        case "de": german
        case "fr": french
        case "es": spanish
        case "it": italian
        case "pt": portuguese
        case let code:
            // The word for "and" still matters, in "voor-⏎en nadelen".
            { var vocabulary = other; vocabulary.code = code; return vocabulary }()
        }
    }
    /// No voice speaks these here. Clean the text, but do not mix in foreign words.
    private static let other = SpeechVocabulary(expands: false)

    /// All-caps words in English text that are said letter by letter although they contain a vowel. Those without one are spelled anyway.
    static let spelled: Set<String> = Set("""
    ABI ACL ADHD AES AGI AI API ASR AWS CDU CEO CFO CI CIA CLI COO CPU CSU CTA CTO DIY DNA DOI EC ECB ECS EKS EOF ETA EU FAQ FBI \
    GPU GUI HDMI HIV IBM ICU ID IDE IEC IEEE IMF IP IRC ISBN ISO ISP IT KPI LED MIT NBA NPU OCR OEM OS OSS PSA QA RIP RNA ROI SAP SEO SLA SSO SUV TUI UAE \
    UDID UDP UHD UI UK UN UPS URI URL US USA USB USD USP UTC UTF UUID UV UX VAT VIP VOIP WPA
    """.split(separator: " ").map(String.init))
    /// These are also words, so they stay whole between other words in capitals.
    static let ambiguous: Set<String> = ["US", "IT", "UN", "RIP", "MIT", "UPS"]
    /// Mixed case that is not a code name.
    static let names: [String: String] = [
        "macOS": "mac O S", "iOS": "i O S", "iPadOS": "iPad O S", "watchOS": "watch O S", "tvOS": "T V O S", "visionOS": "vision O S",
        "GmbH": "G M B H", "IoT": "I O T", "LaTeX": "LaTeX", "PPPoE": "P P P O E", "PhD": "P H D", "AfD": "A F D", "OLED": "OLED"
    ]
    static let fileTypes: Set<String> = Set("""
    c cfg conf cpp css csv dmg doc docx env gif go h html ini java jpeg jpg js json jsx kt lock log md mov mp3 mp4 pdf plist png py rb rs rtf sh sql svg swift \
    toml ts tsx txt wav xls xlsx xml yaml yml zip
    """.split(separator: " ").map(String.init))
    static let domains: Set<String> = Set("com org net io dev app de eu uk fr pt ch info ai co edu gov tv nl xyz fm gg sh cloud blog page tech".split(separator: " ").map(String.init))

    private static func units(_ rows: String) -> [String: Unit] {
        var result: [String: Unit] = [:]
        for row in rows.split(separator: "\n") {
            // names = one | many | f
            let sides = row.components(separatedBy: " = "), words = sides[1].components(separatedBy: " | ")
            for name in sides[0].split(separator: " ") {
                result[String(name)] = Unit(one: words[0], many: words.count > 1 ? words[1] : words[0], feminine: words.count > 2)
            }
        }
        return result
    }
    private static func abbreviations(_ rows: String) -> [Unicode.Scalar: [Abbreviation]] {
        var result: [Unicode.Scalar: [Abbreviation]] = [:]
        for row in rows.split(separator: "\n") {
            let sides = row.components(separatedBy: " = ")
            var spoken = sides[1], numbered = false, ends = false
            if spoken.hasSuffix(" #") { spoken.removeLast(2); numbered = true }
            if spoken.hasSuffix(" .") { spoken.removeLast(2); ends = true }
            let written = Array(sides[0].unicodeScalars)
            result[written[0], default: []].append(Abbreviation(written: written, spoken: spoken, beforeNumber: numbered, ends: ends))
        }
        // "u. a. m." must win over "u. a.".
        return result.mapValues { $0.sorted { $0.written.count > $1.written.count } }
    }
    private static func numbered(_ months: [String]) -> [String: Int] {
        Dictionary(months.enumerated().map { ($0.element, $0.offset + 1) }, uniquingKeysWith: { first, _ in first })
    }
    private static func keys(_ names: [String]) -> ([Unicode.Scalar: String], [String: String]) {
        // Order: command, shift, option, control, caps lock, escape, return, tab, delete, forward delete, space, up, down, left, right.
        let symbols: [[Unicode.Scalar]] = [["⌘"], ["⇧"], ["⌥"], ["⌃"], ["⇪"], ["⎋"], ["⏎", "↩", "↵", "⌅"], ["⇥", "⇤"], ["⌫"], ["⌦"], ["␣"], ["↑", "▲"], ["↓", "▼"], ["←", "◀"], ["→", "▶"]]
        var byName = ["Cmd": names[0], "Command": names[0], "Shift": names[1], "Opt": names[2], "Option": names[2], "Alt": "Alt", "Ctrl": names[3], "Control": names[3],
                      "Esc": names[5], "Enter": "Enter", "Return": names[6], "Tab": "Tab", "Del": names[9], "Space": names[10], "Fn": "F N", "Win": "Windows", "Super": "Super", "Meta": "Meta"]
        if names[0] == "Befehl" { byName["Strg"] = "Steuerung"; byName["Umschalt"] = "Umschalt"; byName["Entf"] = "Entfernen"; byName["Shift"] = "Shift" }
        var bySymbol: [Unicode.Scalar: String] = [:]
        for (name, group) in zip(names, symbols) { for symbol in group { bySymbol[symbol] = name } }
        return (bySymbol, byName)
    }

    private static let english: SpeechVocabulary = {
        var v = SpeechVocabulary(code: "en", group: ",", comma: "point", point: "point", dot: "dot", at: "at", to: "to", times: "times", time: "time", by: "by", per: "per", percent: "percent", permille: "per mille")
        v.spells = true
        v.plus = "plus"; v.minus = "minus"; v.equals = "equals"; v.and = "and"; v.or = "or"; v.number = "number"; v.section = "section"; v.sections = "sections"
        v.about = "about"; v.power = "to the power of"; v.less = "less than"; v.more = "more than"; v.atMost = "at most"; v.atLeast = "at least"; v.unequal = "not equal to"
        v.plusMinus = "plus or minus"; v.divided = "divided by"; v.squared = "squared"; v.cubed = "cubed"; v.degrees = "degrees"
        v.months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
        v.monthNames = numbered(v.months)
        v.units = units("""
        B = byte | bytes
        KB kB = kilobyte | kilobytes
        MB = megabyte | megabytes
        GB = gigabyte | gigabytes
        TB = terabyte | terabytes
        PB = petabyte | petabytes
        KiB = kibibyte | kibibytes
        MiB = mebibyte | mebibytes
        GiB = gibibyte | gibibytes
        TiB = tebibyte | tebibytes
        kbit kbps = kilobit | kilobits
        Mbit = megabit | megabits
        Gbit = gigabit | gigabits
        Mbps = megabit per second | megabits per second
        Gbps = gigabit per second | gigabits per second
        fps = frame per second | frames per second
        dpi = dot per inch | dots per inch
        rpm = revolution per minute | revolutions per minute
        ns = nanosecond | nanoseconds
        µs μs = microsecond | microseconds
        ms = millisecond | milliseconds
        s sec secs = second | seconds
        min mins = minute | minutes
        h hr hrs = hour | hours
        mm = millimeter | millimeters
        cm = centimeter | centimeters
        m = meter | meters
        km = kilometer | kilometers
        nm = nanometer | nanometers
        µm μm = micrometer | micrometers
        m² = square meter | square meters
        km² = square kilometer | square kilometers
        cm² = square centimeter | square centimeters
        m³ = cubic meter | cubic meters
        cm³ = cubic centimeter | cubic centimeters
        ft = foot | feet
        mi = mile | miles
        yd = yard | yards
        mph = mile per hour | miles per hour
        lb lbs = pound | pounds
        oz = ounce | ounces
        mg = milligram | milligrams
        g = gram | grams
        kg = kilogram | kilograms
        t = ton | tons
        ml mL = milliliter | milliliters
        l L = liter | liters
        W = watt | watts
        kW = kilowatt | kilowatts
        MW = megawatt | megawatts
        Wh = watt hour | watt hours
        kWh = kilowatt hour | kilowatt hours
        mAh = milliamp hour | milliamp hours
        V = volt | volts
        mA = milliamp | milliamps
        Hz = hertz
        kHz = kilohertz
        MHz = megahertz
        GHz = gigahertz
        dB = decibel | decibels
        px = pixel | pixels
        pt = point | points
        kcal = kilocalorie | kilocalories
        """)
        let dollar = Money(one: "dollar", many: "dollars", cent: "cent", cents: "cents")
        let euro = Money(one: "euro", many: "euros", cent: "cent", cents: "cents")
        let pound = Money(one: "pound", many: "pounds", cent: "penny", cents: "pence")
        let yen = Money(one: "yen", many: "yen", cent: "", cents: "")
        let franc = Money(one: "Swiss franc", many: "Swiss francs", cent: "centime", cents: "centimes")
        v.money = ["$": dollar, "USD": dollar, "€": euro, "EUR": euro, "£": pound, "GBP": pound, "¥": yen, "JPY": yen, "CHF": franc]
        v.magnitudes = ["thousand": "thousand", "million": "million", "billion": "billion", "trillion": "trillion"]
        v.abbreviations = abbreviations("""
        e. g. = for example
        E. g. = For example
        i. e. = that is
        I. e. = That is
        etc. = et cetera .
        vs. = versus
        approx. = approximately
        Approx. = Approximately
        incl. = including
        cf. = compare
        No. = number #
        no. = number #
        Nos. = numbers #
        Fig. = Figure #
        fig. = figure #
        Vol. = Volume #
        vol. = volume #
        Ch. = Chapter #
        ch. = chapter #
        Sec. = Section #
        sec. = section #
        p. = page #
        pp. = pages #
        Jan. = January #
        Feb. = February #
        Mar. = March #
        Apr. = April #
        Aug. = August #
        Sep. = September #
        Sept. = September #
        Oct. = October #
        Nov. = November #
        Dec. = December #
        """)
        (v.keys, v.keyNames) = keys(["Command", "Shift", "Option", "Control", "Caps Lock", "Escape", "Return", "Tab", "Delete", "Forward Delete", "Space", "Up Arrow", "Down Arrow", "Left Arrow", "Right Arrow"])
        v.fractions = ["1/2": "one half", "1/3": "one third", "2/3": "two thirds", "1/4": "one quarter", "3/4": "three quarters", "1/8": "one eighth", "3/8": "three eighths", "5/8": "five eighths", "7/8": "seven eighths"]
        v.mixed = v.fractions.mapValues { "and " + $0 }; v.mixed["1/2"] = "and a half"; v.mixed["1/4"] = "and a quarter"; v.mixed["1/3"] = "and a third"
        return v
    }()

    private static let german: SpeechVocabulary = {
        var v = SpeechVocabulary(code: "de", comma: "Komma", point: "Punkt", dot: "Punkt", at: "ät", to: "bis", times: "mal", time: "mal", by: "mal", per: "pro", percent: "Prozent", permille: "Promille")
        v.plus = "plus"; v.minus = "minus"; v.equals = "gleich"; v.and = "und"; v.or = "oder"; v.number = "Nummer"; v.section = "Paragraf"; v.sections = "Paragrafen"
        v.about = "ungefähr"; v.power = "hoch"; v.less = "kleiner als"; v.more = "größer als"; v.atMost = "höchstens"; v.atLeast = "mindestens"; v.unequal = "ungleich"
        v.plusMinus = "plus minus"; v.divided = "geteilt durch"; v.squared = "Quadrat"; v.cubed = "hoch drei"; v.degrees = "Grad"
        v.months = ["Januar", "Februar", "März", "April", "Mai", "Juni", "Juli", "August", "September", "Oktober", "November", "Dezember"]
        v.monthNames = numbered(v.months).merging(["Jan": 1, "Feb": 2, "Mär": 3, "Mrz": 3, "Apr": 4, "Jun": 6, "Jul": 7, "Aug": 8, "Sep": 9, "Sept": 9, "Okt": 10, "Nov": 11, "Dez": 12, "Jänner": 1]) { first, _ in first }
        v.units = units("""
        B = Byte
        KB kB = Kilobyte
        MB = Megabyte
        GB = Gigabyte
        TB = Terabyte
        PB = Petabyte
        KiB = Kibibyte
        MiB = Mebibyte
        GiB = Gibibyte
        TiB = Tebibyte
        kbit = Kilobit
        Mbit = Megabit
        Gbit = Gigabit
        Mbps = Megabit pro Sekunde
        Gbps = Gigabit pro Sekunde
        fps = Bild pro Sekunde | Bilder pro Sekunde
        dpi = D P I
        ns = Nanosekunde | Nanosekunden | f
        µs μs = Mikrosekunde | Mikrosekunden | f
        ms = Millisekunde | Millisekunden | f
        s sek Sek = Sekunde | Sekunden | f
        min Min = Minute | Minuten | f
        h Std = Stunde | Stunden | f
        mm = Millimeter
        cm = Zentimeter
        m = Meter
        km = Kilometer
        nm = Nanometer
        µm μm = Mikrometer
        m² qm = Quadratmeter
        km² = Quadratkilometer
        cm² = Quadratzentimeter
        m³ = Kubikmeter
        cm³ = Kubikzentimeter
        ha = Hektar
        mg = Milligramm
        g = Gramm
        kg = Kilogramm
        t = Tonne | Tonnen | f
        ml = Milliliter
        cl = Zentiliter
        l L = Liter
        W = Watt
        kW = Kilowatt
        MW = Megawatt
        Wh = Wattstunde | Wattstunden | f
        kWh = Kilowattstunde | Kilowattstunden | f
        mAh = Milliamperestunde | Milliamperestunden | f
        V = Volt
        mA = Milliampere
        PS = P S
        Hz = Hertz
        kHz = Kilohertz
        MHz = Megahertz
        GHz = Gigahertz
        dB = Dezibel
        px = Pixel
        kcal = Kilokalorie | Kilokalorien | f
        """)
        let dollar = Money(one: "Dollar", many: "Dollar", cent: "Cent", cents: "Cent")
        let euro = Money(one: "Euro", many: "Euro", cent: "Cent", cents: "Cent")
        let pound = Money(one: "Pfund", many: "Pfund", cent: "Penny", cents: "Pence")
        let yen = Money(one: "Yen", many: "Yen", cent: "", cents: "")
        let franc = Money(one: "Franken", many: "Franken", cent: "Rappen", cents: "Rappen")
        v.money = ["$": dollar, "USD": dollar, "€": euro, "EUR": euro, "£": pound, "GBP": pound, "¥": yen, "JPY": yen, "CHF": franc]
        v.magnitudes = ["Millionen": "Millionen", "Million": "Million", "Milliarden": "Milliarden", "Milliarde": "Milliarde", "Billionen": "Billionen", "Billion": "Billion", "Mio": "Millionen", "Mrd": "Milliarden"]
        v.abbreviations = abbreviations("""
        z. B. = zum Beispiel
        Z. B. = Zum Beispiel
        d. h. = das heißt
        D. h. = Das heißt
        u. a. = unter anderem
        U. a. = Unter anderem
        u. U. = unter Umständen
        u. v. m. = und vieles mehr .
        u. v. a. = und viele andere .
        i. d. R. = in der Regel
        I. d. R. = In der Regel
        v. a. = vor allem
        V. a. = Vor allem
        z. T. = zum Teil
        m. E. = meines Erachtens
        s. o. = siehe oben
        s. u. = siehe unten
        n. Chr. = nach Christus .
        v. Chr. = vor Christus .
        Jh. = Jahrhundert .
        bzw. = beziehungsweise
        ca. = circa
        Ca. = Circa
        usw. = und so weiter .
        usf. = und so fort .
        etc. = et cetera .
        evtl. = eventuell
        Evtl. = Eventuell
        ggf. = gegebenenfalls
        Ggf. = Gegebenenfalls
        inkl. = inklusive
        exkl. = exklusive
        zzgl. = zuzüglich
        vgl. = vergleiche
        Vgl. = Vergleiche
        max. = maximal
        Max. = Maximal
        mind. = mindestens
        Mind. = Mindestens
        MwSt. = Mehrwertsteuer .
        Nr. = Nummer
        Nrn. = Nummern
        Tel. = Telefon
        Abb. = Abbildung #
        Abs. = Absatz #
        Art. = Artikel #
        Kap. = Kapitel #
        Bd. = Band #
        S. = Seite #
        """)
        (v.keys, v.keyNames) = keys(["Befehl", "Umschalt", "Wahl", "Control", "Feststelltaste", "Escape", "Zeilenschalter", "Tabulator", "Rückschritt", "Entfernen", "Leertaste", "Aufwärtspfeil", "Abwärtspfeil", "Linkspfeil", "Rechtspfeil"])
        v.fractions = ["1/2": "ein halb", "1/3": "ein Drittel", "2/3": "zwei Drittel", "1/4": "ein Viertel", "3/4": "drei Viertel", "1/8": "ein Achtel", "3/8": "drei Achtel", "5/8": "fünf Achtel", "7/8": "sieben Achtel"]
        v.mixed = v.fractions
        return v
    }()

    private static func romance(_ code: String, _ words: [String], months: String, units rows: String, dollar: [String], pound: [String], cent: [String], keys names: [String], abbreviations short: String) -> SpeechVocabulary {
        var v = SpeechVocabulary(code: code, comma: words[0], point: words[1], dot: words[1], at: words[2], to: words[3], times: words[4], time: words[5], by: words[6], per: words[7], percent: words[8], permille: words[9])
        v.plus = words[10]; v.minus = words[11]; v.equals = words[12]; v.and = words[13]; v.or = words[14]; v.number = words[15]; v.section = words[16]; v.sections = words[17]; v.about = words[18]; v.power = words[19]
        v.less = words[20]; v.more = words[21]; v.atMost = words[22]; v.atLeast = words[23]; v.unequal = words[24]; v.plusMinus = words[25]; v.divided = words[26]; v.squared = words[27]; v.cubed = words[28]; v.degrees = words[29]
        v.months = months.split(separator: " ").map(String.init); v.monthNames = numbered(v.months)
        v.units = units(rows)
        let euro = Money(one: "euro", many: code == "it" ? "euro" : "euros", cent: cent[0], cents: cent[1])
        let dollars = Money(one: dollar[0], many: dollar[1], cent: cent[0], cents: cent[1]), pounds = Money(one: pound[0], many: pound[1], cent: "penny", cents: "pence")
        v.money = ["$": dollars, "USD": dollars, "€": euro, "EUR": euro, "£": pounds, "GBP": pounds]
        v.abbreviations = abbreviations(short)
        (v.keys, v.keyNames) = Self.keys(names)
        return v
    }
    private static let french = romance("fr", ["virgule", "point", "arobase", "à", "fois", "fois", "par", "par", "pour cent", "pour mille", "plus", "moins", "égale", "et", "ou", "numéro", "paragraphe", "paragraphes", "environ", "puissance", "inférieur à", "supérieur à", "au plus", "au moins", "différent de", "plus ou moins", "divisé par", "au carré", "au cube", "degrés"],
        months: "janvier février mars avril mai juin juillet août septembre octobre novembre décembre",
        units: """
        Ko ko KB kB = kilooctet | kilooctets
        Mo MB = mégaoctet | mégaoctets
        Go GB = gigaoctet | gigaoctets
        To TB = téraoctet | téraoctets
        ms = milliseconde | millisecondes
        s = seconde | secondes
        min = minute | minutes
        h = heure | heures
        mm = millimètre | millimètres
        cm = centimètre | centimètres
        m = mètre | mètres
        km = kilomètre | kilomètres
        m² = mètre carré | mètres carrés
        g = gramme | grammes
        kg = kilogramme | kilogrammes
        ml = millilitre | millilitres
        l L = litre | litres
        W = watt | watts
        kW = kilowatt | kilowatts
        kWh = kilowattheure | kilowattheures
        Hz = hertz
        MHz = mégahertz
        GHz = gigahertz
        """, dollar: ["dollar", "dollars"], pound: ["livre", "livres"], cent: ["centime", "centimes"],
        keys: ["Commande", "Majuscule", "Option", "Contrôle", "Verrouillage majuscule", "Échap", "Retour", "Tab", "Supprimer", "Suppression vers l'avant", "Espace", "Flèche vers le haut", "Flèche vers le bas", "Flèche vers la gauche", "Flèche vers la droite"],
        abbreviations: """
        p. ex. = par exemple
        c.-à-d. = c'est-à-dire
        etc. = et cetera .
        env. = environ
        """)
    private static let spanish = romance("es", ["coma", "punto", "arroba", "a", "veces", "vez", "por", "por", "por ciento", "por mil", "más", "menos", "igual a", "y", "o", "número", "sección", "secciones", "aproximadamente", "elevado a", "menor que", "mayor que", "como máximo", "al menos", "distinto de", "más menos", "dividido por", "al cuadrado", "al cubo", "grados"],
        months: "enero febrero marzo abril mayo junio julio agosto septiembre octubre noviembre diciembre",
        units: """
        KB kB = kilobyte | kilobytes
        MB = megabyte | megabytes
        GB = gigabyte | gigabytes
        TB = terabyte | terabytes
        ms = milisegundo | milisegundos
        s = segundo | segundos
        min = minuto | minutos
        h = hora | horas
        mm = milímetro | milímetros
        cm = centímetro | centímetros
        m = metro | metros
        km = kilómetro | kilómetros
        m² = metro cuadrado | metros cuadrados
        g = gramo | gramos
        kg = kilogramo | kilogramos
        ml = mililitro | mililitros
        l L = litro | litros
        W = vatio | vatios
        kW = kilovatio | kilovatios
        kWh = kilovatio hora | kilovatios hora
        Hz = hercio | hercios
        MHz = megahercio | megahercios
        GHz = gigahercio | gigahercios
        """, dollar: ["dólar", "dólares"], pound: ["libra", "libras"], cent: ["céntimo", "céntimos"],
        keys: ["Comando", "Mayúsculas", "Opción", "Control", "Bloqueo de mayúsculas", "Escape", "Retorno", "Tabulador", "Suprimir", "Suprimir", "Espacio", "Flecha arriba", "Flecha abajo", "Flecha izquierda", "Flecha derecha"],
        abbreviations: """
        p. ej. = por ejemplo
        P. ej. = Por ejemplo
        etc. = etcétera .
        aprox. = aproximadamente
        """)
    private static let italian = romance("it", ["virgola", "punto", "chiocciola", "a", "volte", "volta", "per", "per", "per cento", "per mille", "più", "meno", "uguale a", "e", "o", "numero", "paragrafo", "paragrafi", "circa", "elevato a", "minore di", "maggiore di", "al massimo", "almeno", "diverso da", "più o meno", "diviso per", "al quadrato", "al cubo", "gradi"],
        months: "gennaio febbraio marzo aprile maggio giugno luglio agosto settembre ottobre novembre dicembre",
        units: """
        KB kB = kilobyte
        MB = megabyte
        GB = gigabyte
        TB = terabyte
        ms = millisecondo | millisecondi
        s = secondo | secondi
        min = minuto | minuti
        h = ora | ore
        mm = millimetro | millimetri
        cm = centimetro | centimetri
        m = metro | metri
        km = chilometro | chilometri
        m² = metro quadrato | metri quadrati
        g = grammo | grammi
        kg = chilogrammo | chilogrammi
        ml = millilitro | millilitri
        l L = litro | litri
        W = watt
        kW = chilowatt
        kWh = chilowattora
        Hz = hertz
        MHz = megahertz
        GHz = gigahertz
        """, dollar: ["dollaro", "dollari"], pound: ["sterlina", "sterline"], cent: ["centesimo", "centesimi"],
        keys: ["Comando", "Maiuscole", "Opzione", "Control", "Blocco maiuscole", "Escape", "Invio", "Tabulatore", "Elimina", "Elimina avanti", "Spazio", "Freccia su", "Freccia giù", "Freccia sinistra", "Freccia destra"],
        abbreviations: """
        ad es. = ad esempio
        Ad es. = Ad esempio
        ecc. = eccetera .
        ca. = circa
        """)
    private static let portuguese = romance("pt", ["vírgula", "ponto", "arroba", "a", "vezes", "vez", "por", "por", "por cento", "por mil", "mais", "menos", "igual a", "e", "ou", "número", "seção", "seções", "cerca de", "elevado a", "menor que", "maior que", "no máximo", "pelo menos", "diferente de", "mais ou menos", "dividido por", "ao quadrado", "ao cubo", "graus"],
        months: "janeiro fevereiro março abril maio junho julho agosto setembro outubro novembro dezembro",
        units: """
        KB kB = kilobyte | kilobytes
        MB = megabyte | megabytes
        GB = gigabyte | gigabytes
        TB = terabyte | terabytes
        ms = milissegundo | milissegundos
        s = segundo | segundos
        min = minuto | minutos
        h = hora | horas
        mm = milímetro | milímetros
        cm = centímetro | centímetros
        m = metro | metros
        km = quilômetro | quilômetros
        m² = metro quadrado | metros quadrados
        g = grama | gramas
        kg = quilograma | quilogramas
        ml = mililitro | mililitros
        l L = litro | litros
        W = watt | watts
        kW = quilowatt | quilowatts
        kWh = quilowatt-hora | quilowatts-hora
        Hz = hertz
        MHz = megahertz
        GHz = gigahertz
        """, dollar: ["dólar", "dólares"], pound: ["libra", "libras"], cent: ["centavo", "centavos"],
        keys: ["Command", "Shift", "Option", "Control", "Caps Lock", "Escape", "Return", "Tab", "Apagar", "Forward Delete", "Espaço", "Seta para cima", "Seta para baixo", "Seta para a esquerda", "Seta para a direita"],
        abbreviations: """
        p. ex. = por exemplo
        P. ex. = Por exemplo
        etc. = etcétera .
        aprox. = aproximadamente
        """)
}

// MARK: - Writer

/// One pass from left to right. Every rule looks ahead a bounded distance, so time grows with the text, not faster.
nonisolated private struct SpeechWriter {
    private(set) var out: [Unicode.Scalar] = []
    private(set) var words: [SpokenText.Word] = []

    private let s: [Unicode.Scalar]
    private let kinds: [Kind]
    /// UTF-16 offset of every scalar, plus the end.
    private let place: [Int]
    private let v: SpeechVocabulary
    private let count: Int
    private var i = 0
    /// UTF-16 length of `out`.
    private var length = 0
    /// Whitespace seen since the last output.
    private var gap = false
    /// Something silent was skipped since the last output.
    private var dropped = false
    private var tokenEnd = 0
    /// Paths and command line flags: "/", "-" and "_" only separate words.
    private var inCode = false
    private var atLineStart = true
    private var lineStart = 0
    private var lineWords = 0
    private var lineHasTab = false
    private var lineIsHeading = false
    /// The last two words taken over from the text, for rules that depend on "am", "der", "Version".
    private var last = (0, 0), beforeLast = (0, 0)
    /// Where the last word spelled letter by letter ended.
    private var spelledEnd = -1
    private var lastOrdinal: (ending: String, end: Int)?

    init(_ source: String, _ vocabulary: SpeechVocabulary) {
        let scalars = Array(source.unicodeScalars)
        var offsets: [Int] = []; offsets.reserveCapacity(scalars.count + 1)
        var offset = 0
        for scalar in scalars { offsets.append(offset); offset += scalar.value > 0xFFFF ? 2 : 1 }
        offsets.append(offset)
        // PDFs write hyphens as U+2010. For the voice both are the same.
        s = scalars.map { $0 == "\u{2010}" ? "-" : $0 }; place = offsets; kinds = scalars.map(Kind.of); count = scalars.count; v = vocabulary
        out.reserveCapacity(count + count / 4); words.reserveCapacity(count / 5)
    }

    mutating func run() {
        while i < count {
            switch kinds[i] {
            case .space, .newline: whitespace()
            case .invisible, .mark: i += 1
            default:
                if atLineStart { atLineStart = false; if lineMarker() { continue } }
                if i >= tokenEnd { beginToken() }
                switch kinds[i] {
                case .digit: number()
                case .upper, .lower, .letter: word()
                default: symbol()
                }
            }
        }
    }

    // MARK: Looking around

    private func at(_ k: Int) -> Unicode.Scalar { k >= 0 && k < count ? s[k] : "\0" }
    private func kind(_ k: Int) -> Kind { k >= 0 && k < count ? kinds[k] : .invisible }
    private func isDigit(_ k: Int) -> Bool { kind(k) == .digit }
    private func isLetter(_ k: Int) -> Bool { kind(k).isLetter }
    private func isWord(_ k: Int) -> Bool { kind(k).isWord }
    private func isGap(_ k: Int) -> Bool { k < 0 || k >= count || kinds[k] == .space || kinds[k] == .newline }
    private func isDash(_ k: Int) -> Bool { let c = at(k); return c == "-" || c == "–" || c == "\u{2011}" }
    private func text(_ a: Int, _ b: Int) -> String {
        var view = String.UnicodeScalarView()
        for k in a..<b where kinds[k] != .invisible { view.append(s[k]) }
        return String(view)
    }
    private func digitsEnd(_ k: Int) -> Int { var e = k; while isDigit(e) { e += 1 }; return e }
    /// Letters, digits and accents, over soft hyphens and zero-width characters inside.
    private func runEnd(_ k: Int) -> Int {
        var e = k
        while true {
            if isWord(e) { e += 1; continue }
            var next = e
            while next < count, kinds[next] == .invisible, next - e < 8 { next += 1 }
            guard next > e, next > k, isWord(next), !isKeycap(next) else { return e }
            e = next
        }
    }
    private func skipSpace(_ k: Int) -> Int { kind(k) == .space && at(k) != "\t" ? k + 1 : k }
    private func skipSpaces(_ k: Int) -> Int { var e = k; while e - k < 4, kind(e) == .space, at(e) != "\t" { e += 1 }; return e }
    private func value(_ a: Int, _ b: Int) -> Int? {
        guard b > a, b - a <= 12 else { return nil }
        return s[a..<b].reduce(0) { $0 * 10 + Int($1.value) - 48 }
    }
    private func isKeycap(_ k: Int) -> Bool { at(k + 1) == "\u{20E3}" || (at(k + 1) == "\u{FE0F}" && at(k + 2) == "\u{20E3}") }
    /// The word right before `k`, in lower case.
    private func wordBefore(_ k: Int) -> String {
        guard last.1 > last.0, k - last.1 <= 2, (last.1..<k).allSatisfy({ kinds[$0] == .space }) else { return "" }
        return text(last.0, last.1).lowercased()
    }
    private var secondWordBefore: String {
        guard beforeLast.1 > beforeLast.0, last.0 - beforeLast.1 <= 2, (beforeLast.1..<last.0).allSatisfy({ kinds[$0] == .space }) else { return "" }
        return text(beforeLast.0, beforeLast.1).lowercased()
    }
    private func isAllCaps(_ a: Int, _ b: Int) -> Bool { b - a >= 2 && (a..<b).allSatisfy { kinds[$0] == .upper } }
    private func isShouted(_ a: Int, _ b: Int) -> Bool {
        if a - last.1 <= 2, isAllCaps(last.0, last.1) { return true }
        let next = skipSpaces(b)
        return next > b && isAllCaps(next, runEnd(next))
    }

    // MARK: Writing

    private static let closers: Set<Unicode.Scalar> = [".", ",", ";", ":", "!", "?", "…", ")", "]", "}", "»", "”", "’"]
    private static let pauses: Set<Unicode.Scalar> = [".", ",", ";", ":", "!", "?", "…"]
    private static let quotes: Set<Unicode.Scalar> = ["\"", "'", ")", "]", "»", "«", "”", "’", "“", "‘"]

    private mutating func put(_ c: Unicode.Scalar) { out.append(c); length += c.value > 0xFFFF ? 2 : 1 }
    private mutating func beginWord(expansion: Bool) {
        if let end = out.last, end != " " {
            let glued = Kind.of(end).isWord || (expansion && end != "’" && Self.closers.contains(end))
            if gap || glued { put(" ") }
        }
        gap = false; dropped = false
    }
    /// Writes an expansion. Every word in it belongs to the characters `a..<b`.
    private mutating func say(_ phrase: String, _ a: Int, _ b: Int, joined: Bool = false) {
        let source = NSRange(location: place[a], length: place[b] - place[a])
        if joined {
            // "Medien-URL": a hyphen next to single letters would tie them to the word.
            if out.last == "-", out.count > 1, Kind.of(out[out.count - 2]).isWord { out.removeLast(); length -= 1; gap = true }
            spelledEnd = b
        }
        for piece in joined ? [Substring(phrase)] : phrase.split(separator: " ") {
            beginWord(expansion: true)
            var start = length, end = length
            for c in piece.unicodeScalars {
                let before = length
                put(c)
                if Kind.of(c).isWord { if end == start { start = before }; end = length }
            }
            if end > start { words.append(.init(spoken: NSRange(location: start, length: end - start), source: source)) }
        }
    }
    /// Takes a word over as it is, without its soft hyphens and line breaks.
    private mutating func copy(_ a: Int, _ b: Int, without breaks: [Range<Int>] = []) {
        beginWord(expansion: false)
        let start = length
        var from = a
        for gap in breaks + [b..<b] {
            for k in from..<gap.lowerBound where kinds[k] != .invisible { put(s[k]) }
            from = gap.upperBound
        }
        words.append(.init(spoken: NSRange(location: start, length: length - start), source: NSRange(location: place[a], length: place[b] - place[a])))
        beforeLast = last; last = (a, b)
        i = b
    }
    private mutating func skip(to end: Int) { i = end; dropped = true }
    private mutating func punctuation() {
        let c = s[i]
        i += 1
        if dropped, Self.closers.contains(c) {
            // What stood here was silent: "Great 🎉!" has no space, "(🎉)" is nothing at all.
            guard let end = out.last else { return }
            if (c == ")" && end == "(") || (c == "]" && end == "[") {
                out.removeLast(); length -= 1
                if out.last == " " { out.removeLast(); length -= 1 }
                gap = true
                return
            }
            if Self.pauses.contains(c), Self.pauses.contains(end) { return }
            gap = false
        }
        if gap, let end = out.last, end != " " { put(" ") }
        gap = false; dropped = false
        put(c)
    }
    /// Headings, list items and table rows rarely end with punctuation, but the voice needs to stop there.
    private mutating func endSentence() {
        guard words.count > lineWords, var k = out.indices.last else { return }
        while k > 0, Self.quotes.contains(out[k]) { k -= 1 }
        if !Self.pauses.contains(out[k]), !["–", "—", "-"].contains(out[k]) { put(".") }
    }

    // MARK: Lines

    private mutating func whitespace() {
        let start = i
        var breaks = 0, tab = false
        while i < count, kinds[i] == .space || kinds[i] == .newline || kinds[i] == .invisible {
            if kinds[i] == .newline, !(s[i] == "\r" && at(i + 1) == "\n") { breaks += 1 }
            if s[i] == "\t" { tab = true }
            i += 1
        }
        gap = true
        guard breaks > 0 else {
            if tab, words.count > lineWords { lineHasTab = true }
            return
        }
        if breaks > 1 || lineIsHeading || lineHasTab || endsThought(line: start - lineStart, next: i) { endSentence() }
        lineStart = i; lineWords = words.count; lineHasTab = false; lineIsHeading = false; atLineStart = true
    }
    /// A single line break is either the end of a heading or item, or a line wrapped at a fixed width.
    private func endsThought(line: Int, next: Int) -> Bool {
        if next < count {
            if kinds[next] == .lower { return orderedMarker(next) }
            if kinds[next] == .symbol || bulletEnd(next) != nil || orderedMarker(next) { return true }
        }
        // Wrapped lines are 50 to 120 characters long. Shorter ones are headings, longer ones are paragraphs.
        return line < 50 || line > 120
    }
    /// Where the next line starts, if a hyphen at `k` ends this one.
    private func lineAfterHyphen(_ k: Int) -> Int? {
        guard at(k) == "-" || at(k) == "\u{AD}" else { return nil }
        var next = k + 1, breaks = 0
        while next < count, next - k < SpeechWindows.reach, kinds[next] == .space || kinds[next] == .newline || kinds[next] == .invisible {
            if kinds[next] == .newline, !(s[next] == "\r" && at(next + 1) == "\n") { breaks += 1 }
            next += 1
        }
        return breaks == 1 && isWord(next) ? next : nil
    }
    /// Where a word goes on that was cut at the end of a line: "Kranken-⏎versicherung". The hyphen
    /// belongs to the word in "Vor-⏎und Nachteile", "E-⏎mail", "PDF-⏎only" and "Nord-⏎Süd".
    private func continuation(from a: Int, _ e: Int) -> Int? {
        guard !inCode, let next = lineAfterHyphen(e) else { return nil }
        if at(e) == "\u{AD}" { return next }
        guard e - a > 1, kinds[e - 1] == .lower, kinds[next] == .lower else { return nil }
        let second = text(next, runEnd(next))
        if v.code == "en" {
            // "part-⏎time" and "brother-⏎in-law" keep their hyphen. "infor-⏎mation" and "in-⏎to" lose it.
            let first = text(a, e).lowercased(), end = runEnd(next)
            if Self.englishFirstParts.contains(first) { return nil }
            if let words = Self.englishWords {
                // "pre-⏎and postwar" is no "preand", but "act-⏎or" is an actor.
                if isConjunction(next) { return words.contains(first + second) ? next : nil }
                // No list has every word, but two halves that aren't words are one: "organi-⏎sation", "evi-⏎dence-based".
                if !words.contains(first) || !words.contains(second) || (Self.englishEndings.contains(second) && at(a - 1) != "-") { return next }
                return words.contains(first + second) && !(at(end) == "-" && isLetter(end + 1)) ? next : nil
            }
        }
        if isConjunction(next) { return nil }
        if v.code == "fr", Self.frenchSecondParts.contains(second) { return nil }
        return next
    }
    /// "Vor- und Nachteile": the hyphen stands for the rest of the word.
    private func isConjunction(_ k: Int) -> Bool { Self.conjunctions[v.code]?.contains(text(k, runEnd(k))) == true }
    /// By language, because "to" ends a "photo" and "en" a German plural.
    private static let conjunctions: [String: Set<String>] = [
        "de": ["und", "oder", "bzw", "beziehungsweise", "sowie", "bis", "wie"], "en": ["and", "or", "to", "nor"], "fr": ["et", "ou", "à"], "es": ["y", "o", "e", "u"],
        "it": ["e", "o", "ed"], "pt": ["e", "ou"], "nl": ["en", "of"], "sv": ["och", "eller"], "da": ["og", "eller"], "nb": ["og", "eller"], "no": ["og", "eller"]
    ]
    private static let englishFirstParts: Set<String> = Set("well self half two three twenty thirty forty fifty sixty seventy eighty ninety".split(separator: " ").map(String.init))
    /// The list has these too, but none of them is a word: "colour-⏎ful".
    private static let englishEndings: Set<String> = Set("ful fully less ness ment ments tion tions sion sions ing ings ed er ers est ly ity ities ous ously ive able ible al ally ance ence ist ists ism ise ised ising ize ized izing ship ships hood ward wards ty ry cy ic ics ical".split(separator: " ").map(String.init))
    /// Apple's list of common English words.
    nonisolated(unsafe) private static let englishWords = NLEmbedding.wordEmbedding(for: .english)
    private static let frenchSecondParts: Set<String> = Set("il elle ils elles on ce je tu nous vous moi toi lui leur là ci même être t".split(separator: " ").map(String.init))
    private mutating func beginWrappedLine(at next: Int) { lineStart = next; lineWords = words.count; lineHasTab = false }

    private static let bullets: Set<Unicode.Scalar> = ["•", "◦", "▪", "▫", "‣", "⁃", "∙", "·", "●", "○", "■", "□", "–", "—", "-", "*", "+", ">"]
    private func bulletEnd(_ k: Int) -> Int? { Self.bullets.contains(at(k)) && kind(k + 1) == .space ? k + 1 : nil }
    private func orderedMarker(_ k: Int) -> Bool {
        let end = isDigit(k) ? digitsEnd(k) : k + 1
        return end - k <= 3 && (at(end) == ")" || (at(end) == "." && isDigit(k))) && kind(end + 1) == .space
    }
    private mutating func lineMarker() -> Bool {
        if let end = bulletEnd(i) {
            i = skipSpaces(end)
            // A task list: "- [x] Done".
            if at(i) == "[", [" ", "x", "X"].contains(at(i + 1)), at(i + 2) == "]" { i += 3 }
            atLineStart = true
            return true
        }
        if at(i) == "#" {
            var end = i; while at(end) == "#", end - i < 7 { end += 1 }
            if kind(end) == .space { i = end; lineIsHeading = true; return true }
        }
        return false
    }
    private mutating func beginToken() {
        var end = i, slashes = 0, letters = false
        while end < count, kinds[end] != .space, kinds[end] != .newline {
            if s[end] == "/" { slashes += 1 }
            if kinds[end].isLetter { letters = true }
            end += 1
        }
        tokenEnd = end
        var start = i
        while start < end, ["(", "[", "\"", "'", "`", "„", "“", "‘"].contains(s[start]) { start += 1 }
        let c = at(start), next = at(start + 1)
        inCode = letters && ((c == "-" && next == "-" && isLetter(start + 2)) || (c == "/" && isWord(start + 1)) || (c == "~" && next == "/")
            || (c == "." && (next == "/" || (next == "." && at(start + 2) == "/"))) || slashes > 1)
    }

    // MARK: Words

    private mutating func word() {
        let a = i
        var e = runEnd(a), part = a, breaks: [Range<Int>] = []
        func isCut() -> Bool {
            guard let next = continuation(from: part, e) else { return false }
            breaks.append(e..<next); part = next; e = runEnd(next)
            return true
        }
        while isCut() {}
        if breaks.isEmpty, v.expands {
            if address(a) || abbreviation(a, e) || initials(a) || shortcut(a, e) || speed(a, e) || code(a, e) { return }
        }
        // "don't", "l'eau", "geht’s", "l’infor-⏎mation"
        while ["'", "’", "´"].contains(at(e)), isLetter(e + 1), !isSpelled(e + 1, runEnd(e + 1)) {
            part = e + 1; e = runEnd(part)
            while isCut() {}
        }
        if let last = breaks.last { beginWrappedLine(at: last.upperBound) }
        copy(a, e, without: breaks)
    }

    /// "in km/h", without a number.
    private mutating func speed(_ a: Int, _ e: Int) -> Bool {
        guard at(e) == "/", e - a <= 4, let unit = v.units[text(a, e)], let (per, end) = rate(e), e - a > 1 || at(end - 1) == "s" else { return false }
        say(unit.many + per, a, end); i = end
        return true
    }
    private func matches(_ written: [Unicode.Scalar], at a: Int) -> Int? {
        var k = a
        for c in written {
            if c == " " { k = skipSpaces(k); continue }
            guard at(k) == c else { return nil }
            k += 1
        }
        return k
    }
    private mutating func abbreviation(_ a: Int, _ e: Int) -> Bool {
        if e == a + 1, at(e) == "/", s[a] == "w" {
            // "w/o" and "w/ milk" exist in English only.
            guard v.code == "en" else { return false }
            if at(e + 1) == "o", !isWord(e + 2) { say("without", a, e + 2); i = e + 2; return true }
            if kind(e + 1) == .space { say("with", a, e + 1); i = e + 1; return true }
            return false
        }
        guard at(e) == "." || at(e) == " " || at(e) == "\u{A0}" || at(e) == "\u{202F}", let known = v.abbreviations[s[a]] else { return false }
        for entry in known {
            guard let end = matches(entry.written, at: a), !isLetter(end) else { continue }
            let next = skipSpaces(end)
            if entry.beforeNumber, !isDigit(next) { continue }
            finishAbbreviation(entry.spoken, a, end, ends: entry.ends)
            return true
        }
        return false
    }
    /// The period of "etc." can also end the sentence. Only then it stays.
    private mutating func finishAbbreviation(_ spoken: String, _ a: Int, _ end: Int, ends: Bool, joined: Bool = false) {
        say(spoken, a, end, joined: joined)
        i = end
        if endsSentence(at: end, likely: ends) { put(".") }
    }
    private func endsSentence(at end: Int, likely: Bool) -> Bool {
        var next = end
        while next < count, Self.quotes.contains(s[next]) { next += 1 }
        if next < count, !isGap(next) { return false }
        while next < count, kinds[next] == .space || kinds[next] == .invisible { next += 1 }
        if next >= count || kinds[next] == .newline { return likely || next < count }
        guard likely, kinds[next] == .upper else { return false }
        // German nouns are capitalized too, so only a typical first word counts.
        return v.code != "de" || SpeechVocabulary.germanStarters.contains(text(next, runEnd(next)))
    }

    /// "U.S.", "U.K.", "B.B.C."
    private mutating func initials(_ a: Int) -> Bool {
        var k = a, letters = ""
        while kind(k) == .upper, at(k + 1) == "." { letters.unicodeScalars.append(s[k]); k += 2 }
        guard letters.count >= 2, !isWord(k) else { return false }
        finishAbbreviation(self.letters(letters), a, k, ends: k >= count, joined: true)
        return true
    }

    // MARK: Addresses

    private func isAddress(_ k: Int) -> Bool {
        let c = at(k)
        return c.isASCII && (kind(k).isWord || c == "." || c == "-" || c == "_" || c == "+")
    }
    private mutating func address(_ a: Int) -> Bool {
        guard s[a].isASCII, a == 0 || !(at(a - 1) == "." && isWord(a - 2)) else { return false }
        var e = a
        while isAddress(e), e - a < 256 { e += 1 }
        var full = tokenEnd
        while full > e, [".", ",", ";", ":", "!", "?", ")", "]", "}", ">", "\"", "'", "»", "”", "“", "’", "*", "`"].contains(s[full - 1]) { full -= 1 }
        if at(e) == ":", at(e + 1) == "/", at(e + 2) == "/", isWord(e + 3) {
            var host = e + 3
            if text(host, min(host + 4, count)).lowercased() == "www." { host += 4 }
            var hostEnd = host
            while isAddress(hostEnd), hostEnd - host < 256 { hostEnd += 1 }
            guard hostEnd > host else { return false }
            sayDomain(text(host, hostEnd), a, max(full, hostEnd), port: at(hostEnd) == ":" ? digitsEnd(hostEnd + 1) - hostEnd - 1 : 0, portAt: hostEnd + 1)
            return true
        }
        while e > a, [".", "-", "_", "+"].contains(s[e - 1]) { e -= 1 }
        if at(e) == "@", isWord(e + 1) {
            var end = e + 1
            while isAddress(end), end - e < 256 { end += 1 }
            while [".", "-", "_", "+"].contains(at(end - 1)) { end -= 1 }
            guard s[e + 1..<end].contains(".") else { return false }
            say(spokenLabels(text(a, e)), a, end); say(v.at, a, end)
            sayDomain(text(e + 1, end), a, end)
            return true
        }
        let name = text(a, e), labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count > 1, labels.allSatisfy({ !$0.isEmpty }) else { return false }
        let ending = String(labels.last!), path = at(e) == "/" && isWord(e + 1)
        let isWeb = labels[0].lowercased() == "www" || (Self.isDomain(ending) && labels.dropLast().contains { $0.contains { $0.isLetter } })
        guard isWeb, !isWord(e), at(e) != "(" else { return false }
        sayDomain(labels[0].lowercased() == "www" ? labels.dropFirst().joined(separator: ".") : name, a, path ? max(full, e) : e)
        return true
    }
    private static func isDomain(_ ending: String) -> Bool { SpeechVocabulary.domains.contains(ending) }
    private func spokenLabels(_ name: String) -> String {
        name.split(separator: ".").map { $0.split { "-_+".contains($0) }.joined(separator: " ") }.joined(separator: " \(v.dot) ")
    }
    /// The host is enough to know where a link goes. Nobody wants to hear its path.
    private mutating func sayDomain(_ host: String, _ a: Int, _ b: Int, port: Int = 0, portAt: Int = 0) {
        var labels = host.split(separator: ".").map(String.init)
        let ending = labels.count > 1 ? labels.removeLast() : nil
        say(spokenLabels(labels.joined(separator: ".")), a, b)
        if let ending {
            say(v.dot, a, b)
            let spelled = ending.count == 2 && ending.allSatisfy(\.isLetter)
            say(spelled ? letters(ending) : ending, a, b, joined: spelled)
        }
        if port > 0 { say(text(portAt, portAt + port), a, b) }
        i = b
    }

    // MARK: Capitals and code names

    private func letters(_ word: String) -> String { v.spells ? word.uppercased().map(String.init).joined(separator: " ") : word.uppercased() }
    private static func hasVowel(_ word: String) -> Bool { word.contains { "AEIOUYÄÖÜÉ".contains($0) } }
    private func isSpelled(_ a: Int, _ b: Int) -> Bool {
        guard v.spells, isAllCaps(a, b), b - a <= 6 else { return false }
        let name = text(a, b)
        if !Self.hasVowel(name) { return true }
        return SpeechVocabulary.spelled.contains(name) && !(SpeechVocabulary.ambiguous.contains(name) && isShouted(a, b))
    }
    /// Half letter, half word.
    private mutating func wlan(_ a: Int, _ e: Int) -> Bool {
        let name = text(a, e)
        guard v.spells, name == "WLAN" || name == "WLANs" else { return false }
        say("W " + name.dropFirst(), a, e, joined: true); i = e
        return true
    }
    private mutating func spell(_ a: Int, _ b: Int) {
        let spoken = letters(text(a, b))
        say(spoken, a, b, joined: true)
        beforeLast = last; last = (a, b); i = b
    }
    private mutating func code(_ a: Int, _ e: Int) -> Bool {
        var upper = 0, digits = 0, lower = 0, plain = true
        for k in a..<e {
            switch kinds[k] {
            case .upper: upper += 1
            case .digit: digits += 1
            case .lower: lower += 1
            default: plain = false
            }
        }
        if upper == 0 && digits == 0 { return false }
        guard plain else { return false }
        if e == a + 1 {
            if s[a] == "C" || s[a] == "F", at(e) == "#", !isWord(e + 1) { say(s[a] == "C" ? "C sharp" : "F sharp", a, e + 1); i = e + 1; return true }
            if s[a] == "C", at(e) == "+", at(e + 1) == "+" { say("C \(v.plus) \(v.plus)", a, e + 2); i = e + 2; return true }
            return false
        }
        if (s[a] == "v" || s[a] == "V"), upper + lower == 1, digits > 0 { return versionName(a) }
        if digits == 0 {
            if upper == 1, kinds[a] == .upper { return false }
            if upper >= 2, lower == 0 {
                if let money = v.money[text(a, e)], money.one != "", isDigit(skipSpace(e)) { return amount(symbol: a, e) }
                guard isSpelled(a, e) else { return wlan(a, e) }
                // "the API's"
                if at(e) == "'" || at(e) == "’", at(e + 1) == "s", !isWord(e + 2) { say(letters(text(a, e)) + "'s", a, e + 2, joined: true); i = e + 2; return true }
                spell(a, e); return true
            }
            if let name = SpeechVocabulary.names[text(a, e)] {
                if !v.spells || name == text(a, e) { return false }
                say(name, a, e, joined: true)
                beforeLast = last; last = (a, e); i = e
                return true
            }
            if wlan(a, e) { return true }
            // "APIs", "PDFs"
            if lower == 1, s[e - 1] == "s", isSpelled(a, e - 1) {
                say(letters(text(a, e - 1)) + "'s", a, e, joined: true); i = e; return true
            }
            return camelCase(a, e)
        }
        // "MP3", "A100", "H264", "B2B": letters and digits run together only on paper.
        guard v.spells, lower == 0, kinds[a] == .upper, e - a <= 6 else { return false }
        var parts: [String] = [], k = a
        while k < e {
            var end = k
            while end < e, kinds[end] == kinds[k] { end += 1 }
            if kinds[k] == .digit { parts.append(text(k, end)) }
            else {
                guard end - k == 1 || isSpelled(k, end) else { return false }
                parts.append(letters(text(k, end)))
            }
            k = end
        }
        say(parts.joined(separator: " "), a, e, joined: true); i = e
        return true
    }
    /// Splits fooBar and NSTextStorage. Names like GitHub, McDonald or iPhone stay whole.
    private mutating func camelCase(_ a: Int, _ e: Int) -> Bool {
        var parts: [(Int, Int)] = [], start = a
        for k in a + 1..<e where kinds[k] == .upper {
            let next = k + 1 < e ? kinds[k + 1] : .upper
            if kinds[k - 1] != .upper || next == .lower { parts.append((start, k)); start = k }
        }
        parts.append((start, e))
        guard parts.count > 1 else { return false }
        let first = parts[0], second = parts[1]
        let lowerStart = kinds[a] == .lower && first.1 - first.0 > 1
        let capsStart = first.1 - first.0 > 1 && kinds[a + 1] == .upper && second.1 - second.0 > 2
        guard lowerStart || capsStart || parts.count > 2 else { return false }
        for part in parts {
            if isSpelled(part.0, part.1) { spell(part.0, part.1) } else { copy(part.0, part.1) }
        }
        return true
    }

    // MARK: Keyboard shortcuts

    private static let modifiers: Set<Unicode.Scalar> = ["⌘", "⇧", "⌥", "⌃", "⇪"]
    private static let punctuationKeys: [Unicode.Scalar: (String, String)] = [
        ",": ("Comma", "Komma"), ".": ("Period", "Punkt"), "/": ("Slash", "Schrägstrich"), "-": ("Minus", "Minus"), "+": ("Plus", "Plus"),
        "=": ("Equals", "Gleich"), "[": ("Left Bracket", "Eckige Klammer auf"), "]": ("Right Bracket", "Eckige Klammer zu"), "\\": ("Backslash", "Backslash"), "`": ("Backtick", "Backtick"), "?": ("Question Mark", "Fragezeichen")
    ]
    /// "⌘⇧S", "⌘ + ⇧ + S", "⌃⌥→". The whole shortcut is one place on screen.
    private mutating func symbolShortcut() -> Bool {
        guard v.keys[s[i]] != nil else { return false }
        let a = i
        var k = i, names: [String] = [], held = false
        while let name = v.keys[at(k)], names.count < 8 {
            if Self.arrows.contains(s[k]), !held { return false }
            names.append(name)
            held = held || Self.modifiers.contains(s[k])
            k += 1
            while kind(k) == .invisible, k < count { k += 1 }
            let next = joint(k)
            if next > k, v.keys[at(next)] != nil || singleKey(next) != nil { k = next }
        }
        guard held else {
            say(names.joined(separator: " "), a, k); i = k
            return true
        }
        if let (name, end) = singleKey(k) { names.append(name); k = end }
        else if kind(k) == .space, kind(k + 1) == .upper, !isWord(k + 2), at(k + 1) != "I", at(k + 1) != "A", at(k + 2) != "." || isGap(k + 3) {
            names.append(keyName(s[k + 1])); k += 2
        } else if v.code == "en" || v.code == "de", let key = Self.punctuationKeys[at(k)] {
            // "Press ⌘, then" is punctuation. "(⌘,)" can only be the key.
            let next = at(k + 1), isMark = [",", ".", "?"].contains(at(k))
            if isMark ? [")", ",", ".", "\"", "”", "“"].contains(next) : isGap(k + 1) || Self.closers.contains(next) {
                names.append(v.code == "en" ? key.0 : key.1); k += 1
            }
        }
        say(names.joined(separator: " "), a, k); i = k
        return true
    }
    /// The end of a "+" between two keys.
    private func joint(_ k: Int) -> Int {
        let plus = skipSpace(k)
        guard at(plus) == "+" || (plus == k && isDash(k)) else { return k }
        return skipSpace(plus + 1)
    }
    /// The German voice swallows a lone "S" after "Umschalt", but says "Ess" every time.
    private static let germanLetters: [Unicode.Scalar: String] = [
        "A": "Ah", "B": "Beh", "C": "Zeh", "D": "Deh", "E": "Eh", "F": "Eff", "G": "Geh", "H": "Hah", "I": "Ih", "J": "Jott", "K": "Kah", "L": "Ell", "M": "Emm",
        "N": "Enn", "O": "Oh", "P": "Peh", "Q": "Kuh", "R": "Err", "S": "Ess", "T": "Teh", "U": "Uh", "V": "Vau", "W": "Weh", "X": "Ix", "Y": "Ypsilon", "Z": "Zett"
    ]
    private func keyName(_ key: Unicode.Scalar) -> String {
        let name = String(key).uppercased()
        return v.code == "de" ? name.unicodeScalars.first.flatMap { Self.germanLetters[$0] } ?? name : name
    }
    /// A key that is a letter, digit, F-key or a name such as "Tab".
    private func singleKey(_ k: Int) -> (String, Int)? {
        guard isWord(k) else { return nil }
        let end = runEnd(k)
        guard end - k <= 9 else { return nil }
        let name = text(k, end)
        if end - k == 1 { return (keyName(s[k]), end) }
        if let known = v.keyNames[name] { return (known, end) }
        if s[k] == "F", let number = value(k + 1, end), digitsEnd(k + 1) == end, number <= 24 { return ("F \(number)", end) }
        return nil
    }
    /// "Ctrl+C", "Cmd-Shift-P", and "Esc" on its own.
    private mutating func shortcut(_ a: Int, _ e: Int) -> Bool {
        guard kinds[a] == .upper, e - a >= 2, e - a <= 8, "CSOAEWFMUDRTB".unicodeScalars.contains(s[a]), let first = v.keyNames[text(a, e)] else { return false }
        var names = [first], k = e
        while names.count < 6 {
            let next = joint(k)
            let after = at(next)
            guard next > k, let (name, end) = singleKey(next) ?? v.keys[after].map({ ($0, next + 1) }) else { break }
            // "Shift-Taste", "Option-a" and "Tab-1" are ordinary compounds.
            if isDash(k), end - next == 1, kinds[next] != .upper { break }
            names.append(name); k = end
        }
        guard names.count > 1 || ["Esc", "Ctrl", "Cmd", "Strg"].contains(text(a, e)) else { return false }
        say(names.joined(separator: " "), a, k); i = k
        return true
    }

    // MARK: Numbers

    private struct Number {
        var whole: String
        var fraction = ""
        /// The decimal sign as written.
        var sign: Unicode.Scalar = "."
        var grouped = false
        /// An English "1,75" is a decimal only in front of a unit. Otherwise it is a list.
        var needsUnit = false
        var end: Int
        var isPlain: Bool { fraction.isEmpty && !grouped }
        var isOne: Bool { whole == "1" && fraction.isEmpty }
        var amount: Double { Double(whole + "." + (fraction.isEmpty ? "0" : fraction)) ?? 0 }
    }
    private func readNumber(_ a: Int) -> Number {
        let e = digitsEnd(a), sign = at(e)
        var number = Number(whole: text(a, e), end: e)
        guard isDigit(e + 1) else { return number }
        let spaced = sign == "\u{A0}" || sign == "\u{202F}"
        let quoted = sign == "'" || sign == "’"
        guard sign == "." || sign == "," || spaced || quoted else { return number }
        if e - a <= 3, s[a] != "0" {
            var end = e, groups = 0
            while at(end) == sign, digitsEnd(end + 1) - end == 4 { end += 4; groups += 1 }
            let more = at(end) == sign && isDigit(end + 1)
            let decimal: Unicode.Scalar = sign == "." ? "," : sign == "," ? "." : v.group == "," ? "." : ","
            let decimals = at(end) == decimal && isDigit(end + 1) ? digitsEnd(end + 1) : 0
            if groups > 0, !more, sign == v.group || groups > 1 || spaced || quoted || decimals > 0 {
                number.whole = text(a, end).filter(\.isNumber); number.grouped = true; number.end = end
                if decimals > 0 { number.fraction = text(end + 1, decimals); number.sign = decimal; number.end = decimals }
                return number
            }
        }
        guard sign == "." || sign == "," else { return number }
        let end = digitsEnd(e + 1)
        // "1,2,3" and "1.2.3" are not decimals.
        if at(end) == "." || at(end) == ",", isDigit(end + 1) { return number }
        number.fraction = text(e + 1, end); number.sign = sign; number.end = end
        number.needsUnit = sign == v.group && sign == ","
        return number
    }
    private func cardinal(_ digits: String) -> String {
        guard digits.count <= 12, let n = Int(digits) else { return digits.map(String.init).joined(separator: " ") }
        switch v.code {
        case "en": return NumberWords.english(n)
        case "de": return NumberWords.german(standalone: n)
        default: return digits.count > 3 ? NumberWords.romance(n, v.code) ?? digits : digits
        }
    }
    /// The voices read plain integers well, with one exception: the German one says "55" for "450" and "206" for "2026".
    /// It does get small numbers and the years up to 1999 right.
    private func plain(_ digits: String) -> String {
        guard v.code == "de", !digits.hasPrefix("0"), let n = Int(digits), n > 12, !(1_100..<2_000).contains(n) else { return digits }
        return NumberWords.german(standalone: n)
    }
    private func eachDigit(_ digits: String) -> String {
        guard v.code == "en" || v.code == "de" else { return digits.map(String.init).joined(separator: " ") }
        return digits.map { cardinal(String($0)) }.joined(separator: " ")
    }
    private func spoken(_ number: Number) -> String {
        if number.fraction.isEmpty {
            // Long ones are identifiers.
            if !number.grouped, number.whole.count < 7 { return plain(number.whole) }
            return number.grouped || number.whole.hasSuffix("000") ? cardinal(number.whole) : eachDigit(number.whole)
        }
        let sign = number.sign == "," ? v.comma : v.point
        // French, Spanish, Italian and Portuguese read "1,75" as "one comma seventy-five".
        let together = v.code != "en" && v.code != "de" && number.fraction.count == 2 && !number.fraction.hasPrefix("0")
        return cardinal(number.whole) + " \(sign) " + (together ? number.fraction : eachDigit(number.fraction))
    }
    private mutating func say(_ number: Number, _ a: Int, one: String? = nil) {
        if number.isOne, let one { say(one, a, number.end) }
        else if number.isPlain, number.whole.count < 7, plain(number.whole) == number.whole || isPart(a, number.end) { copy(a, number.end) }
        else { say(spoken(number), a, number.end) }
    }
    /// In "3:16" and "24/25" one half in words would read worse than both in digits.
    private func isPart(_ a: Int, _ end: Int) -> Bool {
        let signs: Set<Unicode.Scalar> = [":", "/", ","]
        return (signs.contains(at(a - 1)) && isDigit(a - 2)) || (signs.contains(at(end)) && isDigit(end + 1))
    }
    private func isRange(_ first: Number, _ second: Number, dash: Unicode.Scalar) -> Bool {
        guard !first.needsUnit, !second.needsUnit, at(second.end) != "-", at(second.end) != "–" else { return false }
        let a = first.whole.count, b = second.whole.count
        // "2024–25"
        if a == 4, b == 2, let start = Int(first.whole.suffix(2)), let end = Int(second.whole), first.isPlain, second.isPlain { return end > start }
        if dash == "–" { return a <= 6 && b <= 6 }
        // "3-2" is a score, "555-1234" a phone number, "007-012" an identifier.
        guard first.amount < second.amount, !first.whole.hasPrefix("0") || a == 1 else { return false }
        return b <= 4 && (b - a <= 0 || second.whole.hasSuffix("0") || a <= 2 && b <= 2)
    }

    private mutating func number() {
        let a = i
        guard v.expands else { copy(a, runEnd(a)); return }
        if isKeycap(a) { skip(to: a + (at(a + 1) == "\u{20E3}" ? 2 : 3)); return }
        if date(a) || phone(a) || clock(a) || version(a) || ordinal(a) || fraction(a) || decade(a) || duration(a) || hexadecimal(a) { return }
        quantity(a, readNumber(a))
    }

    private struct Tail { var spoken: String; var start: Int; var end: Int; var one: String?; var joined = false; var dotted = false }

    private mutating func quantity(_ a: Int, _ first: Number) {
        var number = first, dash = 0, start = a
        if isDash(first.end), isDigit(first.end + 1) {
            let second = readNumber(first.end + 1)
            if isRange(first, second, dash: at(first.end)) { dash = first.end; number = second; start = dash + 1 }
        }
        if trailingAmount(number, from: a, second: dash > 0 ? start : nil, first: first) { return }
        let tail = multiplier(number) ?? unit(number)
        if number.needsUnit, tail == nil {
            copy(a, digitsEnd(a)); return
        }
        if dash > 0 {
            say(first, a); say(v.to, dash, dash + 1)
        } else if tail == nil, number.isPlain, isLetter(number.end) {
            // "3D", "4K", "1080p", "7B": the letter has no safe reading.
            copy(a, runEnd(a)); return
        }
        if let tail, tail.spoken == v.times || tail.spoken == v.time, number.isPlain, number.whole.count < 4 { say(v.code == "de" && number.isOne ? "ein" : cardinal(number.whole), start, number.end) }
        else { say(number, start, one: tail?.one) }
        i = number.end
        guard let tail else { return joinRange() }
        if tail.dotted { finishAbbreviation(tail.spoken, tail.start, tail.end, ends: true, joined: tail.joined) }
        else { say(tail.spoken, tail.start, tail.end, joined: tail.joined) }
        i = tail.end
        sayRate()
        joinRange()
    }
    /// The dash in "14:30–16:00" or "10 €–20 €", after the first half was already spoken.
    private mutating func joinRange() {
        guard isDash(i), isDigit(i + 1) || (v.money[String(at(i + 1))] != nil && isDigit(i + 2)), !isDigit(i - 1) || at(i) == "–" || isTime(i + 1) != nil else { return }
        say(v.to, i, i + 1); i += 1
    }

    private static func single(_ magnitude: String) -> String { ["Millionen": "Million", "Milliarden": "Milliarde", "Billionen": "Billion"][magnitude] ?? magnitude }
    private func multiplier(_ number: Number) -> Tail? {
        let k = skipSpace(number.end), c = at(k)
        guard c == "×" || c == "x" else { return nil }
        let next = skipSpace(k + 1)
        if isDigit(next) {
            // "0x1F" was handled before. "1920x1080" is a size, "3 × 4" a product.
            if c == "x", (k > number.end) != (next > k + 1) { return nil }
            return Tail(spoken: k > number.end ? v.times : v.by, start: k, end: k + 1)
        }
        if isWord(k + 1) || (c == "x" && k > number.end) { return nil }
        return Tail(spoken: number.isOne ? v.time : v.times, start: k, end: k + 1)
    }
    private static let unitLetters: Set<Unicode.Scalar> = ["²", "³", "µ", "μ"]
    private func unitEnd(_ k: Int) -> Int {
        var e = k
        while e - k < 9, isLetter(e) || Self.unitLetters.contains(at(e)) { e += 1 }
        return isWord(e) || at(e) == "_" || (["'", "’"].contains(at(e)) && isLetter(e + 1)) ? k : e
    }
    private func unit(_ number: Number) -> Tail? {
        var k = skipSpace(number.end)
        let c = at(k), one = v.code == "de" && number.isOne
        if c == "%", v.code == "de", at(k + 1) == "i", at(k + 2) == "g" { return Tail(spoken: "prozentig" + text(k + 3, runEnd(k + 2)), start: k, end: runEnd(k + 1)) }
        if c == "%" { return Tail(spoken: v.percent, start: k, end: k + 1, one: one ? "ein" : nil) }
        if c == "‰" { return Tail(spoken: v.permille, start: k, end: k + 1, one: one ? "ein" : nil) }
        if c == "°" {
            let scale = skipSpace(k + 1), isScale = !isWord(scale + 1)
            if isScale, at(scale) == "C" { return Tail(spoken: v.degrees + " Celsius", start: k, end: scale + 1, one: one ? "ein" : nil) }
            if isScale, at(scale) == "F" { return Tail(spoken: v.degrees + " Fahrenheit", start: k, end: scale + 1, one: one ? "ein" : nil) }
            return Tail(spoken: number.isOne && v.code == "en" ? "degree" : v.degrees, start: k, end: k + 1, one: one ? "ein" : nil)
        }
        // "16-GB-Karte", "5-km run"
        var hyphenated = false
        if at(k) == "-", k == number.end, isLetter(k + 1), isLetter(k + 2) { k += 1; hyphenated = true }
        let end = unitEnd(k)
        guard end > k else { return nil }
        let name = text(k, end)
        if v.code == "en", !hyphenated, let half = meridiem(k) { return Tail(spoken: half.0, start: k, end: half.1, joined: true, dotted: at(half.1 - 1) == ".") }
        let attached = k == number.end
        if v.code == "en", attached {
            // "5m" may be meters, minutes or millions; "30s" seconds or the thirties.
            if name == "m" || name == "t" || name == "l" { return nil }
            if name == "s", number.isPlain, number.whole.hasSuffix("0"), number.whole.count == 2 || number.whole.count == 4 { return nil }
        }
        if let big = v.magnitudes[name], big != name { return Tail(spoken: number.isOne ? Self.single(big) : big, start: k, end: at(end) == "." ? end + 1 : end, one: "eine", dotted: at(end) == ".") }
        // "Section 10 B"
        if name == "B", !attached { return nil }
        guard let known = v.units[name] else { return nil }
        let single = number.isOne || (hyphenated && v.code == "en")
        var tail = Tail(spoken: single ? known.one : known.many, start: k, end: end)
        if v.code == "de", number.isOne { tail.one = known.feminine ? "eine" : "ein" }
        if at(end) == "/", let (per, after) = rate(end) { tail.spoken += per; tail.end = after }
        else if at(end) == ".", ["min", "Min", "sec", "Sek", "sek", "Std", "hr", "hrs", "mins", "secs", "ft", "lb", "lbs", "oz"].contains(name) { tail.end = end + 1; tail.dotted = true }
        return tail
    }
    /// The "/h" in "km/h", with the slash at `k`.
    private func rate(_ k: Int) -> (String, Int)? {
        let end = unitEnd(k + 1)
        guard end > k + 1 else { return nil }
        let name = text(k + 1, end)
        guard let known = v.units[name] else { return nil }
        if v.code == "it", name == "h" { return (" all'ora", end) }
        return (" \(v.per) \(known.one)", end)
    }
    /// "€/kg" and "$5/month"
    private mutating func sayRate() {
        guard at(i) == "/", isLetter(i + 1) else { return }
        if let (per, after) = rate(i) { say(per, i, after); i = after }
        else if isLetter(i + 3) { say(v.per, i, i + 1); i += 1 }
    }
    private func meridiem(_ k: Int) -> (String, Int)? {
        let c = at(k)
        guard v.code == "en", ["a", "p", "A", "P"].contains(c) else { return nil }
        let spoken = c == "a" || c == "A" ? "A M" : "P M"
        if ["m", "M"].contains(at(k + 1)), !isWord(k + 2) { return (spoken, k + 2) }
        if at(k + 1) == ".", ["m", "M"].contains(at(k + 2)), at(k + 3) == ".", !isWord(k + 4) { return (spoken, k + 4) }
        return nil
    }

    // MARK: Money

    /// "5,50 €", "10–20 USD", "3 Mio. €"
    private mutating func trailingAmount(_ number: Number, from a: Int, second: Int?, first: Number) -> Bool {
        var k = number.end, magnitude: String?
        // "5,– €"
        if at(k) == ",", isDash(k + 1) || at(k + 1) == "—" { k += 2; while isDash(k) { k += 1 } }
        k = skipSpace(k)
        let word = unitEnd(k)
        if word > k, let big = v.magnitudes[text(k, word)] { magnitude = big; k = skipSpace(at(word) == "." ? word + 1 : word) }
        guard let (money, end) = currency(k) else { return false }
        if let second { say(first, a); say(v.to, second - 1, second) }
        let start = second ?? a
        if magnitude == nil, number.isPlain, number.whole.count < 7 {
            say(number, start, one: v.code == "de" ? "ein" : nil)
            say(number.isOne ? money.one : money.many, k, end)
        } else { say(amount(number, money, magnitude, adjective: false), start, end) }
        i = end
        sayRate()
        joinRange()
        return true
    }
    private func currency(_ k: Int) -> (SpeechVocabulary.Money, Int)? {
        if let money = v.money[String(at(k))] { return (money, k + 1) }
        let end = unitEnd(k)
        guard end - k == 3, kind(k) == .upper, let money = v.money[text(k, end)] else { return nil }
        return (money, end)
    }
    private func amount(_ number: Number, _ money: SpeechVocabulary.Money, _ magnitude: String?, adjective: Bool) -> String {
        if let magnitude {
            let count = v.code == "de" && number.isOne ? "eine" : spoken(number)
            return "\(count) \(number.isOne ? Self.single(magnitude) : magnitude) \(adjective ? money.one : money.many)"
        }
        guard number.fraction.count == 2, !money.cents.isEmpty, let cents = Int(number.fraction) else {
            let count = v.code == "de" && number.isOne ? "ein" : spoken(number)
            return "\(count) \(number.isOne || adjective ? money.one : money.many)"
        }
        let whole = Number(whole: number.whole, grouped: number.grouped, end: 0)
        let main = amount(whole, money, nil, adjective: adjective)
        if cents == 0 { return main }
        if number.whole == "0" { return "\(v.code == "de" && cents == 1 ? "ein" : plain(String(cents))) \(cents == 1 ? money.cent : money.cents)" }
        switch v.code {
        case "en": return "\(main) and \(cents) \(cents == 1 ? money.cent : money.cents)"
        case "es": return "\(main) con \(cents)"
        case "it", "pt": return "\(main) e \(cents)"
        default: return "\(main) \(plain(String(cents)))"
        }
    }
    /// "$5", "$1.2M", "$10–$20", "EUR 5". The currency is written first and spoken last, so all words share the whole place.
    private mutating func amount(symbol a: Int, _ e: Int) -> Bool {
        guard let money = v.money[text(a, e)] else { return false }
        let start = skipSpace(e)
        guard isDigit(start) else { return false }
        let adjective = v.code == "en" && ["a", "an"].contains(wordBefore(a))
        var number = readNumber(start), lead = ""
        if isDash(number.end) {
            var next = number.end + 1
            if let (_, after) = currency(next) { next = after }
            if isDigit(next) {
                let second = readNumber(next)
                if next > number.end + 1 || isRange(number, second, dash: at(number.end)) { lead = spoken(number) + " \(v.to) "; number = second }
            }
        }
        var end = number.end, magnitude: String?
        let short: [String: String] = v.code == "en" ? ["k": "thousand", "K": "thousand", "m": "million", "M": "million", "B": "billion", "bn": "billion", "T": "trillion"] : [:]
        let attached = unitEnd(end), spaced = skipSpace(end), wordEnd = unitEnd(spaced)
        if attached > end {
            guard let big = short[text(end, attached)] else { say(lead + amount(number, money, nil, adjective: adjective), a, end); i = end; return true }
            magnitude = big; end = attached
        } else if wordEnd > spaced, let big = v.magnitudes[text(spaced, wordEnd)] { magnitude = big; end = at(wordEnd) == "." && big != text(spaced, wordEnd) ? wordEnd + 1 : wordEnd }
        say(lead + amount(number, money, magnitude, adjective: adjective), a, end)
        i = end
        sayRate()
        return true
    }

    // MARK: Versions, fractions, durations

    private func versionEnd(_ a: Int) -> (parts: [String], end: Int) {
        var parts: [String] = [], k = a
        while true {
            let end = digitsEnd(k)
            parts.append(text(k, end))
            guard at(end) == ".", isDigit(end + 1), parts.count < 12 else { return (parts, end) }
            k = end + 1
        }
    }
    private mutating func version(_ a: Int) -> Bool {
        let (parts, end) = versionEnd(a)
        // "macOS 10.13" is ten point thirteen, "10.13" alone is a decimal.
        let named = parts.count == 2 && ["version", "macos", "ios", "ipados", "watchos", "tvos", "visionos"].contains(wordBefore(a))
        guard parts.count > 2 || named, !readNumber(a).grouped, !isWord(end) else { return false }
        // Four parts are a network address.
        say(parts.map(cardinal).joined(separator: " \(parts.count == 4 ? v.dot : v.point) "), a, end)
        i = end
        if at(i) == "-", isLetter(i + 1) { gap = true; inCode = true; skip(to: i + 1) }
        return true
    }
    /// "v2", "v1.2.3"
    private mutating func versionName(_ a: Int) -> Bool {
        guard isDigit(a + 1) else { return false }
        let (parts, end) = versionEnd(a + 1)
        guard !isWord(end) else { return false }
        if wordBefore(a) != "version" { say(v.code == "de" ? "Version" : ["es": "versión", "it": "versione", "pt": "versão"][v.code] ?? "version", a, end) }
        say(parts.map { parts.count == 1 ? $0 : cardinal($0) }.joined(separator: " \(v.point) "), a, end)
        i = end
        if at(i) == "-", isLetter(i + 1) { gap = true; inCode = true; skip(to: i + 1) }
        return true
    }
    private static let vulgar: [Unicode.Scalar: String] = ["½": "1/2", "⅓": "1/3", "⅔": "2/3", "¼": "1/4", "¾": "3/4", "⅛": "1/8", "⅜": "3/8", "⅝": "5/8", "⅞": "7/8"]
    private func mixedNumber(_ whole: String, _ part: String) -> String? {
        guard let rest = v.mixed[part] else { return nil }
        if v.code == "de", part == "1/2", let n = Int(whole), n < 1_000 { return NumberWords.german(n, final: false) + "einhalb" }
        return "\(cardinal(whole)) \(rest)"
    }
    private mutating func fraction(_ a: Int) -> Bool {
        let e = digitsEnd(a), whole = text(a, e)
        let glyph = skipSpace(e)
        if let part = Self.vulgar[at(glyph)], let spoken = mixedNumber(whole, part) { say(spoken, a, glyph + 1); i = glyph + 1; return true }
        // "1 1/2"
        if e - a <= 3, kind(e) == .space, isDigit(e + 1), at(e + 2) == "/", isDigit(e + 3), !isWord(e + 4), at(e + 4) != "/",
           let spoken = mixedNumber(whole, text(e + 1, e + 4)) { say(spoken, a, e + 4); i = e + 4; return true }
        guard at(e) == "/", isDigit(e + 1) else { return false }
        let end = digitsEnd(e + 1), name = text(a, end)
        guard !isWord(end), at(end) != "/", at(a - 1) != "/" else { return false }
        if name == "24/7" { say("\(cardinal("24")) \(cardinal("7"))", a, end); i = end; return true }
        if ["step", "part", "page", "slide", "chapter", "day", "task", "schritt", "teil", "seite", "folie", "kapitel", "tag", "aufgabe"].contains(wordBefore(a)) {
            copy(a, e); say(v.code == "de" ? "von" : "of", e, e + 1); copy(e + 1, end)
            return true
        }
        guard let spoken = v.fractions[name] else { return false }
        say(spoken, a, end); i = end
        return true
    }
    /// "1990s", "the '80s". Without the apostrophe, "30s" may be seconds.
    private mutating func decade(_ a: Int) -> Bool {
        let e = digitsEnd(a)
        guard v.code == "en", at(e) == "s", !isWord(e + 1), s[e - 1] == "0", let year = value(a, e) else { return false }
        let hasApostrophe = ["'", "’", "‘"].contains(at(a - 1))
        guard (e - a == 4 && (1100...2990).contains(year)) || (e - a == 2 && year >= 20 && hasApostrophe) else { return false }
        if hasApostrophe, let mark = out.last, Self.quotes.contains(mark) { out.removeLast(); length -= 1 }
        say(NumberWords.englishDecade(year), a, e + 1); i = e + 1
        return true
    }
    /// "1h30m", "2m 15s"
    private mutating func duration(_ a: Int) -> Bool {
        var k = a, parts: [(Number, Int, String, Int)] = []
        while isDigit(k), parts.count < 4 {
            let number = Number(whole: text(k, digitsEnd(k)), end: digitsEnd(k)), end = unitEnd(number.end)
            // The unit may be followed directly by the next number, which `unitEnd` rejects.
            var stop = number.end; while isLetter(stop), stop - number.end < 4 { stop += 1 }
            guard stop > number.end, end > number.end || isDigit(stop) else { break }
            let name = text(number.end, stop), full = ["m": "min"][name] ?? name
            guard ["h", "min", "s", "sec"].contains(full), v.units[full] != nil else { break }
            parts.append((number, k, full, stop))
            k = isDigit(stop) ? stop : isDigit(skipSpace(stop)) ? skipSpace(stop) : stop
        }
        guard parts.count > 1, !isWord(parts.last!.3) else { return false }
        for (number, start, name, stop) in parts {
            let unit = v.units[name]!
            say(number, start, one: v.code == "de" ? "eine" : nil)
            say(number.isOne ? unit.one : unit.many, number.end, stop)
            i = stop
        }
        return true
    }
    private mutating func hexadecimal(_ a: Int) -> Bool {
        guard s[a] == "0", at(a + 1) == "x", isWord(a + 2) else { return false }
        let end = runEnd(a + 2)
        guard end - a <= 18 else { return false }
        say(letters(text(a, end)), a, end); i = end
        return true
    }

    // MARK: Phone numbers and other digit groups

    private mutating func phone(_ digits: Int) -> Bool {
        var a = digits
        let plus = at(a - 1) == "+" && !isWord(a - 2)
        var groups: [(Int, Int)] = [], k = a, total = 0, signs = Set<Unicode.Scalar>()
        while isDigit(k), groups.count < 10 {
            let end = digitsEnd(k)
            groups.append((k, end)); total += end - k
            var next = end
            while next - end < 3, [" ", "-", "/", "(", ")", ".", "\u{A0}"].contains(at(next)) { next += 1 }
            guard next > end, isDigit(next) else { break }
            for c in s[end..<next] { signs.insert(c) }
            k = next
        }
        let lengths = groups.map { $0.1 - $0.0 }, end = groups.last!.1
        guard lengths.count > 1 || plus, !isWord(end), total <= 18, !signs.contains(".") || lengths == [3, 3, 4] else { return false }
        let american = lengths == [3, 3, 4] || (lengths == [1, 3, 3, 4] && s[a] == "1")
        let national = lengths.count > 1 && s[a] == "0" && total >= 8 && lengths[0] >= 2 && !signs.contains(".") && lengths[0] + lengths[1] > 3
        let serial = lengths.count > 2 && signs == ["-"] && total >= 7
        guard (plus && total >= 8) || american || national || serial else { return false }
        // The "+" was held back for this.
        // "(555) 123" has no words in brackets, only a digit group.
        if at(digits - 1) == "(", out.last == "(" { out.removeLast(); length -= 1; if out.last == " " { out.removeLast(); length -= 1; gap = true } }
        if plus { a -= 1; say(v.plus, a, a + 1) }
        for (index, group) in groups.enumerated() {
            say(eachDigit(text(group.0, group.1)) + (index < groups.count - 1 ? "," : ""), group.0, group.1)
        }
        i = end
        return true
    }

    // MARK: Times and dates

    private func isTime(_ a: Int) -> (hour: Int, minute: Int, second: Int?, end: Int)? {
        let e = digitsEnd(a)
        let sign = at(e)
        guard e - a <= 2, let hour = value(a, e), hour <= 24, digitsEnd(e + 1) == e + 3, let minute = value(e + 1, e + 3), minute < 60 else { return nil }
        if sign == "." {
            guard v.code == "de" || v.code == "en" else { return nil }
            let next = skipSpace(e + 3)
            let isClock = v.code == "de" ? at(next) == "U" && at(next + 1) == "h" && at(next + 2) == "r" : meridiem(next) != nil
            return isClock ? (hour, minute, nil, e + 3) : nil
        }
        if sign == "h", v.code == "fr", !isWord(e + 3) { return (hour, minute, nil, e + 3) }
        guard sign == ":", !isWord(e + 3) || meridiem(e + 3) != nil else { return nil }
        if at(e + 3) == ":", digitsEnd(e + 4) == e + 6, let second = value(e + 4, e + 6), second < 60, at(e + 6) != ":" { return (hour, minute, second, e + 6) }
        return at(e + 3) == ":" && isDigit(e + 4) ? nil : (hour, minute, nil, e + 3)
    }
    private mutating func clock(_ a: Int) -> Bool {
        guard let (hour, minute, second, close) = isTime(a) else { return ratio(a) }
        var end = close
        let next = skipSpace(end)
        var phrase: String
        switch v.code {
        case "en":
            phrase = NumberWords.english(hour)
            let half = meridiem(next)
            if minute == 0, second == nil { if half == nil { phrase += hour == 0 ? " hundred" : " o'clock" } }
            else { phrase += (minute < 10 ? " oh " : " ") + NumberWords.english(minute) }
            if let second { phrase += (second < 10 ? " oh " : " ") + NumberWords.english(second) }
            say(phrase, a, end)
            i = end
            if let half {
                if at(half.1 - 1) == "." { finishAbbreviation(half.0, next, half.1, ends: true, joined: true) }
                else { say(half.0, next, half.1, joined: true); i = half.1 }
            }
            joinRange()
            return true
        case "de":
            let named = text(next, min(next + 3, count)) == "Uhr" && !isWord(next + 3)
            // "3:16" may be a score or a verse. Only a full clock reading or a word like "um" makes it a time.
            guard named || digitsEnd(a) - a == 2 || ["um", "ab", "bis", "gegen", "seit", "von", "vor", "nach"].contains(wordBefore(a)) else { return false }
            if named { end = next + 3 }
            phrase = NumberWords.german(hour, final: false) + " Uhr" + (minute > 0 || second != nil ? " " + NumberWords.german(minute) : "")
            if let second { phrase += " und " + (second == 1 ? "eine Sekunde" : NumberWords.german(second) + " Sekunden") }
        case "fr": phrase = "\(hour) \(hour == 1 ? "heure" : "heures")" + (minute > 0 ? " \(minute)" : "")
        case "es": phrase = "\(hour)" + (minute > 0 ? " y \(minute)" : " horas")
        case "it": phrase = "\(hour)" + (minute > 0 ? " e \(minute)" : "")
        default: phrase = "\(hour)" + (minute > 0 ? " e \(minute)" : " horas")
        }
        if let second, v.code != "de" { phrase += " \(second)" }
        say(phrase, a, end)
        i = end
        joinRange()
        return true
    }
    /// "16:9". Two digits behind the colon could be a time, so only one is safe.
    private mutating func ratio(_ a: Int) -> Bool {
        let e = digitsEnd(a)
        guard v.code == "en" || v.code == "de", e - a <= 4, at(e) == ":", digitsEnd(e + 1) == e + 2, !isWord(e + 2), at(e + 2) != ":", at(a - 1) != ":" else { return false }
        copy(a, e); say(v.code == "de" ? "zu" : "to", e, e + 1); copy(e + 1, e + 2)
        return true
    }

    private func month(_ k: Int) -> (Int, Int)? {
        guard isLetter(k) else { return nil }
        let end = runEnd(k)
        guard end - k <= 10, let month = v.monthNames[text(k, end)] else { return nil }
        // "27. Dez. 2026"
        return (month, at(end) == "." && end - k <= 4 && v.months[month - 1] != text(k, end) ? end + 1 : end)
    }
    private mutating func date(_ a: Int) -> Bool {
        let e = digitsEnd(a), sign = at(e)
        guard sign == "-" || sign == "." || sign == "/" else { return false }
        let second = e + 1, secondEnd = digitsEnd(second)
        guard secondEnd - second == 2 || secondEnd - second == 1, let middle = value(second, secondEnd) else { return false }
        let third = secondEnd + 1, end = digitsEnd(third), closed = at(secondEnd) == sign
        var day = 0, month = 0, year = ""
        if e - a == 4, sign != ".", closed, end > third, let last = value(third, end), (1000...2999).contains(value(a, e) ?? 0), !isDigit(end), end - third <= 2 {
            (day, month, year) = (last, middle, text(a, e))
            // "2026-12-27T14:30"
            guard at(end) != sign, !isWord(end) || (at(end) == "T" && isDigit(end + 1)) else { return false }
        } else if e - a <= 2, closed, end - third == 4 || (end - third == 2 && sign == "." && v.code != "en" && e - a == 2 && secondEnd - second == 2), !isWord(end), at(end) != sign || !isDigit(end + 1), let first = value(a, e) {
            year = text(third, end)
            (day, month) = (first, middle)
            if sign == "/" && v.code == "en" {
                // 3/4/2026 is March in America and April in Britain. Leave it.
                if middle > 12 { (day, month) = (middle, first) } else if first <= 12 { return false }
            }
            if sign == "-" && v.code == "en" && first <= 12 && middle <= 12 { return false }
        } else if v.code == "de", sign == ".", closed, end == third, e - a <= 2, let first = value(a, e), !isLetter(third),
                  ["am", "vom", "zum", "bis", "dem", "den", "der", "und"].contains(wordBefore(a)) || (isDash(a - 1) && recentEnding(a) != nil) {
            // "am 27.12." without a year
            guard (1...31).contains(first), (1...12).contains(middle) else { return false }
            let ending = germanEnding(a, isMonth: true)!
            say(NumberWords.germanOrdinal(first) + ending + " " + v.months[middle - 1], a, third)
            lastOrdinal = (ending, third)
            i = third
            if endsSentence(at: third, likely: true) { put(".") }
            joinRange()
            return true
        }
        guard (1...31).contains(day), (1...12).contains(month) else { return false }
        let name = v.months[month - 1]
        switch v.code {
        case "en": say("\(name) \(day), \(year)", a, end)
        case "de":
            let ending = germanEnding(a, isMonth: true)!
            say("\(NumberWords.germanOrdinal(day))\(ending) \(name) \(plain(year))", a, end)
            lastOrdinal = (ending, end)
        case "fr": say("\(day == 1 ? "premier" : String(day)) \(name) \(year)", a, end)
        case "it": say("\(day == 1 ? "primo" : String(day)) \(name) \(year)", a, end)
        default: say("\(day) de \(name) de \(year)", a, end)
        }
        i = at(end) == "T" ? end + 1 : end
        if at(end) == "T" { gap = true }
        joinRange()
        return true
    }

    private static let prepositions: Set<String> = ["in", "an", "auf", "aus", "bei", "mit", "nach", "seit", "von", "vor", "zu", "während", "ab", "hinter", "unter", "über", "neben", "zwischen", "wegen", "trotz", "ende", "anfang", "mitte"]
    /// The ending of a spoken German ordinal follows the word before it. Without one, only a date has a safe ending.
    private func germanEnding(_ a: Int, isMonth: Bool) -> String? {
        let before = wordBefore(a)
        switch before {
        case "am", "vom", "zum", "zur", "beim", "im", "dem", "den", "des", "diesem", "diesen", "jedem", "jeden", "einem", "einen", "ihrem", "seinem", "meinem", "unserem": return "en"
        case "ab", "bis", "seit", "nach", "vor": return isMonth ? "en" : nil
        case "der": return Self.prepositions.contains(secondWordBefore) ? "en" : "e"
        case "die", "das", "diese", "dieses", "dieser", "jede", "jedes", "jeder": return "e"
        case "und", "oder": return recentEnding(a) ?? (isMonth ? "er" : nil)
        case "" where isDash(a - 1): return recentEnding(a) ?? (isMonth ? "er" : nil)
        default: return isMonth ? "er" : nil
        }
    }
    private func recentEnding(_ a: Int) -> String? { lastOrdinal.flatMap { a - $0.end <= 24 ? $0.ending : nil } }
    private mutating func ordinal(_ a: Int) -> Bool {
        let e = digitsEnd(a)
        guard e - a <= 4, let n = value(a, e), n > 0 else { return false }
        if v.code == "en" {
            guard e - a <= 3, isLetter(e), isLetter(e + 1), !isWord(e + 2) else { return false }
            let right = (11...13).contains(n % 100) ? "th" : [1: "st", 2: "nd", 3: "rd"][n % 10] ?? "th"
            guard text(e, e + 2).lowercased() == right else { return false }
            say(NumberWords.englishOrdinal(n), a, e + 2); i = e + 2
            return true
        }
        if v.code == "fr", n == 1, e == a + 1 {
            let suffix = text(e, unitEnd(e))
            guard suffix == "er" || suffix == "re" else { return false }
            say(suffix == "er" ? "premier" : "première", a, e + 2); i = e + 2
            return true
        }
        guard v.code == "de", at(e) == ".", e - a <= 3 else { return false }
        let next = skipSpaces(e + 1)
        func finish(_ ending: String) -> Bool {
            say(NumberWords.germanOrdinal(n) + ending, a, e + 1); i = e + 1
            lastOrdinal = (ending, e + 1)
            return true
        }
        if n <= 31, let (month, end) = month(next) {
            let result = finish(germanEnding(a, isMonth: true)!)
            say(v.months[month - 1], next, end); i = end
            if at(end - 1) == ".", endsSentence(at: end, likely: true) { put(".") }
            return result
        }
        // "27.–29. Dezember", "3. und 4. Mai"
        var second = next
        let dashed = next == e + 1 && isDash(next) && isDigit(next + 1)
        if dashed { second = next + 1 }
        else if next > e + 1, isLetter(next), ["und", "oder", "bis"].contains(text(next, runEnd(next))) { second = skipSpaces(runEnd(next)) }
        if second > next, isDigit(second) {
            let stop = digitsEnd(second), after = skipSpaces(stop + 1)
            guard at(stop) == "." else { return false }
            let isDate = month(after) != nil || (dashed && isDigit(stop + 1))
            guard let ending = germanEnding(a, isMonth: isDate), isDate || kind(after) == .upper else { return false }
            _ = finish(ending)
            if dashed {
                say(v.to, next, next + 1); i = second
                // The second day takes the same ending as the first.
                let stem = value(second, stop) ?? 0
                if let (month, end) = month(after), stem > 0 {
                    say(NumberWords.germanOrdinal(stem) + ending, second, stop + 1); say(v.months[month - 1], after, end); i = end
                }
            }
            return true
        }
        guard next > e + 1, kind(next) == .upper, kind(next + 1) == .lower || Self.numberedNames.contains(text(next, runEnd(next))) || (at(runEnd(next)) == "-" && isLetter(runEnd(next) + 1)), !SpeechVocabulary.germanStarters.contains(text(next, runEnd(next))), let ending = germanEnding(a, isMonth: false) else { return false }
        return finish(ending)
    }

    /// "Der 1. FC", "im 3. OG", "die 2. WM". So does "der 75. NATO-Gipfel". Other capitals more often begin a sentence: "Es ist die 7. RTL zeigt …"
    private static let numberedNames: Set<String> = ["FC", "FFC", "FSV", "SC", "SV", "TSV", "OG", "UG", "WM", "EM", "CD", "DVD", "LP", "PC", "LKW", "PKW", "DFB", "SMS"]

    // MARK: Symbols

    private static let arrows: Set<Unicode.Scalar> = ["←", "→", "↑", "↓", "▲", "▼", "◀", "▶"]
    private func run(of c: Unicode.Scalar) -> Int { var e = i; while at(e) == c { e += 1 }; return e }
    private mutating func say(symbol phrase: String, length: Int = 1) { say(phrase, i, i + length); i += length }

    private mutating func symbol() {
        let c = s[i], a = i, next = at(i + 1)
        if isKeycap(i) { skip(to: i + (next == "\u{20E3}" ? 2 : 3)); return }
        switch c {
        case "!" where next == "=" && v.expands:
            let end = at(i + 2) == "=" ? i + 3 : i + 2
            say(v.unequal, a, end); i = end
            return
        case "(" where next == ")" && isWord(i - 1):
            // "call()"
            skip(to: i + 2); return
        case "/" where isDigit(i - 1) && isDigit(i + 1):
            // A date, a fraction, a page: only the reader knows.
            punctuation(); return
        case "!", "?":
            var end = i; while at(end) == "!" || at(end) == "?" { end += 1 }
            punctuation()
            if let other = s[i..<end].first(where: { $0 != c }) { put(other) }
            i = end
            return
        case ".":
            let end = run(of: c)
            // Dot leaders in a table of contents.
            if end - i > 3 { gap = true; skip(to: end); return }
            if inCode, next == "/" || next == "." { gap = true; skip(to: end); return }
            if end == i + 1, isLetter(i + 1) || (inCode && isDigit(i + 1)), v.expands, dotted(a) { return }
            // ".5"
            if end == i + 1, isDigit(i + 1), isGap(i - 1), v.expands { say(symbol: v.point); return }
            for _ in i..<end { punctuation() }
            return
        case "-", "–", "—", "−", "\u{2011}":
            dash(); return
        default: break
        }
        if !v.expands, "%&+=@§/".unicodeScalars.contains(c) || c.properties.generalCategory == .currencySymbol { punctuation(); return }
        guard kinds[i] == .symbol || "/\\#&%*@§†‡•·′″{}".unicodeScalars.contains(c) else { punctuation(); return }
        if v.expands, expandSymbol(c) { return }
        // Brackets around code, Markdown marks, emoji, bullets and pictures make no sound.
        if isWord(i - 1), ["/", "\\", "_", "|", "<", ">", "=", "+", "&", "~", "^", "@"].contains(c) { gap = true }
        skip(to: i + 1)
    }
    private mutating func dotted(_ a: Int) -> Bool {
        let end = runEnd(a + 1), written = text(a + 1, end), ending = written.lowercased()
        let hidden = !isWord(a - 1) && (inCode || kinds[a + 1] == .lower) && (isGap(a - 1) || at(a - 1) == "/" || at(a - 1) == "`")
        let isFile = isWord(a - 1) && SpeechVocabulary.fileTypes.contains(ending) && (written == ending || written == ending.uppercased()) && (end - a > 2 || inCode)
        let isCall = isWord(a - 1) && at(end) == "(" && kinds[a + 1] == .lower
        guard hidden || isFile || isCall || (inCode && isWord(a - 1)) else { return false }
        say(v.dot, a, isFile ? end : a + 1)
        i = a + 1
        if isFile {
            let spelled = !Self.hasVowel(ending.uppercased()) || ["py", "cpp"].contains(ending)
            say(spelled ? letters(ending) : ending, a, end, joined: spelled)
            i = end
            // "main.swift:42"
            if at(i) == ":", isDigit(i + 1) { gap = true; skip(to: i + 1) }
        }
        return true
    }
    private mutating func dash() {
        let c = s[i], a = i
        let end = run(of: c), before = isGap(i - 1) || ["(", "[", "\"", "„", "="].contains(at(i - 1)) || (at(i - 1) == "“" && v.code != "de")
        if c == "-", at(end) == ">" { _ = pauseHere(end - i + 1); return }
        // "Nord-⏎Süd" is one word on two lines, and so is "up-⏎to-date".
        if c == "-", end == i + 1, isLetter(i - 1), let next = lineAfterHyphen(i), !isConjunction(next) || at(runEnd(next)) == "-" {
            beginWrappedLine(at: next); punctuation(); i = next
            return
        }
        // Rules made of dashes, and the dashes in front of a command line flag.
        if end - i > 2 { gap = true; skip(to: end); return }
        if c == "-", before, isLetter(end) { skip(to: end); return }
        if v.expands, c == "−" || c == "-" || c == "–", end == i + 1, isDigit(end) {
            if before || (c == "−" && !isWord(i - 1)) { say(v.minus, a, end); i = end; return }
            if c == "−" { say(v.minus, a, end); i = end; return }
        }
        // "-$5"
        if v.expands, before, end == i + 1, c != "—", v.money[String(at(end))] != nil, isDigit(end + 1) { say(v.minus, a, end); i = end; return }
        if inCode, isWord(i - 1), isWord(end) { gap = true; skip(to: end); return }
        // "UTF-16" and "PDF-only" read better as separate words after spelled letters.
        if c != "—", isWord(end), spelledEnd == a || (isDigit(end) && isAllCaps(last.0, last.1) && last.1 == a) { gap = true; skip(to: end); return }
        if end == i + 2, c == "-" {
            // The typewriter dash.
            if gap, out.last != nil { put(" ") }
            gap = false; put("–"); i = end
            return
        }
        if c == "\u{2011}" { gap = false; put("-"); i = end; return }
        for _ in i..<end { punctuation() }
    }
    private static let digitlike: [Unicode.Scalar: Int] = ["¹": 1, "²": 2, "³": 3]
    private mutating func expandSymbol(_ c: Unicode.Scalar) -> Bool {
        let a = i, next = at(i + 1), before = isGap(i - 1)
        let nextValue = skipSpace(i + 1), numbers = isDigit(nextValue)
        if v.keys[c] != nil {
            if symbolShortcut() { return true }
            // "press ← or →" names a key. "File → Export" is a step.
            let near = [wordBefore(i), text(skipSpaces(i + 1), runEnd(skipSpaces(i + 1))).lowercased()]
            guard near.contains(where: { ["press", "or", "and", "key", "keys", "arrow", "drücke", "oder", "und", "taste"].contains($0) }) else {
                return pauseHere()
            }
            say(symbol: v.keys[c]!); return true
        }
        if let part = Self.vulgar[c], let spoken = v.fractions[part] { say(symbol: spoken); return true }
        if v.money[String(c)] != nil {
            if amount(symbol: a, a + 1) { return true }
            guard before, isGap(i + 1) || Self.closers.contains(next) else { return false }
            say(symbol: v.money[String(c)]!.one); return true
        }
        switch c {
        case "&":
            if next == "&" { say(symbol: v.and, length: 2) } else { say(symbol: v.and) }
        case "·", "•":
            // "Home · About"
            guard before, isGap(i + 1), words.count > lineWords else { return false }
            return pauseHere()
        case "|":
            guard next == "|" else { return before && isGap(i + 1) && words.count > lineWords ? pauseHere() : false }
            say(symbol: v.or, length: 2)
        case "%": say(symbol: v.percent)
        case "@":
            guard isWord(i + 1) else { return false }
            say(symbol: v.at)
        case "§":
            let end = next == "§" ? i + 2 : i + 1
            say(end > i + 1 ? v.sections : v.section, a, end); i = end
        case "#", "№":
            guard isDigit(nextValue), c == "№" || nextValue == i + 1 else { return false }
            say(symbol: v.number)
        case "+":
            // A phone number says its own plus.
            if isDigit(i + 1), !isWord(i - 1) { i += 1; if phone(i) { return true }; i -= 1 }
            // "2+2", "a + b", "Disney+"
            guard isDigit(i + 1) || isWord(i - 1) || (before && isGap(i + 1) && !out.isEmpty) else { return false }
            say(symbol: v.plus)
        case "±": say(symbol: v.plusMinus)
        case "×":
            guard numbers || isWord(skipSpace(i + 1)) else { return false }
            say(symbol: v.times)
        case "*":
            guard numbers, isDigit(i - 1) || (kind(i - 1) == .space && isDigit(i - 2)) else { return false }
            say(symbol: v.times)
        case "÷": say(symbol: v.divided)
        case "^":
            guard isWord(i - 1), isWord(i + 1) else { return false }
            say(symbol: v.power)
        case "~", "≈":
            guard numbers, c == "≈" || !isWord(i - 1) else { return false }
            say(symbol: v.about)
        case "=":
            let end = run(of: c)
            guard end - i <= 3, !out.isEmpty, lineWords < words.count else { gap = true; skip(to: end); return true }
            if next == ">" { return pauseHere(2) }
            say(v.equals, a, end); i = end
        case "≠": say(symbol: v.unequal)
        case "≤": say(symbol: v.atMost)
        case "≥": say(symbol: v.atLeast)
        case "<":
            if next == "=" { say(symbol: v.atMost, length: 2); return true }
            guard numbers else { return false }
            say(symbol: v.less)
        case ">":
            if next == "=" { say(symbol: v.atLeast, length: 2); return true }
            if at(i - 1) == "-" { return false }
            guard numbers, before || isDigit(i - 1) else { return before && isGap(i + 1) ? pauseHere() : false }
            say(symbol: v.more)
        case "²", "³":
            // One letter is a variable, a word before it has a footnote.
            guard isWord(i - 1), !isLetter(i - 2) else { return false }
            say(symbol: c == "²" ? v.squared : v.cubed)
        default: return false
        }
        return true
    }
    /// A step in a path like "File → Export" gets the pause that the symbol shows.
    private mutating func pauseHere(_ length: Int = 1) -> Bool {
        let next = skipSpaces(i + length)
        if let end = out.last, Kind.of(end).isWord || Self.quotes.contains(end), next < count, kinds[next] != .newline { put(",") }
        gap = true; i += length
        return true
    }
}
