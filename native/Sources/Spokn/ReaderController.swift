import AppKit

final class ReadingTextView: NSTextView {
    var onReadHere: ((Int) -> Void)?
    private var clickedLink = false
    /// Hit-test glyph bounds, not the nearest insertion point (which also hits blank space).
    func character(at point: NSPoint) -> Int? {
        guard let layoutManager, let textContainer else { return nil }
        layoutManager.ensureLayout(for: textContainer)
        let local = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = layoutManager.glyphIndex(for: local, in: textContainer)
        guard glyph < layoutManager.numberOfGlyphs,
              layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).contains(local) else { return nil }
        return layoutManager.characterIndexForGlyph(at: glyph)
    }
    override func draw(_ dirtyRect: NSRect) {
        let marks = layoutManager as? ReadingLayoutManager
        marks?.drawTints(at: textContainerOrigin)
        // Drawing the text leaves a clip at the edge of the column, where an outline has to reach over.
        NSGraphicsContext.saveGraphicsState()
        super.draw(dirtyRect)
        NSGraphicsContext.restoreGraphicsState()
        marks?.drawOutlines(at: textContainerOrigin)
    }
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let position = character(at: point)
        // The empty edges of the page move the window.
        if position == nil, event.clickCount == 1, point.x < textContainerOrigin.x - 4 || point.x > bounds.width - textContainerOrigin.x + 4 || point.y < textContainerOrigin.y {
            window?.performDrag(with: event); return
        }
        clickedLink = false
        // NSTextView tracks through mouse-up, preserving drag and double-click selection.
        super.mouseDown(with: event)
        guard event.clickCount == 1, (selectedRange().length == 0 || clickedLink),
              event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
              let position else { return }
        onReadHere?(position)
    }
    override func clicked(onLink link: Any, at charIndex: Int) {
        // A normal word click always seeks, including words styled as hyperlinks.
        clickedLink = true
        guard NSApp.currentEvent?.modifierFlags.contains(.command) == true else { return }
        // Copied text can carry any address. Only open what a browser or mail app handles.
        let url = link as? URL ?? (link as? String).flatMap(URL.init(string:))
        guard let url, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return }
        NSWorkspace.shared.open(url)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        menu.addItem(.separator())
        let item = NSMenuItem(title: "Read from Here", action: #selector(readHere), keyEquivalent: "")
        item.target = self; menu.addItem(item)
        menu.addItem(withTitle: "Paste and Read", action: #selector(ReaderController.pasteText), keyEquivalent: "")
        return menu
    }
    @objc private func readHere() { onReadHere?(selectedRange().location) }
}

/// What the panel shows before there is anything to read.
final class WelcomeView: NSView {
    private let detail = Design.label("", size: 17, color: Palette.quiet)
    let paste: NSButton, access: NSButton, natural: NSButton
    private let mark = NSImageView(image: Design.wave(height: 34))
    private let stack: NSStackView
    init(target: AnyObject, paste: Selector, access: Selector, natural: Selector) {
        self.paste = Design.bordered("Paste and Read   ⌘V", target: target, action: paste)
        self.access = Design.bordered("Allow Selection Access…", target: target, action: access)
        self.natural = Design.bordered("", target: target, action: natural)
        let title = Design.label("Read selected text", size: 26, weight: .semibold)
        let buttons = Design.stack([self.natural, self.paste, self.access], spacing: 8); buttons.alignment = .centerX
        stack = Design.stack([mark, title, detail, buttons], spacing: 12)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        mark.contentTintColor = Palette.accent; mark.setAccessibilityElement(false)
        detail.maximumNumberOfLines = 4; detail.lineBreakMode = .byWordWrapping; detail.alignment = .center
        detail.preferredMaxLayoutWidth = 400
        stack.alignment = .centerX; stack.setCustomSpacing(18, after: mark); stack.setCustomSpacing(22, after: detail)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            detail.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -48)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    /// A low panel keeps every button and gives up the ornament.
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        let low = size.height > 0 && size.height < 300
        guard mark.isHidden != low else { return }
        mark.isHidden = low; stack.setCustomSpacing(low ? 8 : 22, after: detail)
    }
    func show(_ message: String?) { detail.stringValue = message ?? "Select text in any app and press ⌘⇧S." }
    var message: String { detail.stringValue }
}

