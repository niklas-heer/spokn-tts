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
        try await Task.sleep(for: .milliseconds(1500))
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
            let speech = SpeechController(preferences: preferences, neural: NeuralReader(source: FakeSource(), output: FakeOutput()))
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
        try picture("narrow", text: markdown, word: "curlews", dark: true, size: NSSize(width: 420, height: 300))
        try picture("wide", text: markdown, word: "reeds", dark: false, size: NSSize(width: 940, height: 520))
        try picture("welcome-light", text: nil, word: nil, dark: false)
        try picture("welcome-dark", text: nil, word: nil, dark: true)
        try picture("message", text: markdown, word: "entries", dark: false) { $0.strip.show(.init(text: "Alba stopped.", isError: true, actions: [.init(title: "Retry") {}, .init(title: "Voices") {}])) }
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
