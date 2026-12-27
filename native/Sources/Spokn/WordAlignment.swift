import Foundation

/// Finds when each displayed word is spoken by comparing the words a recognizer
/// heard with the words the voice was given. Times always come from the audio.
/// A word nobody heard stays without a time.
nonisolated enum WordAlignment {
    struct Heard: Sendable, Equatable { let word: String; let start: TimeInterval; let end: TimeInterval }

    static func normalized(_ value: String) -> [Character] {
        Array(value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0.isLetter || $0.isNumber })
    }
    /// 0 for different words, 1 for equal ones.
    static func similarity(_ a: [Character], _ b: [Character]) -> Double {
        if a.isEmpty || b.isEmpty { return 0 }
        if a == b { return 1 }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var diagonal = row[0]; row[0] = i
            for j in 1...b.count {
                let next = min(row[j] + 1, row[j - 1] + 1, diagonal + (a[i - 1] == b[j - 1] ? 0 : 1))
                diagonal = row[j]; row[j] = next
            }
        }
        return 1 - Double(row[b.count]) / Double(max(a.count, b.count))
    }
    /// - Parameter partial: the audio is still growing, so the text may continue after the last heard word.
    /// - Returns: ranges relative to the text `spoken` was made from, in reading order.
    static func match(_ spoken: SpokenText, heard: [Heard], partial: Bool = false) -> [AudioWord] {
        let heard = heard.filter { $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end > $0.start }
        let text = spoken.text as NSString
        // Early on, the start of a sentence must not match a similar word far ahead.
        let count = partial ? min(spoken.words.count, heard.count + 4) : spoken.words.count
        guard count > 0, !heard.isEmpty else { return [] }
        let expected = spoken.words.prefix(count).map { normalized(text.substring(with: $0.spoken)) }
        let actual = heard.map { normalized($0.word) }
        let skip = -0.6
        func pair(_ i: Int, _ j: Int) -> Double {
            let value = similarity(expected[i], actual[j])
            // Recognizers respell names and write numbers as digits. One odd word
            // between good neighbours is still that word, so a mismatch beats two gaps.
            return value >= 0.5 ? value * 2 : -0.9
        }
        var score = Array(repeating: Array(repeating: 0.0, count: heard.count + 1), count: count + 1)
        var step = Array(repeating: Array(repeating: UInt8(0), count: heard.count + 1), count: count + 1)
        for i in 1...count { score[i][0] = Double(i) * skip; step[i][0] = 1 }
        for j in 1...heard.count { score[0][j] = Double(j) * skip; step[0][j] = 2 }
        for i in 1...count {
            for j in 1...heard.count {
                let both = score[i - 1][j - 1] + pair(i - 1, j - 1)
                let missed = score[i - 1][j] + skip, extra = score[i][j - 1] + skip
                score[i][j] = max(both, missed, extra)
                step[i][j] = both >= missed && both >= extra ? 0 : missed >= extra ? 1 : 2
            }
        }
        // Unheard words at the end of a partial recording cost nothing.
        var i = partial ? (0...count).max { score[$0][heard.count] < score[$1][heard.count] }! : count
        var j = heard.count
        var result: [AudioWord] = []
        while i > 0 || j > 0 {
            switch i == 0 ? 2 : j == 0 ? 1 : step[i][j] {
            case 0:
                i -= 1; j -= 1
                result.append(AudioWord(range: spoken.words[i].source, start: heard[j].start, end: heard[j].end))
            case 1: i -= 1
            default: j -= 1
            }
        }
        // "Command Shift S" is one shortcut on screen: join spoken words that share a place.
        return result.reversed().reduce(into: []) { words, word in
            if let last = words.last, last.range == word.range {
                words[words.count - 1] = AudioWord(range: last.range, start: last.start, end: max(last.end, word.end))
            } else { words.append(word) }
        }
    }
}
