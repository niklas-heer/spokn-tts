import Testing
import AppKit
@testable import Spokn

@Suite(.serialized) @MainActor struct IntegrationTests {
    @Test func formattedCopyWinsOverFlattenedAccessibilityText() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let html = "<p>Installed and verified.</p><ul><li><strong>Jürgen</strong> prepares audio ahead.</li><li>Speed changes preserve highlights.</li></ul><p><a href='https://example.com'>Pocket TTS</a> runs locally.</p>"
        board.setData(Data(html.utf8), forType: .html)
        board.setString("Installed and verified.Jürgen prepares audio ahead.Speed changes preserve highlights.Pocket TTS runs locally.", forType: .string)
        let copied = try #require(MacIntegration.clipboard(from: board)?.content)
        let flat = NSAttributedString(string: board.string(forType: .string)!)
        let selected = try #require(MacIntegration.preferredSelection(copied: copied, accessibility: flat))
        #expect(selected.string.components(separatedBy: .newlines).filter { !$0.isEmpty }.count >= 4)
        #expect(selected.string.contains("Jürgen"))
        let range = (selected.string as NSString).range(of: "Jürgen")
        let font = try #require(selected.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)
        #expect(NSFontManager.shared.traits(of: font).contains(.boldFontMask))
        let link = (selected.string as NSString).range(of: "Pocket TTS")
        #expect(selected.attribute(.link, at: link.location, effectiveRange: nil) != nil)
        #expect(MacIntegration.preferredSelection(copied: nil, accessibility: flat)?.string == flat.string)
    }
    @Test func detectedLanguageSelectsOnlyMatchingVoicesAndRestoresChoices() throws {
        let suite = "SpoknLanguages.\(UUID().uuidString)"
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        // The fake source keeps every download away from the real models.
        let speech = SpeechController(preferences: preferences, neural: NeuralReader(source: FakeSource(), output: FakeOutput()))
        let cases = [
            ("en", "Installed and verified. Jürgen now prepares audio ahead. Speed changes preserve synchronized word and sentence highlights.", "alba"),
            ("de", "Dieser deutsche Text wird mit der passenden Stimme vorgelesen. Die Sätze bleiben dabei gut lesbar und die Wörter werden hervorgehoben.", "juergen"),
            ("fr", "Ce texte est écrit en français. La voix doit correspondre à la langue du passage et lire chaque phrase naturellement.", "estelle"),
            ("es", "Este texto está escrito en español. La voz debe coincidir con el idioma del texto y leer cada frase de forma natural.", "lola"),
            ("it", "Questo testo è scritto in italiano. La voce deve corrispondere alla lingua del testo e leggere ogni frase in modo naturale.", "giovanni"),
            ("pt", "Este texto está escrito em português. A voz deve corresponder ao idioma do texto e ler cada frase de forma natural.", "rafael")
        ]
        for (language, text, voice) in cases {
            speech.load(ReadingDocument(attributedText: NSAttributedString(string: text)))
            #expect(speech.document.language == language)
            #expect(speech.matchingVoices.allSatisfy { SpeechController.voiceLanguage($0.language, matches: language) })
            #expect(speech.naturalVoices.allSatisfy { $0.language == language })
            speech.selectVoice("pocket.\(language).\(voice)")
            #expect(speech.naturalVoice?.language == language)
        }
        for (language, text, voice) in cases.reversed() {
            speech.load(ReadingDocument(attributedText: NSAttributedString(string: text)))
            #expect(speech.naturalVoice?.identifier == "pocket.\(language).\(voice)")
        }
        speech.load(ReadingDocument(attributedText: NSAttributedString(string: "これは日本語の文章です。選択した文章の言語に合った声で読み上げます。")))
        #expect(speech.document.language == "ja")
        #expect(speech.naturalVoice == nil)
        #expect(speech.matchingVoices.allSatisfy { $0.language.hasPrefix("ja") })
    }
    @Test func selectionRangeUsesUTF16AndRejectsInvalidRanges() {
        let text = "Before 👩🏽‍💻 Grüße after"
        let range = (text as NSString).range(of: "👩🏽‍💻 Grüße")
        #expect(MacIntegration.selectedSubstring(text, range: range) == "👩🏽‍💻 Grüße")
        #expect(MacIntegration.selectedSubstring(text, range: NSRange(location: NSNotFound, length: 1)) == nil)
        #expect(MacIntegration.selectedSubstring(text, range: NSRange(location: 0, length: Int.max)) == nil)
        #expect(MacIntegration.selectedSubstring(text, range: NSRange(location: 0, length: 0)) == nil)
    }
    @Test func copyFallbackRequiresFreshTextAndRestoresAllFormats() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("Original clipboard", forType: .string)
        board.setData(Data([1, 2, 3]), forType: NSPasteboard.PasteboardType("test.custom"))
        let stale = try await MacIntegration.copySelection(from: board) { }
        #expect(stale == nil)
        let fresh = try await MacIntegration.copySelection(from: board) {
            board.clearContents(); board.setString("Selected text 👋", forType: .string)
        }
        #expect(fresh?.string == "Selected text 👋")
        #expect(board.string(forType: .string) == "Original clipboard")
        #expect(board.data(forType: NSPasteboard.PasteboardType("test.custom")) == Data([1, 2, 3]))
    }
    @Test func naturalVoicesAreRememberedOnlyForTheirLanguage() throws {
        let suite = "SpoknTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let speech = SpeechController(preferences: defaults, neural: NeuralReader(source: FakeSource(), output: FakeOutput()))
        speech.selectVoice("pocket.en.alba")
        #expect(speech.naturalVoice?.key == "alba")
        speech.load(ReadingDocument(attributedText: NSAttributedString(string: "Dies ist ein deutscher Text. Wir hören aufmerksam zu.")))
        #expect(speech.naturalVoice?.language == "de")
        speech.selectVoice("pocket.en.alba")
        #expect(speech.preferredVoiceID == nil)
        speech.selectVoice("pocket.de.juergen")
        #expect(speech.naturalVoice?.name == "Jürgen")
        #expect(speech.canSpeak)
    }
    @Test func aVoiceIsFetchedOnRequestWhileTheOldOneKeepsReading() async throws {
        let suite = "SpoknTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = FakeSource(); source.missing = ["jane", "michael"]
        let output = FakeOutput()
        let speech = SpeechController(preferences: defaults, neural: NeuralReader(source: source, output: output))
        speech.load(ReadingDocument(attributedText: NSAttributedString(string: NeuralReaderTests.text)))
        #expect(speech.naturalVoice?.key == "F3", "Automatic takes the best voice that is here")
        #expect(speech.naturalVoiceOffer == nil)
        speech.start()
        // Cancelled: nothing changes.
        source.holdsDownloads = true
        speech.selectVoice("pocket.en.jane")
        await eventually { speech.download?.fraction == 0.5 }
        #expect(speech.state == .speaking); #expect(speech.naturalVoice?.key == "F3")
        #expect(speech.voiceOptions.first { $0.identifier == "pocket.en.jane" }?.progress == 0.5)
        speech.cancelDownload()
        #expect(speech.download == nil); #expect(speech.preferredVoiceID == nil)
        // Failed: the reading goes on, the reason shows, Retry tries again.
        source.holdsDownloads = false; source.failsDownloads = true
        speech.selectVoice("pocket.en.jane")
        await eventually { speech.playbackError != nil }
        #expect(speech.state == .speaking); #expect(speech.naturalVoice?.key == "F3")
        source.failsDownloads = false
        speech.retry()
        await eventually { speech.naturalVoice?.key == "jane" }
        #expect(speech.playbackError == nil); #expect(speech.download == nil)
        #expect(speech.preferredVoiceID == "pocket.en.jane")
        #expect(speech.state == .speaking)
        // A later choice wins over a voice that arrives afterwards.
        source.holdsDownloads = true
        speech.selectVoice("pocket.en.michael")
        await eventually { speech.download?.fraction == 0.5 }
        speech.selectVoice("pocket.en.alba")
        source.holdsDownloads = false
        await eventually { speech.download == nil }
        #expect(speech.naturalVoice?.key == "alba"); #expect(speech.preferredVoiceID == "pocket.en.alba")
        #expect(speech.voiceOptions.first { $0.identifier == "pocket.en.michael" }?.isReady == true)
        // The Mac goes to sleep: pause, also twice, and also while the output refuses to go on.
        speech.pauseForSystem(); speech.pauseForSystem()
        #expect(speech.state == .paused); #expect(!output.playing)
        output.refuses = true
        speech.toggle()
        #expect(speech.state == .paused); #expect(speech.playbackError != nil)
        output.refuses = false
        speech.retry()
        #expect(speech.state == .speaking); #expect(speech.playbackError == nil)
        // The headphones are gone.
        await eventually { output.appended > 0 }
        output.onDeviceLost?()
        #expect(speech.state == .paused)
        speech.stop()
    }
    private func eventually(_ condition: () -> Bool) async {
        for _ in 0..<600 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }
    /// A reading in progress while Jane is on her way.
    private func withDownload(_ body: @MainActor (SpeechController, FakeSource, FakeOutput) async throws -> Void) async throws {
        let suite = "SpoknTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = FakeSource(), output = FakeOutput(); source.missing = ["jane"]
        let speech = SpeechController(preferences: defaults, neural: NeuralReader(source: source, output: output))
        speech.load(ReadingDocument(attributedText: NSAttributedString(string: NeuralReaderTests.text)))
        defer { speech.stop() }
        speech.start(); source.holdsDownloads = true
        speech.selectVoice("pocket.en.jane")
        await eventually { speech.download?.fraction == 0.5 }
        try await body(speech, source, output)
    }
    @Test func aDamagedVoiceIsReplacedAndRetryBringsItBack() async throws {
        let suite = "SpoknDamage.\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = FakeSource(), speech = SpeechController(preferences: defaults, neural: NeuralReader(source: source, output: FakeOutput()))
        speech.load(ReadingDocument(attributedText: NSAttributedString(string: NeuralReaderTests.text)))
        #expect(speech.naturalVoice?.key == "F3")
        source.damaged = "F3"; source.failsDownloads = true
        speech.start()
        await eventually { speech.playbackError != nil }
        #expect(speech.state == .paused); #expect(speech.naturalVoice?.key != "F3", "Another voice is here")
        speech.retry()
        await eventually { speech.playbackError != nil && speech.download == nil }
        source.failsDownloads = false
        speech.retry()
        #expect(speech.download?.voice.key == "F3")
        await eventually { speech.naturalVoice?.key == "F3" }
        #expect(speech.playbackError == nil); #expect(speech.preferredVoiceID == nil, "Automatic stays automatic")
        speech.stop()
    }
    @Test func aDamagedSampleIsRepairedWithoutChoosingIt() async throws {
        let suite = "SpoknDamage.\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = FakeSource(), speech = SpeechController(preferences: defaults, neural: NeuralReader(source: source, output: FakeOutput()))
        speech.load(ReadingDocument(attributedText: NSAttributedString(string: NeuralReaderTests.text)))
        speech.selectVoice("pocket.en.alba")
        source.damaged = "F3"
        speech.previewVoice("supertonic.en.F3")
        await eventually { speech.playbackError != nil }
        let name = try #require(NaturalVoice.voices(for: "en").first { $0.key == "F3" }).name
        #expect(speech.playbackError?.summary == "\(name) stopped."); #expect(speech.naturalVoice?.key == "alba")
        speech.retry()
        #expect(speech.download?.voice.key == "F3")
        await eventually { speech.download == nil }
        #expect(speech.voiceOptions.first { $0.identifier == "supertonic.en.F3" }?.isReady == true)
        #expect(speech.preferredVoiceID == "pocket.en.alba"); #expect(speech.naturalVoice?.key == "alba")
        // Choosing the voice while its files are on their way is a choice.
        source.damaged = "F3"
        speech.previewVoice("supertonic.en.F3")
        await eventually { speech.playbackError != nil }
        source.holdsDownloads = true
        speech.retry(); speech.selectVoice("supertonic.en.F3")
        source.holdsDownloads = false
        await eventually { speech.naturalVoice?.key == "F3" }
        #expect(speech.preferredVoiceID == "supertonic.en.F3")
        speech.stop()
    }
    @Test func playingNeverStartsADownload() async throws {
        let suite = "SpoknDamage.\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = FakeSource(), speech = SpeechController(preferences: defaults, neural: NeuralReader(source: source, output: FakeOutput()))
        speech.load(ReadingDocument(attributedText: NSAttributedString(string: NeuralReaderTests.text)))
        // The files went away after Spokn looked for them.
        source.missing = ["F3"]
        speech.start()
        await eventually { speech.playbackError != nil }
        #expect(source.missing == ["F3"]); #expect(speech.state == .paused)
        speech.stop()
    }
    @Test func aJumpKeepsTheSpeechThatIsStillUseful() async throws {
        let suite = "SpoknJump.\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = FakeSource(), output = FakeOutput(), speech = SpeechController(preferences: defaults, neural: NeuralReader(source: source, output: output))
        let document = ReadingDocument(attributedText: NSAttributedString(string: NeuralReaderTests.text))
        source.delay = .milliseconds(3)
        speech.load(document); speech.start()
        await eventually { source.texts.count == 2 }
        // The second sentence is being made. Somebody goes back into the first one.
        speech.seek(to: document.words[2].location)
        await eventually { output.appended > 0 }
        source.delay = .zero
        await eventually { output.listen(0.5); return speech.state == .finished }
        #expect(source.cancellations == 0); #expect(source.texts.filter { $0.contains("second") }.count == 1)
        speech.stop()
    }
    @Test func aVoiceThatArrivesNeverBreaksASystemPause() async throws {
        try await withDownload { speech, source, output in
            speech.previewVoice("pocket.en.alba")
            speech.pauseForSystem()
            #expect(speech.state == .paused)
            source.holdsDownloads = false
            await eventually { speech.naturalVoice?.key == "jane" }
            #expect(speech.state == .paused); #expect(!output.playing)
        }
    }
    @Test func aVoiceNobodyWaitsForFailsSilently() async throws {
        try await withDownload { speech, source, _ in
            speech.selectVoice("pocket.en.alba")
            source.failsDownloads = true; source.holdsDownloads = false
            await eventually { speech.download == nil }
            #expect(speech.playbackError == nil); #expect(speech.naturalVoice?.key == "alba")
        }
    }
    @Test func aFailedDownloadStaysInItsLanguage() async throws {
        try await withDownload { speech, source, _ in
            speech.load(ReadingDocument(attributedText: NSAttributedString(string: "Dies ist ein deutscher Text. Wir hören aufmerksam zu.")))
            speech.selectVoice("pocket.de.juergen")
            source.failsDownloads = true; source.holdsDownloads = false
            await eventually { speech.download == nil }
            #expect(speech.playbackError == nil)
            #expect(speech.preferredVoiceID == "pocket.de.juergen")
        }
    }
    @Test func aVoiceThatCannotSpeakDoesNotReplaceOneThatCan() async throws {
        try await withDownload { speech, source, _ in
            source.mute = "jane"; source.holdsDownloads = false
            await eventually { speech.playbackError != nil }
            #expect(speech.naturalVoice?.key == "F3"); #expect(speech.preferredVoiceID == nil)
        }
    }
    @Test func automaticIgnoresAVoiceThatNeverSpoke() async throws {
        let suite = "SpoknTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // Nora comes first in Automatic, so she would replace Lina as soon as her files are here.
        let source = FakeSource(); source.missing = ["F3"]; source.mute = "F3"
        let speech = SpeechController(preferences: defaults, neural: NeuralReader(source: source, output: FakeOutput()))
        speech.load(ReadingDocument(attributedText: NSAttributedString(string: NeuralReaderTests.text)))
        defer { speech.stop() }
        let before = try #require(speech.naturalVoice?.identifier)
        speech.start(); speech.selectVoice("supertonic.en.F3")
        await eventually { speech.playbackError != nil }
        speech.refreshVoices()
        #expect(speech.naturalVoice?.identifier == before); #expect(speech.state == .speaking)
        #expect(speech.voiceOptions.first { $0.identifier == "supertonic.en.F3" }?.isReady == false)
        source.mute = nil
        speech.selectVoice("supertonic.en.F3")
        await eventually { speech.naturalVoice?.key == "F3" }
        do {
        }
    }
    @Test(arguments: ["“Read me next,” she said and closed the heavy book. Then nobody spoke.", "• Read this one before all the others. • Then nobody spoke."])
    func nextMovesOnFromAQuoteOrBullet(rest: String) async throws {
        let suite = "SpoknTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = FakeSource(), output = FakeOutput(); source.holdsTiming = true
        let speech = SpeechController(preferences: defaults, neural: NeuralReader(source: source, output: output))
        speech.load(ReadingDocument(attributedText: NSAttributedString(string: "This is the first sentence.\n" + rest.replacingOccurrences(of: " •", with: "\n•"))))
        defer { speech.stop() }
        let text = speech.document.text as NSString, second = text.range(of: "Read").location, third = text.range(of: "Then").location
        speech.start()
        let words = speech.document.words.filter { $0.location < second }.count + 3
        for _ in 0..<words { await eventually { output.appended - output.consumed >= 100 }; output.listen(0.1) }
        await eventually { speech.cursor.restartOffset == second }
        speech.skip(1)
        #expect(speech.cursor.restartOffset == third)
    }
    @Test func theNextSentenceIsAheadEvenWithoutWordTimes() async throws {
        let suite = "SpoknTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = FakeSource(), output = FakeOutput(); source.holdsTiming = true
        let speech = SpeechController(preferences: defaults, neural: NeuralReader(source: source, output: output))
        speech.load(ReadingDocument(attributedText: NSAttributedString(string: NeuralReaderTests.text)))
        defer { speech.stop() }
        let sentences = speech.document.sentences
        speech.start()
        // Ten words into the second sentence.
        let words = speech.document.words.filter { $0.location < sentences[1].location }.count + 10
        for _ in 0..<words { await eventually { output.appended - output.consumed >= 100 }; output.listen(0.1) }
        await eventually { speech.cursor.restartOffset == sentences[1].location }
        speech.skip(1)
        #expect(speech.cursor.restartOffset == sentences[2].location)
        speech.skip(-1)
        #expect(speech.cursor.restartOffset == sentences[1].location)
    }
    @Test func theBestEngineComesFirst() {
        for language in ["en", "de", "fr", "nl"] { #expect(NaturalVoice.voices(for: language, withZonos: false).first?.identifier == "supertonic.\(language).F3") }
        #expect(NaturalVoice.voices(for: "de", withZonos: true).first?.identifier == "zonos.de.Mara")
        #expect(NaturalVoice.voices(for: "fr", withZonos: true).first?.identifier == "supertonic.fr.F3")
        let engines = NaturalVoice.voices(for: "en", withZonos: true).map(\.engine)
        #expect(engines == [NaturalVoice.Engine.zonos, .supertonic, .pocket].flatMap { engine in engines.filter { $0 == engine } })
    }
    @Test func aChosenPocketVoiceStays() throws {
        let suite = "SpoknTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func voice(missing: Set<String> = []) -> String? {
            let source = FakeSource(); source.missing = missing
            let speech = SpeechController(preferences: defaults, neural: NeuralReader(source: source, output: FakeOutput()))
            speech.load(ReadingDocument(attributedText: NSAttributedString(string: NeuralReaderTests.text)))
            return speech.naturalVoice?.key
        }
        #expect(voice() == "F3")
        // Until a Supertonic voice is downloaded, the one that is here goes on reading.
        #expect(voice(missing: ["F1", "F3", "F5", "M3", "M4", "M5"]) == "alba")
        defaults.set("pocket.en.jane", forKey: "native.voice.en")
        #expect(voice() == "jane")
    }
    @Test func aVoiceThatNoLongerExistsCountsAsNoChoice() throws {
        let suite = "SpoknTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // Spokn 0.4 offered Cosette. The licence of its recordings doesn't allow that.
        defaults.set("pocket.en.cosette", forKey: "native.voice.en")
        let speech = SpeechController(preferences: defaults, neural: NeuralReader(source: FakeSource(), output: FakeOutput()))
        speech.load(ReadingDocument(attributedText: NSAttributedString(string: NeuralReaderTests.text)))
        #expect(speech.naturalVoice?.key == "F3")
    }
    @Test func withoutANaturalVoiceAppleReadsAndTheDownloadIsOffered() throws {
        let suite = "SpoknTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = FakeSource(); source.missing = Set(NaturalVoice.voices(for: "en").map(\.key))
        let speech = SpeechController(preferences: defaults, neural: NeuralReader(source: source, output: FakeOutput()))
        speech.load(ReadingDocument(attributedText: NSAttributedString(string: NeuralReaderTests.text)))
        #expect(speech.naturalVoice == nil)
        #expect(speech.naturalVoiceOffer?.name == NaturalVoice.voices(for: "en").first?.name)
        #expect(speech.voiceOptions.filter { $0.kind == .natural }.allSatisfy { !$0.isReady })
    }
    /// Whoever selects text never sees the welcome page, so the offer comes when an Apple voice is done.
    @Test func theDownloadIsOfferedOnceAnAppleVoiceIsDone() throws {
        _ = NSApplication.shared
        let suite = "SpoknTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = FakeSource(); source.missing = Set(NaturalVoice.voices(for: "en").map(\.key))
        let speech = SpeechController(preferences: defaults, neural: NeuralReader(source: source, output: FakeOutput()))
        let best = try #require(NaturalVoice.voices(for: "en").first?.name)
        let controller = FloatingPanelController(preferences: defaults, speech: speech), strip = try #require(controller.reader.strip)
        controller.reader.load(CapturedText(content: NSAttributedString(string: "One sentence is enough for this little test."), source: "Test"))
        #expect(speech.offerAfterReading == nil && strip.message == nil)
        speech.skip(1)
        #expect(speech.state == .finished && speech.offerAfterReading?.name == best)
        #expect(strip.message?.text == "\(best) sounds more natural.")
        #expect(strip.message?.actions.map(\.title).last == "Not Now")
        if let folder = ProcessInfo.processInfo.environment["SPOKN_OFFER_PICTURE"] {
            controller.reader.view.layoutSubtreeIfNeeded()
            let view = controller.reader.view, bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder + "/offer.png"))
        }
        // An Apple voice somebody chose is no makeshift.
        let apple = try #require(speech.matchingVoices.first)
        defaults.set(apple.identifier, forKey: "native.voice.en")
        #expect(speech.offerAfterReading == nil)
        defaults.removeObject(forKey: "native.voice.en")
        strip.message?.actions.last?.run()
        #expect(speech.offerAfterReading == nil && strip.message == nil)
        // Closing the panel is an answer too, until the next start.
        defaults.removeObject(forKey: "native.offer.declined")
        #expect(speech.offerAfterReading != nil)
        speech.stop(); speech.skip(1); speech.skip(1)
        #expect(speech.offerAfterReading == nil)
    }
}
