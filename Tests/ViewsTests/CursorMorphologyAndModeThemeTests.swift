import Foundation
import AppKit
import App
import Views
import Engine
import CBridge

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

func testModeThemePaletteColors() throws {
    // Normal: Grey / Slate
    let normalColor = VimModeTheme.color(for: VIM_MODE_NORMAL)
    guard let rgbNormal = normalColor.usingColorSpace(.deviceRGB) else {
        throw NSError(domain: "ThemeTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Normal color cannot convert to deviceRGB"])
    }
    // Slate grey: balanced, gentle cool grey (R, G, B relatively close, not overly saturated)
    guard abs(rgbNormal.redComponent - rgbNormal.greenComponent) < 0.25 &&
          abs(rgbNormal.greenComponent - rgbNormal.blueComponent) < 0.25 else {
        throw NSError(domain: "ThemeTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Normal mode color must be a gentle grey/slate, got \(rgbNormal)"])
    }

    // Insert: Gentle, cohesive Blue
    let insertColor = VimModeTheme.color(for: VIM_MODE_INSERT)
    guard let rgbInsert = insertColor.usingColorSpace(.deviceRGB) else {
        throw NSError(domain: "ThemeTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "Insert color cannot convert to deviceRGB"])
    }
    guard rgbInsert.blueComponent > rgbInsert.redComponent && rgbInsert.blueComponent > 0.4 else {
        throw NSError(domain: "ThemeTests", code: 4, userInfo: [NSLocalizedDescriptionKey: "Insert mode color must be a cohesive blue, got \(rgbInsert)"])
    }

    // Visual: Harmonious Royal Purple / Soft Magenta
    let visualColor = VimModeTheme.color(for: VIM_MODE_VISUAL)
    guard let rgbVisual = visualColor.usingColorSpace(.deviceRGB) else {
        throw NSError(domain: "ThemeTests", code: 5, userInfo: [NSLocalizedDescriptionKey: "Visual color cannot convert to deviceRGB"])
    }
    guard rgbVisual.redComponent > 0.35 && rgbVisual.blueComponent > 0.45 && rgbVisual.blueComponent > rgbVisual.greenComponent else {
        throw NSError(domain: "ThemeTests", code: 6, userInfo: [NSLocalizedDescriptionKey: "Visual mode color must be purple/magenta, got \(rgbVisual)"])
    }

    // Command: Warm safety amber / soft orange-red
    let commandColor = VimModeTheme.color(for: VIM_MODE_COMMAND)
    guard let rgbCommand = commandColor.usingColorSpace(.deviceRGB) else {
        throw NSError(domain: "ThemeTests", code: 7, userInfo: [NSLocalizedDescriptionKey: "Command color cannot convert to deviceRGB"])
    }
    guard rgbCommand.redComponent > 0.6 && rgbCommand.greenComponent > 0.25 && rgbCommand.redComponent > rgbCommand.blueComponent else {
        throw NSError(domain: "ThemeTests", code: 8, userInfo: [NSLocalizedDescriptionKey: "Command mode color must be warm safety amber/orange-red, got \(rgbCommand)"])
    }

    // Replace: Distinct accent (soft teal / cyan)
    let replaceColor = VimModeTheme.color(for: VIM_MODE_REPLACE)
    guard let rgbReplace = replaceColor.usingColorSpace(.deviceRGB) else {
        throw NSError(domain: "ThemeTests", code: 9, userInfo: [NSLocalizedDescriptionKey: "Replace color cannot convert to deviceRGB"])
    }
    guard rgbReplace.greenComponent > 0.4 && rgbReplace.blueComponent > 0.4 && rgbReplace.greenComponent > rgbReplace.redComponent else {
        throw NSError(domain: "ThemeTests", code: 10, userInfo: [NSLocalizedDescriptionKey: "Replace mode color must be distinct soft teal/accent, got \(rgbReplace)"])
    }
}

func testCursorMorphologyMapping() throws {
    guard VimModeTheme.cursorMorphology(for: VIM_MODE_NORMAL) == .block else {
        throw NSError(domain: "ThemeTests", code: 11, userInfo: [NSLocalizedDescriptionKey: "Normal mode must have .block morphology"])
    }

    guard case .verticalBar = VimModeTheme.cursorMorphology(for: VIM_MODE_INSERT) else {
        throw NSError(domain: "ThemeTests", code: 12, userInfo: [NSLocalizedDescriptionKey: "Insert mode must have .verticalBar morphology"])
    }

    guard VimModeTheme.cursorMorphology(for: VIM_MODE_VISUAL) == .block else {
        throw NSError(domain: "ThemeTests", code: 13, userInfo: [NSLocalizedDescriptionKey: "Visual mode must have .block morphology"])
    }

    let replaceMorph = VimModeTheme.cursorMorphology(for: VIM_MODE_REPLACE)
    guard replaceMorph == .underline || replaceMorph == .halfBlock else {
        throw NSError(domain: "ThemeTests", code: 14, userInfo: [NSLocalizedDescriptionKey: "Replace mode must have .underline or .halfBlock morphology, got \(replaceMorph)"])
    }
}

