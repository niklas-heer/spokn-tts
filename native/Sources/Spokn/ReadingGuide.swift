import AppKit

/// Paint reading marks behind the glyphs, without changing the text's attributes.
nonisolated final class ReadingLayoutManager: NSLayoutManager {
    /// What is on the page right now, in text container coordinates.
    struct Marks {
        var sentence: [NSRect] = []
        var sentenceAlpha: CGFloat = 1
        var word: [NSRect] = []
        var wordAlpha: CGFloat = 1
        /// Outline instead of fill where a fill would hide the source's own colours.
        var outlined = false
        /// The word is where reading will continue, but it isn't being said yet.
        var waiting = false
    }
    var marks = Marks()
    var sentence: NSRange?
    var word: NSRange?

    /// Use each line's baseline and font metrics, never its paragraph/line spacing.
    /// Word and sentence fills share this geometry, including mixed font sizes.
    func highlightRects(for range: NSRange) -> [NSRect] {
        guard let storage = textStorage, let container = textContainers.first,
              range.location >= 0, range.location <= storage.length,
              range.length > 0, range.length <= storage.length - range.location else { return [] }
        ensureLayout(for: container)
        let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var boxes: [NSRect] = []
        enumerateLineFragments(forGlyphRange: glyphs) { line, _, _, lineGlyphs, _ in
            let intersection = NSIntersectionRange(glyphs, lineGlyphs)
            let characters = self.characterRange(forGlyphRange: intersection, actualGlyphRange: nil)
            let content = (storage.string as NSString).substring(with: characters) as NSString
            let first = content.rangeOfCharacter(from: .whitespacesAndNewlines.inverted)
            let last = content.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, options: .backwards)
            guard first.location != NSNotFound, last.location != NSNotFound else { return }
            let trimmed = NSRange(location: characters.location + first.location, length: NSMaxRange(last) - first.location)
            let selected = self.glyphRange(forCharacterRange: trimmed, actualCharacterRange: nil)
            let horizontal = self.boundingRect(forGlyphRange: selected, in: container)
            let baseline = line.minY + self.location(forGlyphAt: lineGlyphs.location).y
            var top: CGFloat = 0, bottom: CGFloat = 0
            let lineCharacters = self.characterRange(forGlyphRange: lineGlyphs, actualGlyphRange: nil)
            storage.enumerateAttribute(.font, in: lineCharacters) { value, _, _ in
                let font = value as? NSFont ?? .systemFont(ofSize: 20)
                top = max(top, font.capHeight); bottom = max(bottom, -font.descender)
            }
            let left = self.overhang(besides: trimmed.location - 1, at: trimmed.location, in: storage)
            let right = self.overhang(besides: NSMaxRange(trimmed), at: NSMaxRange(trimmed) - 1, in: storage)
            boxes.append(NSRect(x: horizontal.minX - left, y: baseline - top - 4,
                                width: horizontal.width + left + right, height: top + bottom + 7))
        }
        return boxes
    }
    /// A mark may use a third of the space beside it, and next to nothing beside a comma. Otherwise
    /// it seems to belong to the neighbour.
    private func overhang(besides neighbour: Int, at edge: Int, in storage: NSTextStorage) -> CGFloat {
        let text = storage.string as NSString
        if neighbour >= 0, neighbour < text.length, let scalar = Unicode.Scalar(text.character(at: neighbour)), !CharacterSet.whitespacesAndNewlines.contains(scalar) { return 0.5 }
        return min(2, ((storage.attribute(.font, at: edge, effectiveRange: nil) as? NSFont)?.pointSize ?? 20) * 0.095)
    }
    /// Inline code and marked phrases hug the type with soft corners, like in a browser.
    override func fillBackgroundRectArray(_ rects: UnsafePointer<NSRect>, count: Int, forCharacterRange range: NSRange, color: NSColor) {
        guard let storage = textStorage, let view = firstTextView, NSMaxRange(range) <= storage.length, range.length > 0,
              storage.attribute(.backgroundColor, at: range.location, effectiveRange: nil) as? NSColor == color else {
            super.fillBackgroundRectArray(rects, count: count, forCharacterRange: range, color: color); return
        }
        let origin = MainActor.assumeIsolated { view.textContainerOrigin }
        color.setFill()
        for rect in highlightRects(for: range) {
            NSBezierPath(roundedRect: rect.offsetBy(dx: origin.x, dy: origin.y), xRadius: 4, yRadius: 4).fill()
        }
    }
    /// Tints lie under what the source brought along, so table cells, coloured phrases and the
    /// selection stay as they are. A code box paints them again on its own fill.
    func drawTints(at origin: NSPoint) {
        func shape(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath {
            NSBezierPath(roundedRect: rect.offsetBy(dx: origin.x, dy: origin.y), xRadius: radius, yRadius: radius)
        }
        if !marks.sentence.isEmpty {
            Palette.sentence.withAlphaComponent(marks.sentenceAlpha).setFill()
            for rect in marks.sentence { shape(rect, 4).fill() }
            Palette.accent.withAlphaComponent(marks.sentenceAlpha).setFill()
            shape(marginMark, 1.5).fill()
        }
        guard !marks.outlined, !marks.waiting else { return }
        for rect in marks.word {
            Palette.word.withAlphaComponent(marks.wordAlpha).setFill()
            let fill = shape(rect, 5); fill.fill()
            // A short baseline inside the shape, so the word stands out without relying on colour.
            NSGraphicsContext.saveGraphicsState()
            fill.addClip()
            Palette.accent.withAlphaComponent(marks.wordAlpha).setFill()
            NSRect(x: rect.minX + origin.x, y: rect.maxY + origin.y - 2, width: rect.width, height: 2).fill()
            if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
                Palette.accent.setStroke(); fill.lineWidth = 4; fill.stroke()
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }
    /// Outlines lie on top, where a source background would cover a tint.
    func drawOutlines(at origin: NSPoint) {
        guard marks.outlined || marks.waiting else { return }
        Palette.accent.withAlphaComponent(marks.waiting ? 0.75 : 1).setStroke()
        for rect in marks.word {
            let line = NSBezierPath(roundedRect: rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: 0, dy: 0.75), xRadius: 5, yRadius: 5)
            // Centred on the edge: any further in, it would cut into the last letter.
            line.lineWidth = 1.5; line.stroke()
        }
    }
    /// A bar beside the sentence. For a long sentence it stays with the current line.
    var marginMark: NSRect {
        var lines = marks.sentence
        if let word = marks.word.first, let first = lines.first, let last = lines.last, last.maxY - first.minY > 88 {
            lines = lines.filter { abs($0.midY - word.midY) < 44 - $0.height / 2 }
        }
        guard let first = lines.first ?? marks.sentence.first else { return .zero }
        let bottom = (lines.last ?? first).maxY
        // Beside the text, but never glued to the edge of a narrow panel.
        let side = textContainers.first?.textView?.textContainerOrigin.x ?? 34
        return NSRect(x: max(-21, 8 - side), y: first.minY + 2, width: 3, height: max(8, bottom - first.minY - 4))
    }
}

