import Foundation
import AppKit
import Engine
import Views

func runTest(name: String, test: () throws -> Void) -> Bool {
    print("[RUN ] \(name)")
    do {
        try test()
        print("[PASS] \(name)")
        return true
    } catch {
        print("[FAIL] \(name): \(error)")
        return false
    }
}

func testHeaderDelimiterExtraction() throws {
    let resolver = MarkdownSyntaxResolver()
    let line = "## Main Title"
    let delimiters = resolver.extractDelimiters(from: line)

    guard delimiters.count == 1 else {
        throw NSError(domain: "ViewsTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Expected 1 header delimiter, got \(delimiters.count)"])
    }
    guard delimiters[0].type == .header(level: 2) else {
        throw NSError(domain: "ViewsTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Expected level 2 header delimiter"])
    }
    guard delimiters[0].range.location == 0 && delimiters[0].range.length == 3 else { // "## "
        throw NSError(domain: "ViewsTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "Header range mismatch: \(delimiters[0].range)"])
    }

    let concealed = resolver.concealedRanges(in: line)
    guard concealed.count == 1 && concealed[0].location == 0 && concealed[0].length == 3 else {
        throw NSError(domain: "ViewsTests", code: 4, userInfo: [NSLocalizedDescriptionKey: "Concealed ranges mismatch for header: \(concealed)"])
    }
}

func testEmphasisAndInlineCodeDelimiters() throws {
    let resolver = MarkdownSyntaxResolver()
    let line = "Text with **bold** and `code` words"
    let delimiters = resolver.extractDelimiters(from: line)

    // Should find bold delimiters and code delimiters
    guard delimiters.contains(where: { $0.type == .bold }) else {
        throw NSError(domain: "ViewsTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing bold delimiter"])
    }
    guard delimiters.contains(where: { $0.type == .inlineCode }) else {
        throw NSError(domain: "ViewsTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing inlineCode delimiter"])
    }

    let concealed = resolver.concealedRanges(in: line)
    // Concealed should include opening '**', closing '**', opening '`', and closing '`'
    guard concealed.count >= 4 else {
        throw NSError(domain: "ViewsTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "Expected at least 4 concealed ranges, got \(concealed.count)"])
    }
}

func testLinkDelimiterExtraction() throws {
    let resolver = MarkdownSyntaxResolver()
    let line = "Visit [OpenAI](https://openai.com) now"
    let delimiters = resolver.extractDelimiters(from: line)

    guard delimiters.contains(where: { $0.type == .link }) else {
        throw NSError(domain: "ViewsTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing link delimiter"])
    }

    let concealed = resolver.concealedRanges(in: line)
    // Should conceal '[' and '](https://openai.com)'
    guard concealed.count == 2 else {
        throw NSError(domain: "ViewsTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Expected 2 concealed ranges for link, got \(concealed.count)"])
    }
}

func testStyledAttributedStringConcealmentToggle() throws {
    let resolver = MarkdownSyntaxResolver()
    let line = "# Heading One"

    // When active editing line: raw unconcealed string
    let unconcealed = resolver.styledAttributedString(from: line, isCurrentEditingLine: true)
    guard unconcealed.string == line else {
        throw NSError(domain: "ViewsTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unconcealed string should equal raw string"])
    }

    // When inactive: concealed styled typography
    let concealed = resolver.styledAttributedString(from: line, isCurrentEditingLine: false)
    guard concealed.string == "Heading One" else {
        throw NSError(domain: "ViewsTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Concealed string should strip delimiter, got '\(concealed.string)'"])
    }
}

func testViewportScrollCompensation() throws {
    let delta = MarkdownTextLayoutFragment.computeScrollCompensation(beforeHeight: 20.0, afterHeight: 35.0)
    guard delta == 15.0 else {
        throw NSError(domain: "ViewsTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Expected delta 15.0, got \(delta)"])
    }
}

func testEmptyStringHandling() throws {
    let resolver = MarkdownSyntaxResolver()
    guard resolver.extractDelimiters(from: "").isEmpty else {
        throw NSError(domain: "ViewsTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Expected no delimiters for empty string"])
    }
    guard resolver.concealedRanges(in: "").isEmpty else {
        throw NSError(domain: "ViewsTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Expected no concealed ranges for empty string"])
    }
    guard resolver.styledAttributedString(from: "", isCurrentEditingLine: false).string.isEmpty else {
        throw NSError(domain: "ViewsTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "Expected empty styled string"])
    }
}

func testMalformedMarkdown() throws {
    let resolver = MarkdownSyntaxResolver()
    let malformed = "This is `unclosed code and **unclosed bold and [incomplete link("
    let delimiters = resolver.extractDelimiters(from: malformed)
    let concealed = resolver.concealedRanges(in: malformed)

    let totalLen = (malformed as NSString).length
    for d in delimiters {
        guard d.range.location + d.range.length <= totalLen else {
            throw NSError(domain: "ViewsTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Delimiter out of bounds"])
        }
    }
    for r in concealed {
        guard r.location + r.length <= totalLen else {
            throw NSError(domain: "ViewsTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Concealed range out of bounds"])
        }
    }
}

