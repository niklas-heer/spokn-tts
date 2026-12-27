import AppKit
import ImageIO

/// Turns copied HTML into rich text without WebKit. Nothing is fetched and nothing runs:
/// only the tags in `Tag` and the CSS properties in `Declarations` are understood at all,
/// and the first use is as fast as the next.
///
/// Browsers copy with their computed styles inline, so style sheets are not needed.
enum HTMLText {
    static let maximumBytes = 16_000_000
    static let pictureBytes = 96_000_000
    /// `images` are pictures that came along on the pasteboard, keyed by their address in the page.
    static func attributedString(_ data: Data, images: [String: Data] = [:]) -> NSAttributedString? {
        guard data.count <= maximumBytes, let html = decode(data) else { return nil }
        var builder = RichTextBuilder()
        var reader = HTMLReader(html: html, images: images)
        reader.read(into: &builder)
        return builder.finish()
    }
    private static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252)
    }
    /// Links lead out of the app, so only addresses a reader would expect to follow survive.
    static func safeLink(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return safeLink(url)
    }
    static func safeLink(_ url: URL) -> URL? {
        ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") ? url : nil
    }
    /// Only bitmap formats: SVG and PDF can carry scripts or point to other files.
    /// Pictures from one copy share `budget`, the bytes they may take up once they are unpacked:
    /// a small file can hold a very large picture.
    static func image(_ data: Data, budget: inout Int) -> NSImage? {
        guard data.count <= 24_000_000, let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?,
              ["public.png", "public.jpeg", "com.compuserve.gif", "public.tiff", "org.webmproject.webp", "public.heic", "public.avif", "com.microsoft.bmp", "com.microsoft.ico"].contains(type),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 100_000_000 / height else { return nil }
        // The panel is 660 points wide; more pixels than a Retina display shows only cost memory.
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1600]
        let shrink = min(1, 1600 / Double(max(width, height)))
        let bytes = Int((Double(width) * shrink).rounded(.up)) * Int((Double(height) * shrink).rounded(.up)) * 4
        guard bytes <= budget, let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        budget -= bytes
        let dpi = properties[kCGImagePropertyDPIWidth] as? Double ?? 72
        let density = dpi >= 143 ? dpi / 72 : 1
        let turned = (properties[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        return NSImage(cgImage: bitmap, size: NSSize(width: Double(turned ? height : width) / density, height: Double(turned ? width : height) / density))
    }
}

// MARK: - Styles

/// The elements that shape text. Unknown elements vanish, their text stays.
enum Tag: String, CaseIterable {
    case html, body, p, div, span, br, hr, wbr, a, img, input, font, center
    case b, strong, i, em, u, s, strike, del, ins, mark, code, kbd, samp, tt, pre, small, big, sub, sup, q
    case cite, dfn, `var`, address, label, time, abbr
    case h1, h2, h3, h4, h5, h6, ul, ol, menu, li, dl, dt, dd, blockquote
    case table, thead, tbody, tfoot, tr, td, th, caption
    case article, section, main, header, footer, nav, aside, figure, figcaption, details, summary, fieldset, form, legend, hgroup
    static let named = Dictionary(uniqueKeysWithValues: allCases.map { ($0.rawValue, $0) })
    var isVoid: Bool { [.br, .hr, .wbr, .img, .input].contains(self) }
}

struct Length: Hashable {
    enum Unit { case point, em }
    var value: CGFloat
    var unit = Unit.point
    func points(em: CGFloat) -> CGFloat { unit == .em ? value * em : value }
}

enum WhiteSpace { case collapse, lines, exact }

enum ListStyle: Hashable {
    case disc, circle, square, decimal, zeroDecimal, lowerAlpha, upperAlpha, lowerRoman, upperRoman, lowerGreek, none, text(String)
    func marker(_ number: Int) -> String? {
        switch self {
        case .none: return nil
        case .disc: return "•"
        case .circle: return "◦"
        case .square: return "▪"
        case .text(let text): return text
        case .zeroDecimal: return number >= 0 && number < 10 ? "0\(number)." : "\(number)."
        case .lowerAlpha: return Self.letters(number, Array("abcdefghijklmnopqrstuvwxyz")).map { $0 + "." }
        case .upperAlpha: return Self.letters(number, Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")).map { $0 + "." }
        case .lowerGreek: return Self.letters(number, Array("αβγδεζηθικλμνξοπρστυφχψω")).map { $0 + "." }
        case .lowerRoman: return Self.roman(number).lowercased() + "."
        case .upperRoman: return Self.roman(number) + "."
        case .decimal: return "\(number)."
        }
    }
    var isOrdered: Bool {
        switch self {
        case .disc, .circle, .square, .none, .text: false
        default: true
        }
    }
    var format: NSTextList.MarkerFormat {
        switch self {
        case .disc: .disc
        case .circle: .circle
        case .square: .square
        case .lowerAlpha: .lowercaseAlpha
        case .upperAlpha: .uppercaseAlpha
        case .lowerRoman: .lowercaseRoman
        case .upperRoman: .uppercaseRoman
        case .none, .text: .hyphen
        default: .decimal
        }
    }
    private static func letters(_ number: Int, _ alphabet: [Character]) -> String? {
        guard number > 0 else { return "\(number)" }
        var rest = number, result = ""
        while rest > 0 { rest -= 1; result = String(alphabet[rest % alphabet.count]) + result; rest /= alphabet.count }
        return result
    }
    private static func roman(_ number: Int) -> String {
        guard (1..<4000).contains(number) else { return "\(number)" }
        var rest = number, result = ""
        for (value, digits) in [(1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"), (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")] {
            while rest >= value { result += digits; rest -= value }
        }
        return result
    }
}

struct Border: Hashable { var width: CGFloat; var color: InkColor? }

/// Everything a `style` attribute may say. Anything else, `url()` included, is never looked at.
struct Declarations {
    enum Display { case block, inline, flex, hidden }
    enum Weight { case absolute(Int), bolder, lighter }
    var color: InkColor?
    var background: InkColor?
    var families: [String]?
    var size: Length?
    var weight: Weight?
    var italic: Bool?
    var underline: Bool?
    var strike: Bool?
    var script: Int?
    var space: WhiteSpace?
    var display: Display?
    var align: NSTextAlignment?
    var rightToLeft: Bool?
    var marginTop: Length?
    var marginBottom: Length?
    var marginLeft: Length?
    var paddingLeft: Length?
    var textIndent: Length?
    var listStyle: ListStyle?
    var borderLeft: Border?

    /// Inline styles win over what the element brings along.
    mutating func apply(_ other: Declarations) {
        color = other.color ?? color; background = other.background ?? background
        families = other.families ?? families; size = other.size ?? size; weight = other.weight ?? weight
        italic = other.italic ?? italic; underline = other.underline ?? underline; strike = other.strike ?? strike
        script = other.script ?? script; space = other.space ?? space; display = other.display ?? display
        align = other.align ?? align; rightToLeft = other.rightToLeft ?? rightToLeft
        marginTop = other.marginTop ?? marginTop; marginBottom = other.marginBottom ?? marginBottom
        marginLeft = other.marginLeft ?? marginLeft; paddingLeft = other.paddingLeft ?? paddingLeft
        textIndent = other.textIndent ?? textIndent; listStyle = other.listStyle ?? listStyle
        borderLeft = other.borderLeft ?? borderLeft
    }