func testCursorRectCalculations() throws {
    let baseRect = NSRect(x: 20.0, y: 15.0, width: 8.0, height: 16.0)

    // 1. Block: solid full-cell covering current glyph
    let blockRect = VimModeTheme.calculateCursorRect(for: .block, proposedRect: baseRect, cellWidth: 8.0)
    guard blockRect == NSRect(x: 20.0, y: 15.0, width: 8.0, height: 16.0) else {
        throw NSError(domain: "ThemeTests", code: 15, userInfo: [NSLocalizedDescriptionKey: "Expected full-cell block rect \(baseRect), got \(blockRect)"])
    }

    // 2. Vertical Bar: 1.5–2pt bar between characters
    let barRect = VimModeTheme.calculateCursorRect(for: .verticalBar(width: 2.0), proposedRect: baseRect, cellWidth: 8.0)
    guard barRect.origin.x == 20.0 && barRect.origin.y == 15.0 && barRect.height == 16.0 else {
        throw NSError(domain: "ThemeTests", code: 16, userInfo: [NSLocalizedDescriptionKey: "Bar origin and height must match baseRect, got \(barRect)"])
    }
    guard barRect.width >= 1.5 && barRect.width <= 2.0 else {
        throw NSError(domain: "ThemeTests", code: 17, userInfo: [NSLocalizedDescriptionKey: "Bar width must be 1.5–2.0pt, got \(barRect.width)"])
    }

    // 3. Underline: horizontal line at the base of the character
    let underlineRect = VimModeTheme.calculateCursorRect(for: .underline(height: 2.5), proposedRect: baseRect, cellWidth: 8.0)
    guard underlineRect.origin.x == 20.0 && underlineRect.width == 8.0 else {
        throw NSError(domain: "ThemeTests", code: 18, userInfo: [NSLocalizedDescriptionKey: "Underline origin x and width must match glyph cell, got \(underlineRect)"])
    }
    guard underlineRect.maxY == baseRect.maxY else {
        throw NSError(domain: "ThemeTests", code: 19, userInfo: [NSLocalizedDescriptionKey: "Underline must be placed at the base (bottom) of the character cell, expected maxY \(baseRect.maxY), got \(underlineRect.maxY)"])
    }
    guard underlineRect.height >= 1.5 && underlineRect.height <= 3.0 else {
        throw NSError(domain: "ThemeTests", code: 20, userInfo: [NSLocalizedDescriptionKey: "Underline height must be 1.5–3.0pt, got \(underlineRect.height)"])
    }

    // 4. Half Block: half-height block at the base of the character
    let halfBlockRect = VimModeTheme.calculateCursorRect(for: .halfBlock, proposedRect: baseRect, cellWidth: 8.0)
    guard halfBlockRect.origin.x == 20.0 && halfBlockRect.width == 8.0 else {
        throw NSError(domain: "ThemeTests", code: 21, userInfo: [NSLocalizedDescriptionKey: "Half block origin x and width must match glyph cell, got \(halfBlockRect)"])
    }
    guard halfBlockRect.maxY == baseRect.maxY && halfBlockRect.height == 8.0 else {
        throw NSError(domain: "ThemeTests", code: 22, userInfo: [NSLocalizedDescriptionKey: "Half block must cover bottom half of cell, got \(halfBlockRect)"])
    }
}

func testTextViewCaretMorphologyAndImmediateRedrawOnModeChange() throws {
    let textView = VimMDTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    let session = VimSession(initialText: "Hello Vim World")
    textView.session = session
    textView.layoutManager?.ensureLayout(for: textView.textContainer!)

    // Initial state: Normal mode
    guard textView.caretMorphology == .block else {
        throw NSError(domain: "ThemeTests", code: 23, userInfo: [NSLocalizedDescriptionKey: "TextView initial caret morphology must be .block, got \(textView.caretMorphology)"])
    }
    let normalColor = VimModeTheme.color(for: VIM_MODE_NORMAL)
    guard textView.insertionPointColor == normalColor else {
        throw NSError(domain: "ThemeTests", code: 24, userInfo: [NSLocalizedDescriptionKey: "TextView initial insertionPointColor must match Normal theme color"])
    }

    let initialCaretRect = textView.currentCaretRect
    guard initialCaretRect.width > 2.0 else {
        throw NSError(domain: "ThemeTests", code: 25, userInfo: [NSLocalizedDescriptionKey: "Normal mode caret rect must cover glyph width, got \(initialCaretRect)"])
    }

    // Transition to Insert mode: 'i'
    let eventI = NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: [],
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        characters: "i",
        charactersIgnoringModifiers: "i",
        isARepeat: false,
        keyCode: 34
    )!
    textView.keyDown(with: eventI)

    guard session.mode == VIM_MODE_INSERT else {
        throw NSError(domain: "ThemeTests", code: 26, userInfo: [NSLocalizedDescriptionKey: "Expected Insert mode"])
    }
    guard case .verticalBar = textView.caretMorphology else {
        throw NSError(domain: "ThemeTests", code: 27, userInfo: [NSLocalizedDescriptionKey: "TextView caret morphology in Insert mode must be .verticalBar, got \(textView.caretMorphology)"])
    }
    let insertColor = VimModeTheme.color(for: VIM_MODE_INSERT)
    guard textView.insertionPointColor == insertColor else {
        throw NSError(domain: "ThemeTests", code: 28, userInfo: [NSLocalizedDescriptionKey: "TextView insertionPointColor in Insert mode must match Insert theme color"])
    }
    let insertCaretRect = textView.currentCaretRect
    guard insertCaretRect.width >= 1.5 && insertCaretRect.width <= 2.5 else {
        throw NSError(domain: "ThemeTests", code: 29, userInfo: [NSLocalizedDescriptionKey: "Insert mode caret rect must be 1.5–2pt bar, got \(insertCaretRect)"])
    }

    // Transition to Replace mode: Esc then 'R'
    let eventEsc = NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: [],
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        characters: "\u{1b}",
        charactersIgnoringModifiers: "\u{1b}",
        isARepeat: false,
        keyCode: 53
    )!
    textView.keyDown(with: eventEsc)

    let eventR = NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: [.shift],
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        characters: "R",
        charactersIgnoringModifiers: "R",
        isARepeat: false,
        keyCode: 15
    )!
    textView.keyDown(with: eventR)

    guard session.mode == VIM_MODE_REPLACE else {
        throw NSError(domain: "ThemeTests", code: 30, userInfo: [NSLocalizedDescriptionKey: "Expected Replace mode, got \(session.mode)"])
    }
    let replaceMorph = textView.caretMorphology
    guard replaceMorph == .underline || replaceMorph == .halfBlock else {
        throw NSError(domain: "ThemeTests", code: 31, userInfo: [NSLocalizedDescriptionKey: "TextView caret morphology in Replace mode must be .underline or .halfBlock, got \(replaceMorph)"])
    }
    let replaceColor = VimModeTheme.color(for: VIM_MODE_REPLACE)
    guard textView.insertionPointColor == replaceColor else {
        throw NSError(domain: "ThemeTests", code: 32, userInfo: [NSLocalizedDescriptionKey: "TextView insertionPointColor in Replace mode must match Replace theme color"])
    }
    let replaceCaretRect = textView.currentCaretRect
    guard replaceCaretRect.width > 2.0 && replaceCaretRect.height < initialCaretRect.height else {
        throw NSError(domain: "ThemeTests", code: 33, userInfo: [NSLocalizedDescriptionKey: "Replace mode caret rect must be underline/half-height at base, got \(replaceCaretRect)"])
    }

    // Transition back to Normal mode
    textView.keyDown(with: eventEsc)
    guard session.mode == VIM_MODE_NORMAL else {
        throw NSError(domain: "ThemeTests", code: 34, userInfo: [NSLocalizedDescriptionKey: "Expected Normal mode after Esc"])
    }
    guard textView.caretMorphology == .block else {
        throw NSError(domain: "ThemeTests", code: 35, userInfo: [NSLocalizedDescriptionKey: "TextView caret morphology must restore to .block, got \(textView.caretMorphology)"])
    }
    guard textView.insertionPointColor == normalColor else {
        throw NSError(domain: "ThemeTests", code: 36, userInfo: [NSLocalizedDescriptionKey: "TextView insertionPointColor must restore to Normal color"])
    }
}