func testItalicAndStrikethroughDelimiters() throws {
    let resolver = MarkdownSyntaxResolver()
    let line = "An *italic* word and _another_ plus ~~strikethrough~~"
    let delimiters = resolver.extractDelimiters(from: line)

    guard delimiters.contains(where: { $0.type == .italic }) else {
        throw NSError(domain: "ViewsTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing italic delimiter"])
    }
    guard delimiters.contains(where: { $0.type == .strikethrough }) else {
        throw NSError(domain: "ViewsTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing strikethrough delimiter"])
    }

    let concealed = resolver.concealedRanges(in: line)
    // 2 for *italic*, 2 for _another_, 2 for ~~strikethrough~~ = 6 ranges
    guard concealed.count == 6 else {
        throw NSError(domain: "ViewsTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "Expected 6 concealed ranges for italic/strike, got \(concealed.count)"])
    }
}

func testRenderSyntaxHeaders() throws {
    let resolver = MarkdownSyntaxResolver()
    let text = "# Main Title\n## Sub Title\n### Section"
    let storage = NSMutableAttributedString(string: text)

    resolver.renderSyntax(in: storage, activeLineIndex: nil, isInsertMode: false)

    // Check line 1 (H1: 22pt bold)
    let fontLine1 = storage.attribute(.font, at: 3, effectiveRange: nil) as? NSFont
    guard let f1 = fontLine1, f1.pointSize == 22 else {
        throw NSError(domain: "ViewsTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Expected 22pt header font for H1, got \(String(describing: fontLine1))"])
    }

    // Check line 2 (H2: 18pt bold)
    let line2Offset = (text as NSString).range(of: "## Sub Title").location + 4
    let fontLine2 = storage.attribute(.font, at: line2Offset, effectiveRange: nil) as? NSFont
    guard let f2 = fontLine2, f2.pointSize == 18 else {
        throw NSError(domain: "ViewsTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Expected 18pt header font for H2, got \(String(describing: fontLine2))"])
    }

    // Check line 3 (H3: 16pt bold)
    let line3Offset = (text as NSString).range(of: "### Section").location + 5
    let fontLine3 = storage.attribute(.font, at: line3Offset, effectiveRange: nil) as? NSFont
    guard let f3 = fontLine3, f3.pointSize == 16 else {
        throw NSError(domain: "ViewsTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "Expected 16pt header font for H3, got \(String(describing: fontLine3))"])
    }
}

func testRenderSyntaxInlineSpans() throws {
    let resolver = MarkdownSyntaxResolver()
    let text = "Here is **bold text** and *italic text* and `code sample` and [a link](https://test.com) and ~~struck~~."
    let storage = NSMutableAttributedString(string: text)

    resolver.renderSyntax(in: storage, activeLineIndex: nil, isInsertMode: false)
    let nsText = text as NSString

    // Bold check
    let boldRange = nsText.range(of: "bold text")
    let boldFont = storage.attribute(.font, at: boldRange.location, effectiveRange: nil) as? NSFont
    guard let bf = boldFont, NSFontManager.shared.traits(of: bf).contains(.boldFontMask) else {
        throw NSError(domain: "ViewsTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Expected bold font for bold text"])
    }

    // Italic check
    let italicRange = nsText.range(of: "italic text")
    let italicFont = storage.attribute(.font, at: italicRange.location, effectiveRange: nil) as? NSFont
    guard let ifont = italicFont, NSFontManager.shared.traits(of: ifont).contains(.italicFontMask) else {
        throw NSError(domain: "ViewsTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Expected italic font for italic text"])
    }

    // Inline code check
    let codeRange = nsText.range(of: "code sample")
    let codeFont = storage.attribute(.font, at: codeRange.location, effectiveRange: nil) as? NSFont
    let codeBg = storage.attribute(.backgroundColor, at: codeRange.location, effectiveRange: nil) as? NSColor
    guard codeFont?.isFixedPitch == true else {
        throw NSError(domain: "ViewsTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "Expected monospaced font for inline code"])
    }
    guard codeBg != nil else {
        throw NSError(domain: "ViewsTests", code: 4, userInfo: [NSLocalizedDescriptionKey: "Expected background color for inline code"])
    }

    // Link check
    let linkRange = nsText.range(of: "a link")
    let linkColor = storage.attribute(.foregroundColor, at: linkRange.location, effectiveRange: nil) as? NSColor
    let linkUnderline = storage.attribute(.underlineStyle, at: linkRange.location, effectiveRange: nil) as? Int
    guard linkColor != nil else {
        throw NSError(domain: "ViewsTests", code: 5, userInfo: [NSLocalizedDescriptionKey: "Expected link foreground color"])
    }
    guard (linkUnderline ?? 0) != 0 else {
        throw NSError(domain: "ViewsTests", code: 6, userInfo: [NSLocalizedDescriptionKey: "Expected underline on link title"])
    }

    // Strikethrough check
    let strikeRange = nsText.range(of: "struck")
    let strikeStyle = storage.attribute(.strikethroughStyle, at: strikeRange.location, effectiveRange: nil) as? Int
    guard (strikeStyle ?? 0) != 0 else {
        throw NSError(domain: "ViewsTests", code: 7, userInfo: [NSLocalizedDescriptionKey: "Expected strikethrough style"])
    }
}

