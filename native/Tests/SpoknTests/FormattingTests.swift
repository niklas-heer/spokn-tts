import Testing
import AppKit
@testable import Spokn

// FIXTURES
/// Small copies modelled on what each app writes to the pasteboard.
enum CopiedText {
    private static let chromeRoot = "color: rgb(31, 35, 40); font-family: -apple-system, BlinkMacSystemFont, &quot;Segoe UI&quot;, Helvetica, Arial, sans-serif; font-size: 16px; font-style: normal; font-variant-ligatures: normal; font-weight: 400; letter-spacing: normal; orphans: 2; text-align: start; text-indent: 0px; text-transform: none; widows: 2; word-spacing: 0px; -webkit-text-stroke-width: 0px; white-space: normal; background-color: rgb(255, 255, 255); text-decoration-thickness: initial; text-decoration-style: initial; text-decoration-color: initial;"
    static let chrome = """
    <meta charset='utf-8'><h1 style="box-sizing: border-box; margin: 0px 0px 16px; font-size: 32px; font-weight: 600; border-bottom: 1px solid rgb(209, 217, 224); color: rgb(31, 35, 40); font-family: -apple-system, sans-serif; background-color: rgb(255, 255, 255);">Getting started</h1><p style="box-sizing: border-box; margin-top: 0px; margin-bottom: 16px; \(chromeRoot)">Run<span> </span><code style="box-sizing: border-box; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 13.6px; padding: 0.2em 0.4em; background-color: rgba(129, 139, 152, 0.12); border-radius: 6px;">swift build</code><span> </span>first, then read<span> </span><a href="https://example.com/guide?a=1&amp;b=2" style="box-sizing: border-box; background-color: transparent; color: rgb(9, 105, 218); text-decoration: underline;">the guide</a>. It is<span> </span><strong style="font-weight: 600;">important</strong><span> </span>and<span> </span><em>short</em>, with one<span> </span><del>old</del><span> </span>word and a<span> </span><mark style="background-color: rgb(255, 248, 197); color: rgb(31, 35, 40);">marked phrase</mark>.</p>
    <ul style="box-sizing: border-box; padding-left: 2em; margin-top: 0px; margin-bottom: 16px; \(chromeRoot)"><li>Pick a voice that you like to hear for longer than a few minutes, because it will read long articles to you.</li><li style="margin-top: 0.25em;">Pick a speed<ul style="padding-left: 2em; margin: 0px;"><li>Slow for study</li><li>Fast for news</li></ul></li></ul>
    <ol start="9" style="padding-left: 2em; margin-top: 0px; margin-bottom: 16px; \(chromeRoot)"><li>Ninth step</li><li>Tenth step</li></ol>
    <blockquote style="margin: 0px 0px 16px; padding: 0px 1em; border-left: 0.25em solid rgb(209, 217, 224); \(chromeRoot) color: rgb(89, 99, 110);"><p style="margin: 0px;">Listening is reading with your eyes at rest.</p></blockquote>
    <div class="highlight" style="margin-bottom: 16px; \(chromeRoot)"><pre style="font-family: ui-monospace, Menlo, monospace; font-size: 13.6px; margin: 0px; padding: 16px; background-color: rgb(246, 248, 250); white-space: pre;"><span style="color: rgb(207, 34, 46);">let</span> voice <span style="color: rgb(5, 80, 174);">=</span> <span style="color: rgb(10, 48, 105);">"Alba"</span>
        <span style="color: rgb(130, 80, 223);">read</span>(voice)

    <span style="color: rgb(89, 99, 110);">// done</span></pre></div>
    <table style="border-spacing: 0px; border-collapse: collapse; margin-bottom: 16px; \(chromeRoot)"><thead><tr><th style="padding: 6px 13px; border: 1px solid rgb(209, 217, 224); font-weight: 600;">Voice</th><th style="padding: 6px 13px; border: 1px solid rgb(209, 217, 224);">Language</th><th style="padding: 6px 13px; border: 1px solid rgb(209, 217, 224);">Notes</th></tr></thead><tbody><tr><td style="border: 1px solid rgb(209, 217, 224);">Alba</td><td style="border: 1px solid rgb(209, 217, 224);">English</td><td style="border: 1px solid rgb(209, 217, 224);">Warm and calm, good for long articles</td></tr><tr style="background-color: rgb(246, 248, 250);"><td>Jürgen</td><td>German</td><td></td></tr></tbody></table><p style="\(chromeRoot)">That is all.</p><br class="Apple-interchange-newline">
    """
    static let chromeDark = """
    <meta charset='utf-8'><h2 style="font-size: 24px; margin: 0px 0px 12px; font-weight: 700; color: oklch(0.985 0.002 247.839); font-family: Inter, &quot;Inter Fallback&quot;, sans-serif; background-color: rgb(13, 17, 23);">Night reading</h2><p style="font-size: 18px; margin: 0px 0px 20px; color: oklch(0.872 0.01 258.338); font-family: Georgia, serif; background-color: rgb(13, 17, 23);">Pale text on a dark page stays readable. A<span> </span><a href="https://example.com" style="color: rgb(125, 211, 252); text-decoration: none;">pale blue link</a><span> </span>keeps its hue and<span> </span><span style="color: rgb(253, 224, 71);">yellow words</span><span> </span>do too.</p><p style="font-size: 14px; color: rgb(148, 163, 184); font-family: Georgia, serif; background-color: rgb(13, 17, 23);">A small grey note.</p>
    """
    static let chromeInline = "<meta charset='utf-8'><span style=\"color: rgb(55, 65, 81); font-family: Georgia, serif; font-size: 17px; background-color: rgb(255, 255, 255); display: inline !important; float: none;\">one sentence out of a paragraph,<span> </span></span><b style=\"color: rgb(55, 65, 81); font-family: Georgia, serif; font-size: 17px; background-color: rgb(255, 255, 255);\">partly bold</b>"
    static let visualStudioCode = """
    <meta charset='utf-8'><div style="color: #d4d4d4;background-color: #1e1e1e;font-family: Menlo, Monaco, 'Courier New', monospace;font-weight: normal;font-size: 12px;line-height: 18px;white-space: pre;"><div><span style="color: #6a9955;"># Greets one person</span></div><div><span style="color: #569cd6;">def</span><span style="color: #d4d4d4;"> </span><span style="color: #dcdcaa;">greet</span><span style="color: #d4d4d4;">(</span><span style="color: #9cdcfe;">name</span><span style="color: #d4d4d4;">):</span></div><div><span style="color: #d4d4d4;">    </span><span style="color: #c586c0;">return</span><span style="color: #d4d4d4;"> </span><span style="color: #ce9178;">"Hello &lt;b&gt; "</span><span style="color: #d4d4d4;"> + name</span></div><br><div><span style="color: #dcdcaa;">print</span><span style="color: #d4d4d4;">(greet(</span><span style="color: #ce9178;">"Ada"</span><span style="color: #d4d4d4;">))</span></div></div>
    """
    static let slack = """
    <meta charset='utf-8'><span style="color: rgb(29, 28, 29); font-family: Slack-Lato, Slack-Fractions, appleLogo, sans-serif; font-size: 15px; white-space: normal; background-color: rgb(248, 248, 248); display: inline !important;">Plan for<span> </span></span><b data-stringify-type="bold" style="color: rgb(29, 28, 29); font-family: Slack-Lato, sans-serif; font-size: 15px; background-color: rgb(248, 248, 248);">Friday</b><img data-stringify-type="emoji" src="https://a.slack-edge.com/tada.png" alt="🎉" style="width: 22px;"><ul data-stringify-type="unordered-list" data-indent="0" style="margin: 0px; padding: 0px; list-style-type: none; color: rgb(29, 28, 29); font-family: Slack-Lato, sans-serif; font-size: 15px;"><li data-stringify-indent="0" style="margin-left: 28px; list-style-type: disc;">Ship it</li></ul><ul data-indent="1" style="margin: 0px; padding: 0px; list-style-type: none; color: rgb(29, 28, 29); font-family: Slack-Lato, sans-serif; font-size: 15px;"><li style="margin-left: 28px; list-style-type: circle;">Tell everyone in<span> </span><code data-stringify-type="code">#general</code></li></ul>
    """
    static let googleDocs = """
    <meta charset='utf-8'><meta charset="utf-8"><b style="font-weight:normal;" id="docs-internal-guid-1234"><p dir="ltr" style="line-height:1.38;margin-top:0pt;margin-bottom:10pt;"><span style="font-size:11pt;font-family:Arial,sans-serif;color:#000000;background-color:transparent;font-weight:400;font-style:normal;text-decoration:none;vertical-align:baseline;white-space:pre-wrap;">A plain sentence with </span><span style="font-size:11pt;font-family:Arial,sans-serif;color:#e69138;background-color:transparent;font-weight:700;font-style:italic;text-decoration:underline;white-space:pre-wrap;">orange words</span><span style="font-size:11pt;font-family:Arial,sans-serif;color:#000000;white-space:pre-wrap;">.</span></p><ul style="margin-top:0;margin-bottom:0;padding-inline-start:48px;"><li dir="ltr" style="list-style-type:disc;font-size:11pt;font-family:Arial,sans-serif;" aria-level="1"><p dir="ltr" style="margin-top:0pt;margin-bottom:0pt;" role="presentation"><span style="font-size:11pt;font-family:Arial,sans-serif;">Outer</span></p></li><ul style="margin-top:0;margin-bottom:0;padding-inline-start:48px;"><li dir="ltr" style="list-style-type:circle;font-size:11pt;font-family:Arial,sans-serif;" aria-level="2"><p dir="ltr" style="margin-top:0pt;margin-bottom:0pt;" role="presentation"><span style="font-size:11pt;">Inner</span></p></li></ul></ul><br><p dir="ltr" style="margin-top:0pt;margin-bottom:0pt;text-align: center;"><span style="font-size:11pt;font-family:Arial,sans-serif;">Centred end</span></p></b><br class="Apple-interchange-newline">
    """
    /// Captured from WebKit itself; Safari and Mail wrap the same markup into a web archive.
    static let safari = """
    <head><meta charset="UTF-8"></head><h2 style="font-size: 24px; font-weight: 600; caret-color: rgb(31, 35, 40); color: rgb(31, 35, 40); font-family: system-ui; background-color: rgb(255, 255, 255);">Install the tool</h2><p style="color: rgb(31, 35, 40); font-family: system-ui; font-size: 16px; white-space: normal; background-color: rgb(255, 255, 255);">Run<span class="Apple-converted-space"> </span><code style="background: rgb(239, 241, 243); font-weight: normal; font-size: 13.6px; font-family: ui-monospace, Menlo; padding: 2px;">swift build</code><span class="Apple-converted-space"> </span>and read<span class="Apple-converted-space"> </span><a href="https://example.com/x" style="color: rgb(9, 105, 218);">the guide</a>.</p><img src="https://example.com/shot.png" alt="A screenshot" width="120" height="60"><pre style="background: rgb(246, 248, 250); padding: 16px; color: rgb(31, 35, 40); font-size: 16px;"><code style="background: none; font-size: 13.6px; font-family: ui-monospace, Menlo;"><span style="color: rgb(207, 34, 46);">let</span> value = 1
    print(value)
    </code></pre>
    """
    /// Notes, TextEdit and Pages write rich text like this.
    static let notes = #"""
    {\rtf1\ansi\ansicpg1252\cocoartf2822
    \cocoatextscaling0\cocoaplatform0{\fonttbl\f0\fswiss\fcharset0 Helvetica-Bold;\f1\fswiss\fcharset0 Helvetica;\f2\froman\fcharset0 Palatino-Italic;}
    {\colortbl;\red255\green255\blue255;\red0\green0\blue0;\red192\green80\blue20;\red255\green240\blue120;}
    {\*\expandedcolortbl;;\cssrgb\c0\c0\c0\cname textColor;\cssrgb\c80000\c38000\c10000;\cssrgb\c100000\c94000\c47000;}
    {\*\listtable{\list\listtemplateid1\listhybrid{\listlevel\levelnfc23\levelnfcn23\leveljc0\leveljcn0\levelfollow0\levelstartat1\levelspace360\levelindent0{\*\levelmarker \{disc\}}{\leveltext\leveltemplateid1\'01\uc0\u8226 ;}{\levelnumbers;}\fi-360\li720\lin720 }{\listname ;}\listid1}}
    {\*\listoverridetable{\listoverride\listid1\listoverridecount0\ls1}}
    \pard\sa120\pardirnatural\partightenfactor0
    \f0\b\fs48 \cf2 Shopping\
    \pard\sa120\pardirnatural\partightenfactor0
    \f1\b0\fs26 \cf2 Things we need for \cb4 the weekend\cb1 , in \f2\i\cf3 no order\f1\i0\cf2 . {\field{\*\fldinst{HYPERLINK "https://example.com"}}{\fldrslt The list}} and {\field{\*\fldinst{HYPERLINK "file:///etc/passwd"}}{\fldrslt a file}}.\
    \pard\tx220\tx720\li720\fi-720\pardirnatural\partightenfactor0
    \ls1\ilvl0\cf2 {\listtext	\uc0\u8226 	}Bread\
    {\listtext	\uc0\u8226 	}Olives from the market on the corner, the green ones, and enough of them for five people\
    }
    """#
    static let plain = "Sometimes the best way to understand an idea is to hear it aloud.\nListen to the rhythm, and notice what stands out.\n\nPrice: $5 * 2; foo_bar_baz."
    static let markdown = "# A little space\n\nSome **bold** and *gentle* words with `code` and [a link](https://example.com).\n\n- First idea\n- Second idea\n  1. Nested\n\n> A quotation.\n\n```swift\nlet value = 1\nprint(value)\n```\n\n| Voice | Language |\n| --- | --- |\n| Alba | English |\n| | German |\n\nThe end."
    static let newsletter = """
    <table width="100%" role="presentation" bgcolor="#eeeeee"><tr><td align="center"><table width="600" bgcolor="#ffffff"><tr><td style="padding:24px;font-family:Verdana,sans-serif;font-size:13px;color:#333333"><p>Dear reader,</p><p>your order is on its way.</p></td></tr><tr><td><table><tr><td>Tea</td><td align="right">€4</td></tr><tr><td>Cups</td><td align="right">€12</td></tr></table></td></tr></table></td></tr></table>
    """
    static let html: [(name: String, text: String)] = [("chrome", chrome), ("chrome-dark", chromeDark), ("chrome-inline", chromeInline), ("vscode", visualStudioCode), ("slack", slack), ("google-docs", googleDocs), ("safari", safari), ("newsletter", newsletter)]
}
// END FIXTURES

@Suite(.serialized) @MainActor struct FormattingTests {
    private func html(_ text: String) throws -> NSAttributedString {
        TextFormatting.prepare(try #require(MacIntegration.richHTML(Data(text.utf8))))
    }
    private func attribute<Value>(_ key: NSAttributedString.Key, of word: String, in text: NSAttributedString) throws -> Value {
        let range = (text.string as NSString).range(of: word)
        try #require(range.location != NSNotFound, "\(word) is missing")
        return try #require(text.attribute(key, at: range.location, effectiveRange: nil) as? Value, "\(word) has no \(key.rawValue)")
    }
    private func has(_ key: NSAttributedString.Key, _ word: String, in text: NSAttributedString) -> Bool {
        let range = (text.string as NSString).range(of: word)
        return range.location != NSNotFound && text.attribute(key, at: range.location, effectiveRange: nil) != nil
    }
    private func color(_ word: String, in text: NSAttributedString) throws -> InkColor { try #require(InkColor(try attribute(.foregroundColor, of: word, in: text) as NSColor)) }
    private func traits(_ word: String, in text: NSAttributedString) throws -> NSFontTraitMask { NSFontManager.shared.traits(of: try attribute(.font, of: word, in: text)) }
    private func everything() throws -> [(name: String, text: NSAttributedString)] {
        var all = try CopiedText.html.map { ($0.name, try html($0.text)) }
        all.append(("notes", try #require(TextFormatting.richText(Data(CopiedText.notes.utf8), type: .rtf))))
        for (name, text) in [("plain", CopiedText.plain), ("markdown", CopiedText.markdown)] { all.append((name, TextFormatting.prepare(NSAttributedString(string: text)))) }
        return all
    }
    private func layout(_ text: NSAttributedString, dark: Bool = false) -> NSTextView {
        let storage = NSTextStorage(), manager = ReadingLayoutManager(), container = NSTextContainer(size: NSSize(width: 660, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(manager); manager.addTextContainer(container); container.widthTracksTextView = true; container.lineFragmentPadding = 0
        let view = ReadingTextView(frame: NSRect(x: 0, y: 0, width: 716, height: 100), textContainer: container)
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.textContainerInset = NSSize(width: 28, height: 16)
        view.drawsBackground = false
        view.linkTextAttributes = [:]
        view.textStorage!.setAttributedString(text)
        manager.ensureLayout(for: view.textContainer!)
        view.setFrameSize(NSSize(width: 716, height: manager.usedRect(for: view.textContainer!).height + 32))
        return view
    }
    private static func picture(width: Int = 40, height: Int = 20) throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    // MARK: Capture

    /// Web pages and Markdown can be broken in every way. The reader shows something, or nothing, but never crashes.
    @Test func anyPageCanBeShown() {
        let html = ["<p>", "</p>", "<b>", "</b>", "<div style=\"color:#77f;background-color:rgba(0,0,0,.2);font:italic 700 90px/0 x\">", "</div>", "<table>", "<tr>", "<td colspan=\"99999\" rowspan=\"-1\">", "<td>", "</td>", "</table>", "<ul>", "<ol start=\"-5\">", "<li>", "</ul>", "</ol>",
                    "<pre><code>", "</code></pre>", "<blockquote>", "</blockquote>", "<h1>", "</h1>", "<img src=\"data:image/png;base64,AAAA\" width=\"-1\">", "<img src=\"http://example.invalid/a.png\" alt=\"x\">", "<a href=\"javascript:x\">", "<a href=\"https://a.b/ü?x=1&y\">", "</a>", "<br>", "<hr>",
                    "<!--", "-->", "<style>", "</style>", "<script>", "</script>", "<span style=\"font-size:1e99px;margin:-9em;padding:1e9px;letter-spacing:nan\">", "</span>", "<", ">", "&", "&#x110000;", "&#0;", "&nbsp;", "&amp", "\"", "=", " ", "\n", "\t", "Text", "ß👩🏽‍💻", "\u{0}", "<sub>", "<sup>", "<input type=checkbox checked>"]
        let markdown = ["#", "## ", "*", "**", "_", "`", "```", "~~~", "\n", "\n\n", "- ", "  - ", "1. ", "9999999999999999999. ", "- [x] ", "> ", "|", "|---|", "[", "](", ")", "https://a.b", "![", "<b>", "\\", "---", " ", "\t", "Text", "ß👩🏽‍💻", "\u{FFFC}"]
        for seed in 0..<3_000 {
            var random = SystemRandomNumberGenerator.seeded(seed)
            func text(_ pieces: [String]) -> String {
                let pool = seed % 3 == 0 ? pieces : (0..<Int.random(in: 2...5, using: &random)).map { _ in pieces.randomElement(using: &random)! }
                return (0..<Int.random(in: 1...16, using: &random)).map { _ in pool.randomElement(using: &random)! }.joined()
            }
            for source in [HTMLText.attributedString(Data(text(html).utf8)), NSAttributedString(string: text(markdown))].compactMap({ $0 }) {
                let page = TextFormatting.prepare(source)
                #expect(ReadingAppearance.display(page, dark: seed % 2 == 0, zoom: 1).length == page.length)
            }
        }
    }
    @Test func browserCopyKeepsTypeColorsAndStructure() throws {
        let text = try html(CopiedText.chrome)
        #expect(text.string.hasPrefix("Getting started\nRun swift build first, then read the guide. It is important and short, with one old word and a marked phrase.\n•\tPick a voice"))
        let title: NSFont = try attribute(.font, of: "Getting", in: text), body: NSFont = try attribute(.font, of: "first", in: text)
        #expect(title.pointSize == body.pointSize * 2)
        #expect(try traits("important", in: text).contains(.boldFontMask))
        #expect(try traits("short", in: text).contains(.italicFontMask))
        #expect(try (attribute(.font, of: "swift build", in: text) as NSFont).isFixedPitch)
        #expect(has(.strikethroughStyle, "old", in: text) && has(.underlineStyle, "the guide", in: text))
        #expect(try attribute(.link, of: "the guide", in: text) == URL(string: "https://example.com/guide?a=1&b=2"))
        #expect(try color("the guide", in: text) == InkColor(red: 9 / 255, green: 105 / 255, blue: 218 / 255))
        #expect(has(.backgroundColor, "marked", in: text) && has(.backgroundColor, "swift build", in: text))
        #expect(!has(.backgroundColor, "first", in: text), "The page's own colour is not a mark")
        #expect(try color("read(", in: text) != color("let", in: text))
        let quote: NSParagraphStyle = try attribute(.paragraphStyle, of: "Listening", in: text)
        #expect(quote.textBlocks.first?.width(for: .border, edge: .minX) == 4)
    }
    @Test func listsKeepTheirMarkersAndDepth() throws {
        let text = try html(CopiedText.chrome)
        #expect(text.string.contains("•\tPick a speed\n◦\tSlow for study\n◦\tFast for news\n9.\tNinth step\n10.\tTenth step\n"))
        let outer: NSParagraphStyle = try attribute(.paragraphStyle, of: "Pick a speed", in: text), inner: NSParagraphStyle = try attribute(.paragraphStyle, of: "Slow", in: text)
        #expect(inner.headIndent > outer.headIndent && outer.headIndent > outer.firstLineHeadIndent)
        #expect(!outer.textLists.isEmpty)
        let markers = try html("<ol type='a' start='26'><li>x<li>y</ol><ol style='list-style-type: upper-roman'><li value='4'>four</li><li>five</li></ol><ol reversed start='2'><li>two</li><li>one</li></ol><ul style='list-style: none'><li>bare</li></ul><ul><li><input type='checkbox' checked> done</li></ul>")
        #expect(markers.string == "z.\tx\naa.\ty\nIV.\tfour\nV.\tfive\n2.\ttwo\n1.\tone\nbare\n•\t☑ done")
        #expect(try html(CopiedText.slack).string == "Plan for Friday🎉\n•\tShip it\n◦\tTell everyone in #general")
    }
    @Test func editorCopyStaysCode() throws {
        let text = try html(CopiedText.visualStudioCode)
        #expect(text.string == "# Greets one person\ndef greet(name):\n    return \"Hello <b> \" + name\n\nprint(greet(\"Ada\"))", "A comment must not turn into a headline")
        #expect(try color("def", in: text) == InkColor(hex: 0x569CD6))
        #expect(try color("return", in: text) == InkColor(hex: 0xC586C0))
        #expect(try (attribute(.font, of: "def", in: text) as NSFont).familyName == "Menlo")
    }
    /// One font, one colour, and the line breaks that make it code.
    @Test func codeInOneColorIsNotMarkdown() throws {
        let code = "# Greets one person\ndef greet(name):\n    return name\n\n- not a list\n* **nor** this"
        #expect(try html("<pre style='font-family: Menlo; font-size: 12px; color: #000'>\(code)</pre>").string == code)
        let menlo = NSAttributedString(string: code, attributes: [.font: try #require(NSFont(name: "Menlo", size: 12))])
        let data = try #require(menlo.rtf(from: NSRange(location: 0, length: menlo.length)))
        #expect(TextFormatting.prepare(try #require(TextFormatting.richText(data, type: .rtf))).string == code)
        #expect(TextFormatting.prepare(NSAttributedString(string: "# Title\n\nWords")).string == "Title\nWords", "Plain text is still Markdown")
    }
    @Test func documentCopyKeepsPointSizesAndAlignment() throws {
        let text = try html(CopiedText.googleDocs)
        #expect(text.string == "A plain sentence with orange words.\n•\tOuter\n◦\tInner\n\nCentred end")
        #expect(try !traits("plain", in: text).contains(.boldFontMask), "Google Docs wraps every copy into a bold tag with normal weight")
        #expect(try traits("orange", in: text).isSuperset(of: [.boldFontMask, .italicFontMask]))
        #expect(try (attribute(.font, of: "plain", in: text) as NSFont).familyName == "Arial")
        #expect(try (attribute(.paragraphStyle, of: "Centred", in: text) as NSParagraphStyle).alignment == .center)
    }
    @Test func tablesStayTables() throws {
        for text in [try html(CopiedText.chrome), TextFormatting.prepare(NSAttributedString(string: CopiedText.markdown))] {
            #expect(text.string.contains("Voice\nLanguage\n"))
            let voice: NSParagraphStyle = try attribute(.paragraphStyle, of: "Voice", in: text), language: NSParagraphStyle = try attribute(.paragraphStyle, of: "Language", in: text), alba: NSParagraphStyle = try attribute(.paragraphStyle, of: "Alba\n", in: text)
            let cells = try [voice, language, alba].map { try #require($0.textBlocks.first as? NSTextTableBlock) }
            #expect(cells[0].table === cells[1].table && cells[1].startingColumn == 1)
            #expect(cells[2].startingRow == 1 && cells[2].startingColumn == 0)
        }
        let spans = try html("<table><tr><td rowspan=2>A<td>B<tr><td>C</table>")
        let cell: NSParagraphStyle = try attribute(.paragraphStyle, of: "C", in: spans)
        #expect((cell.textBlocks.first as? NSTextTableBlock)?.startingColumn == 1)
    }
    @Test func colorsAreReadInEveryNotation() throws {
        for (css, hex) in [("#f00", 0xFF0000), ("rgb(255 0 0 / 100%)", 0xFF0000), ("rgba(255, 0, 0, 1)", 0xFF0000), ("hsl(0, 100%, 50%)", 0xFF0000), ("Navy", 0x000080), ("oklch(0.628 0.2577 29.23)", 0xFF0000), ("color(srgb 1 0 0)", 0xFF0000), ("lab(54.29 80.81 69.89)", 0xFF0000)] as [(String, UInt32)] {
            let found = try #require(CSS.color(css.lowercased()), "\(css)"), wanted = InkColor(hex: hex)
            #expect(abs(found.red - wanted.red) + abs(found.green - wanted.green) + abs(found.blue - wanted.blue) < 0.12, "\(css) became \(found)")
        }
        #expect(CSS.color("url(https://example.com)") == nil && CSS.color("#12") == nil && CSS.color("rgb(1") == nil)
    }
    @Test func richTextKeepsListsMarksAndSafeLinks() throws {
        let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
        board.setData(Data(CopiedText.notes.utf8), forType: .rtf)
        board.setData(Data("<p>Poorer copy</p>".utf8), forType: .html)
        let text = try #require(MacIntegration.clipboard(from: board)?.content)
        #expect(text.string.contains("•\tBread\n•\tOlives"))
        #expect(try traits("Shopping", in: text).contains(.boldFontMask))
        #expect(try (attribute(.font, of: "no order", in: text) as NSFont).familyName == "Palatino")
        #expect(has(.backgroundColor, "the weekend", in: text))
        #expect(try attribute(.link, of: "The list", in: text) == URL(string: "https://example.com"))
        #expect(!has(.link, "a file", in: text))
    }
    /// What AppKit hands over depends on the SDK of the running program, so the app and the
    /// test runner can see different texts for the same copy.
    @Test func listsReadTheSameHoweverMacOSWritesThem() {
        for (format, items, wanted) in [(NSTextList.MarkerFormat.disc, ["Bread", "Olives"], "•\tBread\n•\tOlives\n"), (.disc, ["•\tBread", "•\tOlives"], "•\tBread\n•\tOlives\n"), (.disc, ["\t•\tBread", "\t•\tOlives"], "•\tBread\n•\tOlives\n"), (.decimal, ["\t3.\tBread", "\t4.\tOlives"], "3.\tBread\n4.\tOlives\n")] {
            let style = NSMutableParagraphStyle()
            style.textLists = [NSTextList(markerFormat: format, options: 0)]
            style.headIndent = 36
            let text = NSMutableAttributedString(string: items.map { $0 + "\n" }.joined(), attributes: [.paragraphStyle: style, .font: NSFont.systemFont(ofSize: 13)])
            TextFormatting.insertListMarkers(text)
            #expect(text.string == wanted)
        }
    }
    @Test func picturesComeOnlyFromThePasteboard() throws {
        let png = try Self.picture()
        let inline = try html("<p>Before <img alt='dot' src='data:image/png;base64,\(png.base64EncodedString())'> after <img src='https://example.com/a.png' alt='a remote chart'> <img src='https://example.com/pixel.gif' width=1 height=1 alt='tracker'></p>")
        #expect(inline.string == "Before \u{FFFC} after a remote chart")
        let attachment: NSTextAttachment = try attribute(.attachment, of: "\u{FFFC}", in: inline)
        #expect(attachment.bounds.size == NSSize(width: 40, height: 20))
        // A picture that claims to be a bitmap but is a document with a link in it.
        let drawing = Data("<svg xmlns='http://www.w3.org/2000/svg'><image href='https://example.com/a.png'/></svg>".utf8).base64EncodedString()
        #expect(try html("<p>x<img src='data:image/png;base64,\(drawing)'></p>").string == "x")

        let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
        let archive: [String: Any] = [
            "WebMainResource": ["WebResourceData": Data(CopiedText.safari.utf8), "WebResourceMIMEType": "text/html", "WebResourceTextEncodingName": "UTF-8", "WebResourceURL": "https://example.com/"],
            "WebSubresources": [["WebResourceData": png, "WebResourceMIMEType": "image/png", "WebResourceURL": "https://example.com/shot.png"]]
        ]
        board.setData(try PropertyListSerialization.data(fromPropertyList: archive, format: .binary, options: 0), forType: NSPasteboard.PasteboardType("com.apple.webarchive"))
        let safari = try #require(MacIntegration.clipboard(from: board)?.content)
        #expect(safari.string == "Install the tool\nRun swift build and read the guide.\n\u{FFFC}\nlet value = 1\nprint(value)")

        let wrapper = FileWrapper(regularFileWithContents: png); wrapper.preferredFilename = "dot.png"
        let secret = FileWrapper(regularFileWithContents: Data("notes".utf8)); secret.preferredFilename = "notes.txt"
        let rich = NSMutableAttributedString(string: "Picture ")
        rich.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: wrapper)))
        rich.append(NSAttributedString(string: " and file "))
        rich.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: secret)))
        rich.append(NSAttributedString(string: "end"))
        board.clearContents()
        board.setData(rich.rtfd(from: NSRange(location: 0, length: rich.length)), forType: .rtfd)
        #expect(MacIntegration.clipboard(from: board)?.content.string == "Picture \u{FFFC} and file end")
    }
    @Test func hostileMarkupLoadsNothingAndShowsNoCode() throws {
        // A real listener on this Mac: any attempt to load something would show up as a connection.
        let server = socket(AF_INET, SOCK_STREAM, 0); defer { close(server) }
        var address = sockaddr_in(); address.sin_family = sa_family_t(AF_INET); address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(server, $0, length) == 0 && listen(server, 8) == 0 && getsockname(server, $0, &length) == 0 } }
        try #require(bound)
        let host = "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))"
        let text = try html("""
        <html><head><title>secret title</title><link rel=stylesheet href='\(host)/a.css'><style>@import url(\(host)/b.css); p { color: red }</style><base href='\(host)'></head>
        <body background='\(host)/c.png' onload='alert(1)'><p style="background: url(\(host)/d.png); font-family: evil; src: url(\(host)/e.woff)">Safe &lt;script&gt; text</p>
        <SCRIPT>secretCode("</p>")</SCRIPT ><script src='\(host)/f.js'></script><img src='\(host)/g.png' onerror='secretCode()'><img srcset='\(host)/h.png 2x'>
        <iframe src='\(host)/i'>secret frame</iframe><object data='\(host)/j'>secret object</object><svg><script>secretCode()</script><text>secret drawing</text></svg><video src='\(host)/k'>secret video</video>
        <a href='javascript:secretCode()'>script link</a> <a href=' JaVa&#10;script:secretCode()'>hidden script link</a> <a href='file:///etc/passwd'>file link</a> <a href="https://example.com/?q='&quot;>">good link</a>
        <div style='display:none'>secret hidden <b>text</b></div><!-- secret comment --><p>End<script>secretCode(
        """)
        #expect(text.string.contains("Safe <script> text") && text.string.contains("End"))
        #expect(!text.string.lowercased().contains("secret"))
        for link in ["script link", "hidden script link", "file link"] { #expect(!has(.link, link, in: text)) }
        #expect(has(.link, "good link", in: text))
        _ = layout(ReadingAppearance.display(text, dark: true))
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        var descriptor = pollfd(fd: server, events: Int16(POLLIN), revents: 0)
        #expect(poll(&descriptor, 1, 0) == 0, "Something was requested from the network")
    }
    @Test func brokenMarkupStaysText() throws {
        #expect(try html("<p>1 < 2 && 3 > 2 &copy; &#8364; &#x1F600; &unknown; &amp;lt;").string == "1 < 2 && 3 > 2 © € 😀 &unknown; &lt;")
        #expect(try html("<p>a<br>b<br><br>c</p><div><br></div>d").string == "a\nb\n\nc\n\nd")
        #expect(try html("<p>  two\n   words </p>\n\n<p> <b>bold </b> next</p>").string == "two words\nbold next")
        #expect(try html("<ul><li>one<li>two</ul></div></table>rest").string == "•\tone\n•\ttwo\nrest")
    }

    // MARK: Display

    @Test func displayNeverTouchesTheCharacters() throws {
        for (name, text) in try everything() {
            for dark in [false, true] {
                for zoom in [0.8, 1, 1.6] as [CGFloat] {
                    let shown = ReadingAppearance.display(text, dark: dark, zoom: zoom)
                    #expect(shown.string == text.string && shown.length == text.length, "\(name)")
                }
            }
        }
        let empty = NSAttributedString(string: "")
        #expect(ReadingAppearance.display(empty, dark: true).length == 0)
        let odd = NSAttributedString(string: "\n\u{FFFC}\r\n👩🏽‍💻\u{2028}é\t\n")
        #expect(ReadingAppearance.display(odd, dark: false).string == odd.string)
    }
    @Test func plainTextLooksAsBefore() throws {
        let shown = ReadingAppearance.display(NSAttributedString(string: "Just words."), dark: false)
        #expect(try attribute(.font, of: "Just", in: shown) == NSFont.systemFont(ofSize: 21))
        #expect(try attribute(.foregroundColor, of: "Just", in: shown) == NSColor.labelColor)
        let style: NSParagraphStyle = try attribute(.paragraphStyle, of: "Just", in: shown)
        #expect(style.lineSpacing == 7 && style.paragraphSpacing == 10)
        // The welcome text only sets a font for its title.
        let welcome = NSMutableAttributedString(string: "Your words.\n\nSelect something you'd like to hear.")
        welcome.addAttribute(.font, value: NSFont.systemFont(ofSize: 29, weight: .semibold), range: NSRange(location: 0, length: 11))
        let greeting = ReadingAppearance.display(welcome, dark: true)
        #expect(try (attribute(.font, of: "Your", in: greeting) as NSFont).pointSize == 29)
        #expect(try (attribute(.font, of: "Select", in: greeting) as NSFont).pointSize == 21)
    }
    @Test func typeIsScaledTogether() throws {
        let shown = ReadingAppearance.display(try html(CopiedText.chrome), dark: false)
        let body: NSFont = try attribute(.font, of: "first", in: shown), title: NSFont = try attribute(.font, of: "Getting", in: shown), code: NSFont = try attribute(.font, of: "swift build", in: shown)
        #expect(body.pointSize == 21 && title.pointSize == 42)
        #expect(abs(code.pointSize / body.pointSize - 0.85) < 0.001)
        let large = ReadingAppearance.display(try html(CopiedText.chrome), dark: false, zoom: 1.5)
        #expect(try (attribute(.font, of: "first", in: large) as NSFont).pointSize == 31.5)
        let georgia = ReadingAppearance.display(try html(CopiedText.chromeDark), dark: false)
        #expect(try (attribute(.font, of: "Pale", in: georgia) as NSFont).familyName == "Georgia")
        #expect(try (attribute(.font, of: "small", in: georgia) as NSFont).pointSize < 21)
    }
    @Test func everyColorIsReadableInLightAndDark() throws {
        for (name, text) in try everything() {
            for dark in [false, true] {
                let shown = ReadingAppearance.display(text, dark: dark), surface = ReadingAppearance.surface(dark: dark)
                NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
                    MainActor.assumeIsolated {
                        shown.enumerateAttributes(in: NSRange(location: 0, length: shown.length)) { attributes, range, _ in
                            let boxes = (attributes[.paragraphStyle] as? NSParagraphStyle)?.textBlocks ?? []
                            let box = boxes.reversed().lazy.compactMap { ($0 as? ReadingBlock)?.fill ?? $0.backgroundColor }.first
                            let back = ((attributes[.backgroundColor] as? NSColor) ?? box).flatMap { InkColor($0) } ?? surface
                            guard let color = (attributes[.foregroundColor] as? NSColor).flatMap({ InkColor($0) }) else { Issue.record("No colour in \(name)"); return }
                            #expect(color.over(back).contrast(with: back) >= 4.5, "\(name), dark \(dark): \((shown.string as NSString).substring(with: range))")
                            // The sentence that is spoken lies on a tint, also inside a code box.
                            guard attributes[.backgroundColor] == nil, let sentence = InkColor(Palette.sentence) else { return }
                            #expect(color.over(sentence).contrast(with: sentence) >= 4.5, "\(name), dark \(dark), while spoken: \((shown.string as NSString).substring(with: range))")
                        }
                    }
                }
            }
        }
    }
    @Test func colorsKeepTheirHueAndBodyTextIsInk() throws {
        let text = try html(CopiedText.chromeDark)
        let shown = ReadingAppearance.display(text, dark: false)
        for word in ["pale blue", "yellow"] {
            let before = try color(word, in: text), after = try color(word, in: shown)
            #expect(abs(before.lightnessChromaHue.hue - after.lightnessChromaHue.hue) < 0.1, "\(word)")
            #expect(before != after)
            #expect(try color(word, in: ReadingAppearance.display(text, dark: true)) == before, "Readable colours stay exactly as they were")
        }
        for dark in [false, true] { #expect(try attribute(.foregroundColor, of: "Pale text", in: ReadingAppearance.display(text, dark: dark)) == NSColor.labelColor) }
    }
    @Test func pageBackgroundsGoAndSmallOnesStay() throws {
        for dark in [false, true] {
            for name in ["chrome-dark", "chrome-inline", "vscode", "newsletter"] {
                let text = try html(try #require(CopiedText.html.first { $0.name == name }).text)
                let shown = ReadingAppearance.display(text, dark: dark)
                shown.enumerateAttributes(in: NSRange(location: 0, length: shown.length)) { attributes, _, _ in
                    #expect(attributes[.backgroundColor] == nil, "\(name)")
                    #expect((attributes[.paragraphStyle] as? NSParagraphStyle)?.textBlocks.allSatisfy { ($0 as? ReadingBlock)?.fill == nil && $0.backgroundColor == nil } == true, "\(name)")
                }
            }
            let shown = ReadingAppearance.display(try html(CopiedText.chrome), dark: dark)
            #expect(has(.backgroundColor, "marked", in: shown) && has(.backgroundColor, "swift build", in: shown))
            #expect(((try attribute(.paragraphStyle, of: "voice = ", in: shown) as NSParagraphStyle).textBlocks.last as? ReadingBlock)?.fill != nil)
        }
    }
    @Test func tintsEndWithTheirWords() throws {
        let text = NSAttributedString(string: "one\ntwo\n and plenty of other words", attributes: [.font: NSFont.systemFont(ofSize: 12)]).mutableCopy() as! NSMutableAttributedString
        text.addAttribute(.backgroundColor, value: NSColor.yellow, range: NSRange(location: 0, length: 8))
        let shown = ReadingAppearance.display(text, dark: false)
        let tinted = (0..<shown.length).filter { shown.attribute(.backgroundColor, at: $0, effectiveRange: nil) != nil }
        #expect(tinted == [0, 1, 2, 4, 5, 6])
    }
    @Test func everythingWrapsInsideThePanel() throws {
        let wide = "<p style='margin-left:900px;font-size:16px'>Far to the right, yet still here to read in the panel.</p><table><tr>" + String(repeating: "<td>cell with words</td>", count: 7) + "</tr><tr>" + String(repeating: "<td>12</td>", count: 7) + "</tr></table>"
        for (name, text) in try everything() + [("wide", try html(wide))] {
            let view = layout(ReadingAppearance.display(text, dark: false))
            let manager = try #require(view.layoutManager), container = try #require(view.textContainer)
            let used = manager.usedRect(for: container)
            #expect(used.maxX <= 661, "\(name) is \(used.maxX) wide")
            let glyphs = manager.glyphRange(for: container)
            manager.enumerateLineFragments(forGlyphRange: glyphs) { _, line, _, range, _ in
                #expect(line.maxX <= 661, "\(name)")
                #expect(range.length < 3 || line.width > 12, "\(name) is squeezed into a column of letters")
            }
        }
    }
    @Test func picturesFitTheColumn() throws {
        let png = try Self.picture(width: 1_200, height: 300).base64EncodedString(), image = "<img src='data:image/png;base64,\(png)'>"
        let text = try html("<p>Before</p><p>\(image)</p><ul><li>\(image)</li></ul><blockquote>\(image)</blockquote><table><tr><td>One</td><td>\(image)</td></tr><tr><td>Two</td><td>Three</td></tr></table>")
        for zoom in [1, 2] as [CGFloat] {
            let view = layout(ReadingAppearance.display(text, dark: false, zoom: zoom))
            let manager = try #require(view.layoutManager), container = try #require(view.textContainer)
            // The same page, as wide as the panel and then as narrow as it gets.
            for width in [716, 428, 716] as [CGFloat] {
                view.setFrameSize(NSSize(width: width, height: view.frame.height)); manager.ensureLayout(for: container)
                var sizes: [NSSize] = []
                for index in 0..<(text.string as NSString).length where (text.string as NSString).character(at: index) == 0xFFFC {
                    let glyph = manager.glyphIndexForCharacter(at: index), size = manager.attachmentSize(forGlyphAt: glyph)
                    let left = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minX + manager.location(forGlyphAt: glyph).x
                    sizes.append(size)
                    #expect(left + size.width <= width - 56 + 1, "Zoom \(zoom), \(width): picture \(sizes.count) ends at \(left + size.width)")
                    #expect(abs(size.width / size.height - 4) < 0.05, "It keeps its shape: \(size)")
                }
                #expect(sizes.count == 4)
                #expect(abs(sizes[0].width - (width - 56)) < 1, "A large picture uses the whole column")
            }
        }
    }
    @Test func tablesHaveAllFourEdges() throws {
        let view = layout(ReadingAppearance.display(try html("<table><tr><td>One</td><td>Two</td></tr><tr><td>Three</td><td>Four</td></tr></table>"), dark: false))
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        // Between the text of the first row and its lower edge, only the upright lines have a colour.
        let drawn = (0..<bitmap.pixelsWide).filter { (bitmap.colorAt(x: $0, y: Int(22 * scale))?.alphaComponent ?? 0) > 0.1 }.map { CGFloat($0) / scale }
        #expect(drawn.contains { abs($0 - 28) < 2 } && drawn.contains { abs($0 - 686) < 3 }, "Lines at \(drawn)")
    }
    /// Empty pictures pack well: a few kilobytes on the clipboard, ten megabytes each on the page.
    @Test func unpackedPicturesHaveALimit() throws {
        let png = try Self.picture(width: 1_600, height: 1_600).base64EncodedString()
        let text = try html("<p>" + String(repeating: "<img alt='large' src='data:image/png;base64,\(png)'> ", count: 12) + "</p>")
        let shown = text.string.filter { $0 == "\u{FFFC}" }.count
        #expect(shown == HTMLText.pictureBytes / (1_600 * 1_600 * 4))
        #expect(text.string.components(separatedBy: "large").count - 1 == 12 - shown, "The others say what they are")
    }
    @Test func wordMarksAndClicksFindEveryWord() throws {
        let source = try html(CopiedText.chrome)
        let storage = NSTextStorage(attributedString: ReadingAppearance.display(source, dark: false))
        let manager = ReadingLayoutManager(), container = NSTextContainer(size: NSSize(width: 660, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(manager); manager.addTextContainer(container)
        let view = ReadingTextView(frame: NSRect(x: 0, y: 0, width: 660, height: 4000), textContainer: container)
        for word in ["Getting", "swift build", "guide", "Tenth", "Listening", "read(", "Language", "Warm", "Jürgen", "That is"] {
            let range = (storage.string as NSString).range(of: word)
            let mark = try #require(manager.highlightRects(for: range).first, "\(word)")
            #expect(mark.width > 10 && mark.height > 10 && mark.height < 70, "\(word): \(mark)")
            let origin = view.textContainerOrigin
            let hit = try #require(view.character(at: NSPoint(x: mark.midX + origin.x, y: mark.midY + origin.y)), "\(word)")
            #expect(NSLocationInRange(hit, range), "\(word)")
        }
    }
    /// Generous limits: release builds need about a twentieth of this. They catch work that grows
    /// with the square of the text, not a busy machine.
    @Test func longAndHostileTextStaysQuick() throws {
        let clock = ContinuousClock()
        let article = String(repeating: CopiedText.chrome, count: 210)
        var text = NSAttributedString()
        let time = try clock.measure { text = try html(article); _ = ReadingAppearance.display(text, dark: true) }
        #expect(text.length > 100_000)
        #expect(time < .seconds(5), "\(time)")
        for (name, markup) in [("open", String(repeating: "<div><b>", count: 50_000)), ("angle", String(repeating: "<", count: 200_000)), ("quote", "<a href=\"" + String(repeating: "x<", count: 200_000)), ("cells", "<table>" + String(repeating: "<td>x", count: 30_000)), ("close", String(repeating: "</b><li>x", count: 30_000)), ("nested", String(repeating: "<blockquote>q<table><tr><td>", count: 10_000)), ("lines", "<pre>" + String(repeating: "\n", count: 100_000) + "x")] {
            let time = clock.measure { if let text = MacIntegration.richHTML(Data(markup.utf8)) { _ = ReadingAppearance.display(text, dark: false) } }
            #expect(time < .seconds(5), "\(name): \(time)")
        }
    }
    /// SPOKN_RENDER_PREVIEW=1 writes every sample in light and dark to build/native/format-*.png.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPOKN_RENDER_PREVIEW"] != nil))
    func renderFormattingPreview() throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/native")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in try everything() {
            for dark in [false, true] {
                let view = layout(ReadingAppearance.display(text, dark: dark), dark: dark)
                // One spoken word in the middle, code first: that is where marks are hard to see.
                if let manager = view.layoutManager as? ReadingLayoutManager {
                    let document = ReadingDocument(attributedText: text), code = (text.string as NSString).range(of: "read(voice")
                    let word = document.words[code.location == NSNotFound ? document.words.count / 2 : document.words.firstIndex { $0.location >= code.location + 5 } ?? 0]
                    let guide = ReadingGuide(layout: manager, text: view, scroll: NSScrollView())
                    guide.mark(sentence: document.sentence(containing: word)); guide.mark(word: word); guide.settle()
                }
                // The marks lie under the text view, on the panel's paper.
                let paper = NSBox(frame: view.frame); paper.boxType = .custom; paper.borderWidth = 0; paper.contentViewMargins = .zero
                paper.fillColor = ReadingAppearance.surface(dark: dark).nsColor; paper.addSubview(view)
                let bitmap = try #require(paper.bitmapImageRepForCachingDisplay(in: paper.bounds))
                paper.cacheDisplay(in: paper.bounds, to: bitmap)
                try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("format-\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }
}