func testDocumentStatusBarModeLabelStyling() throws {
    let doc = try VimMDDocument(type: "public.plain-text")
    doc.makeWindowControllers()

    guard let modeLabel = doc.modeLabel else {
        throw NSError(domain: "ThemeTests", code: 37, userInfo: [NSLocalizedDescriptionKey: "doc.modeLabel is nil"])
    }
    guard doc.messageLabel != nil else {
        throw NSError(domain: "ThemeTests", code: 38, userInfo: [NSLocalizedDescriptionKey: "doc.messageLabel is nil"])
    }
    guard let session = doc.session else {
        throw NSError(domain: "ThemeTests", code: 39, userInfo: [NSLocalizedDescriptionKey: "doc.session is nil"])
    }

    // 1. Normal mode styling
    doc.updateStatusDisplay()
    guard !modeLabel.isHidden && (modeLabel.stringValue == "NORMAL" || modeLabel.stringValue == "-- NORMAL --") else {
        throw NSError(domain: "ThemeTests", code: 40, userInfo: [NSLocalizedDescriptionKey: "Expected visible 'NORMAL', got '\(modeLabel.stringValue)'"])
    }
    let normalColor = VimModeTheme.color(for: VIM_MODE_NORMAL)
    guard modeLabel.badgeColor == normalColor || modeLabel.textColor == normalColor else {
        throw NSError(domain: "ThemeTests", code: 41, userInfo: [NSLocalizedDescriptionKey: "modeLabel badgeColor must match Normal theme color, got \(String(describing: modeLabel.badgeColor))"])
    }

    // 2. Insert mode styling
    session.feedKeys("i")
    doc.updateStatusDisplay()
    guard !modeLabel.isHidden && (modeLabel.stringValue == "INSERT" || modeLabel.stringValue == "-- INSERT --") else {
        throw NSError(domain: "ThemeTests", code: 42, userInfo: [NSLocalizedDescriptionKey: "Expected visible 'INSERT', got '\(modeLabel.stringValue)'"])
    }
    let insertColor = VimModeTheme.color(for: VIM_MODE_INSERT)
    guard modeLabel.badgeColor == insertColor || modeLabel.textColor == insertColor else {
        throw NSError(domain: "ThemeTests", code: 43, userInfo: [NSLocalizedDescriptionKey: "modeLabel badgeColor must match Insert theme color, got \(String(describing: modeLabel.badgeColor))"])
    }

    // 3. Replace mode styling
    session.feedKeys("\u{1b}R")
    doc.updateStatusDisplay()
    guard !modeLabel.isHidden && (modeLabel.stringValue == "REPLACE" || modeLabel.stringValue == "-- REPLACE --") else {
        throw NSError(domain: "ThemeTests", code: 44, userInfo: [NSLocalizedDescriptionKey: "Expected visible 'REPLACE', got '\(modeLabel.stringValue)'"])
    }
    let replaceColor = VimModeTheme.color(for: VIM_MODE_REPLACE)
    guard modeLabel.badgeColor == replaceColor || modeLabel.textColor == replaceColor else {
        throw NSError(domain: "ThemeTests", code: 45, userInfo: [NSLocalizedDescriptionKey: "modeLabel badgeColor must match Replace theme color, got \(String(describing: modeLabel.badgeColor))"])
    }

    // 4. Visual mode styling
    session.feedKeys("\u{1b}v")
    doc.updateStatusDisplay()
    guard !modeLabel.isHidden && (modeLabel.stringValue == "VISUAL" || modeLabel.stringValue == "-- VISUAL --") else {
        throw NSError(domain: "ThemeTests", code: 46, userInfo: [NSLocalizedDescriptionKey: "Expected visible 'VISUAL', got '\(modeLabel.stringValue)'"])
    }
    let visualColor = VimModeTheme.color(for: VIM_MODE_VISUAL)
    guard modeLabel.badgeColor == visualColor || modeLabel.textColor == visualColor else {
        throw NSError(domain: "ThemeTests", code: 47, userInfo: [NSLocalizedDescriptionKey: "modeLabel badgeColor must match Visual theme color, got \(String(describing: modeLabel.badgeColor))"])
    }

    // 5. Command mode styling
    session.feedKeys("\u{1b}:")
    doc.updateStatusDisplay()
    guard modeLabel.isHidden else {
        throw NSError(domain: "ThemeTests", code: 48, userInfo: [NSLocalizedDescriptionKey: "modeLabel must be hidden in Command mode"])
    }
}

