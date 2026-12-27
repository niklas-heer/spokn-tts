import AppKit

/// Convert textual markup once, before tokenizing. Display, seeking and speech then
/// share the same rendered UTF-16 string, including list markers and paragraph breaks.
enum TextFormatting {
    static func prepare(_ source: NSAttributedString) -> NSAttributedString {
        // Text from a page, a document or an editor says itself how it wants to look, even
        // if that is one font throughout. Only plain text can be markup, and it has no attributes.
        guard source.length > 0, isPlain(source) else { return source }
        let text = source.string
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{\\rtf"), let data = trimmed.data(using: .utf8), let rich = richText(data, type: .rtf) { return rich }
        if trimmed.range(of: #"(?is)^<(?:!doctype\s+html|html|p|div|h[1-6]|ul|ol|blockquote|pre|table)\b"#, options: .regularExpression) != nil,
           let rich = HTMLText.attributedString(Data(trimmed.utf8)), rich.length > 0 { return rich }
        return markdown(text) ?? source
    }

    private static func isPlain(_ source: NSAttributedString) -> Bool {
        var range = NSRange()
        return source.attributes(at: 0, longestEffectiveRange: &range, in: NSRange(location: 0, length: source.length)).isEmpty && range.length == source.length
    }

    /// Reads RTF or RTFD and keeps only what is safe to show: links a browser would open,
    /// and pictures. Other embedded files disappear together with their placeholder.
    static func richText(_ data: Data, type: NSAttributedString.DocumentType) -> NSAttributedString? {
        guard let rich = try? NSAttributedString(data: data, options: [.documentType: type], documentAttributes: nil) else { return nil }
        let full = NSRange(location: 0, length: rich.length)
        let result = NSMutableAttributedString(attributedString: rich)
        rich.enumerateAttribute(.link, in: full) { value, range, _ in
            guard let value else { return }
            if let url = (value as? URL).flatMap(HTMLText.safeLink) ?? (value as? String).flatMap(HTMLText.safeLink) { result.addAttribute(.link, value: url, range: range) }
            else { result.removeAttribute(.link, range: range) }
        }
        var files: [(NSRange, NSTextAttachment?)] = [], budget = HTMLText.pictureBytes
        rich.enumerateAttribute(.attachment, in: full) { value, range, _ in
            guard let attachment = value as? NSTextAttachment else { return }
            guard let data = attachment.fileWrapper.flatMap({ $0.isRegularFile ? $0.regularFileContents : nil }), let image = HTMLText.image(data, budget: &budget) else { files.append((range, nil)); return }
            let picture = NSTextAttachment()
            picture.image = image
            picture.bounds = NSRect(origin: .zero, size: attachment.bounds.isEmpty ? image.size : attachment.bounds.size)
            files.append((range, picture))
        }
        for (range, picture) in files.reversed() {
            if let picture { result.addAttribute(.attachment, value: picture, range: range) } else { result.deleteCharacters(in: range) }
        }
        insertListMarkers(result)
        return result
    }

    /// Depending on the macOS version and the SDK an app was built with, a copied list arrives
    /// without markers, with "•\t", or with "\t•\t". The panel draws its own highlights with
    /// TextKit 1, which only knows markers as text, so every list ends up as "•\t".
    static func insertListMarkers(_ text: NSMutableAttributedString) {
        let string = text.string as NSString
        var counters: [ObjectIdentifier: Int] = [:]
        var markers: [(NSRange, NSAttributedString, NSRange)] = []
        var location = 0
        while location < string.length {
            let range = string.paragraphRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(range)
            let attributes = text.attributes(at: range.location, effectiveRange: nil)
            guard let paragraph = attributes[.paragraphStyle] as? NSParagraphStyle, let list = paragraph.textLists.last else { continue }
            let content = string.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            let number = counters[ObjectIdentifier(list)] ?? max(1, list.startingItemNumber)
            counters[ObjectIdentifier(list)] = number + 1
            var marker = list.marker(forItemNumber: number)
            if list.isOrdered, !marker.hasSuffix("."), !marker.hasSuffix(")") { marker += "." }
            let written = string.range(of: "^\\t+\\S{1,12}\\t", options: .regularExpression, range: range)
            if written.location != NSNotFound { marker = string.substring(with: written).trimmingCharacters(in: .whitespaces) }
            guard !marker.isEmpty, !content.isEmpty, written.location != NSNotFound || !content.hasPrefix(marker) else { continue }
            let style = paragraph.mutableCopy() as! NSMutableParagraphStyle
            let font = attributes[.font] as? NSFont ?? .systemFont(ofSize: 12)
            let hang = max(1.1 * font.pointSize, (marker as NSString).size(withAttributes: [.font: font]).width + 0.45 * font.pointSize)
            style.headIndent = max(style.headIndent, hang)
            style.firstLineHeadIndent = style.headIndent - hang
            style.tabStops = [NSTextTab(textAlignment: .left, location: style.headIndent)]
            var plain = attributes.filter { [.font, .foregroundColor].contains($0.key) }
            plain[.paragraphStyle] = style
            let replaced = written.location != NSNotFound ? written : NSRange(location: range.location, length: 0)
            markers.append((replaced, NSAttributedString(string: marker + "\t", attributes: plain), range))
        }
        text.beginEditing()
        for (replaced, marker, range) in markers.reversed() {
            text.addAttribute(.paragraphStyle, value: marker.attribute(.paragraphStyle, at: 0, effectiveRange: nil)!, range: range)
            text.replaceCharacters(in: replaced, with: marker)
        }
        text.endEditing()
    }

    static func markdown(_ text: String) -> NSAttributedString? {
        guard let parsed = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .full, failurePolicy: .throwError)) else { return nil }
        let hasMarkup = parsed.runs.contains { run in
            if let inline = run.inlinePresentationIntent,
               !inline.intersection([.stronglyEmphasized, .emphasized, .code, .strikethrough]).isEmpty { return true }
            if run.link != nil || run.imageURL != nil { return true }
            return run.presentationIntent?.components.contains { component in
                if case .paragraph = component.kind { return false }
                return true
            } ?? false
        }
        // Ordinary prose keeps its exact line breaks, whitespace and punctuation.
        guard hasMarkup else { return nil }
        var builder = RichTextBuilder(size: 14)
        var path: [PresentationIntent.IntentType] = []
        var column = 0, columns = 0
        func skipCells(to target: Int) { while column < target { builder.start(.td); builder.end(.td); column += 1 } }
        func close(to depth: Int) {
            while path.count > depth, let component = path.popLast() {
                switch component.kind {
                case .tableHeaderRow, .tableRow: skipCells(to: columns)
                case .thematicBreak: continue
                default: break
                }
                builder.end(tag(component.kind))
            }
        }
        for run in parsed.runs {
            let blocks = Array((run.presentationIntent?.components ?? []).reversed())
            close(to: zip(path, blocks).prefix { $0.identity == $1.identity }.count)
            for component in blocks[path.count...] {
                var attributes = RichTextBuilder.Attributes()
                var style = Declarations()
                style.space = .exact
                switch component.kind {
                case .header(let level): style.size = Length(value: max(16, 24 - CGFloat(level) * 2))
                case .paragraph where path.contains { if case .listItem = $0.kind { true } else { false } }:
                    // Items of one list belong closer together than paragraphs.
                    style.marginTop = Length(value: 0.35, unit: .em); style.marginBottom = style.marginTop
                case .listItem(let ordinal): attributes.value = ordinal
                case .table(let all): columns = min(64, all.count)
                case .tableHeaderRow, .tableRow: column = 0
                case .tableCell(let index):
                    skipCells(to: min(index, columns)); column += 1
                    style.align = .natural
                case .thematicBreak: builder.rule(); path.append(component); continue
                default: break
                }
                attributes.style = style
                let isHeader = path.contains { if case .tableHeaderRow = $0.kind { true } else { false } }
                builder.start(isHeader ? .th : tag(component.kind), attributes)
                path.append(component)
            }
            if case .thematicBreak = blocks.last?.kind { continue }
            let inline = run.inlinePresentationIntent ?? []
            let string = String(parsed[run.range].characters)
            if inline.contains(.lineBreak) || (inline.contains(.inlineHTML) && string.lowercased().hasPrefix("<br")) { builder.lineBreak(); continue }
            var tags: [Tag] = []
            if let link = run.link.flatMap(HTMLText.safeLink) { tags.append(.a); builder.start(.a, .init(link: link)) }
            for (intent, tag) in [(InlinePresentationIntent.stronglyEmphasized, Tag.strong), (.emphasized, .em), (.strikethrough, .s), (.code, .code)] where inline.contains(intent) {
                var style = Declarations()
                if tag == .code { style.background = InkColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 0.16) }
                tags.append(tag); builder.start(tag, .init(style: style))
            }
            builder.text(string)
            for tag in tags.reversed() { builder.end(tag) }
        }
        close(to: 0)
        let result = builder.finish()
        return result.length > 0 ? result : nil
    }
    private static func tag(_ kind: PresentationIntent.Kind) -> Tag {
        switch kind {
        case .header(let level): [.h1, .h2, .h3, .h4, .h5, .h6][min(5, max(0, level - 1))]
        case .orderedList: .ol
        case .unorderedList: .ul
        case .listItem: .li
        case .codeBlock: .pre
        case .blockQuote: .blockquote
        case .thematicBreak: .hr
        case .table: .table
        case .tableHeaderRow, .tableRow: .tr
        case .tableCell: .td
        default: .p
        }
    }
}