final class ReaderController: NSViewController, NSPopoverDelegate {
    let speech: SpeechController
    let highlightLayout = ReadingLayoutManager()
    let textView: ReadingTextView
    let scroll = NSScrollView()
    private(set) var guide: ReadingGuide!
    private(set) var strip: PlayerStrip!
    private(set) var welcome: WelcomeView!
    var onFinish: (() -> Void)?
    var onInteraction: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onPaste: (() -> Void)?
    private let preferences: UserDefaults
    private var popover: NSPopover?
    private var previousState: SpeechController.State = .idle
    private var rateCommit: DispatchWorkItem?
    private var pendingRate: Float?
    private(set) var isWelcome = true
    private var shownDark: Bool?
    private var laidOutWidth: CGFloat = 0
    private struct Place { var range: NSRange?; var distance: CGFloat = 0 }
    private var resizeAnchor: Place?
    private var slowStart: DispatchWorkItem?
    private var showsPreparing = false
    private(set) var zoom: CGFloat

    init(preferences: UserDefaults = .standard, speech: SpeechController? = nil) {
        self.preferences = preferences
        self.speech = speech ?? SpeechController(preferences: preferences)
        let stored = preferences.double(forKey: "native.zoom")
        zoom = stored >= 0.7 && stored <= 2 ? stored : 1
        let storage = NSTextStorage()
        storage.addLayoutManager(highlightLayout)
        let container = NSTextContainer(size: NSSize(width: 572, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true; container.lineFragmentPadding = 0
        highlightLayout.addTextContainer(container)
        textView = ReadingTextView(frame: .zero, textContainer: container)
        super.init(nibName: nil, bundle: nil)
        self.speech.onClearWord = { [weak self] in self?.guide.mark(word: nil) }
        self.speech.onSentence = { [weak self] in self?.guide.mark(sentence: $0); self?.updateProgress() }
        self.speech.onWord = { [weak self] in self?.highlight($0) }
        self.speech.onDestination = { [weak self] in self?.highlight($0, waiting: true) }
        self.speech.onChange = { [weak self] in self?.updatePlayback() }
        textView.onReadHere = { [weak self] position in
            guard let self, !self.isWelcome,
                  self.speech.document.words.contains(where: { NSLocationInRange(position, $0) }) else { return }
            self.onInteraction?(); self.guide.resumeFollowing(reveal: false); self.speech.seek(to: position)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let page = PanelSurface(frame: NSRect(x: 0, y: 0, width: 640, height: 448))
        view = page
        textView.isEditable = false; textView.isSelectable = true
        textView.drawsBackground = false; textView.isRichText = true
        textView.isVerticallyResizable = true; textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero; textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        // Links keep the colour that was checked for contrast.
        textView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        textView.setAccessibilityLabel("Reading text")
        scroll.documentView = textView; scroll.drawsBackground = false; scroll.contentView.drawsBackground = false
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false; scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        guide = ReadingGuide(layout: highlightLayout, text: textView, scroll: scroll)
        guide.onFollowChange = { [weak self] in self?.updateLeadingSlot() }
        guide.rate = { [weak self] in self?.speech.rate ?? 1 }
        strip = PlayerStrip(target: self, back: #selector(back), toggle: #selector(toggle), forward: #selector(forward), dismiss: #selector(dismissPanel), voices: #selector(showVoices), speeds: #selector(showSpeed), follow: #selector(followVoice))
        welcome = WelcomeView(target: self, paste: #selector(pasteText), access: #selector(enableSelectionAccess), natural: #selector(getNaturalVoice))
        for part in [scroll, welcome, strip] as [NSView] { page.addSubview(part) }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: page.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: page.topAnchor), scroll.bottomAnchor.constraint(equalTo: strip.topAnchor),
            welcome.leadingAnchor.constraint(equalTo: page.leadingAnchor), welcome.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            welcome.topAnchor.constraint(equalTo: page.topAnchor), welcome.bottomAnchor.constraint(equalTo: strip.topAnchor),
            strip.leadingAnchor.constraint(equalTo: page.leadingAnchor), strip.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            strip.bottomAnchor.constraint(equalTo: page.bottomAnchor)
        ])
        page.onWillResize = { [weak self] in self?.rememberPlace() }
        page.onLayout = { [weak self] in self?.fitPage() }
        page.onAppearance = { [weak self] in self?.renderIfAppearanceChanged() }
        showWelcome()
    }

    // MARK: Page
    func showWelcome(message: String? = nil) {
        _ = view
        isWelcome = true; speech.stop(); guide.clear()
        welcome.show(message); welcome.isHidden = false; scroll.isHidden = true
        updatePlayback()
    }
    func load(_ capture: CapturedText) {
        _ = view
        onInteraction?(); rateCommit?.cancel(); rateCommit = nil
        // Stop the old text before a pending speed could restart it.
        speech.stop(); guide.clear()
        if let pendingRate { speech.setRate(pendingRate); self.pendingRate = nil }
        isWelcome = false; welcome.isHidden = true; scroll.isHidden = false
        view.window?.title = capture.source.isEmpty ? "Spokn" : "Spokn · \(capture.source)"
        let document = ReadingDocument(attributedText: TextFormatting.prepare(capture.content))
        speech.load(document); render()
        guide.scrollToTop()
        speech.start()
    }
    private func render() {
        let dark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        shownDark = dark
        keepingPlace {
            textView.textStorage?.setAttributedString(ReadingAppearance.display(speech.document.attributedText, dark: dark, zoom: zoom))
        }
    }
    private func renderIfAppearanceChanged() {
        let dark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        guard dark != shownDark, !isWelcome else { return }
        render()
    }
    private func fitPage() {
        let width = scroll.contentView.bounds.width
        guard width > 0 else { return }
        guard width != laidOutWidth else {
            if resizeAnchor != nil { keepingPlace {} }
            return
        }
        keepingPlace {
            laidOutWidth = width
            let side: CGFloat = width <= 460 ? 24 : width < 580 ? 28 : 34
            textView.textContainerInset = NSSize(width: max(side, (width - 680) / 2), height: width <= 460 ? 20 : 26)
        }
    }
    /// Lays the page out again without moving the line the reader is looking at.
    private func keepingPlace(_ change: () -> Void) {
        let anchor = resizeAnchor ?? place()
        guide.isAdjusting = true
        defer { guide.isAdjusting = false; resizeAnchor = nil }
        change()
        if let container = textView.textContainer { highlightLayout.ensureLayout(for: container) }
        textView.sizeToFit()
        guide.relayout()
        guard let range = anchor.range, let line = highlightLayout.highlightRects(for: range).first else { return }
        let limit = max(0, textView.frame.height - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(limit, max(0, line.minY + textView.textContainerOrigin.y - anchor.distance))))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
    /// The views resize one after the other. Note the place before the first one moves.
    private func rememberPlace() {
        guard resizeAnchor == nil, !isWelcome else { return }
        resizeAnchor = place(); guide.isAdjusting = true
    }
    private func place() -> Place {
        let page = scroll.contentView.bounds
        let origin = textView.textContainerOrigin
        let words = highlightLayout.word.map { [$0] } ?? []
        if let word = words.first, let line = highlightLayout.highlightRects(for: word).first, page.minY...page.maxY ~= line.midY + origin.y {
            return Place(range: word, distance: line.minY + origin.y - page.minY)
        } else if page.minY > 1, let index = textView.character(at: NSPoint(x: origin.x + 4, y: page.minY + 20)) {
            let range = NSRange(location: index, length: 1)
            if let line = highlightLayout.highlightRects(for: range).first { return Place(range: range, distance: line.minY + origin.y - page.minY) }
        }
        return Place()
    }
    private func highlight(_ word: NSRange, waiting: Bool = false) {
        guard !isWelcome, NSMaxRange(word) <= textView.string.utf16.count else { return }
        guide.mark(sentence: speech.document.sentence(containing: word))
        guide.mark(word: word, waiting: waiting)
        updateProgress()
    }
    func setZoom(_ value: CGFloat) {
        zoom = min(2, max(0.7, (value * 10).rounded() / 10)); preferences.set(Double(zoom), forKey: "native.zoom")
        if !isWelcome { render() }
    }

    // MARK: Controls
    func refreshEnvironment() { speech.refreshVoices(); updatePlayback() }
    private func updatePlayback() {
        guard isViewLoaded else { return }
        let state = speech.state
        let readable = !isWelcome && !speech.document.words.isEmpty
        strip.play.isEnabled = speech.isPreviewing || (readable && speech.canSpeak)
        strip.previous.isEnabled = readable; strip.next.isEnabled = readable
        // Nothing to play yet, except a voice sample that can be stopped.
        strip.play.isHidden = isWelcome && !speech.isPreviewing
        strip.previous.isHidden = isWelcome; strip.next.isHidden = isWelcome
        strip.showPlaying(state == .speaking, finished: !isWelcome && state == .finished)
        if pendingRate == nil { strip.showSpeed(SpeedPopover.text(speech.rate)) }
        strip.showVoice(speech.activeVoiceName)
        updatePreparing(); updateMessage(); updateLeadingSlot(); updateProgress(); updateWelcome()
        if state == .idle { guide.clear() }
        if state == .finished, previousState != .finished {
            guide.mark(word: nil)
            if !isWelcome { onFinish?() }
        }
        if state != previousState { announce(state) }
        previousState = state
        (popover?.contentViewController as? VoicePopover)?.reload()
    }
    private func updateWelcome() {
        guard isWelcome else { return }
        welcome.access.isHidden = MacIntegration.accessibilityEnabled
        welcome.natural.isHidden = speech.naturalVoiceOffer == nil || speech.download != nil
        if let offer = speech.naturalVoiceOffer { welcome.natural.title = "Download the natural voice \(offer.name)   \(offer.size)" }
    }
    private func updateProgress() {
        if let fraction = speech.download?.fraction, speech.state != .speaking { strip.progress.set(fraction, label: "Download"); return }
        let length = Double(max(1, speech.document.utf16Count))
        strip.progress.isHidden = isWelcome
        strip.progress.set(isWelcome ? 0 : speech.state == .finished ? 1 : Double(speech.cursor.restartOffset) / length, label: "Reading position")
    }
    /// Short waits pass without a word. Only a real delay deserves a message.
    private func updatePreparing() {
        guard speech.isStarting else { slowStart?.cancel(); slowStart = nil; showsPreparing = false; return }
        guard slowStart == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.speech.isStarting else { return }
            self.showsPreparing = true; self.updateLeadingSlot()
        }
        slowStart = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }
    private func updateMessage() {
        if let error = speech.playbackError {
            strip.show(.init(text: error.summary, isError: true, detail: error.detail, actions: [
                .init(title: "Retry") { [weak self] in self?.onInteraction?(); self?.speech.retry() },
                .init(title: "Voices") { [weak self] in self?.showVoices() }
            ]))
        } else if let download = speech.download, isWelcome || speech.state != .speaking {
            let percent = download.fraction.map { " · \(Int($0 * 100)) %" } ?? "…"
            strip.show(.init(text: "\(download.title)\(percent)", actions: [.init(title: "Cancel") { [weak self] in self?.speech.cancelDownload() }]))
        } else if !isWelcome, let offer = speech.offerAfterReading {
            strip.show(.init(text: "\(offer.name) sounds more natural.", detail: "\(offer.name) is a voice that runs on your Mac. An Apple voice read this text.", actions: [
                .init(title: "Download \(offer.size)") { [weak self] in self?.getNaturalVoice() },
                .init(title: "Not Now") { [weak self] in self?.onInteraction?(); self?.speech.declineOffer() }
            ]))
        } else { strip.show(nil) }
    }
    private func updateLeadingSlot() {
        let following = isWelcome || guide.isFollowing || speech.state == .idle || speech.state == .finished
        strip.showFollow(following ? nil : guide.currentLineDirection)
        strip.showStatus(showsPreparing && following ? "Preparing \(speech.activeVoiceName)…" : nil)
    }
    private func announce(_ state: SpeechController.State) {
        guard NSWorkspace.shared.isVoiceOverEnabled, !isWelcome, let window = view.window else { return }
        let text = switch state { case .paused: "Paused"; case .finished: "Finished reading"; default: "" }
        guard !text.isEmpty else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    // MARK: Popovers
    @objc func showVoices() {
        onInteraction?()
        if closePopover(VoicePopover.self) { return }
        speech.refreshVoices()
        let list = VoicePopover(speech: speech); list.onClose = { [weak self] in self?.popover?.close() }
        present(list, from: strip.voice.isHidden ? strip : strip.voice)
    }
    @objc func showSpeed() {
        onInteraction?()
        if closePopover(SpeedPopover.self) { return }
        let speed = SpeedPopover(); _ = speed.view
        speed.slider.floatValue = pendingRate ?? speech.rate
        speed.onChange = { [weak self] in self?.changeSpeed($0) }
        present(speed, from: strip.speed)
        speed.view.window?.makeFirstResponder(speed.slider)
    }
    private func closePopover<Content>(_ content: Content.Type) -> Bool {
        guard let popover, popover.isShown else { return false }
        let same = popover.contentViewController is Content
        popover.close(); return same
    }
    /// Closes an open list first. Escape then stops reading only on the second press.
    func dismissPopover() -> Bool {
        guard let popover, popover.isShown else { return false }
        popover.close(); return true
    }
    private func present(_ content: NSViewController, from anchor: NSView) {
        let popover = NSPopover(); popover.contentViewController = content; popover.behavior = .transient
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion; popover.delegate = self
        self.popover = popover
        guard view.window != nil else { return }
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }
    func popoverDidClose(_ notification: Notification) {
        if notification.object as? NSPopover === popover { popover = nil }
        view.window?.makeFirstResponder(textView)
    }

    // MARK: Actions
    func changeSpeed(_ value: Float) {
        onInteraction?()
        pendingRate = value; strip.showSpeed(SpeedPopover.text(value))
        rateCommit?.cancel()
        // Debounce slider scrubbing so dragging doesn't repeatedly interrupt an Apple voice.
        let commit = DispatchWorkItem { [weak self] in
            guard let self, let rate = self.pendingRate else { return }
            self.pendingRate = nil; self.speech.setRate(rate)
        }
        rateCommit = commit; DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: commit)
    }
    @objc func followVoice() { guard !isWelcome else { return }; onInteraction?(); guide.resumeFollowing() }
    @objc func toggle() { guard !isWelcome || speech.isPreviewing else { return }; onInteraction?(); speech.toggle() }
    @objc func back() { guard !isWelcome else { return }; onInteraction?(); guide.resumeFollowing(reveal: false); speech.skip(-1) }
    @objc func forward() { guard !isWelcome else { return }; onInteraction?(); guide.resumeFollowing(reveal: false); speech.skip(1) }
    @objc private func dismissPanel() { onDismiss?() }
    @objc func pasteText() { onPaste?() }
    @objc private func enableSelectionAccess() { onInteraction?(); MacIntegration.openAccessibility() }
    @objc private func getNaturalVoice() { onInteraction?(); if let offer = speech.naturalVoiceOffer { speech.selectVoice(offer.identifier) } }
}
