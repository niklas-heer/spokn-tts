import Testing
import Foundation
@testable import Spokn

@Suite struct SupertonicTextTests {
    private func german(_ text: String) -> String { SupertonicText.prepared(text, language: "de") }

    @Test func charactersTheModelDoesNotKnowAreReplaced() {
        #expect(SupertonicText.plain("Er rief: „Los!“ und ‚gut‘ – »ja« ‹so›") == "Er rief: \"Los!\" und \"gut' - \"ja\" \"so\"")
        #expect(SupertonicText.plain("She said ‘no’, didn’t she? “Yes” — l’été") == "She said \"no', didn't she? \"Yes\" - l'été")
        #expect(SupertonicText.plain("STRAẞE, Büro\u{2011}Stuhl, Wach\u{AD}stube") == "STRAßE, Büro-Stuhl, Wachstube")
        #expect(SupertonicText.plain("Zwei\u{2028}Zeilen") == "Zwei Zeilen")
        // Everything else stays, also the space that holds an expression together.
        #expect(SupertonicText.plain("Größe: 5\u{A0}€ … ¿Qué? ça") == "Größe: 5\u{A0}€ … ¿Qué? ça")
    }
    @Test func germanIsSpokenAtTheSpeedOfTheModel() {
        #expect(SupertonicText.speed(for: "de") == 1); #expect(SupertonicText.speed(for: "en") > 1)
    }
    @Test func loanwordsAreSpelledTheWayTheySound() {
        #expect(german("Die Trainerin sah beige Fans in der Garage.") == "Die Tränerin sah besch Fäns in der Garahsche.")
        #expect(german("Das Restaurant hat den Code.") == "Das Restohrong hat den Kohd.")
        #expect(german("Der Projektmanager und zwei Projektmanagerinnen") == "Der Projektmännitscher und zwei Projektmännitscherinnen")
        #expect(german("Goldmedaillen im Fernsehtheater, zur Jubiläumsfeier") == "Goldmedall-jen im Fernsehteh-ater, zur Jubilä-umsfeier")
        #expect(german("Unser Serviceteam plant das Softwareupdate und weitere Updates") == "Unser Service-Tiem plant das Softwareapdeht und weitere Abdehts")
        #expect(german("Engagierte Regisseure am Duisburger Hafen") == "Angaschierte Reschissöre am Düsburger Hafen")
    }
    @Test func capitalsDoNotHideAWord() {
        #expect(german("CODE Code code") == "Kohd Kohd kohd")
        #expect(german("Beige Wände, ENGAGEMENT") == "Besch Wände, Anggaschemang")
        #expect(german("WLAN") == "Welan"); #expect(german("Es hat it geheißen") == "Es hat it geheißen")
    }
    /// Words that only look as if they contained one of the table.
    @Test(arguments: ["Hamburger", "Karate", "beraten", "Moderator", "Decoder", "Codein", "Elefant", "Fantasie", "anfangen", "Publikum", "Republik", "Couponheft", "Coupé", "Tabletten",
                      "beschatten", "Chatami", "Sowjetunion", "Jetzt", "genieren", "Geniestreich", "beigebracht", "Beigeschmack", "ausgeleerte", "budgetieren", "saisonale", "Detaillierung", "detailliert", "Dienstunterricht",
                      "Häuser", "Mäuserich", "Anreisetage", "Ostermontage", "filetieren", "journalistisch", "Feuilletonist", "Trikotagen", "Medailleurin", "Scandium", "quizzen", "Humbug", "Cousine", "Cousinen", "Passagier", "folgenreich", "Längenrekord", "Orangeade", "Saisonnier"])
    func otherWordsStayAsTheyAre(_ word: String) {
        #expect(german(word) == word)
    }
    @Test func abbreviationsAreSpelledOut() {
        #expect(german("PDF, PDFs und LKW") == "Peh-Deh-Eff, Peh-Deh-Effs und Ell-Kah-Weh")
        #expect(german("Die URL im QR-Code") == "Die Uh-Err-Ell im Kuh-Err-Kohd")
        #expect(german("GmbH") == "Geh-Emm-Beh-Hah")
        // Words, Roman numbers, single letters and names with digits.
        for text in ["NATO", "UNESCO", "Ludwig XIV.", "Ludwig XV.", "Teil XX", "Vitamin C", "MP3", "H264", "DVBT2", "Dr", "DR. MÜLLER", "Hm", "pdf", "DJ"] { #expect(german(text) == text) }
    }
    @Test func onlyGermanIsRespelled() {
        for language in ["en", "fr", "nl"] { #expect(SupertonicText.prepared("The manager sent a PDF of the garage", language: language) == "The manager sent a PDF of the garage") }
    }
    /// The word timer compares what it hears with the original, so nothing else may change.
    @Test func everythingBetweenTheWordsStays() {
        let text = "Der Code (neu) kostet\u{A0}5 Euro; „Chance“ …\nEnde?!"
        #expect(german(text) == "Der Kohd (neu) kostet\u{A0}5 Euro; \"Schongse\" …\nEnde?!")
        let plain = "Ein ganz normaler Satz, ohne fremde Wörter: 12 Bäume, 3-mal so groß."
        #expect(german(plain) == plain)
    }
    @Test func everyRowOfTheTableIsUsed() {
        let rows = GermanRespelling.table.split(separator: "\n")
        #expect(rows.count > 100)
        var seen: Set<String> = []
        for row in rows {
            let sides = row.components(separatedBy: " = ")
            #expect(sides.count == 2 && !sides[1].contains("*"), "\(row)")
            let word = sides[0].replacingOccurrences(of: "*", with: "")
            #expect(seen.insert(word.lowercased()).inserted, "\(word) stands there twice")
            #expect(german(word) == sides[1], "\(row)")
            #expect(german("Test") == "Test")
        }
    }
}