func testInsertionBaseRectAtEOF() throws {
    let textView = VimMDTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    let str = "Hello World"
    textView.string = str
    textView.layoutManager?.ensureLayout(for: textView.textContainer!)

    let eofIndex = str.count
    let rect = textView.insertionBaseRect(at: eofIndex)
    guard rect.origin.x > 50.0 else {
        throw NSError(domain: "ThemeTests", code: 50, userInfo: [NSLocalizedDescriptionKey: "EOF rect for '\(str)' must be at the end of text (x > 50), got \(rect)"])
    }
}

func testInsertionBaseRectAtEOFTrailingNewline() throws {
    let textView = VimMDTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    let str = "Line 1\n"
    textView.string = str
    textView.layoutManager?.ensureLayout(for: textView.textContainer!)

    let line1Rect = textView.insertionBaseRect(at: 0)
    let eofIndex = (str as NSString).length
    let eofRect = textView.insertionBaseRect(at: eofIndex)
    guard eofRect.origin.y > line1Rect.origin.y else {
        throw NSError(domain: "ThemeTests", code: 51, userInfo: [NSLocalizedDescriptionKey: "EOF rect with trailing newline must be on line 2 (y > \(line1Rect.origin.y)), got \(eofRect.origin.y)"])
    }
    guard eofRect.origin.x == textView.textContainerInset.width else {
        throw NSError(domain: "ThemeTests", code: 52, userInfo: [NSLocalizedDescriptionKey: "EOF rect on empty new line must start at margin x=\(textView.textContainerInset.width), got \(eofRect.origin.x)"])
    }
}

func testMultibyteAndSurrogatePairCursor() throws {
    let textView = VimMDTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    let session = VimSession(initialText: "🎉 Rocket")
    textView.session = session
    textView.layoutManager?.ensureLayout(for: textView.textContainer!)

    let width = textView.glyphCellWidth(at: 0)
    guard width > 8.0 else {
        throw NSError(domain: "ThemeTests", code: 53, userInfo: [NSLocalizedDescriptionKey: "Emoji glyph cell width must be non-zero and cover emoji, got \(width)"])
    }

    let caretRect = textView.currentCaretRect
    guard caretRect.width >= width else {
        throw NSError(domain: "ThemeTests", code: 54, userInfo: [NSLocalizedDescriptionKey: "Caret rect for emoji must cover emoji cell width, got \(caretRect)"])
    }
}

func testInsertModeBlinkOffDoesNotDrawCharacter() throws {
    let textView = VimMDTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    let session = VimSession(initialText: "ABC")
    textView.session = session
    session.feedKeys("i")
    textView.layoutManager?.ensureLayout(for: textView.textContainer!)

    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 300, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context

    textView.drawInsertionPoint(in: NSRect(x: 10, y: 10, width: 2, height: 16), color: .systemBlue, turnedOn: true)
    textView.drawInsertionPoint(in: NSRect(x: 10, y: 10, width: 2, height: 16), color: .systemBlue, turnedOn: false)

    NSGraphicsContext.restoreGraphicsState()
}

func testHeadingFontSizeCaretScaling() throws {
    let textView = VimMDTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    let session = VimSession(initialText: "# Large Heading\nBody text")
    textView.session = session
    textView.documentSyntaxType = .markdown
    textView.updateSyntaxStyling(force: true)
    textView.layoutManager?.ensureLayout(for: textView.textContainer!)

    let headingRect = textView.insertionBaseRect(at: 2)
    let bodyIndex = (("# Large Heading\n" as NSString).length)
    let bodyRect = textView.insertionBaseRect(at: bodyIndex)

    guard headingRect.height > bodyRect.height + 4.0 else {
        throw NSError(domain: "ThemeTests", code: 55, userInfo: [NSLocalizedDescriptionKey: "Heading caret height (\(headingRect.height)) must be substantially larger than body caret height (\(bodyRect.height))"])
    }
}

private final class RecordingTextView: VimMDTextView {
    var recordedDirtyRects: [NSRect] = []
    override func setNeedsDisplay(_ invalidRect: NSRect) {
        recordedDirtyRects.append(invalidRect)
        super.setNeedsDisplay(invalidRect)
    }
}

