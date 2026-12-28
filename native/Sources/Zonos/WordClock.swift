import Foundation

/// Finds out when each word is said. While the model speaks, some of its attention heads follow the text like a finger
/// on a page. Three of them do so reliably, each looking ahead by its own time. They are vague around pauses, but there
/// the sound shows exactly when somebody goes on.
///
/// `docs/embedded-voices.md` says how close that comes.
struct WordClock {
    /// `ahead` is how many seconds before the sound the head arrives, `shift` how far into a token it then is.
    static let heads: [(index: Int, shift: Float, ahead: Double)] = [(4, 0.75, 0.318), (14, 0.75, 0.133), (11, -0.25, 0.937)]
    private static let perFrame = 1 / 15.0

    private struct Word {
        /// Where it starts, counted in tokens.
        let place: Float
        /// Seconds from the start of the text that nobody could beat.
        let earliest: Double
        /// Seconds that it takes at the very least.
        let shortest: Double
        /// A comma or the end of a sentence comes before it.
        let followsMark: Bool
    }
    private let words: [Word]
    /// The farthest place of each head so far, and when it reached each word.
    private var reached = [Float](repeating: -1, count: heads.count)
    private var found = [[Double]](repeating: [], count: heads.count)
    private var frames = 0

    /// - Parameters:
    ///   - text: UTF-8.
    ///   - words: where the words start in it.
    ///   - tokens: the pieces of the text that the model knows.
    init(text: [UInt8], words starts: [Int], tokens: [Range<Int>]) {
        var token = 0
        words = starts.enumerated().map { i, start in
            while token + 1 < tokens.count, tokens[token].upperBound <= start { token += 1 }
            let next = i + 1 < starts.count ? starts[i + 1] : text.count
            let shortest = min(0.022 * Double(next - start), 0.25)
            let before = String(decoding: text[(i > 0 ? starts[i - 1] : 0)..<start], as: UTF8.self)
            let mark = before.last { !$0.isWhitespace && !"\"'”“’»«)]".contains($0) }
            guard token < tokens.count else { return Word(place: 1, earliest: 0, shortest: shortest, followsMark: false) }
            // The space in front belongs to the token, but not to the word.
            let range = tokens[token], first = range.lowerBound + (text[range.lowerBound] == 32 ? 1 : 0)
            // Before the first token comes the one that opens every text.
            let place = 1 + Float(token) + (start > first ? Float(start - first) / Float(range.count) : 0)
            return Word(place: place, earliest: 0.05 * Double(start - starts[0]), shortest: shortest, followsMark: mark.map { ".,;:!?…–—".contains($0) } ?? false)
        }
    }

    /// Takes in where every head looks during the next frame.
    mutating func add(_ place: (Int) -> Float) {
        for (h, head) in Self.heads.enumerated() {
            let before = reached[h], now = max(before, place(head.index))
            while found[h].count < words.count, now >= words[found[h].count].place + head.shift {
                let target = words[found[h].count].place + head.shift
                // Between two frames the place moves evenly.
                let part = frames > 0 && now > before ? Double((max(target, before) - before) / (now - before)) : 1
                found[h].append((Double(frames) - 1 + part) * Self.perFrame + head.ahead)
            }
            reached[h] = now
        }
        frames += 1
    }

