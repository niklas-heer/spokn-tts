import FluidAudio
import Foundation

/// Supertonic reads letters only. It has no dictionary and no phonemes, so whatever it gets wrong has to
/// be written in another way. Only the voice sees this text: the screen, the marks and the word timer
/// keep the original spelling.
nonisolated enum SupertonicText {
    static func prepared(_ text: String, language: String) -> String {
        let plain = plain(text)
        return language == "de" ? GermanRespelling.shared.apply(plain) : plain
    }

    /// FluidAudio speaks 5 % faster than the model by default. In German that costs clarity: at the model's own
    /// speed about an eighth fewer words come out wrong. In English it makes no difference.
    static func speed(for language: String) -> Float { language == "de" ? 1 : Supertonic3Constants.defaultSpeed }

    /// Characters the model has no token for, and what to write instead. It would stumble over each of them.
    static let replacements: [Unicode.Scalar: String] = [
        "„": "\"", "“": "\"", "”": "\"", "‟": "\"", "«": "\"", "»": "\"", "″": "\"",
        "‚": "\"", "‹": "\"", "›": "\"", "‘": "'", "’": "'", "‛": "'", "′": "'", "ʼ": "'", "´": "'", "`": "'",
        "‐": "-", "‑": "-", "‒": "-", "–": "-", "—": "-", "―": "-", "−": "-",
        "ẞ": "ß", "\u{2028}": " ", "\u{2029}": " ", "\u{AD}": "", "\u{200B}": "", "\u{200C}": "", "\u{200D}": "", "\u{2060}": "", "\u{FEFF}": ""
    ]
    static func plain(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0.value > 0x7F || $0 == "`" || $0 == "'" }) else { return text }
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            // FluidAudio swallows the space in front of an apostrophe, so no word may open with one: "du 'nen", "'no'".
            if ["‘", "’", "'", "‚", "‛", "`", "´"].contains(scalar), result.last.map({ !$0.properties.isAlphabetic && !("0"..."9").contains($0) }) ?? true { continue }
            if let other = replacements[scalar] { result.append(contentsOf: other.unicodeScalars) } else { result.append(scalar) }
        }
        return String(result)
    }
}