func testRenderSyntaxInsertModeActiveLineFormattingPermanent() throws {
    let resolver = MarkdownSyntaxResolver()
    let text = "# Heading One\n**Bold Line Two**"
    let storage = NSMutableAttributedString(string: text)

    // In Insert mode on Line 1: Line 1 should retain H1 header font (22pt bold), Line 2 bold
    resolver.renderSyntax(in: storage, activeLineIndex: 1, isInsertMode: true)

    let line1Font = storage.attribute(.font, at: 3, effectiveRange: nil) as? NSFont
    guard let l1f = line1Font, l1f.pointSize == 22, NSFontManager.shared.traits(of: l1f).contains(.boldFontMask) else {
        throw NSError(domain: "ViewsTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Expected active line in insert mode to permanently retain 22pt bold header font, got \(String(describing: line1Font))"])
    }

    let line2Offset = (text as NSString).range(of: "Bold Line Two").location
    let line2Font = storage.attribute(.font, at: line2Offset, effectiveRange: nil) as? NSFont
    guard let l2f = line2Font, NSFontManager.shared.traits(of: l2f).contains(.boldFontMask) else {
        throw NSError(domain: "ViewsTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Expected line 2 to retain bold font, got \(String(describing: line2Font))"])
    }

    // In Insert mode, delimiters should render at full readable contrast (labelColor)
    let delimColor = storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
    guard delimColor == NSColor.labelColor else {
        throw NSError(domain: "ViewsTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "Expected header delimiter '# ' in insert mode to have labelColor, got \(String(describing: delimColor))"])
    }
    let boldDelimColor = storage.attribute(.foregroundColor, at: (text as NSString).range(of: "**Bold").location, effectiveRange: nil) as? NSColor
    guard boldDelimColor == NSColor.labelColor else {
        throw NSError(domain: "ViewsTests", code: 4, userInfo: [NSLocalizedDescriptionKey: "Expected bold delimiter '**' in insert mode to have labelColor, got \(String(describing: boldDelimColor))"])
    }
}

private func colorsMatch(_ c1: NSColor?, _ c2: NSColor) -> Bool {
    guard let c1 = c1 else { return false }
    if c1 == c2 { return true }
    let r1 = c1.usingColorSpace(.sRGB) ?? c1
    let r2 = c2.usingColorSpace(.sRGB) ?? c2
    return abs(r1.redComponent - r2.redComponent) < 0.01 &&
           abs(r1.greenComponent - r2.greenComponent) < 0.01 &&
           abs(r1.blueComponent - r2.blueComponent) < 0.01 &&
           abs(r1.alphaComponent - r2.alphaComponent) < 0.01
}

private func assertRangeColor(_ storage: NSAttributedString, range: NSRange, expected: NSColor, label: String) throws {
    for idx in range.location..<(range.location + range.length) {
        let actual = storage.attribute(.foregroundColor, at: idx, effectiveRange: nil) as? NSColor
        guard colorsMatch(actual, expected) else {
            throw NSError(domain: "ViewsTests", code: 100, userInfo: [NSLocalizedDescriptionKey: "\(label) at offset \(idx): expected \(expected), got \(String(describing: actual))"])
        }
    }
}

