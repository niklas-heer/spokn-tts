import Foundation
import Metal
import Testing
@testable import Spokn
@testable import Zonos

@Suite struct ZonosTextTests {
    @Test func marksPointAtTheWordsOnScreen() {
        let source = "Drücke ⌘⇧S 👋 für 5 € – schön!", spoken = SpokenText(source, language: "de"), marks = ZonosText.marks(of: spoken)
        let bytes = Array(spoken.text.utf8)
        for (index, mark) in marks.enumerated() {
            #expect(index == 0 || mark.source != marks[index - 1].source)
            let word = spoken.words.first { $0.source == mark.source }!
            let rest = String(decoding: bytes[mark.start...], as: UTF8.self)
            #expect(rest.hasPrefix((spoken.text as NSString).substring(with: word.spoken)))
        }
        #expect(Set(marks.map(\.source)) == Set(spoken.words.map(\.source)))
    }
    @Test func aSentenceEndsWithALongerPauseThanAComma() {
        #expect(ZonosText.pause(after: "Er sagte: „Ja.“ ") > ZonosText.pause(after: "Er kam, "))
        #expect(ZonosText.pause(after: "Er kam und") < ZonosText.pause(after: "Er kam."))
    }
    @Test func sizesAreEasyToRead() async {
        await MainActor.run { #expect(SpeechController.size(megabytes: 680) == "680 MB"); #expect(SpeechController.size(megabytes: 1_363) == "1.4 GB") }
        let voice = NaturalVoice.voices(for: "de", withZonos: true)[0]
        #expect(voice.downloadSize(timingInstalled: false) == voice.downloadSize(timingInstalled: true))
    }
    @Test func everyVoiceInTheListExists() {
        for language in ["de", "en"] {
            let voices = NaturalVoice.voices(for: language, withZonos: true).filter { $0.engine == .zonos }
            #expect(voices.count == 4)
            for voice in voices { #expect(ZonosVoice.named(voice.key)?.numbers.count == 192) }
        }
    }
}

@Suite struct WordClockTests {
    /// Heads that see every token at a given time, each as early as it really is.
    private func clock(_ text: String, tokens: [Range<Int>], at times: [Double]) -> WordClock {
        let bytes = Array(text.utf8), starts = bytes.indices.filter { bytes[$0] != 32 && ($0 == 0 || bytes[$0 - 1] == 32) }
        var clock = WordClock(text: bytes, words: starts, tokens: tokens)
        for frame in 0..<150 {
            clock.add { index in
                let head = WordClock.heads.first { $0.index == index }!, now = Double(frame) / 15 + head.ahead
                let next = times.firstIndex { $0 > now } ?? times.count
                guard next > 0 else { return 0 }
                let part = next < times.count ? (now - times[next - 1]) / (times[next] - times[next - 1]) : 0
                return Float(next) + Float(part) + head.shift
            }
        }
        return clock
    }
    private static let text = "one two three four", tokens = [0..<3, 3..<7, 7..<13, 13..<18]
    @Test func wordsStartWhereTheHeadsAre() {
        let times = clock(Self.text, tokens: Self.tokens, at: [1, 1.5, 2, 2.6]).times(from: 1, to: 3, pauses: [], isLast: true)
        #expect(times.count == 4)
        for (time, expected) in zip(times, [1, 1.5, 2, 2.6]) { #expect(abs(time.lowerBound - expected) < 0.08, "\(time)") }
        #expect(times[0].upperBound == times[1].lowerBound && times[3].upperBound == 3)
    }
    @Test func aWordAfterAPauseStartsWhenThePauseEnds() {
        // The heads are late for "two" and early for "three".
        let times = clock(Self.text, tokens: Self.tokens, at: [1, 1.5, 2, 3.2]).times(from: 1, to: 3.6, pauses: [0..<1, 1.8..<2.4], isLast: true)
        #expect(times[2].lowerBound == 2.4 && times[1].upperBound == 1.8)
        #expect(abs(times[1].lowerBound - 1.5) < 0.08)
    }
    @Test func wordsThatTheHeadsRushThroughShareTheTime() {
        // All four before the pause is over, though only one of them is said before it.
        let times = clock("one. two three four", tokens: [0..<4, 4..<8, 8..<14, 14..<19], at: [1, 1.7, 1.75, 1.8]).times(from: 1, to: 3, pauses: [1.5..<2.1], isLast: true)
        #expect(times[1].lowerBound == 2.1)
        #expect(times[2].lowerBound > 2.15 && times[3].lowerBound > times[2].lowerBound + 0.05)
    }
    @Test func aSilentTInsideAWordMovesNothing() {
        let times = clock(Self.text, tokens: Self.tokens, at: [1, 1.5, 2.2, 2.9]).times(from: 1, to: 3.3, pauses: [1.82..<1.94], isLast: true)
        #expect(abs(times[1].lowerBound - 1.5) < 0.08 && abs(times[2].lowerBound - 2.2) < 0.08)
    }
    @Test func aWordWaitsUntilTheSoundAroundItIsThere() {
        let clock = clock(Self.text, tokens: Self.tokens, at: [1, 1.5, 2, 2.6])
        #expect(clock.times(from: 1, to: 1.2, pauses: [], isLast: false).count == 1)
        #expect(clock.times(from: 1, to: 2.1, pauses: [], isLast: false).count == 2)
        #expect(clock.times(from: 1, to: 2.7, pauses: [], isLast: false).count == 3)
    }
    @Test func twoWordsInOneTokenGetTheirOwnTimes() {
        let times = clock("in the house", tokens: [0..<6, 6..<12], at: [1, 2]).times(from: 1, to: 3, pauses: [], isLast: true)
        #expect(times.count == 3)
        #expect(times[1].lowerBound > 1.3 && times[1].lowerBound < 1.7)
    }
    @Test func aTextWithoutWordsHasNoTimes() {
        #expect(clock("", tokens: [], at: [1]).times(from: 0, to: 1, pauses: [], isLast: true).isEmpty)
    }
}

@Suite struct PolishTests {
    private func tone(_ seconds: Double, level: Float = 0.3) -> [Float] { (0..<Int(seconds * 44_100)).map { level * sin(Float($0) * 0.05) } }
    private func quiet(_ seconds: Double) -> [Float] { [Float](repeating: 0, count: Int(seconds * 44_100)) }
    private func run(_ sound: [Float], piece: Int, pause: Double = 0.4) -> (sound: [Float], polish: Polish) {
        var polish = Polish(), out: [Float] = []
        for start in stride(from: 0, to: sound.count, by: piece) { out += polish.add(Array(sound[start..<min(sound.count, start + piece)])) }
        return (out + polish.finish(pause: pause), polish)
    }
    @Test func silenceAtTheEdgesIsEven() throws {
        let sound = quiet(0.6) + tone(0.5) + quiet(0.3) + tone(0.5) + quiet(0.9)
        let (out, polish) = run(sound, piece: 5_000)
        // Two blocks in front of the sound, 0.4 s behind it.
        #expect(abs(Double(out.count) / 44_100 - (0.02 + 1.3 + 0.4)) < 0.03)
        #expect(abs(try #require(polish.start) - 0.58) < 0.02)
        #expect(polish.pauses.count == 2)
        #expect(polish.pauses.contains { abs($0.lowerBound - 1.1) < 0.02 && abs($0.upperBound - 1.4) < 0.02 })
        #expect(out.suffix(4_410).allSatisfy { $0 == 0 })
    }
    @Test(arguments: [100, 441, 2_940, 50_000]) func theSizeOfThePiecesChangesNothing(piece: Int) {
        let sound = quiet(0.31) + tone(0.4) + quiet(0.2) + tone(0.33) + quiet(0.05)
        #expect(run(sound, piece: piece).sound == run(sound, piece: sound.count).sound)
    }
    @Test func aBreathBeforeTheSpeechIsLeftOut() throws {
        // At about -43 dB, then an "f" of 60 ms, just as soft.
        let long = run(quiet(0.2) + tone(0.4, level: 0.01) + tone(0.5), piece: 4_000).polish, short = run(quiet(0.2) + tone(0.06, level: 0.01) + tone(0.5), piece: 4_000).polish
        #expect(abs(try #require(long.start) - 0.48) < 0.02)
        #expect(abs(try #require(short.start) - 0.18) < 0.02)
    }
    @Test func loudSoundIsRoundedOffAndSilenceStaysSilent() {
        let (out, _) = run(tone(0.3, level: 2), piece: 4_000)
        #expect(out.allSatisfy { abs($0) <= 1 })
        #expect(run(quiet(1), piece: 4_000).sound.isEmpty)
    }
}

@Suite struct ZonosFileTests {
    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SpoknTests.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
    @Test func packingKeepsTheNumbers() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let table = (0..<40).map { Float($0) / 8 }, matrix = (0..<128).map { Float16(sin(Double($0))) }
        let header = try JSONSerialization.data(withJSONObject: [
            "tables.a__b": ["dtype": "F32", "shape": [4, 10], "data_offsets": [0, 160]], "matrices.m.weight": ["dtype": "F16", "shape": [2, 64], "data_offsets": [160, 416]]])
        var data = Data()
        withUnsafeBytes(of: UInt64(header.count)) { data.append(contentsOf: $0) }
        data.append(header); table.withUnsafeBytes { data.append(contentsOf: $0) }; matrix.withUnsafeBytes { data.append(contentsOf: $0) }
        let source = folder.appendingPathComponent("a"), target = folder.appendingPathComponent("b")
        try data.write(to: source)
        try Packing.pack(source, to: target, halves: { $0.hasPrefix("tables") }, bytes: { $0.contains("matrices.m") })
        let packed = try RawWeights(target), half = try #require(packed.tensors["tables.a__b"]), bytes = try #require(packed.tensors["matrices.m.weight"])
        #expect(packed.tensors.values.allSatisfy { $0.offset % 256 == 0 })
        #expect(half.type == "F16" && half.shape == [4, 10])
        #expect((0..<40).allSatisfy { Float((packed.start + half.offset).assumingMemoryBound(to: Float16.self)[$0]) == table[$0] })
        let scales = try #require(packed.tensors["matrices.m.scales"]), biases = try #require(packed.tensors["matrices.m.biases"])
        for i in 0..<128 {
            let value = Float((packed.start + bytes.offset).assumingMemoryBound(to: UInt8.self)[i]) * Float((packed.start + scales.offset).assumingMemoryBound(to: Float16.self)[i / 32]) + Float((packed.start + biases.offset).assumingMemoryBound(to: Float16.self)[i / 32])
            #expect(abs(value - Float(matrix[i])) < 0.009)
        }
    }
    @Test func aBrokenFileIsRefused() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for bytes in [Data(), Data(repeating: 0xFF, count: 400), Data([9, 0, 0, 0, 0, 0, 0, 0]) + Data("{\"a\":1}  ".utf8)] {
            let file = folder.appendingPathComponent("broken")
            try bytes.write(to: file)
            #expect(throws: ZonosFiles.Damage.self) { try RawWeights(file) }
        }
        // Sizes that overflow, a negative one, and a range that ends before it starts.
        for (shape, range) in [([Int.max, 4], [0, 16]), ([-2, -2], [0, 16]), ([4], [16, -5])] {
            let header = try JSONSerialization.data(withJSONObject: ["a": ["dtype": "F32", "shape": shape, "data_offsets": range]]), file = folder.appendingPathComponent("broken")
            try (withUnsafeBytes(of: UInt64(header.count)) { Data($0) } + header + Data(count: 16)).write(to: file)
            let damage = try #require(throws: ZonosFiles.Damage.self) { try RawWeights(file) }
            damage.discard()
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
        #expect(!ZonosFiles.areInstalled(in: folder))
    }
    @Test func aFileOfAnotherSizeIsRefused() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Files without content take no space.
        func write(_ source: ZonosFiles.Source, _ size: Int) throws {
            let file = folder.appendingPathComponent(source.target)
            FileManager.default.createFile(atPath: file.path, contents: nil)
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: UInt64(size)); try handle.close()
        }
        for source in ZonosFiles.sources { try write(source, source.packed) }
        try ZonosFiles.checkSizes(in: folder)
        let codec = ZonosFiles.sources[2]
        try write(codec, codec.packed - 256)
        let damage = try #require(throws: ZonosFiles.Damage.self) { try ZonosFiles.checkSizes(in: folder) }
        #expect(damage.file.lastPathComponent == codec.target)
        // A folder with that name is not ours to delete.
        try FileManager.default.removeItem(at: damage.file)
        try FileManager.default.createDirectory(at: damage.file, withIntermediateDirectories: true)
        #expect(throws: CocoaError.self) { try ZonosFiles.checkSizes(in: folder) }
    }
    @Test func aBrokenNoteAboutADownloadCountsAsNothing() throws {
        let folder = try folder(), file = folder.appendingPathComponent("a.download")
        defer { try? FileManager.default.removeItem(at: folder) }
        for (count, expected) in [(Int64.min, 0), (-1, 0), (500, 500)] {
            try (withUnsafeBytes(of: count) { Data($0) } + Data([1])).write(to: file.appendingPathExtension("rest"))
            #expect(Download.loaded(at: file) == expected)
        }
        let model = ZonosFiles.sources[1]
        #expect(ZonosFiles.space(for: [model], loaded: { _ in .max }) == model.packed + 200_000_000)
    }
    @Test func theDiskOnlyNeedsRoomForWhatIsMissing() {
        let model = ZonosFiles.sources[1], codec = ZonosFiles.sources[2], reserve = 200_000_000
        #expect(ZonosFiles.space(for: [model], loaded: { _ in 0 }) == model.size + model.packed + reserve)
        // Somebody quit while the finished download was being packed.
        #expect(ZonosFiles.space(for: [model], loaded: { _ in model.size }) == model.packed + reserve)
        // The first download is gone before the second one starts.
        #expect(ZonosFiles.space(for: [model, codec], loaded: { _ in 0 }) == model.size + model.packed + reserve)
        #expect(ZonosFiles.space(for: [model, codec], loaded: { $0.target == model.target ? model.size : 0 }) == model.packed + reserve)
    }
    @Test func tokensFollowTheRulesOfTheFile() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // One token per byte, and three merges.
        var names: [String] = [], next: UInt32 = 256
        for byte in UInt32(0)..<256 {
            if (33...126).contains(byte) || (161...172).contains(byte) || (174...255).contains(byte) { names.append(String(Unicode.Scalar(byte)!)) } else { names.append(String(Unicode.Scalar(next)!)); next += 1 }
        }
        let space = names[32]
        names += ["th", "the", space + "the"]
        let json: [String: Any] = ["model": ["vocab": Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, $0) }), "merges": [["t", "h"], ["th", "e"], [space, "the"]]]]
        let file = folder.appendingPathComponent("tokenizer.json")
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        let tokens = try TextTokens(file).encode("the the ä1234")
        #expect(tokens.prefix(2).map(\.id) == [257, 258])
        #expect(tokens.first?.range == 0..<3 && tokens.last?.range.upperBound == "the the ä1234".utf8.count)
        #expect(zip(tokens, tokens.dropFirst()).allSatisfy { $0.range.upperBound == $1.range.lowerBound })
        // A number outside of the table would send the GPU to foreign memory.
        for number in [8192, -1] {
            let broken = ["model": ["vocab": Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, $0 == 258 ? number : $0) }), "merges": [["t", "h"], ["th", "e"], [space, "the"]]]]
            try JSONSerialization.data(withJSONObject: broken).write(to: file)
            #expect(throws: ZonosFiles.Damage.self) { try TextTokens(file) }
        }
    }
    @Test func theKernelsCompile() throws {
        guard let device = MTLCreateSystemDefaultDevice(), ZonosModel.isSupported(by: device) else { return }
        #expect(try Pipelines.make(BackboneKernels.source, device: device)["quantized8s"] != nil)
        #expect(try Pipelines.make(CodecKernels.source, device: device)["products"] != nil)
    }
}