    init() {}
    init(css: String) {
        for declaration in CSS.split(css, at: UInt8(ascii: ";")) {
            guard let colon = declaration.firstIndex(of: ":") else { continue }
            let name = declaration[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard Self.understood.contains(name) else { continue }
            var value = declaration[declaration.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if let important = value.range(of: "!important", options: .caseInsensitive) { value = value[..<important.lowerBound].trimmingCharacters(in: .whitespaces) }
            set(name, value)
        }
    }
    private static let understood: Set<String> = [
        "color", "background", "background-color", "font", "font-family", "font-size", "font-weight", "font-style",
        "text-decoration", "text-decoration-line", "vertical-align", "white-space", "white-space-collapse", "display", "visibility",
        "text-align", "direction", "text-indent", "margin", "margin-top", "margin-bottom", "margin-left", "margin-inline-start",
        "margin-block-start", "margin-block-end", "padding", "padding-left", "padding-inline-start",
        "list-style", "list-style-type", "border", "border-left", "border-inline-start"
    ]
    private mutating func set(_ name: String, _ value: String) {
        let word = value.lowercased()
        switch name {
        case "color": color = CSS.color(word) ?? color
        case "background-color": background = CSS.color(word) ?? background
        case "background":
            background = word == "none" ? .clear : CSS.split(word, at: UInt8(ascii: " ")).lazy.compactMap { CSS.color(String($0)) }.first ?? background
        case "font-family": families = CSS.families(value) ?? families
        case "font-size": size = CSS.fontSize(word) ?? size
        case "font-weight": weight = CSS.weight(word) ?? weight
        case "font-style": italic = word.hasPrefix("italic") || word.hasPrefix("oblique") ? true : word == "normal" ? false : italic
        case "font":
            let parts = CSS.split(value, at: UInt8(ascii: " "))
            guard let index = parts.firstIndex(where: { CSS.fontSize(String($0.prefix { $0 != "/" }).lowercased()) != nil && Int($0) == nil }) else { return }
            size = CSS.fontSize(String(parts[index].prefix { $0 != "/" }).lowercased())
            for part in parts[..<index] {
                let part = part.lowercased()
                if part == "italic" || part == "oblique" { italic = true } else if let found = CSS.weight(part), part != "normal" { weight = found }
            }
            families = CSS.families(parts[(index + 1)...].joined(separator: " "))
        case "text-decoration", "text-decoration-line":
            let lines = word.split(separator: " ")
            guard !["inherit", "initial", "unset"].contains(word) else { return }
            underline = lines.contains("underline"); strike = lines.contains("line-through")
        case "vertical-align": script = word == "super" ? 1 : word == "sub" ? -1 : word == "baseline" ? 0 : script
        case "white-space", "white-space-collapse":
            for part in word.split(separator: " ") {
                switch part {
                case "pre", "pre-wrap", "break-spaces", "preserve": space = .exact
                case "pre-line", "preserve-breaks": space = .lines
                case "normal", "nowrap", "collapse": space = .collapse
                default: break
                }
            }
        case "display":
            switch word {
            case "none": display = .hidden
            case "inline", "inline-block", "contents", "inline-flex", "inline-grid", "table-cell", "ruby": display = .inline
            case "flex", "grid": display = .flex
            case "block", "flow-root", "list-item", "table", "table-row", "table-caption", "-webkit-box": display = .block
            default: break
            }
        case "visibility": if word == "hidden" || word == "collapse" { display = .hidden }
        case "text-align":
            switch word {
            case "center", "-webkit-center": align = .center
            case "right", "end", "-webkit-right": align = .right
            case "justify": align = .justified
            case "left", "start", "-webkit-left", "-webkit-auto": align = .natural
            default: break
            }
        case "direction": rightToLeft = word == "rtl"
        case "text-indent": textIndent = CSS.length(word)
        case "margin", "padding":
            let sides = CSS.split(word, at: UInt8(ascii: " ")).map { $0 == "auto" ? Length(value: 0) : CSS.length(String($0)) }
            guard let first = sides.first else { return }
            let left = sides.count == 4 ? sides[3] : sides.count > 1 ? sides[1] : first
            if name == "padding" { paddingLeft = left } else {
                marginTop = first; marginBottom = sides.count > 2 ? sides[2] : first; marginLeft = left
            }
        case "margin-top", "margin-block-start": marginTop = CSS.length(word) ?? marginTop
        case "margin-bottom", "margin-block-end": marginBottom = CSS.length(word) ?? marginBottom
        case "margin-left", "margin-inline-start": marginLeft = CSS.length(word) ?? marginLeft
        case "padding-left", "padding-inline-start": paddingLeft = CSS.length(word) ?? paddingLeft
        case "list-style", "list-style-type": listStyle = CSS.listStyle(value) ?? listStyle
        case "border", "border-left", "border-inline-start": borderLeft = CSS.border(word)
        default: break
        }
    }
}

enum CSS {
    /// Splits outside quotes and parentheses, so `url(a;b)` and "Font; Name" stay whole.
    static func split(_ text: String, at separator: UInt8) -> [Substring] {
        var parts: [Substring] = []
        let bytes = text.utf8
        var start = bytes.startIndex, index = start, depth = 0
        var quote: UInt8 = 0
        while index < bytes.endIndex {
            let byte = bytes[index]
            if quote != 0 { if byte == quote { quote = 0 } }
            else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") { quote = byte }
            else if byte == UInt8(ascii: "(") { depth += 1 }
            else if byte == UInt8(ascii: ")") { depth = max(0, depth - 1) }
            else if byte == separator, depth == 0 {
                if start < index { parts.append(text[start..<index]) }
                start = bytes.index(after: index)
            }
            index = bytes.index(after: index)
        }
        if start < bytes.endIndex { parts.append(text[start...]) }
        return parts
    }
    static func length(_ text: String) -> Length? {
        let units: [(String, CGFloat, Length.Unit)] = [("rem", 16, .point), ("em", 1, .em), ("px", 1, .point), ("pt", 4 / 3, .point), ("ch", 0.5, .em), ("ex", 0.5, .em), ("in", 96, .point), ("cm", 37.8, .point), ("mm", 3.78, .point), ("pc", 16, .point)]
        for (suffix, factor, unit) in units where text.hasSuffix(suffix) {
            guard let value = Double(text.dropLast(suffix.count)), value.isFinite, abs(value) < 10_000 else { return nil }
            return Length(value: value * factor, unit: unit)
        }
        return Double(text) == 0 ? Length(value: 0) : nil
    }
    static func fontSize(_ text: String) -> Length? {
        if text.hasSuffix("%"), let value = Double(text.dropLast()), value.isFinite, (0...2000).contains(value) { return Length(value: value / 100, unit: .em) }
        let words: [String: Length] = [
            "xx-small": .init(value: 9), "x-small": .init(value: 10), "small": .init(value: 13), "medium": .init(value: 16), "large": .init(value: 18),
            "x-large": .init(value: 24), "xx-large": .init(value: 32), "xxx-large": .init(value: 48), "smaller": .init(value: 0.83, unit: .em), "larger": .init(value: 1.2, unit: .em)
        ]
        if let size = words[text] { return size }
        guard let size = length(text), size.value >= 0 else { return nil }
        return size
    }
    static func weight(_ text: String) -> Declarations.Weight? {
        switch text {
        case "normal": .absolute(400)
        case "bold": .absolute(700)
        case "bolder": .bolder
        case "lighter": .lighter
        default: Double(text).flatMap { (1...1000).contains($0) ? .absolute(Int($0)) : nil }
        }
    }
    static func families(_ text: String) -> [String]? {
        let names = split(text, at: UInt8(ascii: ",")).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"' \n\t")) }.filter { !$0.isEmpty && $0.count < 100 }
        guard let first = names.first, !["inherit", "initial", "unset"].contains(first.lowercased()) else { return nil }
        return Array(names.prefix(16))
    }
    static func listStyle(_ text: String) -> ListStyle? {
        for part in split(text, at: UInt8(ascii: " ")) {
            if let quote = part.first, quote == "\"" || quote == "'" {
                let marker = part.trimmingCharacters(in: CharacterSet(charactersIn: "\"' \n\t"))
                return marker.isEmpty ? ListStyle.none : .text(String(marker.prefix(8)))
            }
            switch part.lowercased() {
            case "none": return ListStyle.none
            case "disc": return .disc
            case "circle": return .circle
            case "square": return .square
            case "decimal": return .decimal
            case "decimal-leading-zero": return .zeroDecimal
            case "lower-alpha", "lower-latin": return .lowerAlpha
            case "upper-alpha", "upper-latin": return .upperAlpha
            case "lower-roman": return .lowerRoman
            case "upper-roman": return .upperRoman
            case "lower-greek": return .lowerGreek
            default: continue
            }
        }
        return nil
    }
    static func border(_ text: String) -> Border {
        var border = Border(width: 0)
        var visible = false
        for part in split(text, at: UInt8(ascii: " ")) {
            let part = String(part)
            if let width = length(part) { border.width = width.points(em: 16) }
            else if ["solid", "dashed", "dotted", "double", "groove", "ridge", "inset", "outset"].contains(part) { visible = true }
            else if let color = color(part) { border.color = color }
        }
        return visible ? border : Border(width: 0)
    }
    static func color(_ text: String) -> InkColor? {
        if text.hasPrefix("#") {
            let digits = Array(text.utf8.dropFirst())
            guard [3, 4, 6, 8].contains(digits.count), let value = UInt32(String(decoding: digits, as: UTF8.self), radix: 16) else { return nil }
            let short = digits.count < 6, hasAlpha = digits.count % 4 == 0
            let bits = short ? 4 : 8, top = short ? 15.0 : 255.0
            func channel(_ place: Int) -> Double { Double((value >> UInt32((digits.count / (short ? 1 : 2) - 1 - place) * bits)) & (short ? 15 : 255)) / top }
            return InkColor(red: channel(0), green: channel(1), blue: channel(2), alpha: hasAlpha ? channel(3) : 1)
        }
        guard let open = text.firstIndex(of: "("), text.hasSuffix(")") else {
            if text == "transparent" { return .clear }
            return names[text].map { InkColor(hex: $0) }
        }
        var parts = text[text.index(after: open)...].dropLast().split { $0 == " " || $0 == "," || $0 == "/" }.map(String.init)
        let name = text[..<open]
        var wide = false
        if name == "color" {
            guard let space = parts.first, space == "srgb" || space == "display-p3" else { return nil }
            wide = space == "display-p3"; parts.removeFirst()
        }
        func number(_ index: Int, percent: Double) -> Double? {
            guard index < parts.count else { return nil }
            if parts[index] == "none" { return 0 }
            if parts[index].hasSuffix("%") { return Double(parts[index].dropLast()).map { $0 / 100 * percent } }
            return Double(parts[index].hasSuffix("deg") ? String(parts[index].dropLast(3)) : parts[index])
        }
        guard parts.count >= 3, let alpha = parts.count > 3 ? number(3, percent: 1) : 1 else { return nil }
        func triple(_ x: Double, _ y: Double, _ z: Double) -> (Double, Double, Double)? {
            guard let a = number(0, percent: x), let b = number(1, percent: y), let c = number(2, percent: z), a.isFinite, b.isFinite, c.isFinite else { return nil }
            return (a, b, c)
        }
        switch name {
        case "rgb", "rgba": return triple(255, 255, 255).map { InkColor(red: $0 / 255, green: $1 / 255, blue: $2 / 255, alpha: alpha) }
        case "color":
            guard let (red, green, blue) = triple(1, 1, 1) else { return nil }
            return wide ? InkColor(NSColor(displayP3Red: red, green: green, blue: blue, alpha: alpha)) : InkColor(red: red, green: green, blue: blue, alpha: alpha)
        case "hsl", "hsla":
            guard let (hue, saturation, light) = triple(360, 1, 1) else { return nil }
            // Percent signs are required for the last two, so both already run from 0 to 1.
            func channel(_ n: Double) -> Double {
                let k = (n + hue / 30).truncatingRemainder(dividingBy: 12)
                return light - saturation * min(light, 1 - light) * max(-1, min(k - 3, 9 - k, 1))
            }
            return InkColor(red: channel(0), green: channel(8), blue: channel(4), alpha: alpha)
        case "oklch": return triple(1, 0.4, 360).map { InkColor(lightness: $0, chroma: $1, hue: $2 * .pi / 180, alpha: alpha) }
        case "oklab": return triple(1, 0.4, 0.4).map { InkColor(lightness: $0, chroma: hypot($1, $2), hue: atan2($2, $1), alpha: alpha) }
        case "lab", "lch":
            guard let (light, first, second) = name == "lab" ? triple(100, 125, 125) : triple(100, 150, 360) else { return nil }
            let angle = second * .pi / 180
            let (a, b) = name == "lch" ? (first * cos(angle), first * sin(angle)) : (first, second)
            guard let space = CGColorSpace(name: CGColorSpace.genericLab).flatMap(NSColorSpace.init(cgColorSpace:)) else { return nil }
            return InkColor(NSColor(colorSpace: space, components: [light, a, b, alpha], count: 4))
        default: return nil
        }
    }
    private static let names: [String: UInt32] = {
        let list = "black 000000 silver c0c0c0 gray 808080 grey 808080 white ffffff maroon 800000 red ff0000 purple 800080 fuchsia ff00ff magenta ff00ff green 008000 lime 00ff00 olive 808000 yellow ffff00 navy 000080 blue 0000ff teal 008080 aqua 00ffff cyan 00ffff orange ffa500 aliceblue f0f8ff antiquewhite faebd7 aquamarine 7fffd4 azure f0ffff beige f5f5dc bisque ffe4c4 blanchedalmond ffebcd blueviolet 8a2be2 brown a52a2a burlywood deb887 cadetblue 5f9ea0 chartreuse 7fff00 chocolate d2691e coral ff7f50 cornflowerblue 6495ed cornsilk fff8dc crimson dc143c darkblue 00008b darkcyan 008b8b darkgoldenrod b8860b darkgray a9a9a9 darkgrey a9a9a9 darkgreen 006400 darkkhaki bdb76b darkmagenta 8b008b darkolivegreen 556b2f darkorange ff8c00 darkorchid 9932cc darkred 8b0000 darksalmon e9967a darkseagreen 8fbc8f darkslateblue 483d8b darkslategray 2f4f4f darkslategrey 2f4f4f darkturquoise 00ced1 darkviolet 9400d3 deeppink ff1493 deepskyblue 00bfff dimgray 696969 dimgrey 696969 dodgerblue 1e90ff firebrick b22222 floralwhite fffaf0 forestgreen 228b22 gainsboro dcdcdc ghostwhite f8f8ff gold ffd700 goldenrod daa520 greenyellow adff2f honeydew f0fff0 hotpink ff69b4 indianred cd5c5c indigo 4b0082 ivory fffff0 khaki f0e68c lavender e6e6fa lavenderblush fff0f5 lawngreen 7cfc00 lemonchiffon fffacd lightblue add8e6 lightcoral f08080 lightcyan e0ffff lightgoldenrodyellow fafad2 lightgray d3d3d3 lightgrey d3d3d3 lightgreen 90ee90 lightpink ffb6c1 lightsalmon ffa07a lightseagreen 20b2aa lightskyblue 87cefa lightslategray 778899 lightslategrey 778899 lightsteelblue b0c4de lightyellow ffffe0 limegreen 32cd32 linen faf0e6 mediumaquamarine 66cdaa mediumblue 0000cd mediumorchid ba55d3 mediumpurple 9370db mediumseagreen 3cb371 mediumslateblue 7b68ee mediumspringgreen 00fa9a mediumturquoise 48d1cc mediumvioletred c71585 midnightblue 191970 mintcream f5fffa mistyrose ffe4e1 moccasin ffe4b5 navajowhite ffdead oldlace fdf5e6 olivedrab 6b8e23 orangered ff4500 orchid da70d6 palegoldenrod eee8aa palegreen 98fb98 paleturquoise afeeee palevioletred db7093 papayawhip ffefd5 peachpuff ffdab9 peru cd853f pink ffc0cb plum dda0dd powderblue b0e0e6 rebeccapurple 663399 rosybrown bc8f8f royalblue 4169e1 saddlebrown 8b4513 salmon fa8072 sandybrown f4a460 seagreen 2e8b57 seashell fff5ee sienna a0522d skyblue 87ceeb slateblue 6a5acd slategray 708090 slategrey 708090 snow fffafa springgreen 00ff7f steelblue 4682b4 tan d2b48c thistle d8bfd8 tomato ff6347 turquoise 40e0d0 violet ee82ee wheat f5deb3 whitesmoke f5f5f5 yellowgreen 9acd32".split(separator: " ")
        return Dictionary(uniqueKeysWithValues: stride(from: 0, to: list.count, by: 2).map { (String(list[$0]), UInt32(list[$0 + 1], radix: 16)!) })
    }()
}