func testModalModifierStylingAllElements() throws {
    DelimiterColorManager.shared.resetToDefault()
    defer { DelimiterColorManager.shared.resetToDefault() }

    let resolver = MarkdownSyntaxResolver()
    let doc = [
        "# H1 Title",
        "- dash item",
        "* star item",
        "+ plus item",
        "1. ordered dot",
        "2) ordered paren",
        "> single quote",
        ">> nested quote",
        "> > spaced nested",
        "Inline **bold** and __ubold__ and *italic* and _uitalic_ and `code` and ~~strike~~ and [lnk](https://example.com)",
        "| colA | colB |",
        "---",
        "***",
        "___",
        "- - -",
        "* * *"
    ].joined(separator: "\n")
    let nsDoc = doc as NSString

    let modifierSamples: [(String, NSRange)] = [
        ("# ", NSRange(location: nsDoc.range(of: "# H1 Title").location, length: 2)),
        ("- ", NSRange(location: nsDoc.range(of: "- dash item").location, length: 2)),
        ("* ", NSRange(location: nsDoc.range(of: "* star item").location, length: 2)),
        ("+ ", NSRange(location: nsDoc.range(of: "+ plus item").location, length: 2)),
        ("1. ", NSRange(location: nsDoc.range(of: "1. ordered dot").location, length: 3)),
        ("2) ", NSRange(location: nsDoc.range(of: "2) ordered paren").location, length: 3)),
        ("> ", NSRange(location: nsDoc.range(of: "> single quote").location, length: 2)),
        (">> ", NSRange(location: nsDoc.range(of: ">> nested quote").location, length: 3)),
        ("> > ", NSRange(location: nsDoc.range(of: "> > spaced nested").location, length: 4)),
        ("** open", NSRange(location: nsDoc.range(of: "**bold**").location, length: 2)),
        ("** close", NSRange(location: nsDoc.range(of: "**bold**").location + 6, length: 2)),
        ("__ open", NSRange(location: nsDoc.range(of: "__ubold__").location, length: 2)),
        ("__ close", NSRange(location: nsDoc.range(of: "__ubold__").location + 7, length: 2)),
        ("* open", NSRange(location: nsDoc.range(of: "*italic*").location, length: 1)),
        ("* close", NSRange(location: nsDoc.range(of: "*italic*").location + 7, length: 1)),
        ("_ open", NSRange(location: nsDoc.range(of: "_uitalic_").location, length: 1)),
        ("_ close", NSRange(location: nsDoc.range(of: "_uitalic_").location + 8, length: 1)),
        ("` open", NSRange(location: nsDoc.range(of: "`code`").location, length: 1)),
        ("` close", NSRange(location: nsDoc.range(of: "`code`").location + 5, length: 1)),
        ("~~ open", NSRange(location: nsDoc.range(of: "~~strike~~").location, length: 2)),
        ("~~ close", NSRange(location: nsDoc.range(of: "~~strike~~").location + 8, length: 2)),
        ("[", NSRange(location: nsDoc.range(of: "[lnk](https://example.com)").location, length: 1)),
        ("](url)", NSRange(location: nsDoc.range(of: "](https://example.com)").location, length: "](https://example.com)".count)),
        ("|", NSRange(location: nsDoc.range(of: "| colA | colB |").location, length: 1)),
        ("---", nsDoc.range(of: "---")),
        ("***", nsDoc.range(of: "***")),
        ("___", nsDoc.range(of: "___")),
        ("- - -", nsDoc.range(of: "- - -")),
        ("* * *", nsDoc.range(of: "* * *"))
    ]

    for (isInsert, expectedModColor, modeName) in [
        (false, NSColor.tertiaryLabelColor, "Normal"),
        (true, NSColor.labelColor, "Insert")
    ] {
        let storage = NSMutableAttributedString(string: doc)
        resolver.renderSyntax(in: storage, activeLineIndex: nil, isInsertMode: isInsert)

        for (label, range) in modifierSamples {
            try assertRangeColor(storage, range: range, expected: expectedModColor, label: "\(modeName) modifier '\(label)'")
        }

        // Verify rich typography retained in BOTH modes
        let h1Font = storage.attribute(.font, at: nsDoc.range(of: "H1 Title").location, effectiveRange: nil) as? NSFont
        guard let hf = h1Font, hf.pointSize == 22, NSFontManager.shared.traits(of: hf).contains(.boldFontMask) else {
            throw NSError(domain: "ViewsTests", code: 101, userInfo: [NSLocalizedDescriptionKey: "\(modeName): H1 font not 22pt bold"])
        }

        let boldFont = storage.attribute(.font, at: nsDoc.range(of: "bold").location, effectiveRange: nil) as? NSFont
        guard let bf = boldFont, NSFontManager.shared.traits(of: bf).contains(.boldFontMask) else {
            throw NSError(domain: "ViewsTests", code: 102, userInfo: [NSLocalizedDescriptionKey: "\(modeName): bold font missing"])
        }

        let italicFont = storage.attribute(.font, at: nsDoc.range(of: "italic").location, effectiveRange: nil) as? NSFont
        guard let itf = italicFont, NSFontManager.shared.traits(of: itf).contains(.italicFontMask) else {
            throw NSError(domain: "ViewsTests", code: 103, userInfo: [NSLocalizedDescriptionKey: "\(modeName): italic font missing"])
        }

        let codeLoc = nsDoc.range(of: "code").location
        let codeFont = storage.attribute(.font, at: codeLoc, effectiveRange: nil) as? NSFont
        let codeBg = storage.attribute(.backgroundColor, at: codeLoc, effectiveRange: nil) as? NSColor
        guard codeFont?.isFixedPitch == true, codeBg != nil else {
            throw NSError(domain: "ViewsTests", code: 104, userInfo: [NSLocalizedDescriptionKey: "\(modeName): inline code font/background missing"])
        }
        try assertRangeColor(storage, range: NSRange(location: codeLoc, length: 4), expected: NSColor.labelColor, label: "\(modeName) code interior")

        let strikeStyle = storage.attribute(.strikethroughStyle, at: nsDoc.range(of: "strike").location, effectiveRange: nil) as? Int
        guard (strikeStyle ?? 0) != 0 else {
            throw NSError(domain: "ViewsTests", code: 105, userInfo: [NSLocalizedDescriptionKey: "\(modeName): strikethrough missing"])
        }

        let linkLoc = nsDoc.range(of: "lnk").location
        let linkUnderline = storage.attribute(.underlineStyle, at: linkLoc, effectiveRange: nil) as? Int
        guard (linkUnderline ?? 0) != 0 else {
            throw NSError(domain: "ViewsTests", code: 106, userInfo: [NSLocalizedDescriptionKey: "\(modeName): link underline missing"])
        }
        try assertRangeColor(storage, range: NSRange(location: linkLoc, length: 3), expected: NSColor.linkColor, label: "\(modeName) link title")
    }
}

