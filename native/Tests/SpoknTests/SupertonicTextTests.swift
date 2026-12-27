import Testing
import Foundation
@testable import Spokn

@Suite struct SupertonicTextTests {
    @Test func charactersTheModelDoesNotKnowAreReplaced() {
        #expect(SupertonicText.plain("Er rief: „Los!“ und ‚gut‘ – »ja« ‹so›") == "Er rief: \"Los!\" und \"gut' - \"ja\" \"so\"")
        #expect(SupertonicText.plain("She said ‘no’, didn’t she? “Yes” — l’été") == "She said \"no', didn't she? \"Yes\" - l'été")
        #expect(SupertonicText.plain("STRAẞE, Büro\u{2011}Stuhl, Wach\u{AD}stube") == "STRAßE, Büro-Stuhl, Wachstube")
        #expect(SupertonicText.plain("Zwei\u{2028}Zeilen") == "Zwei Zeilen")
        // Everything else stays, also the space that holds an expression together.
        #expect(SupertonicText.plain("Größe: 5\u{A0}€ … ¿Qué? ça") == "Größe: 5\u{A0}€ … ¿Qué? ça")
    }
}