// MARK: - Fonts

enum FontLibrary {
    private struct Key: Hashable { let families: [String]; let size: CGFloat; let weight: Int; let italic: Bool }
    private static var fonts: [Key: NSFont] = [:]
    /// Follow the source's font list like a browser does, down to the first installed family.
    static func font(_ families: [String], size: CGFloat, weight: Int, italic: Bool) -> NSFont {
        let key = Key(families: families, size: size, weight: weight, italic: italic)
        if let font = fonts[key] { return font }
        // Sizes can come from untrusted text, so the cache must not grow without end.
        if fonts.count > 2000 { fonts.removeAll() }
        let font = find(key)
        fonts[key] = font
        return font
    }
    private static func find(_ key: Key) -> NSFont {
        let strength = NSFont.Weight([(150, -0.8), (250, -0.6), (350, -0.4), (450, 0), (550, 0.23), (650, 0.3), (750, 0.4), (850, 0.56)].first { key.weight < Int($0.0) }?.1 ?? 0.62)
        func slanted(_ font: NSFont) -> NSFont { key.italic ? NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) : font }
        func design(_ design: NSFontDescriptor.SystemDesign) -> NSFont {
            let system = NSFont.systemFont(ofSize: key.size, weight: strength)
            return slanted(system.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: key.size) } ?? system)
        }
        var missing = false
        for family in key.families {
            switch family.lowercased() {
            case "-apple-system", "system-ui", "blinkmacsystemfont", "ui-sans-serif", "sf pro", "sf pro text", "sf pro display", ".sf ns", ".applesystemuifont", "-webkit-standard":
                return design(.default)
            case "ui-monospace", "sf mono", "sfmono-regular": return slanted(.monospacedSystemFont(ofSize: key.size, weight: strength))
            case "ui-serif": return design(.serif)
            case "ui-rounded": return design(.rounded)
            // A page that asks for its own web font and names the generic family as a last
            // resort looked modern there; the system faces come closer than Helvetica and Times.
            case "sans-serif": return missing ? design(.default) : named("Helvetica", key) ?? design(.default)
            case "serif": return missing ? design(.serif) : named("Times", key) ?? design(.serif)
            case "monospace": return missing || key.families.count == 1 ? slanted(.monospacedSystemFont(ofSize: key.size, weight: strength)) : named("Menlo", key) ?? .monospacedSystemFont(ofSize: key.size, weight: strength)
            case "cursive", "fantasy", "emoji", "math": continue
            default:
                if let font = named(family, key) { return font }
                missing = true
            }
        }
        return design(.default)
    }
    private static func named(_ family: String, _ key: Key) -> NSFont? {
        // Asking for one name is quick. Listing all families takes a quarter of a second the first time.
        guard !family.hasPrefix("."), let plain = NSFont(name: family, size: key.size) else { return nil }
        guard key.weight < 350 || key.weight >= 450 || key.italic else { return plain }
        let weight = [(150, 2), (250, 3), (350, 4), (450, 5), (550, 6), (650, 8), (750, 9), (850, 10)].first { key.weight < $0.0 }?.1 ?? 11
        let traits: NSFontTraitMask = key.italic ? .italicFontMask : []
        guard let name = plain.familyName else { return plain }
        let bold = key.weight >= 550 ? traits.union(.boldFontMask) : traits
        return NSFontManager.shared.font(withFamily: name, traits: bold, weight: weight, size: key.size)
            ?? NSFontManager.shared.font(withFamily: name, traits: traits, weight: weight, size: key.size)
            ?? NSFontManager.shared.convert(plain, toHaveTrait: bold)
    }
}