func testModalModifierStylingCustomDelimiterColor() throws {
    let customColor = NSColor(calibratedRed: 0.85, green: 0.25, blue: 0.15, alpha: 1.0)
    DelimiterColorManager.shared.delimiterColor = customColor
    defer { DelimiterColorManager.shared.resetToDefault() }

    let resolver = MarkdownSyntaxResolver()
    let text = "# Title\n- item\n1. ord\n> quote\n---"
    let nsText = text as NSString

    let normalStorage = NSMutableAttributedString(string: text)
    resolver.renderSyntax(in: normalStorage, activeLineIndex: nil, isInsertMode: false)
    try assertRangeColor(normalStorage, range: nsText.range(of: "# "), expected: customColor, label: "Normal custom '# '")
    try assertRangeColor(normalStorage, range: nsText.range(of: "- "), expected: customColor, label: "Normal custom '- '")
    try assertRangeColor(normalStorage, range: nsText.range(of: "1. "), expected: customColor, label: "Normal custom '1. '")
    try assertRangeColor(normalStorage, range: nsText.range(of: "> "), expected: customColor, label: "Normal custom '> '")
    try assertRangeColor(normalStorage, range: nsText.range(of: "---"), expected: customColor, label: "Normal custom '---'")

    let insertStorage = NSMutableAttributedString(string: text)
    resolver.renderSyntax(in: insertStorage, activeLineIndex: nil, isInsertMode: true)
    try assertRangeColor(insertStorage, range: nsText.range(of: "# "), expected: NSColor.labelColor, label: "Insert custom '# '")
    try assertRangeColor(insertStorage, range: nsText.range(of: "- "), expected: NSColor.labelColor, label: "Insert custom '- '")
    try assertRangeColor(insertStorage, range: nsText.range(of: "1. "), expected: NSColor.labelColor, label: "Insert custom '1. '")
    try assertRangeColor(insertStorage, range: nsText.range(of: "> "), expected: NSColor.labelColor, label: "Insert custom '> '")
    try assertRangeColor(insertStorage, range: nsText.range(of: "---"), expected: NSColor.labelColor, label: "Insert custom '---'")
}