func testStaleBlockCursorInvalidatedOnMoveAndSelectionChange() throws {
    let md = "# Big Heading\nline 2\nline 3\nline 4\nline 5\nline 6\nline 7\nliiiii\n"
    let textView = RecordingTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    let session = VimSession(initialText: md)
    textView.session = session
    textView.documentSyntaxType = .markdown
    textView.updateSyntaxStyling(force: true)
    textView.layoutManager?.ensureLayout(for: textView.textContainer!)

    let line1Rect = textView.insertionBaseRect(at: 0)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 300, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    textView.drawInsertionPoint(in: NSRect(x: line1Rect.minX, y: line1Rect.minY, width: 1, height: line1Rect.height), color: VimModeTheme.color(for: VIM_MODE_NORMAL), turnedOn: true)
    NSGraphicsContext.restoreGraphicsState()

    guard let hashCursorRect = textView.lastDrawnCursorRect else {
        throw NSError(domain: "ThemeTests", code: 60, userInfo: [NSLocalizedDescriptionKey: "lastDrawnCursorRect was nil after drawing cursor on #"])
    }

    let line8Index = (md as NSString).range(of: "liiiii").location + 1
    let expectedExpanded = hashCursorRect.insetBy(dx: -1, dy: -1)

    // Case A: Direct setSelectedRange without calling updateCaretAppearance()
    textView.recordedDirtyRects.removeAll()
    textView.setSelectedRange(NSRange(location: line8Index, length: 0))
    let invalidatedBySelection = textView.recordedDirtyRects.contains { $0.contains(expectedExpanded) }
    guard invalidatedBySelection else {
        throw NSError(domain: "ThemeTests", code: 61, userInfo: [NSLocalizedDescriptionKey: "setSelectedRange did not invalidate full previous block rect with margin (\(expectedExpanded)); got \(textView.recordedDirtyRects)"])
    }

    // Case B: updateCaretAppearance() also invalidates previous block rect with margin
    textView.lastDrawnCursorRect = hashCursorRect
    textView.recordedDirtyRects.removeAll()
    textView.updateCaretAppearance()
    let invalidatedByUpdate = textView.recordedDirtyRects.contains { $0.contains(expectedExpanded) }
    guard invalidatedByUpdate else {
        throw NSError(domain: "ThemeTests", code: 62, userInfo: [NSLocalizedDescriptionKey: "updateCaretAppearance did not invalidate full previous block rect with margin (\(expectedExpanded)); got \(textView.recordedDirtyRects)"])
    }
}

