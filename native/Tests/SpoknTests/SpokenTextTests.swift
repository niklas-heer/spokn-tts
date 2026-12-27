import Testing
import Foundation
@testable import Spokn

@Suite nonisolated struct SpokenTextTests {
    struct Example: Sendable, CustomTestStringConvertible {
        let language: String, source: String, text: String
        init(_ language: String, _ source: String, _ text: String) { self.language = language; self.source = source; self.text = text }
        var testDescription: String { "\(language): \(source)" }
    }
    /// "spoken words|source characters" for every word.
    private static func mapping(_ source: String, _ language: String) -> [String] {
        let spoken = SpokenText(source, language: language)
        return spoken.words.map {
            (spoken.text as NSString).substring(with: $0.spoken) + "|" + (source as NSString).substring(with: $0.source)
        }
    }

    // MARK: Expected text

    static let english: [Example] = [
        // Shortcuts
        .init("en", "Press ⌘⇧S. Then ⌥⌘V, ⌃C, ⎋, ⏎ or ⇥.", "Press Command Shift S. Then Option Command V, Control C, Escape, Return or Tab."),
        .init("en", "⌘ + ⇧ + 4, ⌘-S, ⌘→ and ⌘F5", "Command Shift 4, Command S, Command Right Arrow and Command F 5"),
        .init("en", "Settings (⌘,) opens. Use ⌘, then click.", "Settings (Command Comma) opens. Use Command, then click."),
        .init("en", "Ctrl+C, Cmd-Shift-P, or Esc to dismiss. Shift-click.", "Control C, Command Shift P, or Escape to dismiss. Shift-click."),
        .init("en", "Press ↑ or ↓. File → Export", "Press Up Arrow or Down Arrow. File, Export"),
        // Multipliers
        .init("en", "2× playback at 1.75×, 0.5x or 1,75×", "two times playback at one point seven five times, zero point five times or one point seven five times"),
        .init("en", "1920×1080 and 1920x1080, 3 × 4", "1920 by 1080 and 1920 by 1080, three times 4"),
        // Numbers
        .init("en", "Version 0.4.0, v1.2.3 and v2", "Version zero point four point zero, version one point two point three and version 2"),
        .init("en", "macOS 10.13, but 3.14", "mac O S ten point thirteen, but three point one four"),
        .init("en", "1.2.3-beta.1 at 192.168.0.1", "one point two point three beta dot 1 at one hundred ninety-two dot one hundred sixty-eight dot zero dot one"),
        .init("en", "1,234 or 1,234,567.89 or 1.234.567 or 1.234,5", "one thousand two hundred thirty-four or one million two hundred thirty-four thousand five hundred sixty-seven point eight nine or one million two hundred thirty-four thousand five hundred sixty-seven or one thousand two hundred thirty-four point five"),
        .init("en", "50%, 50 % and 12.5%", "50 percent, 50 percent and twelve point five percent"),
        .init("en", "10-12 people, 10–12, 5–10 %, 2019-2021, 2024–25", "10 to 12 people, 10 to 12, 5 to 10 percent, 2019 to 2021, 2024 to 25"),
        .init("en", "The 3rd, 21st, 12th and 100th", "The third, twenty-first, twelfth and one hundredth"),
        .init("en", "the 1990s and the ’80s", "the nineteen nineties and the eighties"),
        .init("en", "1/2 cup, 3/4, 2½, 1 1/2, 24/7, step 2/3", "one half cup, three quarters, two and a half, one and a half, twenty-four seven, step 2 of 3"),
        .init("en", "Call +49 711 1234567 or (555) 123-4567.", "Call plus four nine, seven one one, one two three four five six seven or five five five, one two three, four five six seven."),
        // Money and units
        .init("en", "$5, $5.50, $1, $0.99, $1.2M, $5 million", "5 dollars, 5 dollars and 50 cents, 1 dollar, 99 cents, one point two million dollars, 5 million dollars"),
        .init("en", "a $100 bill, $10–$20, 20 €, EUR 5, $5/month, -$5", "a 100 dollar bill, 10 to 20 dollars, 20 euros, 5 euros, 5 dollars per month, minus 5 dollars"),
        .init("en", "512 GB, 1 GB, 450MB, 16-GB card, 5 ms", "512 gigabytes, 1 gigabyte, 450 megabytes, 16 gigabyte card, 5 milliseconds"),
        .init("en", "120 km/h, 20 °C, -5 °C, 3.5 kWh, 100 MB/s", "120 kilometers per hour, 20 degrees Celsius, minus 5 degrees Celsius, three point five kilowatt hours, 100 megabytes per second"),
        .init("en", "1h30m or 5 min. later", "1 hour 30 minutes or 5 minutes later"),
        // Times and dates
        .init("en", "At 14:30, 2:05 pm, 9am, 9:00, 10:30am", "At fourteen thirty, two oh five P M, 9 A M, nine o'clock, ten thirty A M"),
        .init("en", "Until 5 p.m. The end. At 5 p.m. today.", "Until 5 P M. The end. At 5 P M today."),
        .init("en", "2026-12-27, 12/27/2026, 27.12.2026", "December 27, 2026, December 27, 2026, December 27, 2026"),
        .init("en", "A 16:9 screen", "A 16 to 9 screen"),
        // Abbreviations and acronyms
        .init("en", "e.g. this, i.e. that, etc. And approx. 5 vs. No. 6 w/o p. 7", "for example this, that is that, et cetera. And approximately 5 versus number 6 without page 7"),
        .init("en", "The API's TTS, HTML, EU, APIs, UTF-16 and MP3", "The A P I's T T S, H T M L, E U, A P I's, U T F 16 and M P 3"),
        .init("en", "In the US and the U.S. Army", "In the U S and the U S Army"),
        // Addresses and code
        .init("en", "See https://www.example.com/a?b=1, example.org. Mail jane.doe@example.com!", "See example dot com, example dot org. Mail jane dot doe at example dot com!"),
        .init("en", "http://localhost:3000/x", "localhost 3000"),
        .init("en", "/usr/local/bin, ~/.zshrc, src/main.swift:42, README.md", "usr local bin, dot zshrc, src main dot swift 42, README dot M D"),
        .init("en", "`make --dry-run -v` calls fooBar(), foo_bar and NSTextStorage", "make dry run v calls foo Bar, foo bar and N S Text Storage"),
        .init("en", "a = b, a != b, x == 5, 5 < 6, >= 3, 2 + 2, C++, C#", "a equals b, a not equal to b, x equals 5, 5 less than 6, at least 3, 2 plus 2, C plus plus, C sharp"),
        .init("en", "R&D, ~5, ±2, #1, §5, iCloud+", "R and D, about 5, plus or minus 2, number 1, section 5, iCloud plus"),
        // Silence
        .init("en", "Great job 🎉! Hi 👩🏽‍💻 there (🎉) ok 🇩🇪", "Great job! Hi there ok"),
        .init("en", "1️⃣ First **bold** _it_ | cell | Wait!!! What?!?!", "First bold it, cell, Wait! What?!"),
        .init("en", "Soft\u{AD}hyphen zero\u{200B}width\u{FEFF}", "Softhyphen zerowidth"),
        .init("en", "Intro ........ 5 ---- end", "Intro 5 end"),
        .init("en", "🎉 ••• ---", ""), .init("en", "", ""), .init("en", " \n\t ", ""), .init("en", "...!?", ""),
        // Lines
        .init("en", "Heading\nSome text here.\n\n• One\n\t•\tTwo\n- [x] done\n1. Foo\n2. Bar", "Heading. Some text here. One. Two. done. 1. Foo. 2. Bar"),
        .init("en", "Name\tAge\nBob\t5", "Name Age. Bob 5"),
        .init("en", "# Title\r\ntext", "Title. text"),
        .init("en", "“Quoted heading”\n\nThe list:\n- a", "“Quoted heading”. The list: a")
    ]
    static let german: [Example] = [
        .init("de", "Drücke ⌘⇧S, ⌥→, Strg+C oder Esc.", "Drücke Befehl Umschalt Ess, Wahl Rechtspfeil, Steuerung Zeh oder Escape."),
        .init("de", "Mit 2× oder 1,75×, einmal 1×", "Mit zwei mal oder eins Komma sieben fünf mal, einmal ein mal"),
        .init("de", "Version 0.3.0 benötigt 450 MB, 1 GB oder 2,5 GB.", "Version null Punkt drei Punkt null benötigt vierhundertfünfzig Megabyte, ein Gigabyte oder zwei Komma fünf Gigabyte."),
        .init("de", "1.234 und 1.234.567,89 und 3,14", "tausendzweihundertvierunddreißig und eine Million zweihundertvierunddreißigtausendfünfhundertsiebenundsechzig Komma acht neun und drei Komma eins vier"),
        .init("de", "Am 27. Dezember, der 27. Dezember, 27. Dezember 2026", "Am siebenundzwanzigsten Dezember, der siebenundzwanzigste Dezember, siebenundzwanzigster Dezember zweitausendsechsundzwanzig"),
        .init("de", "am 27.12.2026, bis 31.12. und 2026-01-01", "am siebenundzwanzigsten Dezember zweitausendsechsundzwanzig, bis einunddreißigsten Dezember und ersten Januar zweitausendsechsundzwanzig"),
        .init("de", "vom 27.–29. Dezember, vom 27.–29.12.2026, am 1. und 2. Mai", "vom siebenundzwanzigsten bis neunundzwanzigsten Dezember, vom siebenundzwanzigsten bis neunundzwanzigsten Dezember zweitausendsechsundzwanzig, am ersten und zweiten Mai"),
        .init("de", "Im 19. Jahrhundert, die 3. Woche, in der 3. Woche", "Im neunzehnten Jahrhundert, die dritte Woche, in der dritten Woche"),
        .init("de", "Um 14:30 Uhr, 9:05 Uhr, 14.30 Uhr, 14:30–16:00 Uhr, 9–17 Uhr", "Um vierzehn Uhr dreißig, neun Uhr fünf, vierzehn Uhr dreißig, vierzehn Uhr dreißig bis sechzehn Uhr, 9 bis siebzehn Uhr"),
        .init("de", "50 %, 1 %, 100%ig, 5 km/h, 20 °C, 1 h, 3,5 kWh", "fünfzig Prozent, ein Prozent, hundert prozentig, 5 Kilometer pro Stunde, zwanzig Grad Celsius, eine Stunde, drei Komma fünf Kilowattstunden"),
        .init("de", "5 €, 5,50 €, 1 €, 0,99 €, 3 Mio. €, 1 Mrd. Euro, 5 €/Monat", "5 Euro, 5 Euro fünfzig, ein Euro, neunundneunzig Cent, 3 Millionen Euro, eine Milliarde Euro, 5 Euro pro Monat"),
        .init("de", "z. B. hier, d.h. dort, u. a. so, bzw. ca. 5, Nr. 5, S. 12", "zum Beispiel hier, das heißt dort, unter anderem so, beziehungsweise circa 5, Nummer 5, Seite 12"),
        .init("de", "Äpfel usw. Danach mehr. Äpfel usw. Birnen", "Äpfel und so weiter. Danach mehr. Äpfel und so weiter Birnen"),
        // This voice says acronyms best as they are written, and larger numbers best in words.
        .init("de", "EU, PDF-Datei, WLAN, GmbH, DSGVO, macOS, UTF-16", "EU, PDF-Datei, WLAN, GmbH, DSGVO, macOS, UTF sechzehn"),
        .init("de", "12 Regeln, 42 Bilder, 450 Gäste, Raum 101, 1999 und 2026", "12 Regeln, zweiundvierzig Bilder, vierhundertfünfzig Gäste, Raum hunderteins, 1999 und zweitausendsechsundzwanzig"),
        .init("de", "jane@example.com und https://www.example.de/pfad", "jane ät example Punkt com und example Punkt DE"),
        .init("de", "0711 123456, 1½ Stunden, 16:9, §5", "null sieben eins eins, eins zwei drei vier fünf sechs, eineinhalb Stunden, 16 zu 9, Paragraf 5"),
        .init("de", "Überschrift\nGrüße 👩🏽‍💻 & Küsse", "Überschrift. Grüße und Küsse"),
        .init("de", "Der 1. FC Köln, im 2. OG", "Der erste FC Köln, im zweiten OG"),
        // Words cut at the end of a line
        .init("de", "Die Kranken-\nversicherung und die Donau\u{AD}\n  dampf\u{2010}\r\nschifffahrt", "Die Krankenversicherung und die Donaudampfschifffahrt"),
        .init("de", "Ein- und Ausgang, Vor-\nund Nachteile, be- \noder entladen", "Ein- und Ausgang, Vor- und Nachteile, be- oder entladen"),
        .init("de", "Nord-\nSüd, E-\nMail, PDF-\nfähig, UTF-\n8", "Nord-Süd, E-Mail, PDF-fähig, UTF-8"),
        .init("de", "Ein Haus -\nund ein Garten-\n\nzaun", "Ein Haus - und ein Garten- zaun")
    ]
    static let others: [Example] = [
        .init("fr", "Le 27/12/2026 à 14h30, 2×, 1,75×, 512 Go, 5,50 €, ⌘⇧S", "Le 27 décembre 2026 à 14 heures 30, 2 fois, 1 virgule 75 fois, 512 gigaoctets, 5 euros 50, Commande Majuscule S"),
        .init("fr", "L’API, p. ex. ici, 50 %", "L’API, par exemple ici, 50 pour cent"),
        .init("es", "El 27/12/2026, 2×, 1,75×, 50 %, ⌘⇧S", "El 27 de diciembre de 2026, 2 veces, 1 coma 75 veces, 50 por ciento, Comando Mayúsculas S"),
        .init("it", "5 km/h, 2×, 50%, ad es. 1.234", "5 chilometri all'ora, 2 volte, 50 per cento, ad esempio milleduecentotrentaquattro"),
        .init("pt", "27/12/2026, 2×, 512 GB, 5,50 €", "27 de dezembro de 2026, 2 vezes, 512 gigabytes, 5 euros e 50"),
        .init("de-CH", "2 %", "2 Prozent"), .init("en_US", "2 %", "2 percent"),
        // No vocabulary: clean up, but add no foreign words.
        .init("nl", "Dit is 50% van 1.2.3 🎉 ⌘S\n\nKop", "Dit is 50% van 1.2.3 S. Kop")
    ]
    static let wrapped: [Example] = [
        .init("en", "The infor-\nmation is well-\nknown and forty-\ntwo", "The information is well-known and forty-two"),
        .init("en", "The organi-\nsation uses evi-\ndence-based medicine and colour-\nful kilo-\nmetres", "The organisation uses evidence-based medicine and colourful kilometres"),
        .init("en", "An up-\nto-date, one-\nto-one, black-\nand-white guide", "An up-to-date, one-to-one, black-and-white guide"),
        .init("en", "Both pre-\nand post-war care, more-or-\nless, by an act-\nor", "Both pre- and post-war care, more-or-less, by an actor"),
        .init("fr", "Un va-\net-vient constant", "Un va-et-vient constant"),
        .init("nl", "Wat zijn de voor-\nen nadelen", "Wat zijn de voor- en nadelen"),
        .init("sv", "Vilka för-\noch nackdelar", "Vilka för- och nackdelar"),
        .init("de", "Wir feiern den 75. NATO-Gipfel und die 2. WM in Folge", "Wir feiern den fünfundsiebzigsten NATO-Gipfel und die zweite WM in Folge"),
        .init("en", "He works part-\ntime for low-\nincome families of his brother-\nin-law", "He works part-time for low-income families of his brother-in-law"),
        .init("en", "Walk in-\nto the pho-\nto studio, the act-\nor and the govern-\nment's plan-\net", "Walk into the photo studio, the actor and the government's planet"),
        .init("de", "Die Werk-\nstatt, das Kon-\nto und die Frau-\nen", "Die Werkstatt, das Konto und die Frauen"),
        .init("de", "Die Kranken-\u{A0}\nversicherung", "Die Krankenversicherung"),
        .init("de", "Die Lottozahl ist die 7. RTL zeigt es. Der 1. FC spielt.", "Die Lottozahl ist die 7. RTL zeigt es. Der erste FC spielt."),
        .init("fr", "La possi-\nbilité existe, dit-\nil", "La possibilité existe, dit-il"),
        .init("fr", "L’infor-\nmation", "L’information"),
        .init("nl", "De ver-\nzekering", "De verzekering")
    ]
    @Test func aWordOnTwoLinesKeepsItsPlace() {
        #expect(Self.mapping("Die Kranken-\nversicherung zahlt", "de") == ["Die|Die", "Krankenversicherung|Kranken-\nversicherung", "zahlt|zahlt"])
        #expect(Self.mapping("Vor-\nund", "de") == ["Vor|Vor", "und|und"])
    }
    @Test func aCutInsideAnExpressionIsNoticed() {
        func inside(_ text: String, _ language: String = "de") -> Bool {
            let border = text.firstIndex(of: "|")!.utf16Offset(in: text)
            return SpokenText.isInsideExpression(text.replacingOccurrences(of: "|", with: "") as NSString, at: border, language: language)
        }
        for text in ["am 27. |Dezember", "z.\u{202F}|B. Milch", "z. B. |Milch", "ca. |30 Euro", "10 |MB", "Johann S. |Bach", "J. |R. R. Tolkien", "Prof. |Dr. Meier", "Kranken-\n|versicherung", "500 v. |Chr."] {
            #expect(inside(text), "\(text)")
        }
        for text in ["Das waren 27. |Dann ging er.", "Plan B. |Dann weiter.", "Brot usw. |Danach mehr.", "Ein- |und Ausgang", "Er kam. |Sie ging.", "Satz eins, |Satz zwei"] {
            #expect(!inside(text), "\(text)")
        }
        #expect(inside("See No. |5", "en")); #expect(!inside("Vitamin C. |It helps", "en"))
    }
    @Test func expressionsStayTogetherForTheEngine() {
        #expect(SpokenText("Mit 1,75× und ⌘S", language: "de").phrased == "Mit eins\u{A0}Komma\u{A0}sieben\u{A0}fünf mal und Befehl\u{A0}Ess")
        #expect(SpokenText("Ganz ohne", language: "de").phrased == "Ganz ohne")
    }
    @Test func aSignedNumberWithZerosIsNoPhoneNumber() {
        #expect(SpokenText("The signed value is +00001234.", language: "en").text.contains("signed value"))
    }
    /// Copied text can be anything. Whatever it is, the reader neither crashes nor loses its place.
    @Test(arguments: ["en", "de", "fr", "es", "it", "pt", "ja", "xx"]) func anyTextIsSpeakable(language: String) {
        let pieces = ["0", "00", "1", "7", "12", "2026", "1234567", ".", ",", ":", ";", "-", "–", "—", "+", "−", "/", "\\", "(", ")", "[", "]", "{", "}", "<", ">", "=", "*", "_", "`", "~", "#", "@", "&", "%", "‰", "$", "€", "£", "¥",
                      "\"", "'", "’", "“", "”", "„", "«", "»", "…", "×", "x", "÷", "±", "°", "°C", "²", "½", "⌘", "⇧", "⌥", "⌃", "S", "Cmd", "→", "←", "•", "|", " ", " ", " ", "\n", "\t", "\u{A0}", "\u{200B}", "\u{FFFC}",
                      "a", "s", "th", "I", "IV", "GB", "km", "kg", "h", "min", "ms", "px", "am", "pm", "Uhr", "z.", "B.", "e.g.", "Dr.", "Nr.", "www.", "http://", "https://", "a.com", "me@b.de", ".swift", "fooBar", "FOO_BAR", "--flag", "v", "v1.2", "0x", "1F", "Jan", "März", "März.", "é", "ß", "👩🏽‍💻", "🇩🇪", "漢", "ا", "e\u{301}", "\u{0}"]
        for seed in 0..<20_000 {
            var random = SystemRandomNumberGenerator.seeded(seed * 1_000 + Int(language.utf8.first!))
            // Few pieces repeated in odd ways reach deeper than many that never fit together.
            let pool = seed % 3 == 0 ? pieces : (0..<Int.random(in: 2...4, using: &random)).map { _ in pieces.randomElement(using: &random)! }
            let text = (0..<Int.random(in: 1...14, using: &random)).map { _ in pool.randomElement(using: &random)! }.joined()
            let spoken = SpokenText(text, language: language), length = (text as NSString).length, said = (spoken.text as NSString).length
            var place = 0
            for word in spoken.words {
                guard word.source.length > 0, NSMaxRange(word.source) <= length, word.source.location >= place, word.spoken.length > 0, NSMaxRange(word.spoken) <= said else {
                    Issue.record("\(language) \(text.debugDescription): \(word)"); return
                }
                place = word.source.location
            }
        }
    }
    @Test(arguments: english + german + others + wrapped) func expands(_ example: Example) {
        #expect(SpokenText(example.source, language: example.language).text == example.text)
    }

    // MARK: Deliberately unchanged

    /// Each of these has two or more likely readings. The voice gets what is written.
    static let ambiguous: [Example] = [
        .init("en", "3/4/2026", "March or April"), .init("en", "5/7", "fraction, date or page"), .init("en", "a 3-2 win", "score"), .init("en", "555-1234", "phone number or range"),
        .init("en", "30s", "seconds or decade"), .init("en", "5m", "meters, minutes or millions"), .init("en", "4K and 3D and 1080p", "names"), .init("en", "1,2,3", "list"), .init("en", "1,75", "list or decimal"),
        .init("en", "Section 10 B", "bytes or a letter"), .init("en", "Dr. Smith on Main St. today", "Doctor or Drive, Saint or Street"),
        .init("en", "NASA, NATO, RAM and JSON", "acronyms said as words"), .init("en", "WARNING: DO NOT OPEN", "shouting"), .init("en", "GIVE IT TO US NOW", "shouting, not IT and US"),
        .init("en", "GitHub, YouTube, McDonald, iPhone", "names, not code"), .init("en", "The end.Next one", "a missing space"), .init("en", "document.text", "a missing space or code"),
        .init("en", "sha256, x86, i7, 1e5", "names"), .init("en", "f(x) and item(s)", "brackets"), .init("en", "He got 5. Then 10. In 2024.", "sentence ends"), .init("en", "11st", "not an ordinal"),
        .init("en", "10000 people in room 101, code 007", "plain integers"), .init("en", "Is that so. No. Really", "No, not number"), .init("en", "12/2026 and 2026-12", "month or fraction"),
        .init("de", "Er wurde 3. Dann ging er. Raum 007, Spiel 24/25", "sentence end, not third"), .init("de", "Das ist ein 3. Mann", "dritter or drittes"), .init("de", "iPad (4. Generation)", "vierte or vierten"),
        .init("de", "Es stand 3:16", "score, verse or time"), .init("de", "Sie kam mit. DAS IST MIT ABSICHT SO", "shouting"), .init("de", "die 90er-Jahre", "already readable"),
        .init("de", "Dr. Müller und St. Pauli", "Sankt or Stück"), .init("de", "sog. Experten", "needs an ending")
    ]
    @Test(arguments: ambiguous) func leavesAmbiguousTextAlone(_ example: Example) {
        #expect(SpokenText(example.source, language: example.language).text == example.source)
    }

    static let prose: [Example] = [
        .init("en", "It was the best of times, it was the worst of times; it was the age of wisdom—it was the age of foolishness. “Don’t go,” she said, “I can't bear it...” Was he well-known? Yes! In 1859 there were 12 of them (or 13), and Mr. Lorry's coat was brown.", "prose"),
        .init("en", "When you select a longer passage containing several related ideas, the reader should preserve the flow of the sentence while preparing enough audio to continue smoothly. I am happy: you asked, I answered. A naïve café owner read Emma's 3 letters at 5 o'clock.", "prose"),
        .init("de", "Jemand mußte Josef K. verleumdet haben, denn ohne daß er etwas Böses getan hätte, wurde er eines Morgens verhaftet. „Wer sind Sie?“, fragte K. und saß gleich halb aufrecht im Bett. Geht’s dir gut – oder nicht? Das war 1914, vor mehr als 12 Jahren; die Vor- und Nachteile kennt jeder.", "prose"),
        .init("de", "Nimm dir einen ruhigen Moment zum Zuhören. Die Stimme sollte klar und natürlich klingen, mit einer kurzen Pause zwischen den Sätzen. Jürgen und Alba treffen Niklas in München… Übrigens: Straße, Öl, Äpfel!", "prose"),
        .init("fr", "Longtemps, je me suis couché de bonne heure. « Je m'endors », disait-il ! L'été dernier, 3 amis sont venus à l'œuvre ; était-ce vrai ?", "prose"),
        .init("es", "En un lugar de la Mancha, de cuyo nombre no quiero acordarme. ¿Qué tal? ¡Muy bien! Había 3 niños pequeños.", "prose"),
        .init("it", "Nel mezzo del cammin di nostra vita mi ritrovai per una selva oscura. Perché no? C'è un po' d'acqua, è così.", "prose"),
        .init("pt", "Não é possível, disse a avó. Então, à tarde, fomos à praia: 3 irmãos e o cão.", "prose")
    ]
    @Test(arguments: prose) func ordinaryProsePassesUnchanged(_ example: Example) {
        let spoken = SpokenText(example.source, language: example.language)
        #expect(spoken.text == example.source)
        #expect(spoken.words.allSatisfy { $0.spoken == $0.source })
    }
    @Test func onlyWhitespaceChangesInWrappedProse() {
        let wrapped = "This is a line that was wrapped at a certain width by some old\nEmail client and it goes on until\nthe end.\n\n  Next   one."
        #expect(SpokenText(wrapped, language: "en").text == "This is a line that was wrapped at a certain width by some old Email client and it goes on until the end. Next one.")
    }

    // MARK: Expected places

    @Test func mapsSpokenWordsToDisplayedCharacters() {
        #expect(Self.mapping("Grüße 👩🏽‍💻 Welt", "de") == ["Grüße|Grüße", "Welt|Welt"])
        #expect(Self.mapping("press ⌘⇧S now", "en") == ["press|press", "Command|⌘⇧S", "Shift|⌘⇧S", "S|⌘⇧S", "now|now"])
        #expect(Self.mapping("1.75× speed", "en") == ["one|1.75", "point|1.75", "seven|1.75", "five|1.75", "times|×", "speed|speed"])
        #expect(Self.mapping("512 GB", "en") == ["512|512", "gigabytes|GB"])
        #expect(Self.mapping("10–12 °C", "de") == ["10|10", "bis|–", "12|12", "Grad|°C", "Celsius|°C"])
        #expect(Self.mapping("The API", "en") == ["The|The", "A P I|API"])
        #expect(Self.mapping("die API", "de") == ["die|die", "API|API"])
        #expect(Self.mapping("$5 left", "en") == ["5|$5", "dollars|$5", "left|left"])
        #expect(Self.mapping("am 27.12.2026.", "de") == ["am|am", "siebenundzwanzigsten|27.12.2026", "Dezember|27.12.2026", "zweitausendsechsundzwanzig|27.12.2026"])
        #expect(Self.mapping("z. B. so", "de") == ["zum|z. B.", "Beispiel|z. B.", "so|so"])
        #expect(Self.mapping("see fooBar foo_bar", "en") == ["see|see", "foo|foo", "Bar|Bar", "foo|foo", "bar|bar"])
        #expect(Self.mapping("Ge\u{AD}schwin\u{AD}dig", "de") == ["Geschwindig|Ge\u{AD}schwin\u{AD}dig"])
        // Decomposed accents stay with their letter, and characters outside the basic plane count twice.
        #expect(Self.mapping("Cafe\u{301} u\u{308}ber 𝒳 5 %", "de") == ["Cafe\u{301}|Cafe\u{301}", "u\u{308}ber|u\u{308}ber", "𝒳|𝒳", "5|5", "Prozent|%"])
        #expect(Self.mapping("don’t well-known", "en") == ["don’t|don’t", "well|well", "known|known"])
    }

    // MARK: Properties

    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
    /// Returns what is wrong, so a failing random string is shown once and in full.
    private static func violation(_ source: String, _ language: String) -> String? {
        let spoken = SpokenText(source, language: language), units = spoken.text.utf16.count
        var end = 0, from = 0, to = 0
        var covered = IndexSet()
        for word in spoken.words {
            guard word.spoken.length > 0, word.spoken.location >= end, NSMaxRange(word.spoken) <= units, Range(word.spoken, in: spoken.text) != nil else { return "spoken \(word)" }
            guard word.source.length > 0, NSMaxRange(word.source) <= source.utf16.count, Range(word.source, in: source) != nil else { return "source \(word)" }
            guard word.source.location >= from, NSMaxRange(word.source) >= to else { return "order \(word)" }
            end = NSMaxRange(word.spoken); from = word.source.location; to = NSMaxRange(word.source)
            covered.insert(integersIn: word.spoken.location..<end)
        }
        if spoken.words.isEmpty { return spoken.text.isEmpty ? nil : "text without words" }
        for index in spoken.text.indices where spoken.text[index].isLetter || spoken.text[index].isNumber {
            if !covered.contains(index.utf16Offset(in: spoken.text)) { return "no word for \(spoken.text[index])" }
        }
        if spoken.text.contains("  ") || spoken.text.hasPrefix(" ") || spoken.text.hasSuffix(" ") || spoken.text.contains(where: \.isNewline) { return "whitespace" }
        return nil
    }
    private static let languages = ["en", "de", "fr", "es", "it", "pt", "ja"]
    private static let pieces = (english + german + others + ambiguous).flatMap { $0.source.split(separator: " ").map(String.init) } + ["\n", "\n\n", "\t", "\r\n", "-\n", "\u{AD}\n", "\u{2010}\n", "\u{A0}", "\u{202F}", "\u{200D}", "\u{FE0F}", "\u{20E3}", "\u{301}", ".", ",", "-", "–", "/", ":", "€", "$", "%", "×", "x", "°", "⌘", "→", "0", "1", "27", "2026", "S", "am", "Uhr", "Dezember", "(", ")", "\"", "'", "@", "#", "&", "🎉", "👩🏽‍💻", "½", "²"]

    @Test(arguments: 0..<8) func generatedTextKeepsEveryPlaceValid(_ seed: Int) {
        var random = Generator(state: UInt64(seed))
        for round in 0..<400 {
            var source = ""
            for _ in 0..<Int.random(in: 1...14, using: &random) {
                source += Self.pieces.randomElement(using: &random)!
                if Bool.random(using: &random) { source += " " }
            }
            let language = Self.languages[round % Self.languages.count]
            if let problem = Self.violation(source, language) { Issue.record("\(problem) in \(language) \(source.debugDescription)"); return }
        }
    }
    @Test(arguments: 8..<12) func arbitraryUnicodeIsSafe(_ seed: Int) {
        var random = Generator(state: UInt64(seed))
        let ranges: [ClosedRange<UInt32>] = [0...0x7F, 0x80...0x24F, 0x300...0x36F, 0x590...0x6FF, 0x900...0xDFF, 0x2000...0x27BF, 0x3000...0x30FF, 0xE000...0xE0FF, 0xFE00...0xFFFF, 0x1F000...0x1FAFF, 0xE0000...0xE01FF, 0...0x10FFFF]
        for round in 0..<400 {
            var view = String.UnicodeScalarView()
            for _ in 0..<Int.random(in: 1...40, using: &random) {
                if let scalar = Unicode.Scalar(UInt32.random(in: ranges.randomElement(using: &random)!, using: &random)) { view.append(scalar) }
            }
            let source = String(view), language = Self.languages[round % Self.languages.count]
            if let problem = Self.violation(source, language) { Issue.record("\(problem) in \(language) \(source.debugDescription)"); return }
        }
    }
    /// A chunk can start and end at any character.
    @Test func everyCutOfRealTextIsSafe() {
        for example in Self.english + Self.german + Self.others {
            let scalars = Array(example.source.unicodeScalars)
            for cut in 0...scalars.count {
                for part in [scalars[..<cut], scalars[cut...]] {
                    var view = String.UnicodeScalarView(); view.append(contentsOf: part)
                    if let problem = Self.violation(String(view), example.language) { Issue.record("\(problem) in \(String(view).debugDescription)"); return }
                }
            }
        }
    }

    // MARK: Speed

    /// The promise is for release builds: 1 ms for a chunk, 150 ms for a long article.
    /// `swift test -c release -Xswiftc -enable-testing --filter staysFast` measures it. Debug code is far slower, so there it only guards against quadratic time.
    @Test func staysFast() {
        func text(_ length: Int, _ piece: String) -> String { String(String(repeating: piece, count: length / piece.count + 1).prefix(length)) }
        // The fastest run counts, so other work on the machine does not decide.
        func milliseconds(_ runs: Int, _ body: () -> Void) -> Double {
            (0..<runs).map { _ in ContinuousClock().measure(body) / .milliseconds(1) }.min()!
        }
        let mixed = (Self.prose + Self.english + Self.german).map(\.source).joined(separator: "\n") + "\n"
        let samples = [("mixed", mixed), ("prose", Self.prose[0].source + " "), ("one long token", "a1.b2/c3-d4_e5@"), ("numbers", "1.234,5 "), ("symbols", "⌘⇧→🎉")]
        #if DEBUG
        let slack = 60.0, runs = 1
        #else
        let slack = 1.0, runs = 10
        #endif
        _ = SpokenText("Warm up", language: "en")
        for (name, piece) in samples {
            let short = text(260, piece), long = text(100_000, piece)
            let quick = milliseconds(runs * 5) { _ = SpokenText(short, language: "en") }, slow = milliseconds(runs) { _ = SpokenText(long, language: "en") }
            print("SPOKEN \(name): 260 characters in \(String(format: "%.3f", quick)) ms, 100000 in \(String(format: "%.1f", slow)) ms")
            #expect(quick < 1 * slack, "\(name)")
            #expect(slow < 150 * slack, "\(name)")
        }
    }
}
