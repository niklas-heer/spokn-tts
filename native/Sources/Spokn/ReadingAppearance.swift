import AppKit

/// Turns captured text into what the panel shows: the source's own type and colours, at a
/// comfortable size and with enough contrast. Speech and highlights address the text by
/// UTF-16 offset, so the characters are never touched, only their attributes.
enum ReadingAppearance {
    static func surface(dark: Bool) -> InkColor { InkColor(hex: dark ? 0x202224 : 0xFFFCF6) }
    static let bodySize: CGFloat = 21
    /// Code needs room for its lines more than it needs large letters.
    static let codeSize: CGFloat = 17
    /// WCAG asks for 4.5:1. The small reserve covers rounding when colours are drawn.
    static let contrast = 4.6

    static func display(_ prepared: NSAttributedString, dark: Bool, zoom: CGFloat = 1) -> NSAttributedString {
        guard prepared.length > 0 else { return prepared }
        var result = prepared
        // Named system colours in the source stand for different inks in light and dark.
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            MainActor.assumeIsolated {
                var renderer = Renderer(prepared, dark: dark, zoom: min(4, max(0.5, zoom.isFinite ? zoom : 1)))
                result = renderer.render()
            }
        }
        return result
    }
}

/// A colour that can be measured and moved. Lightness, chroma and hue follow OKLCH, where
/// a change of lightness keeps the hue the eye sees.
struct InkColor: Hashable {
    var red, green, blue: Double
    var alpha = 1.0
    static let clear = InkColor(red: 0, green: 0, blue: 0, alpha: 0)

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        func unit(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0 }
        self.red = unit(red); self.green = unit(green); self.blue = unit(blue); self.alpha = unit(alpha)
    }
    init(hex: UInt32) { self.init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255) }
    init?(_ color: NSColor) {
        guard let color = color.usingColorSpace(.sRGB) else { return nil }
        self.init(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent, alpha: color.alphaComponent)
    }
    /// Screens cannot show every chroma at every lightness; it is lowered until the colour exists.
    init(lightness: Double, chroma: Double, hue: Double, alpha: Double = 1) {
        func linear(_ chroma: Double) -> (Double, Double, Double) {
            let a = chroma * cos(hue), b = chroma * sin(hue)
            let l = pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3)
            let m = pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3)
            let s = pow(lightness - 0.0894841775 * a - 1.2914855480 * b, 3)
            return (4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s, -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s, -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
        }
        func fits(_ c: (Double, Double, Double)) -> Bool { [c.0, c.1, c.2].allSatisfy { $0 > -0.0005 && $0 < 1.0005 } }
        var channels = linear(chroma)
        if !fits(channels) {
            var low = 0.0, high = chroma
            for _ in 0..<14 { let middle = (low + high) / 2; if fits(linear(middle)) { low = middle } else { high = middle } }
            channels = linear(low)
        }
        func encoded(_ value: Double) -> Double { value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055 }
        self.init(red: encoded(channels.0), green: encoded(channels.1), blue: encoded(channels.2), alpha: alpha)
    }
    private static func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
    var lightnessChromaHue: (lightness: Double, chroma: Double, hue: Double) {
        let r = Self.linear(red), g = Self.linear(green), b = Self.linear(blue)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        let x = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let y = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s, hypot(x, y), atan2(y, x))
    }
    var luminance: Double { 0.2126 * Self.linear(red) + 0.7152 * Self.linear(green) + 0.0722 * Self.linear(blue) }
    func contrast(with other: InkColor) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
    func over(_ base: InkColor) -> InkColor {
        InkColor(red: red * alpha + base.red * (1 - alpha), green: green * alpha + base.green * (1 - alpha), blue: blue * alpha + base.blue * (1 - alpha))
    }
    /// White or nearly so: the paper of a page, never an accent.
    var isPaper: Bool { min(red, green, blue) >= 0.975 }
    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
}