    /// When the words so far are said. While the sound grows, the last ones may still move a little.
    /// - Parameters:
    ///   - start: when the speech starts.
    ///   - end: when it ends, or how much of it there is so far.
    ///   - pauses: silence in between.
    func times(from start: Double, to end: Double, pauses: [Range<Double>], isLast: Bool) -> [Range<Double>] {
        guard !words.isEmpty else { return [] }
        let known = isLast ? words.count : found.map(\.count).min()!
        let guesses = (0..<known).map { word in
            let guess = Self.heads.indices.map { word < found[$0].count ? found[$0][word] : Double(frames - 1) * Self.perFrame + Self.heads[$0].ahead }.sorted()[1]
            // The heads don't wait for the voice to begin, so they pass the first words too early.
            return words[word].earliest < 0.8 ? max(guess, start + words[word].earliest) : guess
        }
        guard known > 0 else { return [start..<max(start, end)] }

        // A word after a pause starts exactly when the pause ends.
        let inside = pauses.filter { $0.lowerBound > start + 0.05 && $0.upperBound < end - 0.02 }
        var fixed: [Int: Range<Double>] = [0: start..<start]
        for (pause, word) in zip(inside, assign(inside, guesses)) { if let word { fixed[word] = pause } }

        // The others keep their guess, but every one of them needs some time.
        var times = guesses, stops = [Double](repeating: 0, count: known)
        let edges = fixed.keys.sorted() + [known]
        for (first, next) in zip(edges, edges.dropFirst()) {
            let from = fixed[first]!.upperBound, to = max(from, next < known ? fixed[next]!.lowerBound : isLast ? end : max(end, guesses[known - 1] + words[known - 1].shortest))
            var needs = words[first..<next].map(\.shortest)
            let sum = needs.reduce(0, +)
            if sum > to - from { needs = needs.map { $0 * (to - from) / sum } }
            times[first] = from
            for i in (first + 1)..<max(first + 1, next) { times[i] = max(times[i], times[i - 1] + needs[i - 1 - first]) }
            var latest = to
            for i in stride(from: next - 1, to: first, by: -1) { latest -= needs[i - first]; times[i] = min(times[i], latest) }
            for i in first..<next { stops[i] = i + 1 < next ? times[i + 1] : to }
        }
        // What comes shortly after a word can still change it.
        let settled = isLast ? known : max(1, guesses.firstIndex { $0 + 0.44 >= end } ?? known)
        return (0..<settled).map { times[$0]..<max(times[$0], stops[$0]) }
    }

    /// For every pause the word that follows it, or nil if it lies inside a word. All pauses are looked at together, as
    /// a wrong choice for one of them moves the words around the next.
    private func assign(_ pauses: [Range<Double>], _ guesses: [Double]) -> [Int?] {
        // The cheapest way to place all pauses so far, for every word that may be the last one used.
        var best: [Int: (cost: Double, choice: [Int?])] = [0: (0, [])]
        for pause in pauses {
            let skip = 0.2 + min(0.5, pause.upperBound - pause.lowerBound - Polish.shortestPause)
            var next: [Int: (cost: Double, choice: [Int?])] = [:]
            for (last, way) in best {
                func offer(_ word: Int?, _ cost: Double) {
                    let key = word ?? last
                    if way.cost + cost < next[key]?.cost ?? .infinity { next[key] = (way.cost + cost, way.choice + [word]) }
                }
                offer(nil, skip)
                for word in (last + 1)..<max(last + 1, guesses.count) where guesses[word] > pause.lowerBound - 1.2 && guesses[word] < pause.upperBound + 0.6 {
                    offer(word, cost(of: pause, before: word, guesses))
                }
            }
            best = next
        }
        return best.values.min { $0.cost < $1.cost }!.choice
    }
    /// How badly the guesses for a word and its neighbours fit when it follows a pause. One wrong guess counts only so much.
    private func cost(of pause: Range<Double>, before word: Int, _ guesses: [Double]) -> Double {
        func limited(_ seconds: Double) -> Double { min(0.3, max(0, seconds)) }
        var cost = limited(2 * (guesses[word] - pause.upperBound)) + limited(pause.lowerBound - guesses[word]) + (words[word].followsMark ? -0.25 : 0.15)
        for i in max(0, word - 3)..<word { cost += limited(guesses[i] - pause.lowerBound + 0.08) }
        for i in (word + 1)..<max(word + 1, min(word + 4, guesses.count)) { cost += limited(pause.upperBound + 0.08 - guesses[i]) }
        return cost
    }
}
