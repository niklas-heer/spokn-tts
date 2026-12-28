import Foundation

nonisolated struct AudioWord: Sendable, Equatable {
    let range: NSRange
    let start: TimeInterval
    let end: TimeInterval
}

/// Speech for one stretch of the document. It plays while it is still being
/// generated, so `samples` and `words` grow until `complete`.
final class SpeechClip {
    let range: NSRange
    let spoken: SpokenText
    let sampleRate: Double
    private(set) var samples: [Float] = []
    var words: [AudioWord] = []
    /// Seconds of audio whose word times are known.
    var timed: TimeInterval = 0
    var complete = false
    init(range: NSRange, spoken: SpokenText, sampleRate: Double) {
        self.range = range; self.spoken = spoken; self.sampleRate = sampleRate
    }
    var end: Int { NSMaxRange(range) }
    var duration: TimeInterval { Double(samples.count) / sampleRate }
    func append(_ more: [Float]) { samples.append(contentsOf: more) }
    /// The word being said. It stays lit through the short gap to the next word.
    func word(at time: TimeInterval) -> AudioWord? {
        var low = 0, high = words.count
        while low < high {
            let middle = (low + high) / 2
            if words[middle].start <= time { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { return nil }
        let word = words[low - 1]
        return time < word.end + 0.45 ? word : nil
    }
    func nextWordStart(after time: TimeInterval) -> TimeInterval? {
        words.first { $0.start > time }?.start
    }
    /// Where to start playing for a position in the text, or nil when that part isn't ready.
    func time(for offset: Int) -> TimeInterval? {
        guard NSLocationInRange(offset, range) else { return nil }
        // After a word the recognizer missed, starting a word or two early is fine.
        // Farther back would sound like a wrong jump: better say it again from there.
        let near = 24
        if offset == range.location { return 0 }
        guard let word = words.last(where: { $0.range.location <= offset }) else {
            return (complete || !words.isEmpty) && offset - range.location <= near ? 0 : nil
        }
        let covered = NSLocationInRange(offset, word.range)
        guard covered || (complete || words.last != word) && offset - NSMaxRange(word.range) <= near else { return nil }
        return max(0, word.start - 0.03)
    }
}

/// All finished and running speech for one document and voice. Clips never overlap,
/// so every position belongs to one clip or to a gap that still needs generating.
struct SpeechLibrary {
    private(set) var clips: [SpeechClip] = []
    let byteLimit: Int
    init(byteLimit: Int = 96_000_000) { self.byteLimit = byteLimit }
    var bytes: Int { clips.reduce(0) { $0 + $1.samples.count * MemoryLayout<Float>.size } }

    func clip(at offset: Int) -> SpeechClip? {
        clips.first { NSLocationInRange(offset, $0.range) }
    }
    /// The first position at or after `offset` nobody has generated or started generating.
    func gap(from offset: Int, length: Int) -> Int? {
        var position = offset
        while let clip = clip(at: position) { position = clip.end }
        return position < length ? position : nil
    }
    /// Only other clips lie between a position and this one.
    func isNext(_ wanted: SpeechClip, from offset: Int) -> Bool {
        var position = offset
        while let clip = clip(at: position) { if clip === wanted { return true }; position = clip.end }
        return false
    }
    func nextStart(after offset: Int) -> Int? { clips.first { $0.range.location > offset }?.range.location }
    mutating func insert(_ clip: SpeechClip) {
        precondition(!clips.contains { NSIntersectionRange($0.range, clip.range).length > 0 }, "Speech clips must not overlap")
        clips.insert(clip, at: clips.firstIndex { $0.range.location > clip.range.location } ?? clips.endIndex)
    }
    mutating func remove(_ clip: SpeechClip) { clips.removeAll { $0 === clip } }
    /// Forgets the clips farthest from the listener first, and never what is about to play.
    mutating func trim(around offset: Int) {
        while bytes > byteLimit {
            let candidates = clips.filter { $0.complete && !NSLocationInRange(offset, $0.range) }
            func distance(_ clip: SpeechClip) -> Int { clip.end <= offset ? (offset - clip.end) * 4 + 1 : clip.range.location - offset }
            guard let victim = candidates.max(by: { distance($0) < distance($1) }) else { return }
            remove(victim)
        }
    }
    /// Seconds of speech ready from a point in a clip up to the first gap.
    func ready(from clip: SpeechClip, time: TimeInterval) -> TimeInterval {
        var total = clip.duration - time
        var current = clip
        while current.complete, let next = self.clip(at: current.end) { total += next.duration; current = next }
        return max(0, total)
    }
}

/// Decides how much text to say in one go: whole sentences, because a voice needs
/// the sentence for its melody.
enum SpeechPlan {
    static let longest = 260
    /// - Parameter single: one sentence at a time, however short.
    static func range(in document: ReadingDocument, from start: Int, before limit: Int? = nil, single: Bool = false) -> NSRange {
        let end = min(limit ?? document.utf16Count, document.utf16Count)
        guard start < end else { return NSRange(location: start, length: 0) }
        var stop = start
        for sentence in document.sentences where NSMaxRange(sentence) > start {
            let next = min(NSMaxRange(sentence), end)
            if stop > start, next - start > longest { break }
            // One full sentence is enough. Very short ones travel together.
            if stop - start >= 100 { break }
            stop = next
            if stop == end || single { break }
        }
        if stop == start { stop = end }
        if stop - start > longest { stop = split(document, from: start, near: start + longest) }
        return NSRange(location: start, length: stop - start)
    }
    /// Cuts an overlong sentence where a speaker would breathe, else between words.
    private static func split(_ document: ReadingDocument, from start: Int, near limit: Int) -> Int {
        let text = document.text as NSString
        let window = NSRange(location: start + longest / 3, length: limit - start - longest / 3)
        let pause = text.rangeOfCharacter(from: CharacterSet(charactersIn: ",;:–—\n"), options: .backwards, range: window)
        if pause.location != NSNotFound, let word = document.words.first(where: { $0.location >= NSMaxRange(pause) }), word.location <= limit, !document.isInsideExpression(word.location) { return word.location }
        let words = document.words.filter { $0.location > start && $0.location <= limit }
        if let word = words.last(where: { !document.isInsideExpression($0.location) }) ?? words.last { return word.location }
        return text.rangeOfComposedCharacterSequence(at: limit).location > start ? text.rangeOfComposedCharacterSequence(at: limit).location : limit
    }
}