/// Spellings that make Supertonic say a loanword the way Germans do.
///
/// To add a word, write "Word = Spelling" into the table. Listen to it first, or measure it as described
/// in docs/embedded-voices.md: many spellings that look right sound worse.
nonisolated struct GermanRespelling: Sendable {
    /// `*` stands for more letters: "*Update*" would also cover "Updates" and "Softwareupdate". Without it only the
    /// word itself counts, because "Burger" must not touch "Hamburger". Rows with a capital inside, such as "GmbH",
    /// match exactly. All others also match in lower case, in capitals and at the start of a sentence.
    /// The longest word wins. "Kaffeeservice" stands here to stay as it is, and "*Server*" would be in "Wasserverbrauch".
    static let table = """
    AfD = Ah-Eff-Deh
    *Airbag* = Ärbäck
    Arrangement* = Arrangschemang
    *Backup* = Bäckapp
    Baguette* = Ba-Gett
    Balance* = Balangse
    Barbecue* = Babikjuh
    Baseline* = Behslein
    beige = besch
    beinhalten = beh-inhalten
    Bestseller* = Best-Seller
    Bouillon* = Buljong
    Brunch* = Branntsch
    *Budget* = Büdscheh
    Burger = Börger
    Cache = Käsch
    Cappuccino* = Kaputschino
    Champagner* = Schampanjer
    *Champignon* = Schampinjong
    Champion* = Tschempjen
    *Chance* = Schongse
    Chat = Tschett
    chatten = tschätten
    *Chauffeur* = Schofför
    Chaussee = Schosseh
    Cholera* = Kolera
    Choreografie* = Koreografie
    *Coaching* = Kohtsching
    *Code = Kohd
    *Codes = Kohds
    Cognac* = Konjak
    Coup = Kuh
    Courage = Kurasche
    Cousin = Kusäng
    Coworking* = Ko-Wörking
    Croissant* = Kroassang
    Deadline* = Dettlein
    Debugging* = Diebaging
    Default* = Difolt
    Dessert* = Dessär
    *Detail* = Detai
    Detaillist* = Detaillist
    Donut* = Doh-Natt
    Drainage* = Drenasche
    Duisburg* = Düsburg
    Engagement* = Angaschmang
    engagiert* = angaschiert
    Etage* = Etasche
    Fake* = Fehk
    Fan = Fän
    Fans = Fäns
    *Feature* = Fietscher
    *Feuilleton = Föjetong
    *Filet = Fileh
    *Filets = Filehs
    Firewall* = Feierwoll
    Fondue* = Fondü
    Foul = Faul
    Fouls = Fauls
    Framework* = Frehmwörk
    Frauenchor = Frauenkor
    Freelancer* = Frihlänser
    Gadget* = Gedschett
    Gage = Gasche
    *Garage* = Garahsche
    *Gelee = Scheleh
    Genie = Schenih
    Genre* = Schangre
    Gentleman* = Dschentlmänn
    GmbH = Geh-Emm-Beh-Hah
    Gnocchi* = Njokki
    Goethe* = Göte
    Gouda* = Gauda
    *Handy* = Händi
    *Hashtag* = Häschtäck
    Hattrick* = Hättrick
    Image = Immitsch
    *Ingenieur* = Inschenjör
    IT = Eiti
    Jalousie* = Schalusie
    Jazz* = Dschäss
    Jet = Dschett
    joggen = dschoggen
    Jongleur* = Schonglöhr
    *Jubiläum* = Jubilä-um
    Jury* = Schüri
    *Kampagne* = Kammpannje
    Kompagnon* = Kompanjong
    Laptop* = Läpptopp
    Lasagne* = Lasannje
    Lifestyle* = Leifsteil
    Lounge* = Laundsch
    Malheur* = Malör
    *Management* = Männitschment
    *Manager* = Männitscher
    *Medaille* = Medall-je
    Medaillon* = Medaljong
    Michael* = Micha-el
    *Milieu* = Miljöh
    Muffin* = Maffin
    News = Njuhs
    Nuance* = Nü-angse
    Orange* = Orangsche
    *Pipeline* = Peiplein
    Portemonnaie* = Portmonee
    *Premiere* = Prömjäre
    Pub = Pabb
    Quiche* = Kisch
    *Quiz = Kwiss
    Ragout* = Raguh
    Ranking* = Renking
    Rapper = Räpper
    Rappern = Räppern
    *Recherche* = Reschärsche
    *recherchieren = reschärschieren
    *recherchiert* = reschärschiert
    recyceln = rießeikeln
    recycelt = rießeikelt
    *Regisseur* = Reschissör
    *Release* = Ri-Lies
    Remake* = Rimehk
    Renaissance* = Renässangs
    Rendezvous* = Rongdewu
    *Reportage* = Reportasche
    *Restaurant* = Restorang
    *Restaurants = Restorangs
    *Sabotage* = Sabotasche
    *Saison* = Sesong
    *Sandwich* = Säntwitsch
    *Sauce* = Soße
    Scan = Skenn
    *scannen = skennen
    Scans = Skenns
    Server* = Sörver
    *Server = Sörver
    *Servern = Sörvern
    *Servers = Sörvers
    *Service* = Sörvis
    Kaffeeservice* = Kaffeeservice
    Porzellanservice* = Porzellanservice
    Speiseservice* = Speiseservice
    Tafelservice* = Tafelservice
    Teeservice* = Teeservice
    Single = Singl
    Soest* = Sohst
    Spam = S-pämm
    *Spionage* = Schpionasche
    Startup* = Stahrtapp
    *Steak* = Stehk
    *surfen = sörfen
    Tablet = Tebblett
    Tablets = Tebbletts
    Taille* = Tallje
    Talkshow* = Tockschoh
    Teenager* = Tinehtscher
    Teint* = Teng
    Terrain* = Terräng
    *Theater* = Teh-ater
    Thriller* = Sriller
    Timeline* = Teimlein
    Touchscreen* = Tatsch-Skrien
    Trainee* = Trehnie
    *Trainer* = Träner
    *Trainerin* = Tränerin
    *trainieren = tränieren
    *trainiert* = träniert
    *Trikot* = Triko
    *Update* = Apdeht
    updaten = apdehten
    *Updates = Apdäits
    User* = Juser
    Vignette* = Vinjette
    Viper* = Wieper
    WLAN = Welan
    Workflow* = Wörkfloh
    Workout* = Wörk-aut
    Workshop* = Wörkschop
    Zivilcourage = Zivilkurasche
    """
    /// Abbreviations in capitals without a vowel can only be spelled out. These have one and are spelled out too.
    static let spelled: Set<String> = ["CPU", "GPU", "HIV", "DSGVO", "ADHS", "ADAC", "FAQ", "SAP", "URL", "EDV", "ARD", "API", "CDU", "BKA", "EM", "NGO", "ID", "GEZ", "IBM", "AOK", "IHK", "IG", "LED", "KI", "EZB", "OP", "USB"]
    /// Right as they are, said in English, or no abbreviations at all.
    static let asWritten: Set<String> = ["CD", "CSS", "CT", "DDR", "DFB", "DNS", "FDP", "NDR", "SPD", "SSD", "SSH", "TNT", "BBC", "CNN", "DJ", "JFK", "LGBT", "LGBTQ", "MTV", "NBC", "DR", "NR", "ST", "STR", "MR", "MRS", "JR", "HM", "PSST", "PST"]
    /// The names of the letters. "Peh-Deh-Eff" comes out right where "PDF" turns into "pidiäff".
    static let letters: [Character: String] = [
        "A": "Ah", "B": "Beh", "C": "Zeh", "D": "Deh", "E": "Eh", "F": "Eff", "G": "Geh", "H": "Hah", "I": "Ih", "J": "Jott", "K": "Kah", "L": "Ell", "M": "Emm",
        "N": "Enn", "O": "Oh", "P": "Peh", "Q": "Kuh", "R": "Err", "S": "Ess", "T": "Teh", "U": "Uh", "V": "Fau", "W": "Weh", "X": "Iks", "Y": "Üpsilon", "Z": "Zett"
    ]

    static let shared = GermanRespelling()

    private struct Entry { let spelling: String, opensLeft: Bool, opensRight: Bool }
    /// By lower case spelling, except for names in capitals.
    private let entries: [String: [Entry]]
    private let longest: Int
    private let shortest: Int

    init(table: String = Self.table) {
        var entries: [String: [Entry]] = [:]
        for row in table.split(separator: "\n") {
            let sides = row.components(separatedBy: " = ")
            guard sides.count == 2 else { continue }
            let word = sides[0].trimmingCharacters(in: CharacterSet(charactersIn: "* "))
            entries[Self.isName(word) ? word : word.lowercased(), default: []].append(Entry(spelling: sides[1].trimmingCharacters(in: .whitespaces), opensLeft: sides[0].hasPrefix("*"), opensRight: sides[0].hasSuffix("*")))
        }
        self.entries = entries
        longest = entries.keys.map(\.count).max() ?? 0; shortest = entries.keys.map(\.count).min() ?? 0
    }
    /// "GmbH", "WLAN", "IT"
    private static func isName(_ word: String) -> Bool { word.dropFirst().contains(where: \.isUppercase) }

    func apply(_ text: String) -> String {
        // Words, and what stands in front of, between and behind them.
        var words: [String] = [], gaps = [""], isInside = false
        for character in text {
            if character.isLetter {
                if !isInside { words.append(""); isInside = true }
                words[words.count - 1].append(character)
            } else {
                if isInside { gaps.append(""); isInside = false }
                gaps[gaps.count - 1].append(character)
            }
        }
        if isInside { gaps.append("") }
        return words.indices.reduce(into: gaps[0]) { $0 += respell($1, of: words, gaps) + gaps[$1 + 1] }
    }
    private func respell(_ index: Int, of words: [String], _ gaps: [String]) -> String {
        let word = words[index], previous = index > 0 ? words[index - 1] : ""
        // "Second chance of the day" is English and stays English.
        if isInEnglish(index, of: words, gaps) { return word }
        // "example Punkt IT" is an address.
        if Self.isName(word), previous != "Punkt", previous != "DO" {
            if let entry = entries[word]?.first { return entry.spelling }
            if word.last == "s", let entry = entries[String(word.dropLast())]?.first { return entry.spelling + "s" }
        }
        // "MP3" and "H264" stay as they are.
        let touchesNumber = gaps[index].last?.isNumber == true || gaps[index + 1].first?.isNumber == true
        if !touchesNumber, let letters = spelledOut(word, after: previous) { return letters }
        let isShouted = word.count > 3 && word.allSatisfy(\.isUppercase)
        return replaceParts(isShouted ? word.prefix(1) + word.dropFirst().lowercased() : word) ?? word
    }
    /// Whether one of the three words before or after is English, in the same sentence and the same quotation.
    private func isInEnglish(_ index: Int, of words: [String], _ gaps: [String]) -> Bool {
        func ends(_ gap: String) -> Bool { gap.contains("\"") || gap.contains(where: \.isWhitespace) && gap.contains { ".!?:;".contains($0) } }
        // The "on" in "Add-on" and the "at" in "orf.at" are parts of something else.
        func isEnglish(_ k: Int) -> Bool {
            Self.english.contains(words[k]) && [k, k + 1].allSatisfy { $0 == 0 || $0 == words.count || gaps[$0].contains { $0.isWhitespace || $0 == "\"" } }
        }
        var k = index
        while k > 0, index - k < 3, !ends(gaps[k]) { k -= 1; if isEnglish(k) { return true } }
        k = index
        while k < words.count - 1, k - index < 3, !ends(gaps[k + 1]) { k += 1; if isEnglish(k) { return true } }
        return false
    }
    /// Little words no German sentence has. "Do." is a Thursday and "IS" an abbreviation.
    private static let english: Set<String> = {
        let clear = "the of and this that with for you your my our his their are from".split(separator: " ")
        return Set(clear.flatMap { [String($0), $0.capitalized, $0.uppercased()] } + ["is", "to", "at", "by", "it", "It", "on", "be", "we", "We", "do", "not", "need"])
    }()

    private func spelledOut(_ word: String, after previous: String) -> String? {
        let isPlural = word.count > 2 && word.hasSuffix("s"), name = isPlural ? String(word.dropLast()) : word
        guard (2...5).contains(name.count), name.allSatisfy({ Self.letters[$0] != nil }), !Self.isRoman(name, after: previous) else { return nil }
        guard Self.spelled.contains(name) || !Self.asWritten.contains(name) && !name.contains(where: { "AEIOUY".contains($0) }) else { return nil }
        return name.map { Self.letters[$0]! }.joined(separator: "-") + (isPlural ? "s" : "")
    }
    /// "Ludwig XV.", "Kapitel XL" and "MMXX" are numbers. "Größe XL" isn't, and neither is "CD".
    private static func isRoman(_ name: String, after previous: String) -> Bool {
        guard name.wholeMatch(of: /M{0,3}(CM|CD|D?C{0,3})(XC|XL|L?X{0,3})(IX|IV|V?I{0,3})/) != nil else { return false }
        return name.allSatisfy { "XVI".contains($0) } || name.count > 3 || numbered.contains(previous)
    }
    private static let numbered: Set<String> = ["Kapitel", "Teil", "Band", "Buch", "Jahr", "Abschnitt", "Artikel", "Paragraf", "Paragraph", "Akt", "Szene", "Nummer", "Nr", "Folge", "Phase", "Psalm", "Gesang"]
    /// Replaces the longest known part, then looks at what is left and right of it.
    private func replaceParts(_ word: String) -> String? {
        let letters = Array(word), lower = letters.map { Character($0.lowercased().count == 1 ? $0.lowercased() : String($0)) }
        guard letters.count >= shortest, shortest > 0, letters.count <= 80 else { return nil }
        for length in stride(from: min(longest, letters.count), through: shortest, by: -1) {
            for start in 0...(letters.count - length) {
                let end = start + length
                guard let rows = entries[String(lower[start..<end])] else { continue }
                let left = String(letters[..<start]), right = String(letters[end...])
                // A scrap of one or two letters is no word: "Decoder" is not a code.
                guard let entry = rows.first(where: { row in
                    (left.isEmpty || row.opensLeft && (left.count > 2 || Self.prefixes.contains(left.lowercased())))
                        && (right.isEmpty || row.opensRight && Self.goesOn(right.lowercased(), after: lower[end - 1]))
                }) else { continue }
                let spelling = letters[start].isUppercase ? entry.spelling.prefix(1).uppercased() + entry.spelling.dropFirst() : entry.spelling.prefix(1).lowercased() + entry.spelling.dropFirst()
                return (left.isEmpty ? "" : replaceParts(left) ?? left) + spelling + (right.isEmpty ? "" : replaceParts(right) ?? right)
            }
        }
        return nil
    }
    private static func goesOn(_ rest: String, after last: Character) -> Bool {
        // "spammen" is no "Spam", but "Restauranttermin" is a "Restaurant".
        endings.contains(rest) || rest.count > 2 && !(rest.first == last && doubled.contains(String(rest.dropFirst()))) && !derivations.contains(where: rest.hasPrefix)
    }
    /// "getrainiert", "abscannen"
    private static let prefixes: Set<String> = ["ge", "an", "ab", "un"]
    private static let doubled: Set<String> = ["en", "er", "ern", "ers", "erin", "end", "ende", "t", "te", "ten", "in"]
    private static let endings: Set<String> = ["s", "n", "e", "en", "er", "es", "in"]
    /// They change how the word before them sounds: "Saison" but "saisonal", "Budget" but "budgetieren".
    private static let derivations = ["al", "är", "ier", "lier", "nier", "ist", "ur", "ag", "ade", "ate", "ell", "ine", "llor"]
}