func testModalModifierStylingEdgeCases() throws {
    DelimiterColorManager.shared.resetToDefault()
    defer { DelimiterColorManager.shared.resetToDefault() }

    let resolver = MarkdownSyntaxResolver()
    let doc = [
        "---",
        "title: Frontmatter",
        "---",
        "  - **bold** and *italic*",
        "  10. `link`",
        "> *quoted italic*",
        "* item and *ital*",
        "***",
        "___",
        "---",
        "```swift",
        "- not a list",
        "---",
        "```",
        "3.14 pi",
        "-",
        ""
    ].joined(separator: "\n")
    let nsDoc = doc as NSString

    let storage = NSMutableAttributedString(string: doc)
    resolver.renderSyntax(in: storage, activeLineIndex: nil, isInsertMode: false)

    // 1. YAML frontmatter at line 0 must remain mono + secondaryLabelColor (not HR)
    let fmLine = NSRange(location: 0, length: 3)
    let fmFont = storage.attribute(.font, at: fmLine.location, effectiveRange: nil) as? NSFont
    guard fmFont?.isFixedPitch == true else {
        throw NSError(domain: "ViewsTests", code: 201, userInfo: [NSLocalizedDescriptionKey: "Frontmatter opening '---' should remain monospaced"])
    }
    try assertRangeColor(storage, range: fmLine, expected: NSColor.secondaryLabelColor, label: "Frontmatter opening '---'")
    let fmTitleLoc = nsDoc.range(of: "title: Frontmatter").location
    try assertRangeColor(storage, range: NSRange(location: fmTitleLoc, length: 5), expected: NSColor.secondaryLabelColor, label: "Frontmatter content")
    let fmCloseRange = nsDoc.range(of: "---", options: [], range: NSRange(location: 4, length: nsDoc.length - 4))
    try assertRangeColor(storage, range: fmCloseRange, expected: NSColor.secondaryLabelColor, label: "Frontmatter closing '---'")

    // 2. Indented list item '  - **bold** and *italic*'
    let indListRange = nsDoc.range(of: "  - ")
    try assertRangeColor(storage, range: indListRange, expected: NSColor.tertiaryLabelColor, label: "Indented unordered list marker")
    let boldWordLoc = nsDoc.range(of: "bold").location
    guard let bf = storage.attribute(.font, at: boldWordLoc, effectiveRange: nil) as? NSFont,
          NSFontManager.shared.traits(of: bf).contains(.boldFontMask) else {
        throw NSError(domain: "ViewsTests", code: 202, userInfo: [NSLocalizedDescriptionKey: "Inline bold inside indented list should remain bold"])
    }
    let italWordLoc = nsDoc.range(of: "italic").location
    guard let itf = storage.attribute(.font, at: italWordLoc, effectiveRange: nil) as? NSFont,
          NSFontManager.shared.traits(of: itf).contains(.italicFontMask) else {
        throw NSError(domain: "ViewsTests", code: 203, userInfo: [NSLocalizedDescriptionKey: "Inline italic inside indented list should remain italic"])
    }

    // 3. Indented ordered list '  10. `link`'
    try assertRangeColor(storage, range: nsDoc.range(of: "  10. "), expected: NSColor.tertiaryLabelColor, label: "Indented ordered list marker")
    let linkCodeLoc = nsDoc.range(of: "link").location
    guard (storage.attribute(.font, at: linkCodeLoc, effectiveRange: nil) as? NSFont)?.isFixedPitch == true,
          storage.attribute(.backgroundColor, at: linkCodeLoc, effectiveRange: nil) != nil else {
        throw NSError(domain: "ViewsTests", code: 204, userInfo: [NSLocalizedDescriptionKey: "Inline code inside indented ordered list missing mono/bg"])
    }
    try assertRangeColor(storage, range: NSRange(location: linkCodeLoc - 1, length: 1), expected: NSColor.tertiaryLabelColor, label: "Code open backtick in ordered list")

    // 4. Blockquote with inline italic '> *quoted italic*'
    let bqLineRange = nsDoc.range(of: "> *quoted italic*")
    try assertRangeColor(storage, range: NSRange(location: bqLineRange.location, length: 2), expected: NSColor.tertiaryLabelColor, label: "Blockquote marker")
    let qiLoc = nsDoc.range(of: "quoted italic").location
    guard let qif = storage.attribute(.font, at: qiLoc, effectiveRange: nil) as? NSFont,
          NSFontManager.shared.traits(of: qif).contains(.italicFontMask) else {
        throw NSError(domain: "ViewsTests", code: 205, userInfo: [NSLocalizedDescriptionKey: "Quoted italic should be italic"])
    }
    try assertRangeColor(storage, range: NSRange(location: qiLoc - 1, length: 1), expected: NSColor.tertiaryLabelColor, label: "Quoted italic open '*'")

    // 5. '* item and *ital*' on same line
    let starLineRange = nsDoc.range(of: "* item and *ital*")
    try assertRangeColor(storage, range: NSRange(location: starLineRange.location, length: 2), expected: NSColor.tertiaryLabelColor, label: "Star list marker")
    let itemWordLoc = nsDoc.range(of: "item and").location
    guard let itemFont = storage.attribute(.font, at: itemWordLoc, effectiveRange: nil) as? NSFont,
          !NSFontManager.shared.traits(of: itemFont).contains(.italicFontMask) else {
        throw NSError(domain: "ViewsTests", code: 206, userInfo: [NSLocalizedDescriptionKey: "'item and' must NOT be italic"])
    }
    try assertRangeColor(storage, range: NSRange(location: itemWordLoc, length: 4), expected: NSColor.labelColor, label: "Star list content")
    let ital2Loc = nsDoc.range(of: "ital*").location
    guard let ital2Font = storage.attribute(.font, at: ital2Loc, effectiveRange: nil) as? NSFont,
          NSFontManager.shared.traits(of: ital2Font).contains(.italicFontMask) else {
        throw NSError(domain: "ViewsTests", code: 207, userInfo: [NSLocalizedDescriptionKey: "'*ital*' should be italic"])
    }

    // 6. Horizontal rules '***', '___', and body '---' NOT italic/bold and styled as modifierColor
    for hr in ["***", "___"] {
        let r = nsDoc.range(of: hr)
        try assertRangeColor(storage, range: r, expected: NSColor.tertiaryLabelColor, label: "HR '\(hr)'")
        let hrFont = storage.attribute(.font, at: r.location, effectiveRange: nil) as? NSFont
        let traits = hrFont.map { NSFontManager.shared.traits(of: $0) } ?? []
        guard !traits.contains(.italicFontMask) && !traits.contains(.boldFontMask) else {
            throw NSError(domain: "ViewsTests", code: 208, userInfo: [NSLocalizedDescriptionKey: "HR '\(hr)' must not be italic/bold"])
        }
    }
    let bodyHrSearchStart = nsDoc.range(of: "___").location + 3
    let bodyHrRange = nsDoc.range(of: "---", options: [], range: NSRange(location: bodyHrSearchStart, length: nsDoc.length - bodyHrSearchStart))
    try assertRangeColor(storage, range: bodyHrRange, expected: NSColor.tertiaryLabelColor, label: "Body HR '---'")

    // 7. Fenced code block fence stays secondaryLabelColor; interior stays labelColor + mono (NOT dimmed)
    let fenceRange = nsDoc.range(of: "```swift")
    try assertRangeColor(storage, range: fenceRange, expected: NSColor.secondaryLabelColor, label: "Code fence")
    let insideListRange = nsDoc.range(of: "- not a list")
    try assertRangeColor(storage, range: insideListRange, expected: NSColor.labelColor, label: "Code block interior '- not a list'")
    let insideFont = storage.attribute(.font, at: insideListRange.location, effectiveRange: nil) as? NSFont
    guard insideFont?.isFixedPitch == true else {
        throw NSError(domain: "ViewsTests", code: 209, userInfo: [NSLocalizedDescriptionKey: "Code block interior must be monospace"])
    }
    let insideHrRange = nsDoc.range(of: "---", options: [], range: NSRange(location: insideListRange.location, length: nsDoc.length - insideListRange.location))
    try assertRangeColor(storage, range: insideHrRange, expected: NSColor.labelColor, label: "Code block interior '---'")

    // 8. '3.14 pi' and lone '-' must NOT be treated as list markers
    try assertRangeColor(storage, range: nsDoc.range(of: "3.14 pi"), expected: NSColor.labelColor, label: "Decimal '3.14 pi'")
    let loneDashSearchStart = nsDoc.range(of: "3.14 pi").location + 7
    let loneDashRange = nsDoc.range(of: "-", options: [], range: NSRange(location: loneDashSearchStart, length: nsDoc.length - loneDashSearchStart))
    try assertRangeColor(storage, range: loneDashRange, expected: NSColor.labelColor, label: "Lone '-'")
}