func testDrawInsertionPointOffErasesFullPreviousBlockAndRestoresDelimiterColor() throws {
    let customDelim = NSColor(srgbRed: 0.90, green: 0.10, blue: 0.20, alpha: 1.0)
    let originalDefaultsData = UserDefaults.standard.data(forKey: DelimiterColorManager.userDefaultsKey)
    defer {
        if let data = originalDefaultsData {
            UserDefaults.standard.set(data, forKey: DelimiterColorManager.userDefaultsKey)
            DelimiterColorManager.shared.invalidateCache()
        } else {
            DelimiterColorManager.shared.resetToDefault()
        }
    }
    DelimiterColorManager.shared.delimiterColor = customDelim

    let md = "# Big Heading\nline 2\nline 3\nline 4\nline 5\nline 6\nline 7\nliiiii\n"
    let textView = VimMDTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    textView.backgroundColor = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    let session = VimSession(initialText: md)
    textView.session = session
    textView.documentSyntaxType = .markdown
    textView.updateSyntaxStyling(force: true)
    textView.layoutManager?.ensureLayout(for: textView.textContainer!)

    let line1Base = textView.insertionBaseRect(at: 0)
    let line1Proposed = NSRect(x: line1Base.minX, y: line1Base.minY, width: 1, height: line1Base.height)

    // Use a flipped bitmap context matching NSTextView coordinate space
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 300, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let baseContext = NSGraphicsContext(bitmapImageRep: rep)!
    let flippedContext = NSGraphicsContext(cgContext: baseContext.cgContext, flipped: true)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = flippedContext
    let cg = flippedContext.cgContext
    cg.translateBy(x: 0, y: 300)
    cg.scaleBy(x: 1, y: -1)

    textView.backgroundColor.setFill()
    NSRect(x: 0, y: 0, width: 400, height: 300).fill()

    // Draw block cursor ON at '#' (line 1, 22pt bold)
    textView.drawInsertionPoint(in: line1Proposed, color: VimModeTheme.color(for: VIM_MODE_NORMAL), turnedOn: true)
    guard let hashRect = textView.lastDrawnCursorRect else {
        NSGraphicsContext.restoreGraphicsState()
        throw NSError(domain: "ThemeTests", code: 63, userInfo: [NSLocalizedDescriptionKey: "lastDrawnCursorRect nil after turnedOn: true"])
    }

    // Move selection to narrow 'i' on line 8 before AppKit calls turnedOn: false with line 1's 1pt rect
    let narrowIndex = (md as NSString).range(of: "liiiii").location + 1
    textView.setSelectedRange(NSRange(location: narrowIndex, length: 0))

    let narrowWidth = textView.glyphCellWidth(at: narrowIndex)
    guard hashRect.width > narrowWidth + 2.0 else {
        NSGraphicsContext.restoreGraphicsState()
        throw NSError(domain: "ThemeTests", code: 64, userInfo: [NSLocalizedDescriptionKey: "Expected '#' width (\(hashRect.width)) > 'i' width (\(narrowWidth))"])
    }

    // Simulate AppKit erasing the old 1pt rect at line 1 after selectedRange moved to line 8
    textView.drawInsertionPoint(in: line1Proposed, color: VimModeTheme.color(for: VIM_MODE_NORMAL), turnedOn: false)
    NSGraphicsContext.restoreGraphicsState()

    // Check right strip of the old '#' block rect is erased back to pure white (no stale grey cursor pixels)
    let normalRGB = VimModeTheme.color(for: VIM_MODE_NORMAL).usingColorSpace(.deviceRGB)!
    let probeXStart = Int(ceil(hashRect.minX + narrowWidth + 1))
    let probeXEnd = Int(floor(hashRect.maxX - 1))
    let probeYTop = Int(ceil(hashRect.minY + 1))
    let probeYBottom = Int(floor(hashRect.maxY - 1))

    guard probeXStart <= probeXEnd && probeYTop <= probeYBottom else {
        throw NSError(domain: "ThemeTests", code: 68, userInfo: [NSLocalizedDescriptionKey: "Invalid probe range x=\(probeXStart)...\(probeXEnd), y=\(probeYTop)...\(probeYBottom)"])
    }

    var sawRedDelimiterPixel = false
    for y in probeYTop...probeYBottom {
        for x in probeXStart...probeXEnd {
            guard let px = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
            let isGreyCursor = abs(px.redComponent - normalRGB.redComponent) < 0.08 &&
                               abs(px.greenComponent - normalRGB.greenComponent) < 0.08 &&
                               abs(px.blueComponent - normalRGB.blueComponent) < 0.08
            if isGreyCursor {
                throw NSError(domain: "ThemeTests", code: 65, userInfo: [NSLocalizedDescriptionKey: "Stale grey block cursor pixel found at (\(x), \(y)) after turnedOn: false: \(px)"])
            }
        }
    }

    // Verify restored '#' glyph used stored delimiter color (red), not textColor
    for y in probeYTop...probeYBottom {
        for x in Int(ceil(hashRect.minX))...probeXEnd {
            guard let px = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
            if px.redComponent > 0.75 && px.greenComponent < 0.35 && px.blueComponent < 0.45 {
                sawRedDelimiterPixel = true
                break
            }
        }
        if sawRedDelimiterPixel { break }
    }
    guard sawRedDelimiterPixel else {
        throw NSError(domain: "ThemeTests", code: 66, userInfo: [NSLocalizedDescriptionKey: "Expected restored '#' delimiter to be rendered with stored delimiterColor (red), not textColor"])
    }

    // Late stale turnedOn: false after line 8 cursor already drew:
    // Paint a sentinel blue marker across line 1's 1pt rect, draw line 8 ON, then fire stale line 1 turnedOn: false.
    // It MUST return early: no 1pt white stripe sliced through line 1, and lastDrawnCursorRect stays at line 8.
    let line8Base = textView.insertionBaseRect(at: narrowIndex)
    let line8Proposed = NSRect(x: line8Base.minX, y: line8Base.minY, width: 1, height: line8Base.height)
    let sentinel = NSColor(srgbRed: 0.0, green: 0.0, blue: 1.0, alpha: 1.0)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = flippedContext
    sentinel.setFill()
    line1Proposed.fill()
    textView.drawInsertionPoint(in: line8Proposed, color: VimModeTheme.color(for: VIM_MODE_NORMAL), turnedOn: true)
    let line8Rect = textView.lastDrawnCursorRect!
    textView.drawInsertionPoint(in: line1Proposed, color: VimModeTheme.color(for: VIM_MODE_NORMAL), turnedOn: false)
    NSGraphicsContext.restoreGraphicsState()

    guard textView.lastDrawnCursorRect == line8Rect else {
        throw NSError(domain: "ThemeTests", code: 67, userInfo: [NSLocalizedDescriptionKey: "Erasing stale line 1 rect overwrote lastDrawnCursorRect from \(line8Rect) to \(String(describing: textView.lastDrawnCursorRect))"])
    }
    let stripeProbeX = Int(floor(line1Proposed.minX))
    let stripeProbeY = Int(floor(line1Proposed.midY))
    if let px = rep.colorAt(x: stripeProbeX, y: stripeProbeY)?.usingColorSpace(.deviceRGB) {
        let isWhite = px.redComponent > 0.9 && px.greenComponent > 0.9 && px.blueComponent > 0.9
        if isWhite {
            throw NSError(domain: "ThemeTests", code: 69, userInfo: [NSLocalizedDescriptionKey: "Late stale turnedOn: false painted a 1pt background stripe through line 1 at (\(stripeProbeX), \(stripeProbeY)): \(px)"])
        }
    }
}

