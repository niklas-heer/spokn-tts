import Foundation

/// Splits text into the pieces that the language model knows. The pieces may span several words.
final class TextTokens {
    private struct Pair: Hashable { let a: Int32, b: Int32 }
    private struct Merge { let rank: Int32, result: Int32 }
    /// How many pieces the table of the model holds.
    private static let most = 8192
    private let bytes: [Int32], merges: [Pair: Merge], splitter: NSRegularExpression

    init(_ url: URL) throws {
        // Keys as NSString, because Swift strings with different code points can be equal.
        let data = try Data(contentsOf: url), damage = ZonosFiles.Damage(file: url)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let model = json["model"] as? [String: Any],
              let vocabulary = model["vocab"] as? [NSString: Int], let list = model["merges"] as? [[NSString]],
              // The GPU looks them up without asking.
              vocabulary.values.allSatisfy((0..<Self.most).contains) else { throw damage }
        // Bytes without a visible character of their own are written as characters from U+0100 on.
        var next: UInt32 = 256
        bytes = try (0..<256).map { byte in
            let visible = (33...126).contains(byte) || (161...172).contains(byte) || (174...255).contains(byte)
            let scalar = Unicode.Scalar(visible ? UInt32(byte) : next)!
            if !visible { next += 1 }
            guard let id = vocabulary[String(Character(scalar)) as NSString] else { throw damage }
            return Int32(id)
        }
        var merges: [Pair: Merge] = [:]
        merges.reserveCapacity(list.count)
        for (rank, pair) in list.enumerated() {
            guard pair.count == 2, let a = vocabulary[pair[0]], let b = vocabulary[pair[1]], let result = vocabulary[pair[0].appending(pair[1] as String) as NSString] else { throw damage }
            merges[Pair(a: Int32(a), b: Int32(b))] = Merge(rank: Int32(rank), result: Int32(result))
        }
        self.merges = merges
        splitter = try NSRegularExpression(pattern: #"\p{N}{1,3}| ?[^\s\p{L}\p{N}]{2,}[\r\n/]*| +(?!\S)"#)
    }

    struct Token: Equatable { let id: Int32, range: Range<Int> }

    /// The pieces of a text, each with its place in UTF-8 bytes.
    func encode(_ text: String) -> [Token] {
        let whole = text as NSString
        var tokens: [Token] = [], position = 0, offset = 0
        func add(_ range: NSRange) {
            guard range.length > 0 else { return }
            let piece = merge(whole.substring(with: range).utf8.map { bytes[Int($0)] })
            for (id, count) in piece { tokens.append(Token(id: id, range: offset..<(offset + count))); offset += count }
        }
        for match in splitter.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
            add(NSRange(location: position, length: match.range.location - position))
            add(match.range)
            position = NSMaxRange(match.range)
        }
        add(NSRange(location: position, length: whole.length - position))
        return tokens
    }

    private func merge(_ symbols: [Int32]) -> [(Int32, Int)] {
        var symbols = symbols.map { ($0, 1) }
        while true {
            var best: (pair: Pair, merge: Merge)?
            for i in symbols.indices.dropLast() {
                let pair = Pair(a: symbols[i].0, b: symbols[i + 1].0)
                if let merge = merges[pair], merge.rank < best?.merge.rank ?? .max { best = (pair, merge) }
            }
            guard let best else { return symbols }
            var i = 0, merged: [(Int32, Int)] = []
            merged.reserveCapacity(symbols.count)
            while i < symbols.count {
                if i + 1 < symbols.count, symbols[i].0 == best.pair.a, symbols[i + 1].0 == best.pair.b {
                    merged.append((best.merge.result, symbols[i].1 + symbols[i + 1].1)); i += 2
                } else { merged.append(symbols[i]); i += 1 }
            }
            symbols = merged
        }
    }
}