func testVimMDTextViewModalTransitionUpdatesModifierColors() throws {
    DelimiterColorManager.shared.resetToDefault()
    defer { DelimiterColorManager.shared.resetToDefault() }

    let content = "# Heading\n- bullet **bold**\n1. item `code`\n> quote\n---"
    let nsContent = content as NSString
    let textView = VimMDTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    textView.documentSyntaxType = .markdown
    let session = VimSession(initialText: content)
    textView.session = session

    guard let storage = textView.textStorage else {
        throw NSError(domain: "ViewsTests", code: 300, userInfo: [NSLocalizedDescriptionKey: "textStorage is nil"])
    }

    let checkModes: [(String, NSColor)] = [
        ("Normal", NSColor.tertiaryLabelColor),
        ("Insert", NSColor.labelColor),
        ("NormalAfterInsert", NSColor.tertiaryLabelColor),
        ("Replace", NSColor.labelColor),
        ("NormalAfterReplace", NSColor.tertiaryLabelColor),
        ("Visual", NSColor.tertiaryLabelColor),
        ("NormalAfterVisual", NSColor.tertiaryLabelColor)
    ]

    for (step, expectedColor) in checkModes {
        switch step {
        case "Insert": session.feedKeys("i")
        case "NormalAfterInsert": session.feedKeys("\u{1b}")
        case "Replace": session.feedKeys("R")
        case "NormalAfterReplace": session.feedKeys("\u{1b}")
        case "Visual": session.feedKeys("v")
        case "NormalAfterVisual": session.feedKeys("\u{1b}")
        default: break
        }
        guard textView.string == content else {
            throw NSError(domain: "ViewsTests", code: 301, userInfo: [NSLocalizedDescriptionKey: "\(step): buffer text altered unexpectedly"])
        }
        try assertRangeColor(storage, range: nsContent.range(of: "# "), expected: expectedColor, label: "\(step) '# '")
        try assertRangeColor(storage, range: nsContent.range(of: "- "), expected: expectedColor, label: "\(step) '- '")
        try assertRangeColor(storage, range: NSRange(location: nsContent.range(of: "**bold**").location, length: 2), expected: expectedColor, label: "\(step) '**'")
        try assertRangeColor(storage, range: nsContent.range(of: "1. "), expected: expectedColor, label: "\(step) '1. '")
        try assertRangeColor(storage, range: NSRange(location: nsContent.range(of: "`code`").location, length: 1), expected: expectedColor, label: "\(step) '`'")
        try assertRangeColor(storage, range: nsContent.range(of: "> "), expected: expectedColor, label: "\(step) '> '")
        try assertRangeColor(storage, range: nsContent.range(of: "---"), expected: expectedColor, label: "\(step) '---'")
    }
}