/// Draws code boxes with round corners and quotes with a quiet bar.
nonisolated final class ReadingBlock: NSTextBlock {
    var fill: NSColor?
    var bar: NSColor?
    var line: NSColor?
    var barWidth: CGFloat = 0
    override func drawBackground(withFrame frame: NSRect, in view: NSView?, characterRange: NSRange, layoutManager: NSLayoutManager) {
        // The frame includes the margins, which must stay empty.
        let left = width(for: .margin, edge: .minX), top = width(for: .margin, edge: .minY)
        let frame = NSRect(x: frame.minX + left, y: frame.minY + top, width: frame.width - left - width(for: .margin, edge: .maxX), height: frame.height - top - width(for: .margin, edge: .maxY))
        if let fill {
            fill.setFill()
            let box = NSBezierPath(roundedRect: frame, xRadius: 8, yRadius: 8)
            box.fill()
            if let marks = layoutManager as? ReadingLayoutManager, let view = view as? NSTextView {
                NSGraphicsContext.saveGraphicsState()
                box.addClip()
                marks.drawTints(at: MainActor.assumeIsolated { view.textContainerOrigin })
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        if let bar {
            bar.setFill()
            NSBezierPath(roundedRect: NSRect(x: frame.minX, y: frame.minY, width: barWidth, height: frame.height), xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
        }
        if let line { line.setFill(); NSRect(x: frame.minX, y: frame.midY, width: frame.width, height: 1).fill() }
    }
}

/// A picture that shrinks to the column it stands in. The page asks again whenever it gets a new width.
nonisolated final class ReadingPicture: NSTextAttachment {
    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment line: NSRect, glyphPosition position: NSPoint, characterIndex: Int) -> NSRect {
        // The proposed line starts before the indent of a list.
        var room = line.width - 2 * (textContainer?.lineFragmentPadding ?? 0)
        if let text = textContainer?.layoutManager?.textStorage, characterIndex < text.length,
           let style = text.attribute(.paragraphStyle, at: characterIndex, effectiveRange: nil) as? NSParagraphStyle { room -= max(style.headIndent, style.firstLineHeadIndent) }
        guard room > 1, bounds.width > room else { return bounds }
        let scale = room / bounds.width
        return NSRect(x: 0, y: bounds.minY * scale, width: room, height: bounds.height * scale)
    }
}

private struct Renderer {
    private struct Paragraph { let range: NSRange; let style: NSParagraphStyle? }
    private final class Grid {
        var rows: Set<Int> = []; var columns: Set<Int> = []; var cells: [ObjectIdentifier: Int] = [:]
        var nested = false
        /// Tables that only arrange a page read better as running text.
        var isData: Bool { !nested && columns.count > 1 && rows.count > 1 && !cells.values.contains { $0 > 1200 } }
    }
    private let source: NSAttributedString
    private let dark: Bool
    private let zoom: CGFloat
    private let surface: InkColor
    /// Lies behind the current sentence, on the page and in code boxes.
    private let sentence: InkColor
    private var paragraphs: [Paragraph] = []
    private var grids: [ObjectIdentifier: Grid] = [:]
    private var body: CGFloat = 0
    private var factor: CGFloat = 1
    private var ink: InkColor?
    private var pageTints: Set<InkColor> = []
    private var plainSpacing = false
    private var fonts: [NSFont: NSFont] = [:]
    private var colors: [NSColor: InkColor] = [:]
    private var inks: [[InkColor]: NSColor] = [:]
    private var blocks: [ObjectIdentifier: NSTextBlock?] = [:]
    private var tables: [ObjectIdentifier: NSTextTable] = [:]
    private var backings: [ObjectIdentifier: InkColor] = [:]

    init(_ source: NSAttributedString, dark: Bool, zoom: CGFloat) {
        self.source = source; self.dark = dark; self.zoom = zoom
        surface = ReadingAppearance.surface(dark: dark)
        sentence = InkColor(Palette.sentence) ?? surface
        measure()
    }

    // MARK: Looking at the source

    private mutating func measure() {
        let full = NSRange(location: 0, length: source.length)
        var sizes: [CGFloat: Int] = [:], codeSizes: [CGFloat: Int] = [:], tints: [InkColor: Int] = [:], boxes: [InkColor: Int] = [:], texts: [InkColor: Int] = [:]
        var unset = 0
        source.enumerateAttribute(.font, in: full) { value, range, _ in
            guard let font = value as? NSFont else { unset += range.length; return }
            if font.isFixedPitch { codeSizes[font.pointSize, default: 0] += range.length } else { sizes[font.pointSize, default: 0] += range.length }
        }
        // Prose sets the scale even beside a long listing. A selection of pure code is scaled as code.
        let prose = sizes.values.reduce(0, +), code = codeSizes.values.reduce(0, +)
        let isCode = code > 0 && prose * 5 < code
        body = (isCode ? codeSizes : sizes).max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? 0
        let target = isCode ? ReadingAppearance.codeSize : ReadingAppearance.bodySize
        factor = body > 0 ? target / body : ReadingAppearance.bodySize / 16
        // Text that mostly names no font was written for this panel, so its few sizes already fit.
        if unset * 2 > source.length { body = ReadingAppearance.bodySize; factor = 1 }
        var unusual: [NSColor: Int] = [:]
        source.enumerateAttribute(.foregroundColor, in: full) { value, range, _ in if let color = value as? NSColor { unusual[color, default: 0] += range.length } }
        for (value, count) in unusual { if let found = color(value) { texts[found, default: 0] += count } }
        // The colour of most of the text is its ink, even where the source made it a soft grey.
        if let main = texts.max(by: { $0.value < $1.value }), main.value * 2 > source.length, main.key.lightnessChromaHue.chroma < 0.05 { ink = main.key }
        source.enumerateAttribute(.backgroundColor, in: full) { value, range, _ in
            if let value = value as? NSColor, let found = color(value) { tints[found, default: 0] += range.length }
        }
        source.enumerateAttribute(.paragraphStyle, in: full) { value, range, _ in paragraphs.append(Paragraph(range: range, style: value as? NSParagraphStyle)) }
        for paragraph in paragraphs {
            let cells = paragraph.style?.textBlocks.compactMap { $0 as? NSTextTableBlock } ?? []
            for (index, cell) in cells.enumerated() {
                let grid = grids[ObjectIdentifier(cell.table)] ?? Grid()
                grids[ObjectIdentifier(cell.table)] = grid
                grid.rows.insert(cell.startingRow); grid.columns.insert(cell.startingColumn)
                grid.cells[ObjectIdentifier(cell), default: 0] += paragraph.range.length
                if index + 1 < cells.count { grid.nested = true }
            }
            for block in paragraph.style?.textBlocks ?? [] {
                if let value = block.backgroundColor, let found = color(value) { boxes[found, default: 0] += paragraph.range.length }
            }
        }
        // A tint behind most of the text was the page. A strong colour is a marker and stays.
        for (tint, count) in tints where count * 2 >= source.length && tint.lightnessChromaHue.chroma < 0.1 { pageTints.insert(tint) }
        for (tint, count) in boxes where count * 10 >= source.length * 9 && tint.lightnessChromaHue.chroma < 0.1 { pageTints.insert(tint) }
        plainSpacing = paragraphs.allSatisfy { ($0.style?.paragraphSpacing ?? 0) == 0 && ($0.style?.paragraphSpacingBefore ?? 0) == 0 && ($0.style?.textBlocks.isEmpty ?? true) }
            && !isCode && !source.string.contains("\n\n")
    }
    private mutating func color(_ color: NSColor) -> InkColor? {
        if let known = colors[color] { return known }
        guard let found = InkColor(color) else { return nil }
        colors[color] = found
        return found
    }

    // MARK: Type and colour

    /// Headlines keep their rank but not their full height, and fine print stays readable.
    private func size(_ original: CGFloat) -> CGFloat {
        guard body > 0 else { return ReadingAppearance.bodySize * zoom }
        var ratio = original / body
        if ratio > 2 { ratio = 2 + (ratio - 2) * 0.25 }
        if ratio < 0.7 { ratio = 0.7 - (0.7 - ratio) * 0.3 }
        return min(4, ratio) * body * factor * zoom
    }
    private mutating func font(_ original: NSFont?) -> NSFont {
        guard let original else { return .systemFont(ofSize: (body > 0 ? body * factor : ReadingAppearance.bodySize) * zoom) }
        if let known = fonts[original] { return known }
        let size = size(original.pointSize)
        let font = NSFont(descriptor: original.fontDescriptor, size: size) ?? .systemFont(ofSize: size)
        fonts[original] = font
        return font
    }
    private mutating func ink(_ original: InkColor?, on backing: InkColor) -> NSColor {
        guard var color = original else { return .labelColor }
        // Half-transparent ink was mixed with its page, which was light behind dark ink and the other way round.
        if color.alpha < 1 { color = color.over(InkColor(hex: color.luminance < 0.4 ? 0xFFFFFF : 0)) }
        if let known = inks[[color, backing]] { return known }
        let (lightness, chroma, hue) = color.lightnessChromaHue
        let result: NSColor
        if original == ink || (chroma < 0.05 && (lightness < 0.36 || lightness > 0.83)) { result = .labelColor }
        else if isReadable(color, on: backing) { result = color.nsColor }
        else {
            var near = lightness, far = dark ? 1.0 : 0.0
            for _ in 0..<14 {
                let middle = (near + far) / 2
                if isReadable(InkColor(lightness: middle, chroma: chroma, hue: hue), on: backing) { far = middle } else { near = middle }
            }
            result = InkColor(lightness: far, chroma: chroma, hue: hue).nsColor
        }
        inks[[color, backing]] = result
        return result
    }
    /// Text has to stay readable while its sentence is spoken, too.
    private func isReadable(_ color: InkColor, on backing: InkColor) -> Bool {
        min(color.contrast(with: backing), color.contrast(with: sentence)) >= ReadingAppearance.contrast
    }
    private func tint(_ original: InkColor?, strength: Double = 1) -> InkColor? {
        guard let original, original.alpha > 0.02, !original.isPaper, !pageTints.contains(original) else { return nil }
        let (_, chroma, hue) = original.over(InkColor(hex: 0xFFFFFF)).lightnessChromaHue
        if chroma < 0.02 { return InkColor(red: dark ? 1 : 0, green: dark ? 1 : 0, blue: dark ? 1 : 0, alpha: (dark ? 0.09 : 0.065) * strength).over(surface) }
        return InkColor(lightness: dark ? 0.38 : 0.94, chroma: min(chroma, dark ? 0.07 : 0.12), hue: hue)
    }
    private var rule: NSColor { InkColor(red: dark ? 1 : 0, green: dark ? 1 : 0, blue: dark ? 1 : 0, alpha: dark ? 0.2 : 0.16).over(surface).nsColor }

    // MARK: Blocks

    private mutating func block(_ original: NSTextBlock) -> NSTextBlock? {
        let id = ObjectIdentifier(original)
        if let known = blocks[id] { return known }
        let result = makeBlock(original)
        blocks[id] = .some(result)
        return result
    }
    private mutating func makeBlock(_ original: NSTextBlock) -> NSTextBlock? {
        let scale = factor * zoom
        var fill = tint(original.backgroundColor.flatMap { color($0) }, strength: 0.75)
        if let cell = original as? NSTextTableBlock, let grid = grids[ObjectIdentifier(cell.table)] {
            if grid.isData {
                let table = tables[ObjectIdentifier(cell.table)] ?? {
                    let table = NSTextTable()
                    table.numberOfColumns = max(1, cell.table.numberOfColumns); table.collapsesBorders = true
                    table.layoutAlgorithm = .automaticLayoutAlgorithm
                    // Without this, the line on the right falls just outside the column and is cut off.
                    table.setContentWidth(99.5, type: .percentageValueType)
                    return table
                }()
                tables[ObjectIdentifier(cell.table)] = table
                let result = NSTextTableBlock(table: table, startingRow: cell.startingRow, rowSpan: cell.rowSpan, startingColumn: cell.startingColumn, columnSpan: cell.columnSpan)
                result.setWidth(1, type: .absoluteValueType, for: .border)
                result.setBorderColor(rule)
                result.setWidth(6 * zoom, type: .absoluteValueType, for: .padding)
                for edge in [NSRectEdge.minX, .maxX] { result.setWidth((grid.columns.count > 4 ? 6 : 10) * zoom, type: .absoluteValueType, for: .padding, edge: edge) }
                result.verticalAlignment = cell.verticalAlignment
                result.backgroundColor = fill?.nsColor
                backings[ObjectIdentifier(result)] = fill
                return result
            }
            // Rich text files store boxes and quotes as tables with a single cell.
            guard !grid.nested, grid.columns.count == 1, grid.rows.count == 1 else { return nil }
        }
        let left = original.width(for: .border, edge: .minX), right = original.width(for: .border, edge: .maxX)
        let isRule = original.width(for: .border, edge: .maxY) > 0 && left == 0 && fill == nil
        let bar = left >= 2 && right < 2 ? left : 0
        guard fill != nil || bar > 0 || isRule else { return nil }
        let result = ReadingBlock()
        result.setContentWidth(100, type: .percentageValueType)
        result.setWidth(gap(original.width(for: .margin, edge: .minY)), type: .absoluteValueType, for: .margin, edge: .minY)
        result.setWidth(gap(original.width(for: .margin, edge: .maxY)), type: .absoluteValueType, for: .margin, edge: .maxY)
        result.setWidth(min(160, original.width(for: .margin, edge: .minX) * scale), type: .absoluteValueType, for: .margin, edge: .minX)
        if isRule { result.line = rule; return result }
        if fill != nil {
            result.fill = fill?.nsColor
            result.setWidth(12 * zoom, type: .absoluteValueType, for: .padding)
        }
        if bar > 0 {
            result.barWidth = min(4, max(3, bar)) * zoom
            let color = original.borderColor(for: .minX).flatMap { self.color($0) }
            // A pale grey bar would vanish on the panel; coloured ones carry meaning and keep their hue.
            if let color, color.lightnessChromaHue.chroma > 0.05 {
                result.bar = InkColor(lightness: dark ? 0.68 : 0.62, chroma: color.lightnessChromaHue.chroma, hue: color.lightnessChromaHue.hue).nsColor
            } else { result.bar = rule }
        }
        result.setWidth(16 * zoom, type: .absoluteValueType, for: .padding, edge: .minX)
        backings[ObjectIdentifier(result)] = fill
        fill = nil
        return result
    }
    private func gap(_ original: CGFloat) -> CGFloat { min(original * factor, 2.2 * ReadingAppearance.bodySize) * zoom }

    private mutating func paragraph(_ original: NSParagraphStyle?, at location: Int) -> (NSParagraphStyle, InkColor) {
        let style = original?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        let first = source.attribute(.font, at: location, effectiveRange: nil) as? NSFont
        let isHeadline = body > 0 && (first?.pointSize ?? 0) >= body * 1.25, isCode = first?.isFixedPitch == true
        style.textBlocks = (original?.textBlocks ?? []).compactMap { block($0) }
        if (original?.textBlocks ?? []).contains(where: { $0 is NSTextTableBlock && block($0) == nil }) { style.paragraphSpacing = max(style.paragraphSpacing, 8 / factor) }
        let inTable = style.textBlocks.contains { $0 is NSTextTableBlock }
        // Line heights of the source belong to its type size, and would clip the larger letters.
        style.minimumLineHeight = 0; style.maximumLineHeight = 0; style.lineHeightMultiple = 0
        style.lineSpacing = (isHeadline || isCode || inTable ? 4 : 7) * zoom
        style.paragraphSpacing = plainSpacing ? 10 * zoom : gap(style.paragraphSpacing)
        style.paragraphSpacingBefore = gap(style.paragraphSpacingBefore)
        style.lineBreakMode = .byWordWrapping
        let scale = factor * zoom
        // Wide source layouts wrap within the panel, however far they were indented.
        let indent = max(style.headIndent, style.firstLineHeadIndent) * scale
        let limit = (inTable ? 60 : 200) * zoom, squeeze = indent > limit ? limit / indent : 1
        style.headIndent *= scale * squeeze; style.firstLineHeadIndent *= scale * squeeze
        style.tailIndent = 0
        let last = (style.tabStops.last?.location ?? 0) * scale, tabs = last > 600 * zoom ? 600 * zoom / last : 1
        style.tabStops = style.tabStops.map { NSTextTab(textAlignment: $0.alignment, location: $0.location * scale * min(tabs, squeeze)) }
        style.defaultTabInterval = max(0, style.defaultTabInterval) * scale
        let backing = style.textBlocks.last { backings[ObjectIdentifier($0)] != nil }.flatMap { backings[ObjectIdentifier($0)] } ?? surface
        return (style, backing)
    }

    // MARK: Result

    mutating func render() -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: source)
        let text = source.string as NSString
        result.beginEditing()
        var afterTable = false
        for paragraph in paragraphs {
            var (style, backing) = self.paragraph(paragraph.style, at: paragraph.range.location)
            let inTable = style.textBlocks.contains { $0 is NSTextTableBlock }
            // Rich text files do not say how far text stays away from a table above it.
            if afterTable, !inTable, style.paragraphSpacingBefore == 0, let spaced = style.mutableCopy() as? NSMutableParagraphStyle {
                spaced.paragraphSpacingBefore = 12 * zoom; style = spaced
            }
            afterTable = inTable
            source.enumerateAttributes(in: paragraph.range) { attributes, range, _ in
                var values: [NSAttributedString.Key: Any] = [.paragraphStyle: style, .font: font(attributes[.font] as? NSFont)]
                let mark = tint((attributes[.backgroundColor] as? NSColor).flatMap { color($0) })
                let color = (attributes[.foregroundColor] as? NSColor).flatMap { self.color($0) }
                if attributes[.link] != nil, color == nil || color == ink { values[.foregroundColor] = Palette.link }
                else { values[.foregroundColor] = ink(color, on: mark ?? backing) }
                for key in [NSAttributedString.Key.link, .underlineStyle, .strikethroughStyle, .superscript, .obliqueness, .ligature, .writingDirection] { values[key] = attributes[key] }
                for key in [NSAttributedString.Key.baselineOffset, .kern] {
                    if let offset = attributes[key] as? CGFloat, offset != 0 { values[key] = offset * factor * zoom }
                }
                if let attachment = attributes[.attachment] as? NSTextAttachment { values[.attachment] = fitted(attachment, line: (values[.font] as? NSFont)?.pointSize ?? 21) }
                result.setAttributes(values, range: range)
                if let mark {
                    // A tint on a line end would run to the edge of the panel.
                    var start = range.location
                    while start < NSMaxRange(range) {
                        let rest = NSRange(location: start, length: NSMaxRange(range) - start)
                        let end = min(NSMaxRange(range), text.rangeOfCharacter(from: .newlines, range: rest).location)
                        if end > start { result.addAttribute(.backgroundColor, value: mark.nsColor, range: NSRange(location: start, length: end - start)) }
                        start = end + 1
                    }
                }
            }
        }
        result.endEditing()
        return result
    }
    private func fitted(_ original: NSTextAttachment, line: CGFloat) -> NSTextAttachment {
        guard let image = original.image else { return original }
        let size = original.bounds.isEmpty ? image.size : original.bounds.size
        let isSymbol = size.height * factor * zoom < line * 2
        let scale = min(isSymbol ? factor * zoom : min(1, factor) * zoom, 420 * max(1, zoom) / max(1, size.height))
        let copy = ReadingPicture()
        copy.image = image
        // Small pictures such as emoji sit in the line like a letter.
        copy.bounds = NSRect(x: 0, y: isSymbol ? -0.18 * size.height * scale : 0, width: size.width * scale, height: size.height * scale)
        return copy
    }
}