// MARK: - Building

/// Collects text with nested styles and lays it out as paragraphs. HTML and Markdown share it,
/// so lists, quotes, code and tables look the same wherever they came from.
struct RichTextBuilder {
    /// The part of a style that belongs to single characters.
    struct Inline: Hashable {
        var families: [String] = []
        var size: CGFloat = 16
        var weight = 400
        var italic = false
        var underline = false
        var strike = false
        var script = 0
        var color: InkColor?
        var background: InkColor?
        var link: URL?
    }
    struct State {
        var inline = Inline()
        var style = 0
        var hidden = false
        var space = WhiteSpace.collapse
        var align = NSTextAlignment.natural
        var rightToLeft = false
        var indent: CGFloat = 0
        var textIndent: CGFloat = 0
        var header = 0
        var blocks: [Int] = []
        var box: InkColor?
        var table = -1
        var tableDepth = 0
        var list = -1
        var flex = false
        var preformatted = false
    }
    struct Frame {
        let tag: Tag
        let before: State
        var isBlock = false
        var marginBottom: CGFloat = 0
        var cell = false
        var paragraphs = 0
        var page: InkColor?
        var start = 0
    }
    private struct List { var style: ListStyle; var next: Int; let step: Int; let depth: Int; let object: NSTextList }
    private struct Table { var row = -1; var column = 0; var spans: [Int] = []; var columns = 1 }
    private struct Block {
        enum Kind { case box, rule, cell(table: Int, row: Int, column: Int, rows: Int, columns: Int) }
        let kind: Kind
        var background: InkColor?
        var border: Border?
        var indent: CGFloat = 0
    }
    private struct Paragraph {
        var start: Int
        var end: Int
        let blocks: [Int]
        let indent: CGFloat
        let firstIndent: CGFloat
        let align: NSTextAlignment
        let rightToLeft: Bool
        let header: Int
        let list: Int
        let tab: CGFloat
        var gap: CGFloat = 0
        var blank = false
    }

    private(set) var state = State()
    private(set) var stack: [Frame] = []
    private var units: [UInt16] = []
    private var runs: [(start: Int, style: Int)] = []
    private var styles: [Inline]
    private var styleIDs: [Inline: Int]
    private var bareIDs: [Int: Int] = [:]
    private struct MarkerKey: Hashable { let text: String; let style: Int }
    private var markerWidths: [MarkerKey: CGFloat] = [:]
    private var cells = 0
    private var paragraphs: [Paragraph] = []
    private var open = false
    private var pendingSpace = -1
    private var gap: CGFloat = 0
    private var firstLine: CGFloat = 0
    private var marker: (text: String, style: Int)?
    private var blanks = 0
    private var skipNewline = false
    private var blocks: [Block] = []
    private var lists: [List] = []
    private var tables: [Table] = []
    private var pages: [InkColor: Int] = [:]
    private var attachments: [(Int, NSTextAttachment)] = []

    init(size: CGFloat = 16) {
        state.inline.size = size
        styles = [state.inline]; styleIDs = [state.inline: 0]
    }

    // MARK: Text

    /// The start of a word, a line or a gap: everything before a character that will be shown.
    private mutating func begin() {
        if !open { startParagraph() }
        if pendingSpace >= 0 { put(32, pendingSpace); pendingSpace = -1 }
    }
    private mutating func put(_ unit: UInt16, _ style: Int) {
        if runs.last?.style != style { runs.append((units.count, style)) }
        units.append(unit)
    }
    /// One character of source text, with white space treated the way the source asked for.
    @inline(__always) mutating func character(_ unit: UInt16) {
        switch unit {
        case 32, 9, 12:
            if state.space == .exact { begin(); put(unit == 12 ? 32 : unit, state.style) } else if open, pendingSpace < 0 { pendingSpace = state.style }
        case 10, 0x2028, 0x2029:
            if skipNewline { skipNewline = false; return }
            if state.space == .collapse { if open, pendingSpace < 0 { pendingSpace = state.style } } else { lineBreak() }
        case 13, 0, 0xAD, 0xFEFF, 0x200B: break // Invisible characters would only disturb word marks.
        case 1..<32, 127: break
        default:
            begin()
            put(unit, state.style)
        }
        skipNewline = false
    }
    mutating func text(_ string: String) { guard !state.hidden else { return }; for unit in string.utf16 { character(unit) } }
    mutating func softSpace() { if open, pendingSpace < 0 { pendingSpace = state.style } }
    mutating func lineBreak() {
        guard !state.hidden else { return }
        if open { endLine(); return }
        guard marker == nil else { return }
        // Pages use rows of empty lines as spacing. In code they are part of the text.
        guard state.preformatted || state.space == .exact || blanks < 2 else { return }
        blanks += 1
        startParagraph(blank: true); endLine(blank: true)
    }
    mutating func image(_ image: NSImage, size: NSSize) {
        guard !state.hidden else { return }
        begin()
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = NSRect(origin: .zero, size: size)
        attachments.append((units.count, attachment))
        put(0xFFFC, state.style)
    }

    // MARK: Paragraphs

    private mutating func startParagraph(blank: Bool = false) {
        if !paragraphs.isEmpty { paragraphs[paragraphs.count - 1].gap = gap }
        gap = 0; open = true
        if !blank { blanks = 0 }
        let em = state.inline.size
        var first = max(0, state.indent + (firstLine != 0 ? firstLine : 0)), indent = state.indent, tab: CGFloat = 0
        firstLine = 0
        if let marker, !blank {
            // Markers end shortly before the text, so 9. and 10. line up like in a browser.
            let hang = max(1.1 * em, width(marker) + 0.45 * em)
            first = max(0, indent - hang); indent = max(indent, first + hang); tab = indent
        }
        paragraphs.append(Paragraph(start: units.count, end: units.count, blocks: state.blocks, indent: indent, firstIndent: first, align: state.align, rightToLeft: state.rightToLeft,
                                    header: state.header, list: state.list, tab: tab, blank: blank))
        for index in stack.indices.reversed() where stack[index].cell { stack[index].paragraphs += 1 }
        if let marker, !blank {
            for unit in marker.text.utf16 { put(unit, marker.style) }
            put(9, marker.style)
            self.marker = nil
        }
    }
    private mutating func width(_ marker: (text: String, style: Int)) -> CGFloat {
        let key = MarkerKey(text: marker.text, style: marker.style)
        if let known = markerWidths[key] { return known }
        let inline = styles[marker.style]
        let font = FontLibrary.font(inline.families, size: max(1, inline.size), weight: inline.weight, italic: inline.italic)
        let width = (marker.text as NSString).size(withAttributes: [.font: font]).width
        markerWidths[key] = width
        return width
    }
    private mutating func endLine(blank: Bool = false) {
        pendingSpace = -1
        guard open else { return }
        put(10, bare(state.style))
        paragraphs[paragraphs.count - 1].end = units.count
        open = false
    }
    /// Line ends and list markers carry the type, not underlines, links or tints.
    private mutating func bare(_ style: Int) -> Int {
        if let known = bareIDs[style] { return known }
        var inline = styles[style]
        inline.background = nil; inline.underline = false; inline.strike = false; inline.link = nil; inline.script = 0
        let id = intern(inline)
        bareIDs[style] = id
        return id
    }
    private mutating func intern(_ inline: Inline) -> Int {
        if let id = styleIDs[inline] { return id }
        styles.append(inline); styleIDs[inline] = styles.count - 1
        return styles.count - 1
    }

    // MARK: Elements

    struct Attributes {
        var style: Declarations?
        var link: URL?
        var start: Int?
        var step = 1
        var value: Int?
        var rows = 1
        var columns = 1
        var level = 0
    }