func testCommonMarkDelimiterEdgeCases() throws {
    let resolver = MarkdownSyntaxResolver()

    // 1. CommonMark italic edge case: '*this is not italic, but *this* is'
    let italicEdgeText = "*this is not italic, but *this* is"
    let italicDelims = resolver.extractDelimiters(from: italicEdgeText)
    guard italicDelims.count == 1, italicDelims[0].type == .italic else {
        throw NSError(domain: "ViewsTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Expected exactly 1 italic delimiter for edge case, got \(italicDelims.count)"])
    }
    let matchedItalic = (italicEdgeText as NSString).substring(with: italicDelims[0].range)
    guard matchedItalic == "*this*" else {
        throw NSError(domain: "ViewsTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Expected match '*this*', got '\(matchedItalic)'"])
    }

    // Test in renderSyntax
    let storageItalic = NSMutableAttributedString(string: italicEdgeText)
    resolver.renderSyntax(in: storageItalic, activeLineIndex: nil, isInsertMode: false)

    let nonItalicOffset = (italicEdgeText as NSString).range(of: "this is not italic").location
    let nonItalicFont = storageItalic.attribute(.font, at: nonItalicOffset, effectiveRange: nil) as? NSFont
    guard let nif = nonItalicFont, !NSFontManager.shared.traits(of: nif).contains(.italicFontMask) else {
        throw NSError(domain: "ViewsTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "'this is not italic' must NOT have italic font"])
    }

    let actualItalicOffset = (italicEdgeText as NSString).range(of: "this* is").location
    let actualItalicFont = storageItalic.attribute(.font, at: actualItalicOffset, effectiveRange: nil) as? NSFont
    guard let aif = actualItalicFont, NSFontManager.shared.traits(of: aif).contains(.italicFontMask) else {
        throw NSError(domain: "ViewsTests", code: 4, userInfo: [NSLocalizedDescriptionKey: "'*this*' must have italic font"])
    }

    // 2. CommonMark bold edge case: '**this is not bold, but **this** is'
    let boldEdgeText = "**this is not bold, but **this** is"
    let boldDelims = resolver.extractDelimiters(from: boldEdgeText)
    guard boldDelims.count == 1, boldDelims[0].type == .bold else {
        throw NSError(domain: "ViewsTests", code: 5, userInfo: [NSLocalizedDescriptionKey: "Expected exactly 1 bold delimiter for edge case, got \(boldDelims.count)"])
    }
    let matchedBold = (boldEdgeText as NSString).substring(with: boldDelims[0].range)
    guard matchedBold == "**this**" else {
        throw NSError(domain: "ViewsTests", code: 6, userInfo: [NSLocalizedDescriptionKey: "Expected match '**this**', got '\(matchedBold)'"])
    }
}

print("=== MarkdownSyntax Unit Tests ===")
var total = 0
var passed = 0

let tests: [(String, () throws -> Void)] = [
    ("testHeaderDelimiterExtraction", testHeaderDelimiterExtraction),
    ("testEmphasisAndInlineCodeDelimiters", testEmphasisAndInlineCodeDelimiters),
    ("testLinkDelimiterExtraction", testLinkDelimiterExtraction),
    ("testStyledAttributedStringConcealmentToggle", testStyledAttributedStringConcealmentToggle),
    ("testViewportScrollCompensation", testViewportScrollCompensation),
    ("testEmptyStringHandling", testEmptyStringHandling),
    ("testMalformedMarkdown", testMalformedMarkdown),
    ("testItalicAndStrikethroughDelimiters", testItalicAndStrikethroughDelimiters),
    ("testRenderSyntaxHeaders", testRenderSyntaxHeaders),
    ("testRenderSyntaxInlineSpans", testRenderSyntaxInlineSpans),
    ("testRenderSyntaxInsertModeActiveLineFormattingPermanent", testRenderSyntaxInsertModeActiveLineFormattingPermanent),
    ("testModalModifierStylingAllElements", testModalModifierStylingAllElements),
    ("testModalModifierStylingCustomDelimiterColor", testModalModifierStylingCustomDelimiterColor),
    ("testModalModifierStylingEdgeCases", testModalModifierStylingEdgeCases),
    ("testVimMDTextViewModalTransitionUpdatesModifierColors", testVimMDTextViewModalTransitionUpdatesModifierColors),
    ("testCommonMarkDelimiterEdgeCases", testCommonMarkDelimiterEdgeCases)
]

for (name, test) in tests {
    total += 1
    if runTest(name: name, test: test) {
        passed += 1
    }
}

print("Result: \(passed)/\(total) tests passed.")
if passed != total {
    exit(1)
}
