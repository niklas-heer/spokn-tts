import Testing
import AppKit
@testable import Spokn

@Suite(.serialized) @MainActor struct ReadingTests {
    @Test func preservesRichTextAndUnicode() {
        let text = "Grüße 👩🏽‍💻\nDas ist schön.\n\n• Café\n• Spaß\n\nEin Gedanke."
        let rich = NSMutableAttributedString(string: text)
        let emphasis = (text as NSString).range(of: "schön")
        rich.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 16), range: emphasis)
        let document = ReadingDocument(attributedText: rich)
        #expect(document.text == text)
        #expect(document.language == "de")
        for word in document.words { #expect(Range(word, in: text) != nil) }
        #expect(document.attributedText.attribute(.font, at: emphasis.location, effectiveRange: nil) as? NSFont == .boldSystemFont(ofSize: 16))
        rich.mutableString.setString("Changed source")
        #expect(document.text == text)
        #expect(document.attributedText.string == text)
    }
    @Test func browserClipboardPreservesEmphasisWithoutResources() throws {
        let html = "<html><head><style>body { background: url(https://example.com/pixel); }</style></head><body><h2>A thought</h2><p>Hello <b>beautiful</b> world.</p><script>alert('no')</script><img src='https://example.com/pixel'></body></html>"
        let rich = try #require(MacIntegration.richHTML(Data(html.utf8)))
        #expect(rich.string.contains("A thought"))
        #expect(rich.string.contains("Hello beautiful world."))
        #expect(!rich.string.contains("alert"))
        let bold = (rich.string as NSString).range(of: "beautiful")
        let font = try #require(rich.attribute(.font, at: bold.location, effectiveRange: nil) as? NSFont)
        #expect(NSFontManager.shared.traits(of: font).contains(.boldFontMask))
    }
    @Test func sentenceTracksWordAfterSpeedChange() {
        let text = "Hello 👩🏽‍💻. Eine schöne Welt. Noch ein Satz."
        let document = ReadingDocument(attributedText: NSAttributedString(string: text))
        let offset = (text as NSString).range(of: "schöne").location
        var cursor = SpeechCursor()
        let old = cursor.begin(length: document.utf16Count, offset: 0)
        #expect(cursor.accept(NSRange(location: offset, length: 6), session: old)?.location == offset)
        let fresh = cursor.begin(length: document.utf16Count, offset: cursor.restartOffset)
        #expect(cursor.accept(NSRange(location: 0, length: 5), session: old) == nil)
        let word = cursor.accept(NSRange(location: 0, length: 6), session: fresh)!
        #expect(word == NSRange(location: offset, length: 6))
        let sentence = document.sentence(containing: word)!
        #expect((text as NSString).substring(with: sentence).contains("Eine schöne Welt."))
        #expect(!((text as NSString).substring(with: sentence).contains("Noch")))
    }
    @Test func pauseSeekAndStopRejectStaleCallbacks() {
        var cursor = SpeechCursor()
        let first = cursor.begin(length: 100, offset: 25)
        _ = cursor.accept(NSRange(location: 7, length: 4), session: first)
        cursor.invalidate()
        #expect(cursor.restartOffset == 32)
        #expect(cursor.accept(NSRange(location: 12, length: 5), session: first) == nil)
        let resumed = cursor.begin(length: 100, offset: 32)
        #expect(cursor.accept(NSRange(location: 0, length: 4), session: resumed)?.location == 32)
        let seek = cursor.begin(length: 100, offset: 70)
        #expect(cursor.accept(NSRange(location: 5, length: 4), session: resumed) == nil)
        #expect(cursor.accept(NSRange(location: 0, length: 8), session: seek)?.location == 70)
        cursor.invalidate()
        #expect(cursor.accept(NSRange(location: 10, length: 4), session: seek) == nil)
    }
    @Test func rejectsInvalidSpeechRanges() {
        var cursor = SpeechCursor(); let token = cursor.begin(length: 20, offset: 10)
        for range in [NSRange(location: NSNotFound, length: 1), NSRange(location: -1, length: 2), NSRange(location: 9, length: 3), NSRange(location: 0, length: 0), NSRange(location: Int.max, length: Int.max)] {
            #expect(cursor.accept(range, session: token) == nil)
        }
    }
    @Test func sentenceNavigationAndEmptyText() {
        let document = ReadingDocument(attributedText: NSAttributedString(string: "First thought. Another idea!"))
        let next = document.sentenceStart(from: 0, direction: 1)
        #expect(next > 0)
        #expect(document.sentenceStart(from: next, direction: -1) == 0)
        #expect(document.sentenceStart(from: next, direction: 1) == document.utf16Count)
        let empty = ReadingDocument(attributedText: NSAttributedString(string: ""))
        #expect(empty.words.isEmpty)
        #expect(empty.sentence(containing: NSRange(location: 0, length: 1)) == nil)
    }
    @Test func voiceFollowsLanguageAndRateIsBounded() {
        let controller = SpeechController()
        let originalRate = controller.rate
        defer { controller.setRate(originalRate) }
        for (text, language) in [("Das ist ein deutscher Text. Wir hören den Worten aufmerksam zu.", "de"), ("This is an English passage. We are listening carefully to the words.", "en")] {
            controller.load(ReadingDocument(attributedText: NSAttributedString(string: text)))
            #expect(controller.document.language == language)
            if let voice = controller.selectedVoice { #expect(voice.language.hasPrefix(language)) }
        }
        controller.setRate(10); #expect(controller.rate == 2)
        controller.setRate(0); #expect(controller.rate == 0.5)
        controller.setRate(.nan); #expect(controller.rate == 0.5)
    }
    @Test func panelIsFloatingCompactAndDoesNotBecomeMainWindow() {
        _ = NSApplication.shared
        let controller = FloatingPanelController()
        let panel = controller.window as! FloatingPanel
        panel.contentView?.layoutSubtreeIfNeeded()
        #expect(panel.level == .floating)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
        #expect(panel.frame.size == NSSize(width: 640, height: 448))
        #expect(controller.reader.scroll.frame.height == 392)
        #expect(controller.reader.strip.frame.height == 56)
    }
    @Test func panelStaysOnScreenAndKeepsItsPlacePerDisplay() {
        let screen = NSRect(x: 16, y: 16, width: 1_000, height: 700)
        #expect(FloatingPanelController.fit(NSRect(x: 900, y: -50, width: 640, height: 448), in: screen) == NSRect(x: 376, y: 16, width: 640, height: 448))
        #expect(FloatingPanelController.fit(NSRect(x: 0, y: 0, width: 2_000, height: 2_000), in: screen) == screen)
    }
    @Test func completionStaysVisibleUnlessEnabledAndReopeningCancelsDismissal() async throws {
        _ = NSApplication.shared
        let suite = "SpoknPanelTests.\(UUID().uuidString)"
        let preferences = try #require(UserDefaults(suiteName: suite))
        let controller = FloatingPanelController(preferences: preferences)
        defer { controller.dismiss(); preferences.removePersistentDomain(forName: suite) }
        #expect(!controller.dismissAfterPlayback)
        #expect(controller.window?.hidesOnDeactivate == false)
        guard controller.reader.speech.selectedVoice != nil else { return }
        controller.receive(CapturedText(content: NSAttributedString(string: "Hello."), source: "Test"))
        for _ in 0..<100 where controller.reader.speech.state != .finished {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(controller.reader.speech.state == .finished)
        #expect(controller.reader.view.frame.height == 448)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(controller.window?.isVisible == true)
        controller.dismissAfterPlayback = true
        #expect(FloatingPanelController(preferences: preferences).dismissAfterPlayback)
        for _ in 0..<100 where controller.window?.isVisible == true { try await Task.sleep(for: .milliseconds(50)) }
        #expect(controller.window?.isVisible == false)
        controller.show()
        controller.reader.speech.start()
        for _ in 0..<100 where controller.reader.speech.state != .finished {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(controller.reader.speech.state == .finished)
        controller.show()
        try await Task.sleep(for: .milliseconds(1500))
        #expect(controller.window?.isVisible == true)
        controller.dismissAfterPlayback = true
        controller.dismissAfterPlayback = false
        try await Task.sleep(for: .milliseconds(1500))
        #expect(controller.window?.isVisible == true)
    }
    @Test func highlightsAreCenteredOnTypeAndExcludeParagraphSpacing() throws {
        _ = NSApplication.shared
        let reader = ReaderController(); _ = reader.view
        let font = NSFont.systemFont(ofSize: 21)
        let style = NSMutableParagraphStyle(); style.lineSpacing = 20; style.paragraphSpacing = 70
        let text = "A centered thought.\nAnother sentence that wraps onto several lines in a narrow container."
        reader.textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: [.font: font, .paragraphStyle: style]))
        reader.textView.textContainer?.widthTracksTextView = false
        reader.textView.textContainer?.containerSize = NSSize(width: 220, height: 2000)
        let word = (text as NSString).range(of: "centered")
        let sentence = (text as NSString).range(of: "A centered thought.")
        let wordRect = try #require(reader.highlightLayout.highlightRects(for: word).first)
        let sentenceRect = try #require(reader.highlightLayout.highlightRects(for: sentence).first)
        #expect(abs(wordRect.midY - sentenceRect.midY) < 0.1)
        #expect(wordRect.height < 30, "Highlight height must not absorb line/paragraph spacing")
        #expect(sentenceRect.width < 220, "Highlight must stop at text, not fill trailing line space")
        let wraps = reader.highlightLayout.highlightRects(for: NSRange(location: NSMaxRange(sentence) + 1, length: (text as NSString).length - NSMaxRange(sentence) - 1))
        #expect(wraps.count > 1)
        #expect(wraps.allSatisfy { abs($0.height - wordRect.height) < 0.1 })
        #expect(reader.highlightLayout.highlightRects(for: NSRange(location: Int.max, length: 5)).isEmpty)
    }
    /// Pictures of every state, to look at: `SPOKN_RENDER_PREVIEW=1 swift test --filter renderPreview`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPOKN_RENDER_PREVIEW"] != nil))
    func renderPreview() throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/native")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let markdown = "# A night on the salt marsh\n\nAt low tide, the path to the hide was dry. We could **hear the curlews** calling across the creek before we saw them.\n\nBy dusk we had two entries in the [field notes](https://example.com).\n\n- A barn owl flew low over the reeds.\n- Three hares sat on the sea wall.\n\nI saved the recording as `marsh.wav`. You can hear the wind turn halfway through."
        let long = markdown + "\n\n" + (1...12).map { "Paragraph \($0) goes on about the tide, the wind and the birds that crossed the marsh that evening." }.joined(separator: "\n\n")
        let suite = "SpoknPictures.\(UUID().uuidString)"
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        func picture(_ name: String, text: String?, word: String?, dark: Bool, size: NSSize = FloatingPanelController.standardSize, prepare: (ReaderController) -> Void = { _ in }) throws {
            // Every natural voice counts as installed, as on a Mac that has been used for a while.
            let source = FakeSource(); source.hasZonos = true
            let speech = SpeechController(preferences: preferences, neural: NeuralReader(source: source, output: FakeOutput()))
            let controller = FloatingPanelController(preferences: preferences, speech: speech), reader = controller.reader
            controller.window?.setContentSize(size)
            reader.view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            reader.view.layoutSubtreeIfNeeded()
            if let text { reader.load(CapturedText(content: NSAttributedString(string: text), source: "Preview")); reader.speech.toggle() }
            defer { reader.speech.stop() }
            if let word {
                let range = (reader.textView.string as NSString).range(of: word)
                reader.guide.mark(sentence: reader.speech.document.sentence(containing: range)); reader.guide.mark(word: range)
            }
            prepare(reader)
            reader.guide.settle(); reader.view.layoutSubtreeIfNeeded()
            let bitmap = try #require(reader.view.bitmapImageRepForCachingDisplay(in: reader.view.bounds))
            reader.view.cacheDisplay(in: reader.view.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("preview-\(name).png"))
        }
        try picture("light", text: markdown, word: "hide", dark: false)
        try picture("dark", text: markdown, word: "hide", dark: true)
        try picture("code", text: markdown, word: "marsh.wav", dark: false)
        let code = "Set the speed before you start:\n\n```swift\nlet voice = Voice(named: \"Alba\")\nvoice.speed = 1.25\nfor page in book {\n    voice.read(page)\n}\n```\n\nThen press ⌘⇧S to read selected text."
        for dark in [false, true] {
            let name = dark ? "dark" : "light"
            try picture("codeblock-\(name)", text: code, word: "read", dark: dark)
            try picture("shortcut-\(name)", text: code, word: "⌘⇧S", dark: dark)
        }
        // A wide drawing with a ring at each end: both have to be on the page, and round.
        let drawing = NSImage(size: NSSize(width: 900, height: 300), flipped: false) { rect in
            NSColor.systemTeal.setFill(); rect.fill(); NSColor.white.setStroke()
            for x in [20, 620] as [CGFloat] { let ring = NSBezierPath(ovalIn: NSRect(x: x, y: 20, width: 260, height: 260)); ring.lineWidth = 16; ring.stroke() }
            return true
        }
        let png = try #require(drawing.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]))
        for (name, zoom) in [("picture-narrow", 1), ("picture-zoomed", 2)] as [(String, CGFloat)] {
            try picture(name, text: nil, word: nil, dark: false, size: NSSize(width: 420, height: 448)) { reader in
                reader.setZoom(zoom)
                reader.load(CapturedText(content: HTMLText.attributedString(Data("<p>Before it.</p><img src='data:image/png;base64,\(png.base64EncodedString())'><p>After it.</p>".utf8))!, source: "Preview"))
                reader.setZoom(zoom); reader.view.layoutSubtreeIfNeeded(); reader.speech.toggle()
            }
        }
        preferences.removeObject(forKey: "native.zoom")
        try picture("narrow", text: markdown, word: "curlews", dark: true, size: NSSize(width: 420, height: 300))
        try picture("wide", text: markdown, word: "reeds", dark: false, size: NSSize(width: 940, height: 520))
        try picture("welcome-light", text: nil, word: nil, dark: false)
        try picture("welcome-dark", text: nil, word: nil, dark: true)
        try picture("message", text: markdown, word: "entries", dark: false) { $0.strip.show(.init(text: "June stopped.", isError: true, actions: [.init(title: "Retry") {}, .init(title: "Voices") {}])) }
        try picture("detached", text: long, word: "hide", dark: true) { reader in
            reader.scroll.contentView.scroll(to: NSPoint(x: 0, y: 420))
            #expect(!reader.guide.isFollowing)
        }
        for dark in [false, true] {
            let speech = SpeechController(); speech.load(ReadingDocument(attributedText: NSAttributedString(string: markdown)))
            for (name, content) in [("voices", VoicePopover(speech: speech)), ("speed", SpeedPopover())] as [(String, NSViewController)] {
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 380), styleMask: .borderless, backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); window.contentViewController = content
                window.backgroundColor = .windowBackgroundColor
                window.setFrameOrigin(NSPoint(x: -9_000, y: -9_000)); window.orderBack(nil); defer { window.orderOut(nil) }
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                content.view.layoutSubtreeIfNeeded()
                let bitmap = try #require(content.view.bitmapImageRepForCachingDisplay(in: content.view.bounds))
                content.view.cacheDisplay(in: content.view.bounds, to: bitmap)
                try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("preview-\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }
    @Test func speedUsesQuarterSteps() {
        for (input, expected): (Float, Float) in [(0.51, 0.5), (0.72, 0.75), (0.99, 1), (1.24, 1.25), (1.49, 1.5), (1.76, 1.75), (1.99, 2)] {
            #expect(SpeechController.snappedRate(input) == expected)
        }
        let popover = SpeedPopover(); _ = popover.view
        #expect(popover.slider.numberOfTickMarks == 7)
        #expect(popover.slider.allowsTickMarkValuesOnly)
        #expect(popover.slider.tickMarkValue(at: 2) == 1)
    }
    @Test func voicesCanBeChosenOnTheWelcomePage() throws {
        _ = NSApplication.shared
        let suite = "SpoknVoices.\(UUID().uuidString)"
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let reader = FloatingPanelController(preferences: preferences).reader
        reader.view.layoutSubtreeIfNeeded()
        #expect(reader.isWelcome)
        #expect(!reader.strip.voice.isHiddenOrHasHiddenAncestor)
        #expect(reader.strip.voice.attributedTitle.string.contains(reader.speech.activeVoiceName))
        let list = VoicePopover(speech: reader.speech); _ = list.view
        let options = reader.speech.voiceOptions
        #expect(options.first?.kind == .automatic)
        #expect(options.filter(\.isChosen).count == 1)
        #expect(list.rows.count >= options.count + 1)
        guard let voice = options.last(where: { $0.kind == .apple }) else { return }
        reader.speech.selectVoice(voice.identifier)
        #expect(reader.speech.selectedVoice?.identifier == voice.identifier)
        #expect(reader.speech.voiceOptions.first(where: \.isChosen)?.identifier == voice.identifier)
        #expect(reader.strip.voice.attributedTitle.string.contains(voice.name))
    }
    @Test func voicePreferencesAreRestrictedAndRememberedPerLanguage() throws {
        let suite = "SpoknTests.\(UUID().uuidString)"
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let controller = SpeechController(preferences: preferences)
        let english = ReadingDocument(attributedText: NSAttributedString(string: "This is an English passage. Listen to the words."))
        let german = ReadingDocument(attributedText: NSAttributedString(string: "Dies ist ein deutscher Text. Wir hören den Worten aufmerksam zu."))
        controller.load(english)
        #expect(controller.matchingVoices.allSatisfy { $0.language.hasPrefix("en") })
        guard let englishVoice = controller.matchingVoices.last else { return }
        controller.selectVoice(englishVoice.identifier)
        #expect(controller.selectedVoice?.identifier == englishVoice.identifier)
        controller.load(german)
        #expect(controller.matchingVoices.allSatisfy { $0.language.hasPrefix("de") })
        controller.selectVoice(englishVoice.identifier)
        #expect(controller.preferredVoiceID == nil)
        if let voice = controller.matchingVoices.first {
            controller.selectVoice(voice.identifier)
            #expect(controller.selectedVoice?.identifier == voice.identifier)
        }
        controller.load(english)
        #expect(controller.selectedVoice?.identifier == englishVoice.identifier)
        let restarted = SpeechController(preferences: preferences)
        restarted.load(english)
        #expect(restarted.selectedVoice?.identifier == englishVoice.identifier)
        restarted.selectVoice(nil)
        #expect(restarted.preferredVoiceID == nil)
        #expect(SpeechController.voiceLanguage("zh-CN", matches: "zh-Hans"))
        #expect(!SpeechController.voiceLanguage("zh-TW", matches: "zh-Hans"))
    }
    @Test func highlightsDoNotModifyOriginalFormatting() {
        _ = NSApplication.shared
        let reader = ReaderController(); _ = reader.view
        let rich = NSAttributedString(string: "Bold thought. Another sentence.", attributes: [.font: NSFont.boldSystemFont(ofSize: 14)])
        reader.textView.textStorage?.setAttributedString(rich)
        let word = NSRange(location: 0, length: 4)
        reader.guide.mark(sentence: NSRange(location: 0, length: 13)); reader.guide.mark(word: word)
        #expect(!reader.highlightLayout.marks.word.isEmpty)
        #expect(reader.textView.attributedString().isEqual(to: rich))
        reader.guide.clear()
        #expect(reader.textView.attributedString().isEqual(to: rich))
    }

    @Test func markdownRendersStructureBeforeSpeechTokenization() throws {
        let input = "# Grüße 👩🏽‍💻\n\nA **bold** and *gentle* thought with `code`.\n\n- First idea\n- [Second idea](https://example.com)\n\n> A quotation.\n\n```swift\nlet value = 1\nprint(value)\n```"
        let rich = TextFormatting.prepare(NSAttributedString(string: input))
        #expect(rich.string.hasPrefix("Grüße 👩🏽‍💻\nA bold and gentle thought with code.\n•\tFirst idea\n•\tSecond idea\n"))
        #expect(rich.string.contains("let value = 1\nprint(value)"))
        let bold = (rich.string as NSString).range(of: "bold")
        let font = try #require(rich.attribute(.font, at: bold.location, effectiveRange: nil) as? NSFont)
        #expect(NSFontManager.shared.traits(of: font).contains(.boldFontMask))
        let link = (rich.string as NSString).range(of: "Second idea")
        #expect(rich.attribute(.link, at: link.location, effectiveRange: nil) as? URL == URL(string: "https://example.com"))
        let document = ReadingDocument(attributedText: rich)
        #expect(document.wordStart(near: bold.location + 2) == bold.location)
        #expect(document.words.allSatisfy { Range($0, in: rich.string) != nil })
        let literal = "A plain line.\nAnother line.\n\nPrice: $5 * 2; foo_bar_baz."
        #expect(TextFormatting.prepare(NSAttributedString(string: literal)).string == literal)
        let styled = NSAttributedString(string: "**Keep the editor's text**", attributes: [.font: NSFont.boldSystemFont(ofSize: 15)])
        #expect(TextFormatting.prepare(styled).isEqual(to: styled))
        let html = TextFormatting.prepare(NSAttributedString(string: "<h1>A heading</h1><p>A <strong>thought</strong>.</p>"))
        #expect(html.string.contains("A heading\n"))
        #expect(html.string.contains("A thought."))
    }

    @Test func wordHitTestingAndSeekingFollowRenderedUTF16Text() throws {
        _ = NSApplication.shared
        let panel = FloatingPanelController()
        let reader = panel.reader
        reader.load(CapturedText(content: NSAttributedString(string: "# A thought\n\nHello 👩🏽‍💻. A **beautiful** second sentence.\n\nThe last thought."), source: "Test"))
        reader.speech.stop()
        defer { reader.speech.stop() }
        reader.view.layoutSubtreeIfNeeded()
        reader.highlightLayout.ensureLayout(for: try #require(reader.textView.textContainer))
        let text = reader.textView.string as NSString
        for target in ["last", "beautiful", "Hello"] {
            let range = text.range(of: target)
            let box = try #require(reader.highlightLayout.highlightRects(for: range).first)
            let origin = reader.textView.textContainerOrigin
            let point = NSPoint(x: box.midX + origin.x, y: box.midY + origin.y)
            let position = try #require(reader.textView.character(at: point))
            #expect(NSLocationInRange(position, range))
            reader.textView.onReadHere?(position)
            #expect(reader.speech.cursor.restartOffset == range.location)
            #expect(reader.highlightLayout.word == range)
            #expect(reader.highlightLayout.sentence == reader.speech.document.sentence(containing: range))
        }
        #expect(reader.textView.character(at: NSPoint(x: -10, y: -10)) == nil)
        #expect(reader.textView.character(at: NSPoint(x: 700, y: 1000)) == nil)
    }

    // MARK: Words on the page and in the voice

    private func document(_ text: String) -> ReadingDocument { ReadingDocument(attributedText: NSAttributedString(string: text)) }
    @Test func aShortcutIsOneWordOnThePageToo() throws {
        let text = "Press ⌘⇧S to read selected text", found = document(text)
        #expect(found.words.map { (text as NSString).substring(with: $0) } == ["Press", "⌘⇧S", "to", "read", "selected", "text"])
        for offset in 6...8 { #expect(found.wordStart(near: offset) == 6, "Every key belongs to the shortcut") }
        func words(_ text: String) -> [String] { document(text).words.map { (text as NSString).substring(with: $0) } }
        #expect(words("Press Cmd-Shift-P now and read on").contains("Cmd-Shift-P"))
        #expect(words("Das ist z. B. ein schöner Tag im Sommer").contains("z. B."))
        #expect(words("The whole thing costs $5.50 in the shop").contains("$5.50"))
    }
    /// Whatever the voice expands, the page has a word at exactly that place.
    @Test func thePageKnowsEveryPlaceTheVoiceExpands() {
        for example in SpokenTextTests.english + SpokenTextTests.german {
            let padding = example.language == "de" ? "Das ist ein ganz gewöhnlicher deutscher Satz, der hier steht. " : "This is a very ordinary English sentence that just stands here. "
            let text = padding + example.source, found = document(text), source = text as NSString
            guard found.language == example.language else { continue }
            #expect(zip(found.words, found.words.dropFirst()).allSatisfy { NSMaxRange($0) <= $1.location }, "Words overlap in \(example.source)")
            #expect(found.words.allSatisfy { $0.length > 0 && Range($0, in: text) != nil })
            let spoken = SpokenText(text, language: found.language)
            for word in spoken.words where (spoken.text as NSString).substring(with: word.spoken) != source.substring(with: word.source) {
                #expect(found.words.contains(word.source), "\(source.substring(with: word.source)) in \(example.source)")
            }
        }
    }
    @Test func ordinaryProseKeepsTheTokenizersWords() {
        let text = "Don’t go, she said. The well-known café was open; nobody spoke for a while."
        #expect(document(text).words.count == 15)
        #expect(document("今日は天気がいいので、公園まで歩いて行きました。").words.count > 6, "No spaces, still words")
    }
    @Test(arguments: [
        ["Am 27. Dezember geht es los. ", "Dann ist Schluss."],
        ["Vom 3. bis 5. Mai ist zu. ", "Danach nicht."],
        ["Nimm z.\u{202F}B. Milch. ", "Oder d. h. Quark."],
        ["Das kostet ca. 30 Euro bzw. 40 Euro. ", "Das ist viel."],
        ["Er kam im 3. Stock an. ", "Der 1. FC Köln spielt dort."],
        ["Im 19. Jahrhundert war das anders. ", "Um 500 v. Chr. auch."],
        ["Wir hörten Johann S. Bach und J. R. R. Tolkien. ", "Prof. Dr. Meier kam auch."],
        ["Es gab Milch, Brot usw. ", "Dann kam der Käse."],
        ["Er zahlt 3.500 Euro. ", "Das waren 27. ", "Danach kam nichts."],
        ["Die Kranken-\nversicherung zahlt nicht. ", "Die Pflege\u{AD}\nversicherung auch nicht."],
        ["See Fig. 3 and No. 5. ", "He read J. R. R. Tolkien at home."],
        ["The letter was from Vitamin C. ", "It helps."],
        ["Meet me at Main St.\n", "Parking is free."],
        ["Am Montag besuche ich Dr.\nMüller in Berlin. ", "Er liest gern."],
        ["We use vitamin C.\n", "Vitamin D is important too."],
        ["Take Vitamin C. ", "Doctors recommend it daily."],
        ["I live on Main St. ", "Yesterday it rained."],
        ["Er arbeitet für die Firma X. ", "Morgen ist Feiertag."],
        ["Die Nord-\nSüd-Strecke ist lang. ", "Das weiß jeder."],
        ["Walk in-\nto the pho-\nto studio today. ", "It is open."]
    ]) func sentencesEndWhereTheVoiceEndsThem(sentences: [String]) {
        let document = document(sentences.joined())
        #expect(document.sentences.map { (document.text as NSString).substring(with: $0) } == sentences)
        // The first sound comes from a single sentence.
        #expect(SpeechPlan.range(in: document, from: 0, single: true).length == (sentences[0] as NSString).length)
    }
    @Test func aWordOnTwoLinesIsOnePlace() {
        let document = document("Die Kranken-\nversicherung zahlt, die Pflege\u{AD}\nversicherung nicht. Vor-\nund Nachteile gibt es viele.")
        let words = document.words.map { (document.text as NSString).substring(with: $0) }
        #expect(words.prefix(3) == ["Die", "Kranken-\nversicherung", "zahlt"])
        #expect(words.contains("Pflege\u{AD}\nversicherung") && words.contains("Vor") && words.contains("und"))
    }
    @Test func wordsCutByALineBreakAreOnePlaceInEveryLanguage() {
        for (text, word) in [("De ver-\nzekering is niet duur en de andere mensen wonen in de stad.", "ver-\nzekering"), ("Ich habe eine Kranken-\u{A0}\nversicherung für alle Fälle.", "Kranken-\u{A0}\nversicherung")] {
            let document = document(text), words = document.words.map { (text as NSString).substring(with: $0) }
            #expect(words.contains(word), "\(document.language) \(words)")
        }
    }
    /// Whatever stands between the words, a longer text may only take longer in proportion.
    @Test(arguments: ["Hallo.\u{A0}", "Das\u{A0}ist\u{A0}ein\u{A0}kurzer\u{A0}Satz.\u{A0}", "Satz.Satz.", "ab-\n", "Hallo. "]) func longTextsStayFast(piece: String) {
        let clock = ContinuousClock(), short = String(repeating: piece, count: 400), long = String(repeating: piece, count: 1_600)
        let first = clock.measure { _ = document(short) }, second = clock.measure { _ = document(long) }
        #expect(second < max(first, .milliseconds(20)) * 9, "\(first) → \(second)")
    }
    @Test func longSentencesAreNotCutInsideADate() {
        for padding in 230...262 {
            let text = String(repeating: "Der Zug hält heute nicht in Hanau und ", count: padding / 38) + String(repeating: "a", count: padding % 38) + " am 27. Dezember oder z. B. im Mai geht genau derselbe Satz dann noch sehr lange weiter und weiter"
            let source = text as NSString, end = NSMaxRange(SpeechPlan.range(in: document(text), from: 0))
            for place in ["27. Dezember", "z. B."].map(source.range(of:)) {
                #expect(!(end > place.location && end < NSMaxRange(place)), "Cut at \(end) in \(source.substring(with: place))")
            }
        }
    }
    @Test func speechIsNeverCutInsideAShortcut() {
        for padding in 235...262 {
            let text = String(repeating: "word ", count: padding / 5) + String(repeating: "a", count: padding % 5) + " ⌃⌥⌘⇧S and then the very same sentence simply goes on and on for a good while longer"
            let shortcut = (text as NSString).range(of: "⌃⌥⌘⇧S"), end = NSMaxRange(SpeechPlan.range(in: document(text), from: 0))
            #expect(!(end > shortcut.location && end < NSMaxRange(shortcut)), "Cut at \(end) in \(shortcut)")
        }
    }

    // MARK: Following

    /// A long page whose voice is at sentence 3 while the reader looks somewhere else.
    private func detachedReader() -> (FloatingPanelController, ReaderController) {
        let panel = FloatingPanelController(), reader = panel.reader
        reader.load(CapturedText(content: NSAttributedString(string: (1...60).map { "Sentence \($0) is here to fill the page with words." }.joined(separator: "\n\n")), source: "Test"))
        reader.speech.toggle(); reader.view.layoutSubtreeIfNeeded()
        mark("3", in: reader)
        reader.scroll.contentView.scroll(to: NSPoint(x: 0, y: 1_200))
        return (panel, reader)
    }
    private func mark(_ sentence: String, in reader: ReaderController) {
        let word = (reader.textView.string as NSString).range(of: "\(sentence) is")
        reader.guide.mark(sentence: reader.speech.document.sentence(containing: word)); reader.guide.mark(word: word)
    }
    /// The first word of a sentence between two heights of the page.
    private func sentence(in heights: Range<CGFloat>, of reader: ReaderController) -> NSRange? {
        let text = reader.textView.string as NSString
        return (1...60).map { text.range(of: "\($0) is") }.first { heights.contains((reader.highlightLayout.highlightRects(for: $0).first?.midY ?? 0) + reader.textView.textContainerOrigin.y) }
    }
    @Test func clickingAheadGoesStraightThere() throws {
        _ = NSApplication.shared
        let (panel, reader) = detachedReader(); defer { reader.speech.stop() }
        try withExtendedLifetime(panel) {
            #expect(!reader.guide.isFollowing)
            var places: [CGFloat] = []
            let page = reader.scroll.contentView
            let observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: page, queue: nil) { _ in MainActor.assumeIsolated { places.append(page.bounds.minY) } }
            defer { NotificationCenter.default.removeObserver(observer) }
            reader.textView.onReadHere?(try #require(sentence(in: 1_300..<1_500, of: reader)).location); reader.guide.settle()
            #expect(reader.guide.isFollowing)
            #expect(places.allSatisfy { $0 > 1_000 }, "The page went to \(places)")
            // The same word again, from somewhere else: the page has to come back to it.
            page.scroll(to: .zero)
            reader.textView.onReadHere?(reader.speech.cursor.restartOffset); reader.guide.settle()
            #expect(page.bounds.minY > 1_000)
        }
    }
    @Test func theArrowPointsToTheVoice() throws {
        _ = NSApplication.shared
        let (panel, reader) = detachedReader(); defer { reader.speech.stop() }
        try withExtendedLifetime(panel) {
            func title() -> String { reader.strip.follow.attributedTitle.string }
            #expect(title() == "↑ Follow")
            reader.guide.mark(word: try #require(sentence(in: 1_300..<1_500, of: reader)))
            #expect(title() == "Follow", "The voice is on the page the reader looks at")
            mark("58", in: reader)
            #expect(title() == "↓ Follow")
            #expect(reader.scroll.contentView.bounds.minY == 1_200)
        }
    }

    @Test func scrollingIsShortAndEndsWithReducedMotion() throws {
        _ = NSApplication.shared
        let panel = FloatingPanelController(), reader = panel.reader, guide = try #require(reader.guide)
        reader.load(CapturedText(content: NSAttributedString(string: (1...60).map { "Sentence \($0) is here to fill the page with words." }.joined(separator: "\n\n")), source: "Test"))
        reader.speech.toggle(); defer { reader.speech.stop() }
        reader.view.layoutSubtreeIfNeeded()
        var reduces = false, rate: Float = 1
        guide.reducesMotion = { reduces }; guide.rate = { rate }
        for (speed, time) in [(1, 0.19), (1.25, 0.19), (1.5, 0.14), (2, 0.14)] as [(Float, Double)] {
            mark("20", in: reader); guide.settle()
            rate = speed
            mark("22", in: reader)
            #expect(guide.scrollTime == time, "At \(speed)")
        }
        // Everything stops at its end the moment the setting changes.
        reduces = true
        #expect(guide.isMoving)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        #expect(!guide.isMoving && reader.highlightLayout.marks.sentenceAlpha == 1 && reader.highlightLayout.marks.wordAlpha == 1)
        reduces = false
        mark("30", in: reader)
        #expect(guide.scrollTime == nil, "A long way is a jump")
    }

    // MARK: Marks

    /// The colour on the page right beside a word, inside its mark.
    private func markColor(_ word: String, in reader: ReaderController) throws -> InkColor {
        reader.guide.settle()
        let rect = try #require(reader.highlightLayout.marks.word.first), origin = reader.textView.textContainerOrigin
        reader.textView.scrollRangeToVisible((reader.textView.string as NSString).range(of: word))
        let bitmap = try #require(reader.view.bitmapImageRepForCachingDisplay(in: reader.view.bounds))
        reader.view.cacheDisplay(in: reader.view.bounds, to: bitmap)
        let point = reader.view.convert(NSPoint(x: rect.midX + origin.x, y: rect.minY + origin.y + 1), from: reader.textView)
        let scale = CGFloat(bitmap.pixelsWide) / reader.view.bounds.width, y = reader.view.isFlipped ? point.y : reader.view.bounds.height - point.y
        return try #require(bitmap.colorAt(x: Int(point.x * scale), y: Int(y * scale)).flatMap { InkColor($0) })
    }
    @Test func theMarkShowsInsideCodeBoxes() throws {
        _ = NSApplication.shared
        for dark in [false, true] {
            let panel = FloatingPanelController(), reader = panel.reader
            reader.view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            reader.load(CapturedText(content: NSAttributedString(string: "Words before it.\n\n```\nlet voice = 1\nspeak(loudly)\n```\n\nWords after it."), source: "Test"))
            reader.speech.toggle(); defer { reader.speech.stop() }
            reader.view.layoutSubtreeIfNeeded()
            var wanted: InkColor?
            for word in ["before", "voice", "loudly", "after"] {
                reader.guide.mark(word: (reader.textView.string as NSString).range(of: word))
                #expect(!reader.highlightLayout.marks.outlined)
                let found = try markColor(word, in: reader)
                let page = wanted ?? found; wanted = page
                #expect(abs(found.red - page.red) + abs(found.green - page.green) + abs(found.blue - page.blue) < 0.03, "\(word), dark \(dark): \(found)")
            }
        }
    }
    @Test func anOutlineIsClosedAtTheStartOfALine() throws {
        _ = NSApplication.shared
        let reader = FloatingPanelController().reader
        reader.load(CapturedText(content: NSAttributedString(string: "Words to wait for."), source: "Test"))
        reader.speech.toggle(); defer { reader.speech.stop() }
        reader.view.layoutSubtreeIfNeeded()
        reader.guide.clear(); reader.guide.mark(word: NSRange(location: 0, length: 5), waiting: true)
        let bitmap = try #require(reader.textView.bitmapImageRepForCachingDisplay(in: reader.textView.bounds))
        reader.textView.cacheDisplay(in: reader.textView.bounds, to: bitmap)
        let rect = reader.highlightLayout.marks.word[0].offsetBy(dx: reader.textView.textContainerOrigin.x, dy: reader.textView.textContainerOrigin.y)
        let scale = CGFloat(bitmap.pixelsWide) / reader.textView.bounds.width
        #expect((bitmap.colorAt(x: Int(rect.minX * scale), y: Int(rect.midY * scale))?.alphaComponent ?? 0) > 0.5)
    }
    @Test func aWordIsFilledOnlyIfAllOfItStaysReadable() throws {
        _ = NSApplication.shared
        let reader = FloatingPanelController().reader; _ = reader.view
        reader.view.appearance = NSAppearance(named: .aqua)
        let text = NSMutableAttributedString(string: "plain mixed marked", attributes: [.font: NSFont.systemFont(ofSize: 20), .foregroundColor: NSColor.labelColor])
        text.addAttribute(.foregroundColor, value: InkColor(hex: 0x6E6E6E).nsColor, range: NSRange(location: 9, length: 2))
        text.addAttribute(.backgroundColor, value: NSColor.yellow, range: NSRange(location: 15, length: 3))
        reader.textView.textStorage?.setAttributedString(text)
        for (range, outlined) in [(NSRange(location: 0, length: 5), false), (NSRange(location: 6, length: 5), true), (NSRange(location: 12, length: 6), true)] {
            reader.guide.mark(word: range)
            #expect(reader.highlightLayout.marks.outlined == outlined, "\(range)")
        }
    }
    @Test func marksLeaveRoomBetweenWords() throws {
        _ = NSApplication.shared
        let reader = FloatingPanelController().reader
        reader.load(CapturedText(content: NSAttributedString(string: "I saved it as `marsh.wav`. You know."), source: "Test"))
        defer { reader.speech.stop() }
        reader.view.layoutSubtreeIfNeeded()
        for zoom in [1, 0.7, 2] as [CGFloat] {
            reader.setZoom(zoom)
            let text = reader.textView.string as NSString, layout = reader.highlightLayout
            let container = try #require(reader.textView.textContainer)
            func type(_ word: String) -> NSRect { layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: text.range(of: word), actualCharacterRange: nil), in: container) }
            func mark(_ word: String) throws -> NSRect { try #require(layout.highlightRects(for: text.range(of: word)).first) }
            let gap = try mark("marsh.wav").minX - type("as").maxX
            #expect(gap >= 2, "\(gap) at \(zoom), space \(type("marsh").minX - type("as").maxX)")
            #expect(try mark("marsh.wav").maxX - type(". You").minX <= 0.5, "The period stays visible")
            #expect(try type("saved").minX - mark("I").maxX >= 2)
            #expect(try mark("saved").minX < type("saved").minX)
        }
        reader.setZoom(1)
    }
    @Test func theWelcomePageShowsOnlyWhatWorks() throws {
        _ = NSApplication.shared
        let reader = FloatingPanelController().reader
        reader.view.layoutSubtreeIfNeeded()
        for button in [reader.strip.play, reader.strip.previous, reader.strip.next] { #expect(button.isHiddenOrHasHiddenAncestor) }
        #expect(!reader.strip.voice.isHiddenOrHasHiddenAncestor && !reader.strip.speed.isHiddenOrHasHiddenAncestor)
        #expect(reader.strip.frame.height == 56)
        reader.load(CapturedText(content: NSAttributedString(string: "A thought to read."), source: "Test")); defer { reader.speech.stop() }
        for button in [reader.strip.play, reader.strip.previous, reader.strip.next] { #expect(!button.isHiddenOrHasHiddenAncestor) }
        reader.showWelcome()
        #expect(reader.strip.play.isHiddenOrHasHiddenAncestor)
    }

    @Test func skippingFindsTheFirstSpokenWord() throws {
        for text in ["This is the first sentence. “Read me next,” she said.", "First point here.\n• Read this one.\n• Then that one."] {
            let document = ReadingDocument(attributedText: NSAttributedString(string: text))
            let next = document.sentenceStart(from: 0, direction: 1)
            #expect((text as NSString).substring(from: next).hasPrefix("Read"))
            #expect(document.wordStart(near: next) == next)
            #expect(document.sentenceStart(from: next, direction: -1) == 0)
        }
    }
    @Test func theSmallestWelcomePageShowsEveryButton() throws {
        _ = NSApplication.shared
        let reader = FloatingPanelController().reader
        reader.showWelcome(message: "Spokn needs permission to read your highlighted text. Click Enable Selection Access below, enable Spokn, then return to your text and press ⌘⇧S. You can also paste here with ⌘V.")
        for button in [reader.welcome.natural, reader.welcome.paste, reader.welcome.access] { button.isHidden = false }
        reader.welcome.natural.title = "Download the natural voice Alba   920 MB"
        for size in [NSSize(width: 420, height: 280), NSSize(width: 640, height: 448)] {
            reader.view.setFrameSize(size); reader.view.layoutSubtreeIfNeeded()
            for view in [reader.welcome.natural, reader.welcome.paste, reader.welcome.access] {
                #expect(reader.welcome.bounds.contains(view.convert(view.bounds, to: reader.welcome)), "\(size)")
            }
        }
    }
    @Test func theMarginMarkKeepsItsDistanceToTheEdge() throws {
        _ = NSApplication.shared
        let reader = FloatingPanelController().reader
        reader.load(CapturedText(content: NSAttributedString(string: "A thought to read. Another one follows it."), source: "Test")); defer { reader.speech.stop() }
        for (width, x) in [(420.0, 8.0), (640.0, 13.0)] {
            reader.view.setFrameSize(NSSize(width: width, height: 448)); reader.view.layoutSubtreeIfNeeded()
            #expect(abs(reader.highlightLayout.marginMark.minX + reader.textView.textContainerOrigin.x - x) < 0.01)
        }
    }
    @Test func theOutlineGoesWhenTheVoiceMovesOn() throws {
        _ = NSApplication.shared
        let reader = FloatingPanelController().reader
        reader.load(CapturedText(content: NSAttributedString(string: "A thought to read. Another one follows it."), source: "Test")); defer { reader.speech.stop() }
        let document = reader.speech.document
        reader.speech.onDestination?(document.words[0])
        #expect(reader.highlightLayout.marks.waiting)
        reader.speech.onSentence?(document.sentences[1])
        #expect(!reader.highlightLayout.marks.waiting); #expect(reader.highlightLayout.marks.word.isEmpty)
        #expect(reader.highlightLayout.sentence == document.sentences[1])
    }

    @Test func thePageNeverMovesForControlsOrMessages() throws {
        _ = NSApplication.shared
        let reader = FloatingPanelController().reader
        reader.load(CapturedText(content: NSAttributedString(string: "A thought to read. Another one follows it."), source: "Test"))
        defer { reader.speech.stop() }
        reader.view.layoutSubtreeIfNeeded()
        let frame = reader.scroll.frame
        for step in [{ reader.toggle() }, { reader.strip.show(.init(text: "A problem", isError: true, actions: [.init(title: "Retry") {}])) }, { reader.strip.show(nil) }, { reader.speech.stop() }] {
            step(); reader.view.layoutSubtreeIfNeeded()
            #expect(reader.scroll.frame == frame)
        }
    }
    @Test func theGuideKeepsTheLineInViewUntilTheReaderScrolls() throws {
        _ = NSApplication.shared
        let reader = FloatingPanelController().reader
        let text = (1...60).map { "Sentence \($0) is here to fill the page with words." }.joined(separator: "\n\n")
        reader.load(CapturedText(content: NSAttributedString(string: text), source: "Test"))
        reader.speech.toggle(); defer { reader.speech.stop() }
        reader.view.layoutSubtreeIfNeeded()
        func show(_ sentence: Int) -> CGFloat {
            reader.guide.mark(word: (reader.textView.string as NSString).range(of: "\(sentence) is")); reader.guide.settle()
            let line = reader.highlightLayout.marks.word[0].midY + reader.textView.textContainerOrigin.y
            return (line - reader.scroll.contentView.bounds.minY) / reader.scroll.contentView.bounds.height
        }
        #expect(show(1) < 0.2, "The first line stays at the top")
        for sentence in 5...55 { let place = show(sentence); #expect(place > 0.2 && place < 0.62, "Sentence \(sentence) sits at \(place)") }
        #expect(reader.guide.isFollowing)
        reader.scroll.contentView.scroll(to: .zero)
        #expect(!reader.guide.isFollowing)
        #expect(show(20) > 1, "The page stays where the reader put it")
        #expect(reader.scroll.contentView.bounds.minY == 0)
        #expect(!reader.strip.follow.isHidden)
        reader.followVoice(); reader.guide.settle()
        #expect(reader.guide.isFollowing)
        #expect(reader.strip.follow.isHidden)
        #expect(reader.scroll.contentView.bounds.minY > 500)
    }
    @Test func resizingAndZoomingKeepTheLineInPlace() throws {
        _ = NSApplication.shared
        let suite = "SpoknZoom.\(UUID().uuidString)"
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let panel = FloatingPanelController(preferences: preferences), reader = panel.reader
        let text = (1...60).map { "Sentence \($0) is here to fill the page with quite a few more words than fit on one line." }.joined(separator: "\n\n")
        reader.load(CapturedText(content: NSAttributedString(string: text), source: "Test"))
        reader.speech.toggle(); defer { reader.speech.stop() }
        reader.view.layoutSubtreeIfNeeded()
        reader.guide.mark(word: (reader.textView.string as NSString).range(of: "30 is")); reader.guide.settle()
        func distance() -> CGFloat { reader.highlightLayout.marks.word[0].minY + reader.textView.textContainerOrigin.y - reader.scroll.contentView.bounds.minY }
        let before = distance(), content = reader.textView.string
        for change in [{ reader.setZoom(1.4) }, { reader.setZoom(0.8) }, { panel.window?.setContentSize(NSSize(width: 460, height: 448)) }, { panel.window?.setContentSize(NSSize(width: 900, height: 448)) }] {
            change(); reader.view.layoutSubtreeIfNeeded()
            #expect(abs(distance() - before) < 3)
            #expect(reader.guide.isFollowing)
        }
        #expect(reader.textView.string == content)
        #expect(ReaderController(preferences: preferences).zoom == 0.8)
    }
    /// The longest text Spokn takes. Limits are generous so a busy build machine passes too.
    @Test func longTextsStayQuick() throws {
        _ = NSApplication.shared
        let reader = FloatingPanelController().reader
        let paragraph = "The tide went out before dawn, and **the whole marsh** began to tick and pop as the mud let go of its water. Nobody spoke for a while; there was a lot to hear.\n\n"
        let text = String(repeating: paragraph, count: 99_000 / paragraph.count)
        func milliseconds(_ work: () -> Void) -> Double { let start = CACurrentMediaTime(); work(); return (CACurrentMediaTime() - start) * 1_000 }
        let load = milliseconds {
            reader.load(CapturedText(content: NSAttributedString(string: text), source: "Test")); reader.view.layoutSubtreeIfNeeded()
        }
        reader.speech.toggle(); defer { reader.speech.stop() }
        let words = reader.speech.document.words
        let bitmap = try #require(reader.view.bitmapImageRepForCachingDisplay(in: reader.view.bounds))
        var steps: [Double] = []
        for index in stride(from: words.count - 200, to: words.count, by: 1) {
            steps.append(milliseconds { reader.speech.onWord?(words[index]); reader.guide.settle() })
        }
        let draw = milliseconds { for _ in 0..<10 { reader.view.cacheDisplay(in: reader.view.bounds, to: bitmap) } } / 10
        let seek = milliseconds { reader.speech.seek(to: words[words.count / 2].location) }
        print(String(format: "PERF %d characters: load %.0f ms, word median %.2f ms, worst %.2f ms, whole page drawn in %.1f ms, seek %.1f ms", text.count, load, steps.sorted()[100], steps.max()!, draw, seek))
        #expect(load < 4_000)
        #expect(steps.sorted()[100] < 8, "A word mark has to fit into one frame")
    }
}