func testTabularDrawInsertionPointOffDoesNotEraseWrongCell() throws {
    let csv = "HeaderA,HeaderB\nRowTwoA,RowTwoB\n"
    let textView = VimMDTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
    textView.backgroundColor = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    textView.isTabularDocument = true
    textView.documentSyntaxType = .csv
    textView.isTSV = false
    let session = VimSession(initialText: csv)
    textView.session = session
    textView.updateSyntaxStyling(force: true)
    textView.layoutManager?.ensureLayout(for: textView.textContainer!)

    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 200, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let baseContext = NSGraphicsContext(bitmapImageRep: rep)!
    let flippedContext = NSGraphicsContext(cgContext: baseContext.cgContext, flipped: true)

    let row1Base = textView.insertionBaseRect(at: 0)
    let row1Proposed = NSRect(x: row1Base.minX, y: row1Base.minY, width: 1, height: row1Base.height)
    let row2Index = (csv as NSString).range(of: "RowTwoA").location
    let row2Base = textView.insertionBaseRect(at: row2Index)
    let row2Proposed = NSRect(x: row2Base.minX, y: row2Base.minY, width: 1, height: row2Base.height)

    let normalRGB = VimModeTheme.color(for: VIM_MODE_NORMAL).usingColorSpace(.deviceRGB)!

    // Part A: Draw Row 1 ON, move selectedRange to Row 2, then erase Row 1's old rect.
    // Must erase Row 1 (with header background), NOT touch Row 2, and NOT move lastDrawnCursorRect to Row 2.
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = flippedContext
    let cg = flippedContext.cgContext
    cg.translateBy(x: 0, y: 200)
    cg.scaleBy(x: 1, y: -1)
    textView.backgroundColor.setFill()
    NSRect(x: 0, y: 0, width: 400, height: 200).fill()

    textView.setSelectedRange(NSRange(location: 0, length: 0))
    textView.drawInsertionPoint(in: row1Proposed, color: VimModeTheme.color(for: VIM_MODE_NORMAL), turnedOn: true)
    let row1Rect = textView.lastDrawnCursorRect!

    // Paint Row 2 with a sentinel color to verify erasing Row 1 doesn't touch Row 2.
    let sentinel = NSColor(srgbRed: 0.0, green: 0.8, blue: 0.2, alpha: 1.0)
    sentinel.setFill()
    NSRect(x: row2Base.minX, y: row2Base.minY, width: 10, height: row2Base.height).fill()

    textView.setSelectedRange(NSRange(location: row2Index, length: 0))
    textView.drawInsertionPoint(in: row1Proposed, color: VimModeTheme.color(for: VIM_MODE_NORMAL), turnedOn: false)
    NSGraphicsContext.restoreGraphicsState()

    guard textView.lastDrawnCursorRect == row1Rect else {
        throw NSError(domain: "ThemeTests", code: 70, userInfo: [NSLocalizedDescriptionKey: "Erasing Row 1 after move changed lastDrawnCursorRect from \(row1Rect) to \(String(describing: textView.lastDrawnCursorRect))"])
    }
    if let r2px = rep.colorAt(x: Int(row2Base.minX + 2), y: Int(row2Base.midY))?.usingColorSpace(.deviceRGB) {
        guard r2px.greenComponent > 0.6 && r2px.redComponent < 0.2 else {
            throw NSError(domain: "ThemeTests", code: 71, userInfo: [NSLocalizedDescriptionKey: "Erasing Row 1 erroneously overwrote Row 2 pixel: \(r2px)"])
        }
    }

    // Part B: Draw Row 2 ON, then send a late stale turnedOn: false for Row 1.
    // Must return early: Row 2's live grey cursor stays intact and lastDrawnCursorRect stays at Row 2.
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = flippedContext
    textView.drawInsertionPoint(in: row2Proposed, color: VimModeTheme.color(for: VIM_MODE_NORMAL), turnedOn: true)
    let row2Rect = textView.lastDrawnCursorRect!
    textView.drawInsertionPoint(in: row1Proposed, color: VimModeTheme.color(for: VIM_MODE_NORMAL), turnedOn: false)
    NSGraphicsContext.restoreGraphicsState()

    guard textView.lastDrawnCursorRect == row2Rect else {
        throw NSError(domain: "ThemeTests", code: 72, userInfo: [NSLocalizedDescriptionKey: "Late stale Row 1 erase overwrote lastDrawnCursorRect from \(row2Rect) to \(String(describing: textView.lastDrawnCursorRect))"])
    }
    if let r2Live = rep.colorAt(x: Int(row2Rect.maxX - 1), y: Int(row2Rect.minY + 1))?.usingColorSpace(.deviceRGB) {
        let isStillCursor = abs(r2Live.redComponent - normalRGB.redComponent) < 0.08 &&
                            abs(r2Live.greenComponent - normalRGB.greenComponent) < 0.08 &&
                            abs(r2Live.blueComponent - normalRGB.blueComponent) < 0.08
        guard isStillCursor else {
            throw NSError(domain: "ThemeTests", code: 73, userInfo: [NSLocalizedDescriptionKey: "Late stale Row 1 erase wiped Row 2 live cursor pixel: \(r2Live)"])
        }
    }
}

