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

/// Spellings that make Supertonic say a loanword the way Germans do.
///
/// To add a word, write "Word = Spelling" into the table. Listen to it first, or measure it as described
/// in docs/embedded-voices.md: many spellings that look right sound worse.
nonisolated struct GermanRespelling: Sendable {
    /// `*` stands for more letters: "*Update*" would also cover "Updates" and "Softwareupdate". Without it only the
    /// word itself counts, because "Burger" must not touch "Hamburger". Rows with a capital inside, such as "GmbH",
    /// match exactly. All others also match in lower case, in capitals and at the start of a sentence.
    static let table = """
    AfD = Ah-Eff-Deh
    *Airbag* = Ärbäck
    *Akquise* = Akwise
    Arrangement* = Arrongschemong
    *Atelier* = Atellieh
    *Backup* = Bäckapp
    Baguette* = Baggett
    Balance* = Balangse
    Bandage* = Bandasche
    Barbecue* = Babikjuh
    Baseline* = Behslein
    beige = besch
    beinhalten = beh-inhalten
    Bestseller* = Best-Seller
    *Billard* = Billjart
    *Blamage* = Blamasche
    Bluetooth* = Bluhtuhs
    Bouillon* = Buljong
    *Bronze* = Brong-se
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
    chatten = tschetten
    *Chauffeur* = Schofför
    Chaussee = Schosseh
    Cholera* = Kolera
    Choreografie* = Koreografie
    *Coaching* = Kohtsching
    *Code = Kohd
    *Codes = Kohds
    Cognac* = Konjak
    Collage* = Kollasche
    Coup = Kuh
    *Courage = Kurasche
    Cousin = Kusäng
    Coworking* = Ko-Wörking
    Croissant* = Kroassong
    Deadline* = Dettlein
    Debugging* = Diebagging
    Default* = Difolt
    Dessert* = Dessär
    *Detail* = Detai
    Donut* = Doh-Natt
    Drainage* = Drenasche
    Duisburg* = Düsburg
    Engagement* = Anggaschemang
    engagiert* = angaschiert
    Espresso* = Ess-Presso
    Etage* = Etasche
    Fake* = Fehk
    Fan = Fän
    Fans = Fäns
    *Feature* = Fihtscher
    *Feuilleton = Föjetong
    Filet* = Fileh
    Firewall* = Feierwoll
    Fondue* = Fondü
    Foul* = Faul
    Framework* = Frehmwörk
    Frauenchor = Frauenkor
    Freelancer* = Frielänser
    Gadget* = Gedschett
    Gage = Gasche
    Gangster* = Gängster
    *Garage* = Garahsche
    *Gelee = Scheleh
    Genie = Schenih
    Genre* = Schangre
    Gentleman* = Dschentlmänn
    *Giro* = Schiro
    GmbH = Geh-Emm-Beh-Hah
    Gnocchi* = Njokki
    Goethe* = Göte
    Gouda* = Gauda
    *Handy* = Händi
    *Hashtag* = Häschtäck
    Hattrick* = Hättrick
    Image = Immitsch
    *Ingenieur* = Inschenjör
    international* = internatzional
    IT = Eiti
    Jalousie* = Schalusie
    Jazz* = Dschäss
    Jet = Dschett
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
    *Massage* = Massasche
    *Medaille* = Medall-je
    Medaillon* = Medaljong
    Michael* = Micha-el
    *Milieu* = Miljöh
    Muffin* = Maffin
    Networking* = Nettwörking
    News = Njuhs
    Newsroom* = Njuhs-ruhm
    Nuance* = Nü-angse
    Orange* = Orangsche
    Pager = Peh-dscher
    *Passage* = Passasche
    *Pavillon* = Pawiljong
    Petroleum* = Petroleh-um
    *Pipeline* = Peiplein
    Portemonnaie* = Portmoneh
    *Premiere* = Prömjäre
    Prestige* = Prestiesche
    Pub = Pabb
    Quiche* = Kisch
    *Quiz = Kwiss
    Ragout* = Raguh
    Ranking* = Renking
    Rapper* = Räpper
    Rate = Rahte
    *Recherche* = Reschärsche
    *recherchieren = reschärschieren
    *recherchiert* = reschärschiert
    recyceln = rießeikeln
    recycelt = rießeikelt
    *Regisseur* = Reschissör
    *Release* = Rielies
    Remake* = Riemehk
    Renaissance* = Renässangs
    Rendezvous* = Rongdewu
    *Reportage* = Reportasche
    responsiv* = ress-ponsief
    *Restaurant* = Restohrong
    *Restaurants* = Restorangs
    *Sabotage* = Sabotasche
    *Saison* = Sesong
    *Sandwich* = Säntwitsch
    *Sauce* = Soße
    Scan = Skenn
    *scannen = skennen
    Scans = Skenns
    *Serviceteam* = Service-Tiem
    Single = Singl
    Smoothie* = Smuhssi
    Soest* = Sohst
    Spam* = S-pämm
    *Spionage* = Schpionasche
    Startup* = Stahrtapp
    *Steak* = Stehk
    Stunt* = Stannt
    *surfen = sörfen
    Tablet = Tebblett
    Tablets = Tebbletts
    Taille* = Talie
    Talkshow* = Tockschoh
    Teenager* = Tinehtscher
    Teint* = Teng
    Terrain* = Tereng
    *Theater* = Teh-ater
    Thriller* = Sriller
    Timeline* = Teimlein
    Touchscreen* = Tatsch-Skrien
    Trainee* = Trehnie
    *Trainer* = Tränner
    *Trainerin* = Tränerin
    *trainieren = tränieren
    *trainiert* = träniert
    *Trikot* = Triko
    *Update* = Apdeht
    updaten = apdehten
    *Updates* = Abdehts
    User* = Juser
    Vignette* = Vinjette
    Viper* = Wieper
    *Volleyball* = Wolliball
    WLAN = Welan
    Workflow* = Wörkfloh
    Workout* = Wörk-aut
    Workshop* = Wörkschop
    """
    /// Abbreviations in capitals without a vowel can only be spelled out. These have one and are spelled out too.
    static let spelled: Set<String> = ["CPU", "GPU", "HIV", "DSGVO", "ADHS", "ADAC", "FAQ", "SAP", "URL", "EDV", "ARD", "API", "CDU", "BKA", "EM", "NGO", "ID", "GEZ", "IBM", "AOK", "IHK", "IG", "LED", "KI", "EZB", "OP", "USB"]
    /// Right as they are, said in English, or no abbreviations at all.
    static let asWritten: Set<String> = ["CD", "CSS", "CT", "DDR", "DFB", "DNS", "FDP", "NDR", "SPD", "SSD", "SSH", "TNT", "BBC", "CNN", "DJ", "JFK", "LGBT", "LGBTQ", "MTV", "NBC", "DR", "NR", "ST", "STR"]
    /// The names of the letters. "Peh-Deh-Eff" comes out right where "PDF" turns into "pidiäff".
    static let letters: [Character: String] = [
        "A": "Ah", "B": "Beh", "C": "Zeh", "D": "Deh", "E": "Eh", "F": "Eff", "G": "Geh", "H": "Hah", "I": "Ih", "J": "Jott", "K": "Kah", "L": "Ell", "M": "Emm",
        "N": "Enn", "O": "Oh", "P": "Peh", "Q": "Kuh", "R": "Err", "S": "Ess", "T": "Teh", "U": "Uh", "V": "Fau", "W": "Weh", "X": "Iks", "Y": "Üpsilon", "Z": "Zett"
    ]

    static let shared = GermanRespelling()

    private struct Entry { let spelling: String, opensLeft: Bool, opensRight: Bool }
    /// By lower case spelling, except for names in capitals.
    private let entries: [String: Entry]
    private let longest: Int
    private let shortest: Int

    init(table: String = Self.table) {
        var entries: [String: Entry] = [:]
        for row in table.split(separator: "\n") {
            let sides = row.components(separatedBy: " = ")
            guard sides.count == 2 else { continue }
            let word = sides[0].trimmingCharacters(in: CharacterSet(charactersIn: "* "))
            entries[Self.isName(word) ? word : word.lowercased()] = Entry(spelling: sides[1].trimmingCharacters(in: .whitespaces), opensLeft: sides[0].hasPrefix("*"), opensRight: sides[0].hasSuffix("*"))
        }
        self.entries = entries
        longest = entries.keys.map(\.count).max() ?? 0; shortest = entries.keys.map(\.count).min() ?? 0
    }
    /// "GmbH", "WLAN", "IT"
    private static func isName(_ word: String) -> Bool { word.dropFirst().contains(where: \.isUppercase) }

    func apply(_ text: String) -> String {
        var result = "", word = "", previous: Character = " "
        for character in text {
            if character.isLetter { word.append(character); continue }
            if !word.isEmpty { result += respell(word, after: previous, before: character); word = "" }
            result.append(character); previous = character
        }
        return result + (word.isEmpty ? "" : respell(word, after: previous, before: " "))
    }
    private func respell(_ word: String, after previous: Character, before next: Character) -> String {
        if let entry = entries[word], Self.isName(word) { return entry.spelling }
        // "MP3" and "H264" stay as they are.
        if !previous.isNumber, !next.isNumber, let letters = spelledOut(word) { return letters }
        let isShouted = word.count > 3 && word.allSatisfy(\.isUppercase)
        return replaceParts(isShouted ? word.prefix(1) + word.dropFirst().lowercased() : word) ?? word
    }
    private func spelledOut(_ word: String) -> String? {
        let isPlural = word.count > 2 && word.hasSuffix("s"), name = isPlural ? String(word.dropLast()) : word
        guard (2...5).contains(name.count), name.allSatisfy({ Self.letters[$0] != nil }) else { return nil }
        // "Ludwig XV." is a number.
        guard Self.spelled.contains(name) || !Self.asWritten.contains(name) && !name.contains(where: { "AEIOUY".contains($0) }) && !name.allSatisfy({ "XV".contains($0) }) else { return nil }
        return name.map { Self.letters[$0]! }.joined(separator: "-") + (isPlural ? "s" : "")
    }
    /// Replaces the longest known part, then looks at what is left and right of it.
    private func replaceParts(_ word: String) -> String? {
        let letters = Array(word), lower = letters.map { Character($0.lowercased().count == 1 ? $0.lowercased() : String($0)) }
        guard letters.count >= shortest, shortest > 0 else { return nil }
        for length in stride(from: min(longest, letters.count), through: shortest, by: -1) {
            for start in 0...(letters.count - length) {
                let end = start + length
                guard let entry = entries[String(lower[start..<end])] else { continue }
                let left = String(letters[..<start]), right = String(letters[end...])
                // A scrap of one or two letters is no word: "Decoder" is not a code.
                guard left.isEmpty || entry.opensLeft && left.count > 2, right.isEmpty || entry.opensRight && Self.goesOn(right.lowercased()) else { continue }
                let spelling = letters[start].isUppercase ? entry.spelling.prefix(1).uppercased() + entry.spelling.dropFirst() : entry.spelling.prefix(1).lowercased() + entry.spelling.dropFirst()
                return (left.isEmpty ? "" : replaceParts(left) ?? left) + spelling + (right.isEmpty ? "" : replaceParts(right) ?? right)
            }
        }
        return nil
    }
    private static func goesOn(_ rest: String) -> Bool {
        endings.contains(rest) || rest.count > 2 && !derivations.contains(where: rest.hasPrefix)
    }
    private static let endings: Set<String> = ["s", "n", "e", "en", "er", "es", "in"]
    /// They change how the word before them sounds: "Saison" but "saisonal", "Budget" but "budgetieren".
    private static let derivations = ["al", "är", "ier", "lier", "nier", "ist", "ur", "ag", "ade", "ate"]
}
