import Testing
import Foundation
@testable import Spokn

@Suite struct SupertonicTextTests {
    private func german(_ text: String) -> String { SupertonicText.prepared(text, language: "de") }

    @Test func charactersTheModelDoesNotKnowAreReplaced() {
        #expect(SupertonicText.plain("Er rief: „Los!“ und ‚gut‘ – »ja« ‹so›") == "Er rief: \"Los!\" und gut' - \"ja\" \"so\"")
        // FluidAudio would glue these to the word in front.
        #expect(SupertonicText.plain("Hast du ’nen Stift? She said 'no', rock ‘n’ roll") == "Hast du nen Stift? She said no', rock n' roll")
        #expect(SupertonicText.plain("She said ‘no’, didn’t she? “Yes” — l’été") == "She said no', didn't she? \"Yes\" - l'été")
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
        #expect(german("Das Restaurant hat den Code.") == "Das Restorang hat den Kohd.")
        #expect(german("Der Projektmanager und zwei Projektmanagerinnen") == "Der Projektmännitscher und zwei Projektmännitscherinnen")
        #expect(german("Goldmedaillen im Fernsehtheater, zur Jubiläumsfeier") == "Goldmedall-jen im Fernsehteh-ater, zur Jubilä-umsfeier")
        #expect(german("Unser Serviceteam plant das Softwareupdate und weitere Updates") == "Unser Sörvisteam plant das Softwareapdeht und weitere Apdäits")
        #expect(german("Engagierte Regisseure am Duisburger Hafen") == "Angaschierte Reschissöre am Düsburger Hafen")
    }
    @Test func capitalsDoNotHideAWord() {
        #expect(german("CODE Code code") == "Kohd Kohd kohd")
        #expect(german("Beige Wände, ENGAGEMENT") == "Besch Wände, Angaschmang")
        #expect(german("WLAN") == "Welan"); #expect(german("Es hat it geheißen") == "Es hat it geheißen")
    }
    /// Words that only look as if they contained one of the table.
    @Test(arguments: ["Hamburger", "Karate", "beraten", "Moderator", "Decoder", "Codein", "Elefant", "Fantasie", "anfangen", "Publikum", "Republik", "Couponheft", "Coupé", "Tabletten",
                      "beschatten", "Chatami", "Sowjetunion", "Jetzt", "genieren", "Geniestreich", "beigebracht", "Beigeschmack", "ausgeleerte", "budgetieren", "saisonale", "Detaillierung", "detailliert", "Dienstunterricht",
                      "Häuser", "Mäuserich", "Anreisetage", "Ostermontage", "filetieren", "journalistisch", "Feuilletonist", "Trikotagen", "Medailleurin", "Scandium", "quizzen", "Humbug", "Cousine", "Cousinen", "Passagier", "folgenreich", "Längenrekord", "Orangeade", "Saisonnier", "Filetypen", "Filetransfer", "Rapperswil", "Foulard", "Girolamo", "Collagencreme", "Responsivität",
                      "Detaillist", "saisonell", "spammen", "Trikotine", "Chancellor", "discourage"])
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
    @Test func englishInsideGermanStaysEnglish() {
        for text in ["Do it at this rate", "No chance of success", "Er sagte: Please update the default release.", "JUST DO IT", "Besuche example Punkt IT"] { #expect(german(text) == text) }
        #expect(german("Die IT plant das Update") == "Die Eiti plant das Apdeht")
    }
    @Test func romanNumbersAreNoAbbreviations() {
        for text in ["Kapitel XL und Kapitel LX", "Im Jahr MMXX", "Band CC", "Abschnitt CL", "MR. SMITH"] { #expect(german(text) == text) }
        #expect(german("LCD") == "Ell-Zeh-Deh")
    }
    @Test func prefixesAndPluralsCount() {
        #expect(german("getrainiert, abscannen, WLANs und GmbHs") == "geträniert, abskennen, Welans und Geh-Emm-Beh-Hahs")
    }
    /// The table knows parts of words, and German puts words together in every way.
    @Test func partsThatOnlyLookLikeALoanwordStay() {
        for text in ["Die Wasserversorgung und der Wasserverbrauch", "Besserverdiener und Messerverletzungen", "Autoreserveräder im Notreserveraum", "Häuserverkauf", "Porzellanservice und Kaffeeservice", "Detaillisten"] {
            #expect(german(text) == text)
        }
        #expect(german("Updateserver, Webservern, Serverraum, Updatestatus und Restaurantseite") == "Apdehtsörver, Websörvern, Sörverraum, Apdehtstatus und Restorangseite")
        #expect(german("Featureliste, Serverliste und Restauranttermin") == "Fietscherliste, Sörverliste und Restorangtermin")
    }
    @Test func englishEndsWithItsSentence() {
        #expect(german("Am Do. hat der Manager ein Coaching.") == "Am Do. hat der Männitscher ein Kohtsching.")
        #expect(german("Wir nutzen das Add-on. Der Manager plant das Update.") == "Wir nutzen das Add-on. Der Männitscher plant das Apdeht.")
        #expect(german("Der On-Premise-Server auf orf.at braucht ein Update.") == "Der On-Premise-Sörver auf orf.at braucht ein Apdeht.")
        #expect(german("DI MI DO FR: Service geschlossen") == "DI MI DO Eff-Err: Sörvis geschlossen")
        for text in ["Read the PDF of the report.", "Check the FAQ and API docs.", "THE NEW SERVER IS ONLINE", "JUST DO IT", "Please click the PDF to open it", "Do not update", "We need backup", "Please update it.", "(for updates)"] { #expect(german(text) == text) }
        #expect(german("\"Read the report\" steht im Update") == "\"Read the report\" steht im Apdeht")
    }
    @Test func endlessWordsCostNothing() {
        let clock = ContinuousClock(), word = String(repeating: "update", count: 2_000)
        #expect(clock.measure { _ = german(word) } < .seconds(1))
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
            #expect(seen.insert(sides[0].lowercased()).inserted, "\(sides[0]) stands there twice")
            #expect(german(word) == sides[1], "\(row)")
            #expect(german("Test") == "Test")
        }
    }
}