    mutating func start(_ tag: Tag, _ attributes: Attributes = Attributes()) {
        closeImplied(by: tag)
        guard stack.count < 256 else { return }
        var frame = Frame(tag: tag, before: state)
        let parent = state
        var rules = defaults(tag, parent: parent, link: attributes.link)
        if let style = attributes.style { rules.apply(style) }

        // Characters
        var inline = parent.inline
        if let size = rules.size { inline.size = min(400, size.points(em: parent.inline.size)) }
        let em = inline.size
        inline.families = rules.families ?? inline.families
        switch rules.weight {
        case .absolute(let value): inline.weight = value
        case .bolder: inline.weight = inline.weight < 600 ? 700 : 900
        case .lighter: inline.weight = inline.weight < 600 ? 300 : 400
        case nil: break
        }
        inline.italic = rules.italic ?? inline.italic
        inline.underline = inline.underline || rules.underline == true
        inline.strike = inline.strike || rules.strike == true
        inline.script = rules.script ?? inline.script
        inline.color = rules.color ?? inline.color
        inline.link = attributes.link ?? inline.link
        if rules.display == .hidden || em < 1 { state.hidden = true }

        // White space, direction
        state.space = rules.space ?? state.space
        state.align = rules.align ?? state.align
        state.rightToLeft = rules.rightToLeft ?? state.rightToLeft
        state.flex = rules.display == .flex
        if tag == .pre { state.preformatted = true }
        if let indent = rules.textIndent { state.textIndent = indent.points(em: em) }

        let isTablePart = parent.table >= 0 && [.tr, .td, .th, .thead, .tbody, .tfoot, .caption].contains(tag)
        frame.isBlock = isTablePart || rules.display == .block || rules.display == .flex
        let background = rules.background.flatMap { $0.alpha > 0.02 ? $0 : nil }
        // Browsers repeat the page's own colour on every outermost element they copy.
        let outermost = !stack.contains { $0.tag != .html && $0.tag != .body } && ![.pre, .code, .mark].contains(tag)
        if outermost, let background { frame.page = background; frame.start = units.count }

        if frame.isBlock, !state.hidden {
            endLine()
            gap = max(gap, clamp(rules.marginTop, em))
            frame.marginBottom = clamp(rules.marginBottom, em)
            inline.background = nil
            let border = rules.borderLeft.flatMap { $0.width >= 2 ? $0 : nil }
            let bar = tag != .table && !isTablePart ? border : nil
            var tint: InkColor?
            if tag == .pre { tint = rules.background == nil ? (parent.box == nil ? InkColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 0.14) : nil) : background }
            else if tag != .html, tag != .body, !isTablePart, tag != .table { tint = background }
            if tint == parent.box { tint = nil }
            let left = max(0, rules.marginLeft?.points(em: em) ?? 0)
            if [.ul, .ol, .menu].contains(tag) {
                let padding = rules.paddingLeft?.points(em: em) ?? 40
                state.indent += left + (rules.listStyle == ListStyle.none && padding == 0 ? 0 : 1.75 * em)
                startList(tag, rules, attributes)
            } else if bar != nil || tint != nil, parent.blocks.count < 8 {
                state.indent += left
                blocks.append(Block(kind: .box, background: tint, border: bar, indent: state.indent))
                state.blocks.append(blocks.count - 1)
                state.box = tint ?? state.box
                state.indent = 0
            } else { state.indent += left + max(0, tag == .table || isTablePart ? 0 : rules.paddingLeft?.points(em: em) ?? 0) }
            firstLine = state.textIndent
            if let level = [Tag.h1: 1, .h2: 2, .h3: 3, .h4: 4, .h5: 5, .h6: 6][tag] { state.header = level }
            if tag == .pre { skipNewline = true }
            startTablePart(tag, attributes, background: background, frame: &frame)
        } else if let background {
            inline.background = background == state.box ? nil : background
        } else if [.code, .kbd, .samp, .tt].contains(tag), rules.background == nil, !parent.preformatted, parent.space != .exact {
            inline.background = InkColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 0.16)
        }
        if parent.flex { softSpace() }
        if inline != parent.inline { state.inline = inline; state.style = intern(inline) }
        if tag == .li, !state.hidden { startItem(rules, attributes) }
        stack.append(frame)
        if tag == .q { text("“") }
    }

    private mutating func startList(_ tag: Tag, _ rules: Declarations, _ attributes: Attributes) {
        let depth = (state.list >= 0 ? lists[state.list].depth + 1 : 0) + attributes.level
        // Slack writes nested lists side by side and only notes their level.
        state.indent += CGFloat(attributes.level) * 1.75 * state.inline.size
        let style = rules.listStyle ?? (tag == .ol ? .decimal : depth == 0 ? .disc : depth == 1 ? .circle : .square)
        let object = NSTextList(markerFormat: style.format, options: 0)
        object.startingItemNumber = attributes.start ?? 1
        lists.append(List(style: style, next: attributes.start ?? 1, step: attributes.step, depth: depth, object: object))
        state.list = lists.count - 1
    }
    private mutating func startItem(_ rules: Declarations, _ attributes: Attributes) {
        var number = attributes.value ?? 1
        if state.list >= 0 {
            number = attributes.value ?? lists[state.list].next
            lists[state.list].next = number &+ lists[state.list].step
        }
        guard rules.display != .inline else { softSpace(); return }
        let style = rules.listStyle ?? (state.list >= 0 ? lists[state.list].style : .disc)
        marker = style.marker(number).map { ($0, bare(state.style)) }
    }
    private mutating func startTablePart(_ tag: Tag, _ attributes: Attributes, background: InkColor?, frame: inout Frame) {
        switch tag {
        case .table:
            guard state.tableDepth < 4 else { state.table = -1; return }
            tables.append(Table()); state.table = tables.count - 1; state.tableDepth += 1
            // A table does not sit inside the list item's hanging indent.
            state.textIndent = 0; marker = nil
        case .tr where state.table >= 0:
            tables[state.table].row += 1; tables[state.table].column = 0
            tables[state.table].spans = tables[state.table].spans.map { max(0, $0 - 1) }
        case .td where state.table >= 0, .th where state.table >= 0:
            let id = state.table
            var table = tables[id]
            table.row = max(0, table.row)
            while table.column < table.spans.count, table.spans[table.column] > 0 { table.column += 1 }
            // A page can claim any number of columns; a panel cannot show more than a few dozen.
            let column = min(63, table.column), width = max(1, min(attributes.columns, 64 - column)), rows = max(1, min(attributes.rows, 1000))
            if table.spans.count < column + width { table.spans += Array(repeating: 0, count: column + width - table.spans.count) }
            for index in column..<(column + width) { table.spans[index] = rows }
            table.column = column + width; table.columns = max(table.columns, column + width)
            tables[id] = table
            // Laying out a grid gets slow with thousands of cells; the rest of such a table reads as lines.
            cells += 1
            state.indent = 0; state.list = -1; state.table = -1
            // The space above a table belongs to what came before it, not between its cells.
            if table.row > 0 || column > 0 { gap = 0 }
            guard cells <= 4000 else { return }
            blocks.append(Block(kind: .cell(table: id, row: table.row, column: column, rows: rows, columns: width), background: background))
            state.blocks.append(blocks.count - 1)
            frame.cell = true
        default: break
        }
    }

    mutating func end(_ tag: Tag) {
        let part = [Tag.table, .thead, .tbody, .tfoot, .tr, .td, .th].contains(tag)
        for index in stack.indices.reversed() {
            if stack[index].tag == tag { while stack.count > index { pop() }; return }
            // A stray end tag inside a cell must not close what surrounds the table.
            if stack[index].cell, !part { return }
        }
    }
    private mutating func pop() {
        if stack.last?.tag == .q { text("”") }
        guard let frame = stack.popLast() else { return }
        if let page = frame.page { pages[page, default: 0] += units.count - frame.start }
        if frame.isBlock, !state.hidden {
            endLine()
            if frame.cell {
                if frame.paragraphs == 0 { marker = nil; startParagraph(blank: true); endLine(blank: true) }
                gap = 0; marker = nil
            } else { gap = max(gap, frame.marginBottom) }
            if frame.tag == .li { marker = nil }
        }
        state = frame.before
        if state.flex { softSpace() }
    }
    mutating func rule() {
        guard !state.hidden else { return }
        endLine()
        blocks.append(Block(kind: .rule))
        gap = max(gap, 0.5 * state.inline.size)
        state.blocks.append(blocks.count - 1)
        startParagraph(blank: true); endLine(blank: true)
        state.blocks.removeLast()
        gap = 0.8 * state.inline.size
    }

    /// HTML lets authors leave out end tags.
    private mutating func closeImplied(by tag: Tag) {
        func close(_ targets: Set<Tag>, within: Set<Tag>) {
            for index in stack.indices.reversed() {
                if targets.contains(stack[index].tag) { while stack.count > index { pop() }; return }
                if within.contains(stack[index].tag) { return }
            }
        }
        switch tag {
        case .li: close([.li], within: [.ul, .ol, .menu, .td, .th])
        case .dt, .dd: close([.dt, .dd], within: [.dl, .td, .th])
        case .td, .th: close([.td, .th], within: [.table])
        case .tr: close([.tr], within: [.table])
        case .thead, .tbody, .tfoot: close([.thead, .tbody, .tfoot], within: [.table])
        case .a: close([.a], within: [.td, .th, .table])
        default: break
        }
        if [.p, .div, .ul, .ol, .menu, .dl, .blockquote, .pre, .table, .h1, .h2, .h3, .h4, .h5, .h6, .address, .article, .section, .main, .header, .footer, .nav, .aside, .figure, .hr, .form, .fieldset].contains(tag) {
            close([.p], within: [.td, .th, .li, .div, .blockquote, .table, .section, .article, .dd])
        }
    }
    private func clamp(_ length: Length?, _ em: CGFloat) -> CGFloat { max(0, min(3 * em, length?.points(em: em) ?? 0)) }

    /// What the elements mean before any style is applied.
    private func defaults(_ tag: Tag, parent: State, link: URL?) -> Declarations {
        var rules = Declarations()
        func block(_ margin: CGFloat = 0) {
            rules.display = .block
            rules.marginTop = Length(value: margin, unit: .em); rules.marginBottom = rules.marginTop
        }
        func heading(_ size: CGFloat, _ margin: CGFloat) { block(margin); rules.size = Length(value: size, unit: .em); rules.weight = .absolute(700) }
        func mono() {
            rules.families = ["monospace"]
            if parent.inline.families != ["monospace"], !parent.preformatted { rules.size = Length(value: 0.9, unit: .em) }
        }
        switch tag {
        case .h1: heading(2, 0.67)
        case .h2: heading(1.5, 0.83)
        case .h3: heading(1.17, 1)
        case .h4: heading(1, 1.33)
        case .h5: heading(0.83, 1.67)
        case .h6: heading(0.67, 2.33)
        case .p, .dl: block(1)
        case .figure: block(1)
        case .ul, .ol, .menu: block(parent.list >= 0 ? 0 : 1)
        case .blockquote:
            block(1)
            rules.borderLeft = Border(width: 3)
        case .dd: block(); rules.marginLeft = Length(value: 40)
        case .pre: block(1); mono(); rules.space = .exact
        case .center: block(); rules.align = .center
        case .caption, .figcaption: block(0.5); if tag == .caption { rules.align = .center }
        case .th: block(); rules.weight = .absolute(700); rules.align = .center
        case .td, .table: block(); if tag == .table { rules.align = .natural }
        case .html, .body, .div, .li, .dt, .tr, .thead, .tbody, .tfoot, .address, .article, .section, .main, .header, .footer, .nav, .aside, .details, .summary, .fieldset, .form, .legend, .hgroup:
            block()
            if tag == .address { rules.italic = true }
        case .b, .strong: rules.weight = .bolder
        case .i, .em, .cite, .dfn, .var: rules.italic = true
        case .u, .ins: rules.underline = true
        case .s, .strike, .del: rules.strike = true
        case .code, .kbd, .samp, .tt: mono()
        case .mark: rules.background = InkColor(hex: 0xFFF06A)
        case .small, .big: rules.size = Length(value: tag == .small ? 0.83 : 1.2, unit: .em)
        case .sub, .sup: rules.script = tag == .sup ? 1 : -1; rules.size = Length(value: 0.75, unit: .em)
        case .a: rules.underline = link != nil
        default: break
        }
        return rules
    }

    // MARK: Result

    mutating func finish() -> NSAttributedString {
        while !stack.isEmpty { pop() }
        endLine()
        // Line ends close paragraphs; the last one would only add an empty line below the text.
        while let last = paragraphs.last, last.blank, !isCell(last) { units.removeSubrange(last.start...); paragraphs.removeLast() }
        let leading = paragraphs.prefix { $0.blank && $0.blocks.isEmpty }.count
        if leading > 0 { drop(leading) }
        if let last = paragraphs.last, !last.blank, units.last == 10 { units.removeLast(); paragraphs[paragraphs.count - 1].end -= 1 }
        guard !units.isEmpty else { return NSAttributedString() }

        let page = pages.max { $0.value < $1.value }?.key
        func shown(_ color: InkColor?) -> InkColor? { color.flatMap { $0 == page || $0.isPaper ? nil : $0 } }

        let result = NSMutableAttributedString(string: NSString(characters: units, length: units.count) as String)
        result.beginEditing()
        var attributes: [Int: [NSAttributedString.Key: Any]] = [:]
        for (index, run) in runs.enumerated() where run.start < units.count {
            let end = index + 1 < runs.count ? min(units.count, runs[index + 1].start) : units.count
            let values: [NSAttributedString.Key: Any]
            if let known = attributes[run.style] { values = known } else {
                var inline = styles[run.style]
                inline.background = shown(inline.background)
                values = Self.attributes(inline); attributes[run.style] = values
            }
            result.setAttributes(values, range: NSRange(location: run.start, length: end - run.start))
        }
        for (location, attachment) in attachments where location < units.count { result.addAttribute(.attachment, value: attachment, range: NSRange(location: location, length: 1)) }

        // Boxes in the page's own colour were the page, not a part of the text.
        let gone = Set(blocks.indices.filter { index in
            if case .box = blocks[index].kind { return shown(blocks[index].background) == nil && blocks[index].border == nil }
            return false
        })
        let textTables = tables.map { table -> NSTextTable in
            let result = NSTextTable()
            result.numberOfColumns = table.columns; result.collapsesBorders = true
            result.layoutAlgorithm = .automaticLayoutAlgorithm
            return result
        }
        let textBlocks = blocks.map { block -> NSTextBlock in
            let result: NSTextBlock
            switch block.kind {
            case .cell(let table, let row, let column, let rows, let columns):
                result = NSTextTableBlock(table: textTables[table], startingRow: row, rowSpan: rows, startingColumn: column, columnSpan: columns)
                result.setWidth(6, type: .absoluteValueType, for: .padding)
                result.setWidth(1, type: .absoluteValueType, for: .border)
                result.setBorderColor(.separatorColor)
            case .rule:
                result = NSTextBlock()
                result.setContentWidth(100, type: .percentageValueType)
                result.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                result.setBorderColor(.separatorColor)
            case .box:
                result = NSTextBlock()
                result.setContentWidth(100, type: .percentageValueType)
                if let border = block.border {
                    result.setWidth(border.width, type: .absoluteValueType, for: .border, edge: .minX)
                    result.setBorderColor(border.color?.nsColor ?? .separatorColor, for: .minX)
                }
                result.setWidth(12, type: .absoluteValueType, for: .padding, edge: .minX)
                if shown(block.background) != nil { result.setWidth(10, type: .absoluteValueType, for: .padding); result.setWidth(14, type: .absoluteValueType, for: .padding, edge: .minX) }
                result.setWidth(block.indent, type: .absoluteValueType, for: .margin, edge: .minX)
            }
            result.backgroundColor = shown(block.background)?.nsColor
            return result
        }
        let kept = paragraphs.map { gone.isEmpty ? $0.blocks : $0.blocks.filter { !gone.contains($0) } }
        var known: [ParagraphKey: NSParagraphStyle] = [:]
        var before: CGFloat = 0
        for (index, paragraph) in paragraphs.enumerated() where paragraph.start < units.count {
            var gap = paragraph.gap, above = before
            before = 0
            if index + 1 < paragraphs.count, gap > 0 {
                // Space after a quote or code box belongs outside of it. Tables ignore
                // their own margins, so there the next paragraph keeps the distance.
                let shared = zip(kept[index], kept[index + 1]).prefix { $0 == $1 }.count
                if shared < kept[index].count {
                    if case .cell = blocks[kept[index][shared]].kind { before = gap }
                    else { textBlocks[kept[index][shared]].setWidth(gap, type: .absoluteValueType, for: .margin, edge: .maxY) }
                    gap = 0
                }
            }
            if above > 0, let outer = kept[index].first, case .box = blocks[outer].kind {
                textBlocks[outer].setWidth(above, type: .absoluteValueType, for: .margin, edge: .minY); above = 0
            }
            let shift = paragraph.blocks.reduce(0) { gone.contains($1) ? $0 + blocks[$1].indent : $0 }
            let key = ParagraphKey(indent: paragraph.indent + shift, first: paragraph.firstIndent + shift, gap: gap, above: above, tab: paragraph.tab == 0 ? 0 : paragraph.tab + shift,
                                   align: paragraph.align.rawValue, rightToLeft: paragraph.rightToLeft, header: paragraph.header, list: paragraph.list, blocks: kept[index])
            let style = known[key] ?? {
                let style = NSMutableParagraphStyle()
                style.firstLineHeadIndent = key.first; style.headIndent = key.indent
                style.paragraphSpacing = key.gap; style.paragraphSpacingBefore = key.above; style.alignment = paragraph.align
                if key.rightToLeft { style.baseWritingDirection = .rightToLeft }
                if key.tab > 0 { style.tabStops = [NSTextTab(textAlignment: .left, location: key.tab)] }
                style.defaultTabInterval = 32
                style.headerLevel = key.header
                if key.list >= 0 { style.textLists = [lists[key.list].object] }
                style.textBlocks = key.blocks.map { textBlocks[$0] }
                return style
            }()
            known[key] = style
            let end = min(units.count, paragraph.end)
            if end > paragraph.start { result.addAttribute(.paragraphStyle, value: style, range: NSRange(location: paragraph.start, length: end - paragraph.start)) }
        }
        result.endEditing()
        return result
    }
    private struct ParagraphKey: Hashable {
        let indent, first, gap, above, tab: CGFloat
        let align: Int
        let rightToLeft: Bool
        let header, list: Int
        let blocks: [Int]
    }
    private func isCell(_ paragraph: Paragraph) -> Bool {
        paragraph.blocks.contains { if case .cell = blocks[$0].kind { true } else { false } }
    }
    /// Empty lines above the text would only push it down.
    private mutating func drop(_ count: Int) {
        let length = paragraphs[count - 1].end
        units.removeSubrange(0..<length); paragraphs.removeFirst(count)
        for index in paragraphs.indices { paragraphs[index].start -= length; paragraphs[index].end -= length }
        attachments = attachments.map { ($0.0 - length, $0.1) }
        let first = (runs.lastIndex { $0.start <= length } ?? 0)
        runs = runs[first...].map { (max(0, $0.start - length), $0.style) }
    }
    private static func attributes(_ inline: Inline) -> [NSAttributedString.Key: Any] {
        let font = FontLibrary.font(inline.families, size: max(1, inline.size), weight: inline.weight, italic: inline.italic)
        var values: [NSAttributedString.Key: Any] = [.font: font]
        // Some families have no italic face; slant the upright one like browsers do.
        if inline.italic, !font.fontDescriptor.symbolicTraits.contains(.italic) { values[.obliqueness] = 0.2 }
        if let color = inline.color { values[.foregroundColor] = color.nsColor }
        if let color = inline.background { values[.backgroundColor] = color.nsColor }
        if inline.underline { values[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if inline.strike { values[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if inline.script != 0 { values[.superscript] = inline.script }
        if let link = inline.link { values[.link] = link }
        return values
    }
}

// MARK: - Reading HTML

/// A forgiving, linear scan over the markup. Each byte is looked at once or twice, whatever the input.
private struct HTMLReader {
    private let bytes: [UInt8]
    private let images: [String: Data]
    private var position = 0
    private var styles: [String: Declarations] = [:]
    private var pictureBudget = HTMLText.pictureBytes
    private static let rawText: Set<String> = ["script", "style", "title", "textarea", "xmp", "iframe", "noembed", "noframes", "noscript", "plaintext"]
    private static let dropped: Set<String> = ["svg", "math", "object", "applet", "audio", "video", "canvas", "select", "button", "template", "datalist", "map", "rt", "rp"]
    private static let kept: Set<String> = ["style", "href", "src", "alt", "width", "height", "start", "value", "type", "reversed", "colspan", "rowspan", "align", "dir", "color", "face", "size", "bgcolor", "hidden", "class", "checked", "data-indent"]

    init(html: String, images: [String: Data]) { bytes = Array(html.utf8); self.images = images }

    private struct Element { var name = ""; var closing = false; var empty = false; var attributes: [(name: String, value: Range<Int>)] = [] }

    mutating func read(into builder: inout RichTextBuilder) {
        while position < bytes.count {
            let start = position
            while position < bytes.count, bytes[position] != UInt8(ascii: "<") { position += 1 }
            if start < position { text(start..<position, into: &builder) }
            guard position < bytes.count else { return }
            let mark = position
            guard let element = element() else {
                if position == mark { builder.text("<"); position += 1 }
                continue
            }
            if !element.closing, !element.empty || Self.rawText.contains(element.name) {
                if Self.rawText.contains(element.name) { skipRawText(element.name); continue }
                if Self.dropped.contains(element.name) { skipElement(element.name); continue }
            }
            guard let tag = Tag.named[element.name] else { continue }
            if element.closing { builder.end(tag); continue }
            handle(tag, element, into: &builder)
        }
    }

    private mutating func handle(_ tag: Tag, _ element: Element, into builder: inout RichTextBuilder) {
        func value(_ name: String) -> String? { element.attributes.first { $0.name == name }.map { decoded($0.value) } }
        func number(_ name: String) -> Int? { value(name).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }.map { max(-1_000_000, min(1_000_000, $0)) } }
        switch tag {
        case .br: if value("class") != "Apple-interchange-newline" { builder.lineBreak() }; return
        case .hr: builder.rule(); return
        case .wbr: return
        case .input:
            if value("type")?.lowercased() == "checkbox" { builder.text(value("checked") != nil ? "☑ " : "☐ ") }
            return
        case .img: picture(element, into: &builder); return
        default: break
        }
        var attributes = RichTextBuilder.Attributes()
        guard !element.attributes.isEmpty else { builder.start(tag, attributes); return }
        var rules = Declarations()
        if let align = value("align") { rules = Declarations(css: "text-align:\(align)") }
        if value("dir")?.lowercased() == "rtl" { rules.rightToLeft = true }
        if let color = value("bgcolor").flatMap({ CSS.color($0.lowercased()) }) { rules.background = color }
        if tag == .font {
            rules.color = value("color").flatMap { CSS.color($0.lowercased()) }
            rules.families = value("face").flatMap(CSS.families)
            if let size = number("size"), (1...7).contains(size) { rules.size = Length(value: [10, 13, 16, 18, 24, 32, 48][size - 1]) }
        }
        if value("hidden") != nil { rules.display = .hidden }
        if let css = value("style") {
            let parsed = styles[css] ?? Declarations(css: css)
            if styles.count < 5000 { styles[css] = parsed }
            rules.apply(parsed)
        }
        switch tag {
        case .a: attributes.link = value("href").flatMap(HTMLText.safeLink)
        case .ol, .ul, .menu:
            attributes.start = number("start"); attributes.step = value("reversed") != nil ? -1 : 1
            attributes.level = max(0, min(8, number("data-indent") ?? 0))
            if rules.listStyle == nil, let type = value("type") { rules.listStyle = ["a": .lowerAlpha, "A": .upperAlpha, "i": .lowerRoman, "I": .upperRoman, "1": .decimal][type] ?? CSS.listStyle(type) }
        case .li: attributes.value = number("value")
        case .td, .th: attributes.columns = number("colspan") ?? 1; attributes.rows = number("rowspan") ?? 1
        default: break
        }
        attributes.style = rules
        let spaced = tag == .span && value("class") == "Apple-converted-space"
        builder.start(tag, attributes)
        // WebKit protects ordinary spaces as fixed ones; turned back, lines can wrap there again.
        guard spaced else { return }
        for space in [[0xC2, 0xA0], Array("&nbsp;".utf8)] where bytes[position...].starts(with: space) { position += space.count; builder.softSpace(); return }
    }

    private mutating func picture(_ element: Element, into builder: inout RichTextBuilder) {
        func value(_ name: String) -> String? { element.attributes.first { $0.name == name }.map { decoded($0.value) } }
        guard !builder.state.hidden else { return }
        let rules = value("style").map { Declarations(css: $0) }
        if rules?.display == .hidden { return }
        func length(_ name: String) -> CGFloat? { value(name).flatMap { Double($0.replacingOccurrences(of: "px", with: "")) }.flatMap { $0 > 0 && $0 < 20_000 ? $0 : nil } }
        let source = value("src") ?? ""
        var data = images[source]
        if data == nil, source.prefix(11).lowercased() == "data:image/", let comma = source.firstIndex(of: ","), source[..<comma].lowercased().hasSuffix(";base64"), source.utf8.count < 32_000_000 {
            data = Data(base64Encoded: String(source[source.index(after: comma)...]), options: .ignoreUnknownCharacters)
        }
        let width = length("width"), height = length("height")
        if let width, let height, width <= 2, height <= 2 { return }
        if let data, let image = HTMLText.image(data, budget: &pictureBudget) {
            image.accessibilityDescription = value("alt")
            var size = image.size
            if let width { size = NSSize(width: width, height: height ?? width * size.height / max(1, size.width)) }
            else if let height { size = NSSize(width: height * size.width / max(1, size.height), height: height) }
            if size.width > 2 || size.height > 2 { builder.image(image, size: size) }
        } else if let alt = value("alt")?.trimmingCharacters(in: .whitespacesAndNewlines), !alt.isEmpty { builder.text(String(alt.prefix(2000))) }
    }

    // MARK: Scanning

    private func isSpace(_ byte: UInt8) -> Bool { byte == 32 || (9...13).contains(byte) }
    private func isLetter(_ byte: UInt8) -> Bool { (65...90).contains(byte) || (97...122).contains(byte) }
    private func lowercased(_ range: Range<Int>) -> String { String(decoding: bytes[range].lazy.map { (65...90).contains($0) ? $0 + 32 : $0 }, as: UTF8.self) }

    /// Reads one tag. Leaves the position alone when `<` was only a character.
    private mutating func element() -> Element? {
        var index = position + 1
        guard index < bytes.count else { return nil }
        if bytes[index] == UInt8(ascii: "!") || bytes[index] == UInt8(ascii: "?") {
            if index + 2 < bytes.count, bytes[index + 1] == UInt8(ascii: "-"), bytes[index + 2] == UInt8(ascii: "-") {
                index += 1
                while index < bytes.count, !(bytes[index] == UInt8(ascii: ">") && bytes[index - 1] == UInt8(ascii: "-") && bytes[index - 2] == UInt8(ascii: "-")) { index += 1 }
            } else { while index < bytes.count, bytes[index] != UInt8(ascii: ">") { index += 1 } }
            position = min(bytes.count, index + 1)
            return nil
        }
        var element = Element()
        if bytes[index] == UInt8(ascii: "/") { element.closing = true; index += 1 }
        guard index < bytes.count, isLetter(bytes[index]) else { return nil }
        let start = index
        while index < bytes.count, !isSpace(bytes[index]), bytes[index] != UInt8(ascii: ">"), bytes[index] != UInt8(ascii: "/") { index += 1 }
        element.name = lowercased(start..<index)
        while index < bytes.count, bytes[index] != UInt8(ascii: ">") {
            if isSpace(bytes[index]) || bytes[index] == UInt8(ascii: "/") { element.empty = bytes[index] == UInt8(ascii: "/"); index += 1; continue }
            element.empty = false
            let nameStart = index
            while index < bytes.count, !isSpace(bytes[index]), ![UInt8(ascii: "="), UInt8(ascii: ">"), UInt8(ascii: "/")].contains(bytes[index]) || index == nameStart { index += 1 }
            let name = nameStart..<index
            while index < bytes.count, isSpace(bytes[index]) { index += 1 }
            var value = index..<index
            if index < bytes.count, bytes[index] == UInt8(ascii: "=") {
                index += 1
                while index < bytes.count, isSpace(bytes[index]) { index += 1 }
                if index < bytes.count, bytes[index] == UInt8(ascii: "\"") || bytes[index] == UInt8(ascii: "'") {
                    let quote = bytes[index]
                    index += 1
                    let valueStart = index
                    while index < bytes.count, bytes[index] != quote { index += 1 }
                    value = valueStart..<index
                    index = min(bytes.count, index + 1)
                } else {
                    let valueStart = index
                    while index < bytes.count, !isSpace(bytes[index]), bytes[index] != UInt8(ascii: ">") { index += 1 }
                    value = valueStart..<index
                }
            }
            if !element.closing, name.count <= 16, element.attributes.count < 32 {
                let name = lowercased(name)
                if Self.kept.contains(name) { element.attributes.append((name, value)) }
            }
        }
        position = min(bytes.count, index + 1)
        return element
    }
    private mutating func skipRawText(_ name: String) {
        let wanted = Array(name.utf8)
        while position < bytes.count {
            if bytes[position] == UInt8(ascii: "<"), position + 1 + wanted.count < bytes.count, bytes[position + 1] == UInt8(ascii: "/"),
               wanted.indices.allSatisfy({ bytes[position + 2 + $0] | 0x20 == wanted[$0] }) {
                while position < bytes.count, bytes[position] != UInt8(ascii: ">") { position += 1 }
                position = min(bytes.count, position + 1)
                return
            }
            position += 1
        }
    }
    private mutating func skipElement(_ name: String) {
        var depth = 1
        while position < bytes.count, depth > 0 {
            guard bytes[position] == UInt8(ascii: "<") else { position += 1; continue }
            let mark = position
            guard let element = element() else { if position == mark { position += 1 }; continue }
            if element.name == name { if element.closing { depth -= 1 } else if !element.empty { depth += 1 } }
            else if !element.closing, Self.rawText.contains(element.name) { skipRawText(element.name) }
        }
    }
    private func text(_ range: Range<Int>, into builder: inout RichTextBuilder) {
        guard !builder.state.hidden else { return }
        var index = range.lowerBound
        while index < range.upperBound {
            let byte = bytes[index]
            if byte == UInt8(ascii: "&"), let (scalars, length) = entity(index, range.upperBound) {
                // An encoded space is content, not layout.
                for unit in scalars.utf16 { builder.character(unit) }
                index += length
            } else if byte < 0x80 { builder.character(UInt16(byte)); index += 1 } else {
                let length = byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : 2
                let end = min(range.upperBound, index + length)
                var scalar = UInt32(byte) & (length == 4 ? 0x07 : length == 3 ? 0x0F : 0x1F)
                for next in (index + 1)..<max(index + 1, end) { scalar = scalar << 6 | UInt32(bytes[next] & 0x3F) }
                if scalar < 0x10000 { builder.character(UInt16(scalar)) } else {
                    builder.character(UInt16(0xD800 + ((scalar - 0x10000) >> 10 & 0x3FF))); builder.character(UInt16(0xDC00 + ((scalar - 0x10000) & 0x3FF)))
                }
                index = end
            }
        }
    }
    private func decoded(_ range: Range<Int>) -> String {
        guard bytes[range].contains(UInt8(ascii: "&")) else { return String(decoding: bytes[range], as: UTF8.self) }
        var output: [UInt8] = []
        output.reserveCapacity(range.count)
        var index = range.lowerBound
        while index < range.upperBound {
            if bytes[index] == UInt8(ascii: "&"), let (scalars, length) = entity(index, range.upperBound) { output += Array(scalars.utf8); index += length }
            else { output.append(bytes[index]); index += 1 }
        }
        return String(decoding: output, as: UTF8.self)
    }
    private func entity(_ start: Int, _ limit: Int) -> (String, Int)? {
        var index = start + 1
        let end = min(limit, start + 34)
        if index < end, bytes[index] == UInt8(ascii: "#") {
            index += 1
            let hex = index < end && bytes[index] | 0x20 == UInt8(ascii: "x")
            if hex { index += 1 }
            let digits = index
            while index < end, Character(UnicodeScalar(bytes[index])).isHexDigit, hex || bytes[index] < 58 { index += 1 }
            guard digits < index, let value = UInt32(String(decoding: bytes[digits..<index], as: UTF8.self), radix: hex ? 16 : 10) else { return nil }
            if index < limit, bytes[index] == UInt8(ascii: ";") { index += 1 }
            // Old pages number quotes and dashes by their Windows code.
            if (0x80..<0xA0).contains(value), let text = String(data: Data([UInt8(value)]), encoding: .windowsCP1252) { return (text, index - start) }
            return (UnicodeScalar(value).map(String.init) ?? "\u{FFFD}", index - start)
        }
        while index < end, isLetter(bytes[index]) || (48...57).contains(bytes[index]) { index += 1 }
        guard index < end, bytes[index] == UInt8(ascii: ";"), let value = Self.entities[String(decoding: bytes[(start + 1)..<index], as: UTF8.self)] else { return nil }
        return (value, index + 1 - start)
    }
    private static let entities: [String: String] = {
        var table = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "zwnj": "\u{200C}", "zwj": "\u{200D}", "lrm": "\u{200E}", "rlm": "\u{200F}"]
        let latin = "nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn sup2 sup3 acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml"
        for (index, name) in latin.split(separator: " ").enumerated() { table[String(name)] = String(UnicodeScalar(UInt8(160 + index))) }
        let greek = "Alpha Beta Gamma Delta Epsilon Zeta Eta Theta Iota Kappa Lambda Mu Nu Xi Omicron Pi Rho - Sigma Tau Upsilon Phi Chi Psi Omega"
        for (index, name) in greek.split(separator: " ").enumerated() where name != "-" {
            table[String(name)] = String(UnicodeScalar(UInt32(913 + index))!); table[name.lowercased()] = String(UnicodeScalar(UInt32(945 + index))!)
        }
        let rest = "sigmaf ς OElig Œ oelig œ Scaron Š scaron š Yuml Ÿ fnof ƒ circ ˆ tilde ˜ ensp \u{2002} emsp \u{2003} thinsp \u{2009} ndash – mdash — lsquo ‘ rsquo ’ sbquo ‚ ldquo “ rdquo ” bdquo „ dagger † Dagger ‡ bull • hellip … permil ‰ prime ′ Prime ″ lsaquo ‹ rsaquo › oline ‾ frasl ⁄ euro € image ℑ weierp ℘ real ℜ trade ™ alefsym ℵ larr ← uarr ↑ rarr → darr ↓ harr ↔ crarr ↵ lArr ⇐ uArr ⇑ rArr ⇒ dArr ⇓ hArr ⇔ forall ∀ part ∂ exist ∃ empty ∅ nabla ∇ isin ∈ notin ∉ ni ∋ prod ∏ sum ∑ minus − lowast ∗ radic √ prop ∝ infin ∞ ang ∠ and ∧ or ∨ cap ∩ cup ∪ int ∫ there4 ∴ sim ∼ cong ≅ asymp ≈ ne ≠ equiv ≡ le ≤ ge ≥ sub ⊂ sup ⊃ nsub ⊄ sube ⊆ supe ⊇ oplus ⊕ otimes ⊗ perp ⊥ sdot ⋅ loz ◊ check ✓ star ☆"
        let pairs = rest.split(separator: " ")
        for index in stride(from: 0, to: pairs.count - 1, by: 2) { table[String(pairs[index])] = String(pairs[index + 1]) }
        return table
    }()
}
