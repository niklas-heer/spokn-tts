import AppKit
import NaturalLanguage

struct ReadingDocument {
    /// Finished speech belongs to one loaded text, even if two texts read the same.
    let id = UUID()
    let attributedText: NSAttributedString
    let text: String
    let words: [NSRange]
    let sentences: [NSRange]
    let language: String
    var utf16Count: Int { (text as NSString).length }

    init(attributedText: NSAttributedString) {
        self.attributedText = attributedText.copy() as! NSAttributedString
        let output = attributedText.string
        text = output
        let recognizer = NLLanguageRecognizer(); recognizer.processString(output)
        language = recognizer.dominantLanguage?.rawValue ?? "en"
        func ranges(_ unit: NLTokenUnit) -> [NSRange] {
            let tokenizer = NLTokenizer(unit: unit); tokenizer.string = output
            if let detected = recognizer.dominantLanguage { tokenizer.setLanguage(detected) }
            var ranges: [NSRange] = []
            tokenizer.enumerateTokens(in: output.startIndex..<output.endIndex) { range, _ in ranges.append(NSRange(range, in: output)); return true }
            return ranges
        }
        // Marks, clicks, restarts and chunks all use these, so they have to agree with the voice.
        words = SpokenText.words(in: output, language: language, tokens: ranges(.word)); sentences = SpokenText.sentences(in: output, language: language, tokens: ranges(.sentence))
    }
    func sentence(containing word: NSRange) -> NSRange? {
        sentences.first { NSIntersectionRange($0, word).length > 0 }
    }
    /// Text cut here would be read differently: "Am 27. | Dezember".
    func isInsideExpression(_ offset: Int) -> Bool { SpokenText.isInsideExpression(text as NSString, at: offset, language: language) }
    func wordStart(near offset: Int) -> Int {
        words.last(where: { $0.location <= max(0, offset) })?.location ?? 0
    }
    /// Where the next or previous sentence begins to be spoken, past its quotes and bullets.
    func sentenceStart(from offset: Int, direction: Int) -> Int {
        var starts: [Int] = [], index = 0
        for sentence in sentences {
            while index < words.count, words[index].location < sentence.location { index += 1 }
            if index < words.count, words[index].location < NSMaxRange(sentence) { starts.append(words[index].location) }
        }
        if direction > 0 { return starts.first { $0 > offset } ?? utf16Count }
        return starts.last { $0 < max(0, offset - 2) } ?? 0
    }
}

/// Speech APIs and NSTextStorage both use UTF-16. Never mix their NSRanges with String.count.
struct SpeechCursor {
    private(set) var session: UUID?
    private(set) var base = 0
    private(set) var word: NSRange?
    private(set) var length = 0
    /// How far the voice has come while the words have no times yet.
    private var reached = 0
    mutating func begin(length: Int, offset: Int) -> UUID {
        let token = UUID(); session = token; self.length = length
        base = min(max(offset, 0), length); word = nil; reached = base
        return token
    }
    mutating func accept(_ range: NSRange, session token: UUID) -> NSRange? {
        guard token == session, range.location != NSNotFound, range.location >= 0, range.length > 0,
              range.location <= length - base, range.length <= length - base - range.location else { return nil }
        let mapped = NSRange(location: base + range.location, length: range.length)
        word = mapped; return mapped
    }
    mutating func reach(_ offset: Int) { reached = min(max(reached, offset), length) }
    mutating func invalidate() { session = nil }
    var restartOffset: Int { max(word?.location ?? base, reached) }
}