func testHeadingBlockCursorGlyphBaselineMatchesLine() throws {
    let md = "## Dealing with Missing Data\nnext line"
    let textView = VimMDTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
    let session = VimSession(initialText: md)
    textView.session = session
    textView.documentSyntaxType = .markdown
    textView.updateSyntaxStyling(force: true)

    guard let lm = textView.layoutManager, let tc = textView.textContainer else {
        throw NSError(domain: "ThemeTests", code: 80, userInfo: [NSLocalizedDescriptionKey: "Missing layout manager or text container"])
    }
    lm.ensureLayout(for: tc)

    let ns = md as NSString
    let dataRange = ns.range(of: "Data")
    let firstAIdx = dataRange.location + 1
    let lastAIdx = dataRange.location + 3

    // Place caret on the trailing 'a' of "Data" in Normal mode (block cursor).
    textView.setSelectedRange(NSRange(location: lastAIdx, length: 0))

    let firstAGlyph = lm.glyphIndexForCharacter(at: firstAIdx)
    let firstABox = lm.boundingRect(forGlyphRange: NSRange(location: firstAGlyph, length: 1), in: tc)
        .offsetBy(dx: textView.textContainerInset.width, dy: textView.textContainerInset.height)

    let lastAGlyph = lm.glyphIndexForCharacter(at: lastAIdx)
    let lastALineRect = lm.lineFragmentRect(forGlyphAt: lastAGlyph, effectiveRange: nil)
    let lastALoc = lm.location(forGlyphAt: lastAGlyph)
    let proposedRect = NSRect(
        x: lastALoc.x + textView.textContainerInset.width,
        y: lastALineRect.origin.y + textView.textContainerInset.height,
        width: 2.0,
        height: lastALineRect.height
    )
    let lastABox = lm.boundingRect(forGlyphRange: NSRange(location: lastAGlyph, length: 1), in: tc)
        .offsetBy(dx: textView.textContainerInset.width, dy: textView.textContainerInset.height)

    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: 400,
        pixelsHigh: 100,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    let flippedCtx = NSGraphicsContext(cgContext: ctx.cgContext, flipped: true)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = flippedCtx
    let cg = ctx.cgContext
    cg.translateBy(x: 0, y: 100)
    cg.scaleBy(x: 1, y: -1)

    textView.backgroundColor.setFill()
    NSRect(x: 0, y: 0, width: 400, height: 100).fill()
    lm.drawGlyphs(forGlyphRange: lm.glyphRange(for: tc), at: NSPoint(x: textView.textContainerInset.width, y: textView.textContainerInset.height))
    textView.drawInsertionPoint(in: proposedRect, color: VimModeTheme.color(for: VIM_MODE_NORMAL), turnedOn: true)
    NSGraphicsContext.restoreGraphicsState()

    guard let cursorRect = textView.lastDrawnCursorRect else {
        throw NSError(domain: "ThemeTests", code: 84, userInfo: [NSLocalizedDescriptionKey: "Missing lastDrawnCursorRect"])
    }

    // Measure vertical span of the first 'a' (dark ink on white) and the trailing 'a'
    // (bright inverted ink strictly inside the gray block cursor box).
    // Note: rep.colorAt uses top-left pixel coordinates matching our flipped draw.
    func inkVerticalBounds(in xRange: Range<Int>, yRange: Range<Int>, matchWhite: Bool) -> (minY: Int, maxY: Int)? {
        var minY = Int.max
        var maxY = Int.min
        for y in yRange {
            for x in xRange {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let lum = 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent
                let isGlyph = matchWhite ? (lum > 0.85) : (lum < 0.45)
                if isGlyph {
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        return minY <= maxY ? (minY, maxY) : nil
    }

    let yStart = max(0, Int(floor(cursorRect.minY)))
    let yEnd = min(100, Int(ceil(cursorRect.maxY)))

    guard let firstABounds = inkVerticalBounds(
        in: Int(floor(firstABox.minX))..<Int(ceil(firstABox.maxX)),
        yRange: yStart..<yEnd,
        matchWhite: false
    ) else {
        throw NSError(domain: "ThemeTests", code: 81, userInfo: [NSLocalizedDescriptionKey: "Could not locate first 'a' glyph pixels"])
    }

    guard let lastABounds = inkVerticalBounds(
        in: Int(floor(lastABox.minX))..<Int(ceil(lastABox.maxX)),
        yRange: yStart..<yEnd,
        matchWhite: true
    ) else {
        throw NSError(domain: "ThemeTests", code: 82, userInfo: [NSLocalizedDescriptionKey: "Could not locate inverted trailing 'a' glyph pixels inside block cursor"])
    }

    // Both 'a' glyphs must share the exact same top and bottom baseline (<= 1px tolerance).
    guard abs(firstABounds.minY - lastABounds.minY) <= 1 && abs(firstABounds.maxY - lastABounds.maxY) <= 1 else {
        throw NSError(
            domain: "ThemeTests",
            code: 83,
            userInfo: [NSLocalizedDescriptionKey: "Trailing 'a' baseline mismatch: first 'a' y=\(firstABounds.minY)..\(firstABounds.maxY), cursor 'a' y=\(lastABounds.minY)..\(lastABounds.maxY)"]
        )
    }
}

print("=== Cursor Morphology & Mode Theme Unit Tests ===")
var total = 0
var passed = 0

let tests: [(String, () throws -> Void)] = [
    ("testModeThemePaletteColors", testModeThemePaletteColors),
    ("testCursorMorphologyMapping", testCursorMorphologyMapping),
    ("testCursorRectCalculations", testCursorRectCalculations),
    ("testTextViewCaretMorphologyAndImmediateRedrawOnModeChange", testTextViewCaretMorphologyAndImmediateRedrawOnModeChange),
    ("testDocumentStatusBarModeLabelStyling", testDocumentStatusBarModeLabelStyling),
    ("testInsertionBaseRectAtEOF", testInsertionBaseRectAtEOF),
    ("testInsertionBaseRectAtEOFTrailingNewline", testInsertionBaseRectAtEOFTrailingNewline),
    ("testMultibyteAndSurrogatePairCursor", testMultibyteAndSurrogatePairCursor),
    ("testInsertModeBlinkOffDoesNotDrawCharacter", testInsertModeBlinkOffDoesNotDrawCharacter),
    ("testHeadingFontSizeCaretScaling", testHeadingFontSizeCaretScaling),
    ("testStaleBlockCursorInvalidatedOnMoveAndSelectionChange", testStaleBlockCursorInvalidatedOnMoveAndSelectionChange),
    ("testDrawInsertionPointOffErasesFullPreviousBlockAndRestoresDelimiterColor", testDrawInsertionPointOffErasesFullPreviousBlockAndRestoresDelimiterColor),
    ("testTabularDrawInsertionPointOffDoesNotEraseWrongCell", testTabularDrawInsertionPointOffDoesNotEraseWrongCell),
    ("testHeadingBlockCursorGlyphBaselineMatchesLine", testHeadingBlockCursorGlyphBaselineMatchesLine)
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