/// Moves the marks with the voice and keeps the current line where the eyes already are.
final class ReadingGuide: NSObject {
    private let layout: ReadingLayoutManager
    private let text: NSTextView
    private let scroll: NSScrollView
    private var link: CADisplayLink?
    private var glide: Glide?
    private var fade: (start: CFTimeInterval, sentence: Bool, word: Bool)?
    private var travel: Travel?
    private var lastWord: CFTimeInterval = 0
    private var pace: [CFTimeInterval] = []
    /// Where the voice is, also between two words.
    private var currentLine: NSRect?
    private var shownDirection = 0
    private var ownScroll = false
    /// False once the reader scrolls away. The page then stays where they put it.
    private(set) var isFollowing = true { didSet { if isFollowing != oldValue { onFollowChange?() } } }
    var onFollowChange: (() -> Void)?
    /// Set while the page is laid out again, so a moved page isn't taken for scrolling.
    var isAdjusting = false
    var reducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    var rate: () -> Float = { 1 }

    private struct Glide { let from: NSRect, to: NSRect; let start, duration: CFTimeInterval }
    private struct Travel { let from, to: CGFloat; let start, duration: CFTimeInterval }

    init(layout: ReadingLayoutManager, text: NSTextView, scroll: NSScrollView) {
        self.layout = layout; self.text = text; self.scroll = scroll
        super.init()
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(pageMoved), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displayOptionsChanged), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }
    isolated deinit {
        link?.invalidate(); NotificationCenter.default.removeObserver(self); NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    // MARK: Marks
    func mark(sentence: NSRange?) {
        guard sentence != layout.sentence else { return }
        // The voice is past the word it started with, although no word has a time yet.
        if layout.marks.waiting, let word = layout.word, let sentence, !NSLocationInRange(word.location, sentence) { mark(word: nil) }
        redraw { layout.sentence = sentence; layout.marks.sentence = sentence.map(layout.highlightRects) ?? [] }
        layout.marks.sentenceAlpha = 1
        if sentence != nil, !reducesMotion(), wordTime > 0.16 { layout.marks.sentenceAlpha = 0; startFade(sentence: true, word: false) }
        voiceMoved(to: layout.marks.sentence.first)
        if layout.word == nil, let currentLine { follow(currentLine) }
    }
    func mark(word: NSRange?, waiting: Bool = false) {
        let now = CACurrentMediaTime()
        guard let word else {
            glide = nil
            redraw { layout.word = nil; layout.marks.word = []; layout.marks.waiting = false }
            return
        }
        if word == layout.word, waiting == layout.marks.waiting {
            // A jump to the word that is already marked still has to show it.
            if let currentLine { follow(currentLine) }
            return
        }
        if !waiting, layout.word != nil {
            pace.append(min(1, now - lastWord)); if pace.count > 4 { pace.removeFirst() }
        }
        lastWord = now
        let target = layout.highlightRects(for: word)
        let previous = layout.marks.word.first
        let outlined = needsOutline(word)
        let still = reducesMotion() || waiting || layout.marks.waiting || outlined || layout.marks.outlined || wordTime < 0.16
        glide = nil
        if !still, let from = previous, let to = target.first, target.count == 1, layout.marks.word.count == 1,
           abs(from.midY - to.midY) < 2, abs(from.midX - to.midX) < 150 + (from.width + to.width) / 2 {
            layout.word = word
            glide = Glide(from: from, to: to, start: now, duration: min(0.086, wordTime * 0.32))
            run()
        } else {
            redraw {
                layout.word = word
                layout.marks.word = target; layout.marks.wordAlpha = 1
                layout.marks.outlined = outlined; layout.marks.waiting = waiting
            }
            if !still { layout.marks.wordAlpha = 0.75; startFade(sentence: false, word: true) }
        }
        if let line = target.first { voiceMoved(to: line); follow(line) }
    }
    func clear() { mark(word: nil); mark(sentence: nil); pace = []; travel = nil; voiceMoved(to: nil) }
    private func voiceMoved(to line: NSRect?) {
        currentLine = line
        if !isFollowing, currentLineDirection != shownDirection { directionChanged() }
    }
    private func directionChanged() { shownDirection = currentLineDirection; onFollowChange?() }
    /// The typical time a word lasts. Fast speech gets no movement: the eye needs the rest.
    private var wordTime: CFTimeInterval { pace.isEmpty ? 0.3 : pace.sorted()[pace.count / 2] }

    /// The page changed shape: same words, new places.
    func relayout() {
        glide = nil; travel = nil
        layout.marks.sentence = layout.sentence.map(layout.highlightRects) ?? []
        layout.marks.word = layout.word.map(layout.highlightRects) ?? []
        if let word = layout.word { layout.marks.outlined = needsOutline(word) }
        layout.marks.sentenceAlpha = 1; layout.marks.wordAlpha = 1
        voiceMoved(to: layout.marks.word.first ?? layout.marks.sentence.first)
        text.needsDisplay = true
    }
    /// A fill is only for words that stay readable on it, in every colour they have, and only
    /// where the source has no colour of its own behind them.
    private func needsOutline(_ word: NSRange) -> Bool {
        guard let storage = text.textStorage, NSMaxRange(word) <= storage.length, word.length > 0 else { return false }
        var outline = false
        text.effectiveAppearance.performAsCurrentDrawingAppearance {
            storage.enumerateAttributes(in: word) { attributes, _, stop in
                let blocks = (attributes[.paragraphStyle] as? NSParagraphStyle)?.textBlocks ?? []
                let ink = attributes[.foregroundColor] as? NSColor
                guard attributes[.backgroundColor] != nil || blocks.contains(where: { $0.backgroundColor != nil }) || ink.map({ Palette.contrast($0, Palette.word) < 4.5 }) == true else { return }
                outline = true; stop.pointee = true
            }
        }
        return outline
    }
    private func redraw(_ change: () -> Void) {
        let before = dirtyArea; change(); let after = dirtyArea
        for area in [before, after] where !area.isEmpty { text.setNeedsDisplay(area) }
    }
    private var dirtyArea: NSRect {
        var area = layout.marks.word.reduce(NSRect.null) { $0.union($1) }
        if !layout.marks.sentence.isEmpty { area = layout.marks.sentence.reduce(area) { $0.union($1) }.union(layout.marginMark) }
        guard !area.isNull else { return .zero }
        return area.offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y).insetBy(dx: -4, dy: -4)
    }

    // MARK: Following
    /// Without `reveal`, the page waits for the place the voice jumps to.
    func resumeFollowing(reveal: Bool = true) {
        isFollowing = true
        if reveal, let currentLine { follow(currentLine) }
    }
    /// 1 when the current line is below the visible page, -1 above, 0 on it.
    var currentLineDirection: Int {
        guard let line = currentLine else { return 0 }
        let y = line.midY + text.textContainerOrigin.y, page = scroll.contentView.bounds
        return y < page.minY ? -1 : y > page.maxY ? 1 : 0
    }
    private func follow(_ line: NSRect) {
        guard isFollowing else { return }
        let page = scroll.contentView.bounds, height = page.height
        guard height > 0 else { return }
        let current = travel?.to ?? page.minY
        let y = line.midY + text.textContainerOrigin.y
        guard y < current + height * 0.28 || y > current + height * 0.58 else { return }
        let target = min(max(0, y - height * 0.40), max(0, text.frame.height - height)).rounded()
        guard abs(target - current) > 1 else { return }
        // Over a longer way the eye finds the line faster on a page that stands still.
        if reducesMotion() || abs(target - page.minY) > height * 0.45 { travel = nil; move(to: target); return }
        travel = Travel(from: page.minY, to: target, start: CACurrentMediaTime(), duration: rate() >= 1.5 ? 0.14 : 0.19)
        run()
    }
    func scrollToTop() { travel = nil; isFollowing = true; move(to: 0) }
    private func move(to y: CGFloat) {
        ownScroll = true
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y)); scroll.reflectScrolledClipView(scroll.contentView)
        ownScroll = false
    }
    @objc private func pageMoved() {
        guard !ownScroll, !isAdjusting, text.window?.inLiveResize != true, layout.word != nil || layout.sentence != nil else { return }
        travel = nil; isFollowing = false; directionChanged()
    }

    // MARK: Motion
    private func startFade(sentence: Bool, word: Bool) {
        let running = fade
        fade = (CACurrentMediaTime(), sentence || running?.sentence == true, word || running?.word == true)
        run()
    }
    private func run() {
        if link == nil {
            link = text.displayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
        }
        link?.isPaused = false
        if text.window == nil { settle() }
    }
    var isMoving: Bool { glide != nil || fade != nil || travel != nil }
    var scrollTime: CFTimeInterval? { travel?.duration }
    @objc private func displayOptionsChanged() {
        if reducesMotion() { settle() }
        text.needsDisplay = true
    }
    /// Finishes every movement at once, for a hidden panel and for pictures of it.
    func settle() { step(at: .infinity) }
    @objc private func tick(_ link: CADisplayLink) { step(at: link.targetTimestamp) }
    private func step(at time: CFTimeInterval) {
        if let glide {
            let part = Curve.glide.value(at: (time - glide.start) / glide.duration)
            redraw {
                layout.marks.word = [NSRect(
                    x: glide.from.minX + (glide.to.minX - glide.from.minX) * part, y: glide.to.minY,
                    width: glide.from.width + (glide.to.width - glide.from.width) * part, height: glide.to.height)]
                layout.marks.wordAlpha = 1
            }
            if part >= 1 { self.glide = nil }
        }
        if let fade {
            let part = min(1, max(0, time - fade.start) / 0.1)
            redraw {
                if fade.sentence { layout.marks.sentenceAlpha = part }
                if fade.word { layout.marks.wordAlpha = 0.75 + 0.25 * min(1, part * 1.8) }
            }
            if part >= 1 { self.fade = nil }
        }
        if let travel {
            let part = Curve.scroll.value(at: (time - travel.start) / travel.duration)
            move(to: travel.from + (travel.to - travel.from) * part)
            if part >= 1 { self.travel = nil }
        }
        if !isMoving { link?.isPaused = true }
    }
}

/// A cubic Bézier timing curve, evaluated on the display link.
nonisolated struct Curve {
    let x1, y1, x2, y2: Double
    static let glide = Curve(x1: 0.20, y1: 0.70, x2: 0.25, y2: 1)
    static let scroll = Curve(x1: 0.30, y1: 0.10, x2: 0.20, y2: 1)
    func value(at time: Double) -> Double {
        guard time > 0 else { return 0 }
        guard time < 1 else { return 1 }
        var low = 0.0, high = 1.0, t = time
        for _ in 0..<20 {
            if point(t, x1, x2) < time { low = t } else { high = t }
            t = (low + high) / 2
        }
        return point(t, y1, y2)
    }
    private func point(_ t: Double, _ a: Double, _ b: Double) -> Double {
        3 * a * t * (1 - t) * (1 - t) + 3 * b * t * t * (1 - t) + t * t * t
    }
}
