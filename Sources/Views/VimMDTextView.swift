import AppKit
import Engine
import CBridge

open class VimMDTextView: NSTextView {
    public weak var session: VimSession? {
        didSet {
            invalidateColumnWidthsCache()
            bindSession()
        }
    }

    /// Callback invoked when a Vim quit command (e.g. :q, :wq, ZZ, ZQ) is triggered.
    public var onQuitRequested: (() -> Void)?

    /// Callback invoked when cursor position moves (typing, arrows, clicks).
    public var onCursorMoved: (() -> Void)?

    /// Callback invoked when Vim mode changes.
    public var onModeChanged: ((VimEngineMode) -> Void)?

    /// Callback invoked when wrap lines is toggled.
    public var onToggleWrapLines: (() -> Void)?

    /// Callback invoked when status bar should be refreshed (command buffer, search, messages).
    public var onStatusChanged: (() -> Void)?

    /// Callback invoked when search execution or navigation updates the search status line.
    public var onSearchNavigated: ((String) -> Void)?

    /// Callback invoked when viewport zoom / magnification changes.
    public var onMagnificationChanged: ((CGFloat) -> Void)?

    /// Callback invoked when command mode is cancelled with Escape.
    public var onCommandCancelled: (() -> Void)?

    /// Callback invoked when flash feedback status is generated (e.g. header copy).
    public var onFlashFeedback: ((String) -> Void)?

    /// Callback invoked at the start of a user keystroke so transient status bar
    /// messages (e.g. search echoes, save confirmations, action warnings) clear
    /// before the engine processes the new input.
    public var onUserAction: (() -> Void)?

    public var wrapLines: Bool = true {
        didSet {
            applyWrapLinesSetting()
        }
    }

    // MARK: - Spreadsheet Properties

    public var freezeFirstRow: Bool = false {
        didSet {
            needsDisplay = true
        }
    }

    public var freezeFirstColumn: Bool = false {
        didSet {
            needsDisplay = true
        }
    }

    public var wrapTableCells: Bool = false {
        didSet {
            updateSyntaxStyling(force: true)
            updateFrameForUnwrappedLines()
            needsDisplay = true
        }
    }

    public var activeRowDragRange: ClosedRange<Int>?
    public var activeColDragRange: ClosedRange<Int>?
    public var transientFlashRect: NSRect?

    public var customColumnWidths: [Int: CGFloat] = [:] {
        didSet {
            invalidateColumnWidthsCache()
        }
    }
    public var isResizingColumn: Bool = false
    public var resizingColumnIndex: Int?
    public var resizeStartX: CGFloat = 0.0
    public var initialColumnWidth: CGFloat = 0.0

    private var tabularTrackingArea: NSTrackingArea?
    public var isDraggingRow: Bool = false
    public var isDraggingCol: Bool = false
    private var dragStartRowIndex: Int?
    private var dragStartColIndex: Int?

    public var currentSelectedRange: NSRange = NSRange(location: 0, length: 0)
    public var activeMarkedRange: NSRange = NSRange(location: NSNotFound, length: 0)

    public var usesCustomTabularCellRendering: Bool {
        return isTabularDocument
    }

    public let syntaxResolver = MarkdownSyntaxResolver()
    public let tabularResolver = TabularSyntaxResolver()
    private var cachedColumnWidths: [CGFloat]?
    private var cachedRecordRanges: [NSRange]?
    private var cachedRecordRangesLength: Int = -1
    private var cachedRowMetrics: TabularCellLayout.RowMetrics?

    public func tabularRecordRanges() -> [NSRange] {
        guard let storage = self.textStorage else { return [] }
        let fullString = storage.string as NSString
        let len = fullString.length
        guard len > 0 else { return [] }
        if let cached = cachedRecordRanges, cachedRecordRangesLength == len {
            return cached
        }
        let parsed = tabularResolver.parseRecordRanges(in: fullString, isTSV: isTSV)
        cachedRecordRanges = parsed
        cachedRecordRangesLength = len
        return parsed
    }

    public func invalidateRecordRangesCache() {
        cachedRecordRanges = nil
        cachedRecordRangesLength = -1
        cachedRowMetrics = nil
    }

    public func invalidateColumnWidthsCache() {
        cachedColumnWidths = nil
        invalidateRecordRangesCache()
    }

    public func rowMetrics() -> TabularCellLayout.RowMetrics {
        guard let storage = self.textStorage else { return .empty }
        let fullString = storage.string as NSString
        let records = tabularRecordRanges()
        if let cached = cachedRowMetrics, cached.rowHeights.count == records.count {
            return cached
        }
        let widths = columnWidths()
        let fontSize = self.font?.pointSize ?? 13.0
        let metrics = TabularCellLayout.computeRowMetrics(
            in: fullString,
            recordRanges: records,
            colWidths: widths,
            isTSV: isTSV,
            wrapTableCells: wrapTableCells,
            fontSize: fontSize,
            resolver: tabularResolver
        )
        cachedRowMetrics = metrics
        return metrics
    }

    public enum DocumentSyntaxType: Equatable {
        case markdown
        case csv
        case tsv
        case plainText
    }

    public var documentSyntaxType: DocumentSyntaxType = .markdown {
        didSet {
            if documentSyntaxType == .plainText {
                let monoFont = VimMDFont.regular(size: 13)
                self.font = monoFont
                self.textColor = NSColor.textColor
                self.typingAttributes = [
                    .font: monoFont,
                    .foregroundColor: NSColor.textColor
                ]
            }
            if isTabularDocument {
                wrapTableCells = true
            }
            updateHorizontalRulerVisibility()
            updateSyntaxStyling(force: true)
        }
    }

    public var isTabularDocument: Bool {
        get {
            return documentSyntaxType == .csv || documentSyntaxType == .tsv
        }
        set {
            if newValue {
                if documentSyntaxType != .csv && documentSyntaxType != .tsv {
                    documentSyntaxType = .csv
                }
            } else {
                documentSyntaxType = .markdown
            }
        }
    }

    public var isTSV: Bool {
        get {
            return documentSyntaxType == .tsv
        }
        set {
            if newValue {
                documentSyntaxType = .tsv
            } else if documentSyntaxType == .tsv {
                documentSyntaxType = .csv
            }
        }
    }

    override public init(frame frameRect: NSRect, textContainer: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: textContainer)
        setupDefaults()
    }

    required public init?(coder: NSCoder) {
        super.init(coder: coder)
        setupDefaults()
    }

    override public init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupDefaults()
    }

    override open var usesRuler: Bool {
        get { return false }
        set {}
    }

    private func setupDefaults() {
        super.usesRuler = false
        if !(self.layoutManager is TabularLayoutManager), let container = self.textContainer {
            container.replaceLayoutManager(TabularLayoutManager())
        }
        let defaultMono = VimMDFont.regular(size: 13)
        self.font = defaultMono
        self.textColor = NSColor.textColor
        self.typingAttributes = [
            .font: defaultMono,
            .foregroundColor: NSColor.textColor
        ]
        self.isVerticallyResizable = true
        self.isHorizontallyResizable = false
        self.autoresizingMask = [.width]
        self.textContainer?.widthTracksTextView = true
        self.textContainer?.containerSize = NSSize(width: self.frame.width, height: CGFloat.greatestFiniteMagnitude)
        self.insertionPointColor = VimModeTheme.color(for: VIM_MODE_NORMAL)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(delimiterColorDidChangeNotification(_:)),
            name: DelimiterColorManager.didChangeNotification,
            object: nil
        )
    }

    @objc private func delimiterColorDidChangeNotification(_ notification: Notification) {
        if Thread.isMainThread {
            self.updateSyntaxStyling(force: true)
            self.needsDisplay = true
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.updateSyntaxStyling(force: true)
                self.needsDisplay = true
            }
        }
    }

    override open func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if self.superview != nil {
            applyWrapLinesSetting()
            updateHorizontalRulerVisibility()
            if let contentView = enclosingScrollView?.contentView {
                contentView.postsBoundsChangedNotifications = true
                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(scrollViewDidScroll(_:)),
                    name: NSView.boundsDidChangeNotification,
                    object: contentView
                )
            }
        }
    }

    public func updateHorizontalRulerVisibility() {
        self.usesRuler = false
        guard let sv = enclosingScrollView else { return }
        if isTabularDocument {
            if sv.horizontalRulerView == nil {
                let colRuler = ColumnLetterRulerView(scrollView: sv, orientation: .horizontalRuler)
                colRuler.clientView = self
                sv.horizontalRulerView = colRuler
            }
            sv.hasHorizontalRuler = true
            sv.rulersVisible = true
        } else {
            sv.hasHorizontalRuler = false
        }
    }

    override open func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if self.window != nil {
            let isAtTopLeft = session == nil || (session?.cursorPosition.line == 1 && (session?.cursorPosition.byteCol ?? 1) <= 1)
            if isAtTopLeft {
                pinViewportToTopLeft()
                DispatchQueue.main.async { [weak self] in
                    if self?.session == nil || (self?.session?.cursorPosition.line == 1 && (self?.session?.cursorPosition.byteCol ?? 1) <= 1) {
                        self?.pinViewportToTopLeft()
                    }
                }
            }
        }
    }

    public var verticalRulerOffset: CGFloat {
        guard let sv = enclosingScrollView, sv.hasVerticalRuler, sv.rulersVisible else { return 0 }
        return -(sv.verticalRulerView?.ruleThickness ?? 0)
    }

    public var horizontalRulerOffset: CGFloat {
        guard let sv = enclosingScrollView, sv.hasHorizontalRuler, sv.rulersVisible else { return 0 }
        return -(sv.horizontalRulerView?.ruleThickness ?? 0)
    }

    public var verticalRulerThickness: CGFloat {
        guard let sv = enclosingScrollView, sv.hasVerticalRuler, sv.rulersVisible else { return 0 }
        return sv.verticalRulerView?.ruleThickness ?? 0
    }

    public var horizontalRulerThickness: CGFloat {
        guard let sv = enclosingScrollView, sv.hasHorizontalRuler, sv.rulersVisible else { return 0 }
        return sv.horizontalRulerView?.ruleThickness ?? 0
    }

    public var clipBoundsOrigin: NSPoint {
        if let cv = enclosingScrollView?.contentView {
            return cv.bounds.origin
        }
        return self.visibleRect.origin
    }

    public var isFirstRowFrozenActive: Bool {
        guard isTabularDocument && freezeFirstRow else { return false }
        return clipBoundsOrigin.y > (horizontalRulerOffset + 0.5)
    }

    public var isFirstColumnFrozenActive: Bool {
        guard isTabularDocument && freezeFirstColumn else { return false }
        return clipBoundsOrigin.x > (verticalRulerOffset + 0.5)
    }

    public func pinViewportToTopLeft() {
        if self.frame.origin != .zero {
            self.setFrameOrigin(.zero)
        }
        self.scrollToBeginningOfDocument(nil)
        self.setSelectedRange(NSRange(location: 0, length: 0))
        if let session = self.session {
            session.setCursor(line: 1, byteCol: 1)
            synchronizeCaretWithSession()
            onCursorMoved?()
        }
        if let scrollView = self.enclosingScrollView {
            let xOffset = verticalRulerOffset
            let yOffset = horizontalRulerOffset
            scrollView.contentView.scroll(to: NSPoint(x: xOffset, y: yOffset))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    /// After `scrollRangeToVisible`, repairs the clip view's vertical origin so Row 1 is not occluded.
    ///
    /// When rulers are visible in a spreadsheet, AppKit places the horizontal ruler at the top of
    /// the scroll view. To position the document text view below the horizontal ruler,
    /// `clip.bounds.origin.y` must align to `horizontalRulerOffset` (`-horizontalRulerThickness`).
    ///
    /// - Tabular documents on line 1: pin y to `horizontalRulerOffset` (x preserved) so Row 1 is
    ///   never occluded behind the horizontal ruler, but only when the caret remains visible within
    ///   the viewport.
    /// - Everything else: only clamp a negative y back to `horizontalRulerOffset`.
    private func keepTopRowVisibleIfNeeded(line: Int, caretLocation: Int) {
        guard let scrollView = self.enclosingScrollView else { return }
        let clip = scrollView.contentView
        let yOffset = horizontalRulerOffset
        if isTabularDocument && line == 1 {
            if freezeFirstRow { return }
            let caretBottom = insertionBaseRect(at: caretLocation).maxY
            if caretBottom <= clip.bounds.height {
                if abs(clip.bounds.origin.y - yOffset) > 0.001 {
                    clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: yOffset))
                }
                scrollView.reflectScrolledClipView(clip)
                return
            }
        }
        if clip.bounds.origin.y < yOffset {
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: yOffset))
            scrollView.reflectScrolledClipView(clip)
        }
    }

    public func resetScrollToTopLeft() {
        invalidatePreviousCursorRect()
        if self.frame.origin != .zero {
            self.setFrameOrigin(.zero)
        }
        self.scrollToBeginningOfDocument(nil)
        if let scrollView = self.enclosingScrollView {
            let xOffset = verticalRulerOffset
            let yOffset = horizontalRulerOffset
            scrollView.contentView.scroll(to: NSPoint(x: xOffset, y: yOffset))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    @objc private func scrollViewDidScroll(_ notification: Notification) {
        if freezeFirstRow || freezeFirstColumn {
            self.needsDisplay = true
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override open func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = tabularTrackingArea {
            removeTrackingArea(old)
        }
        let tracking = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(tracking)
        tabularTrackingArea = tracking
    }

    public func availableContentWidth() -> CGFloat {
        guard let sv = enclosingScrollView else { return self.frame.width }
        let mag = max(0.001, sv.magnification)
        var width = sv.contentView.bounds.width
        if width <= 0 {
            width = sv.contentSize.width / mag
        }
        if sv.rulersVisible && sv.hasVerticalRuler, let ruler = sv.verticalRulerView {
            width = max(0, width - (ruler.ruleThickness / mag))
        }
        return width
    }

    public func applyWrapLinesSetting() {
        guard let textContainer = self.textContainer else { return }
        if wrapLines && !isTabularDocument {
            let contentWidth = availableContentWidth()
            let containerWidth = max(0, contentWidth - (self.textContainerInset.width * 2))
            textContainer.widthTracksTextView = true
            textContainer.containerSize = NSSize(width: containerWidth, height: CGFloat.greatestFiniteMagnitude)
            self.isHorizontallyResizable = false
            self.autoresizingMask = [.width]
            self.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            if let scrollView = self.enclosingScrollView {
                scrollView.hasHorizontalScroller = false
                if abs(self.frame.width - contentWidth) > 0.5 {
                    self.setFrameSize(NSSize(width: contentWidth, height: self.frame.height))
                }
            }
            updateFrameHeightToFitText()
        } else {
            self.autoresizingMask = []
            textContainer.widthTracksTextView = false
            textContainer.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            self.isHorizontallyResizable = true
            self.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            if let scrollView = self.enclosingScrollView {
                scrollView.hasHorizontalScroller = true
            }
            updateFrameForUnwrappedLines()
        }
        if let session = self.session, session.cursorPosition.line == 1 && session.cursorPosition.byteCol <= 1 {
            resetScrollToTopLeft()
        }
    }

    private func availableViewportHeight() -> CGFloat {
        return enclosingScrollView?.contentView.bounds.height
            ?? enclosingScrollView?.contentSize.height
            ?? minSize.height
    }

    private func estimatedLineBasedHeight() -> CGFloat {
        let linesCount = session?.lineCount ?? (textStorage?.string as NSString?)?.components(separatedBy: "\n").count ?? 1
        return CGFloat(linesCount) * 18.0 + self.textContainerInset.height * 2
    }

    public func updateFrameForUnwrappedLines() {
        let viewportWidth = availableContentWidth()
        let viewportHeight = availableViewportHeight()

        var tableWidth: CGFloat = 0.0
        let contentHeight: CGFloat
        if isTabularDocument {
            tableWidth = columnWidths().reduce(0, +)
            contentHeight = rowMetrics().totalHeight + self.textContainerInset.height * 2
        } else if let layoutManager = self.layoutManager, let textContainer = self.textContainer {
            layoutManager.ensureLayout(for: textContainer)
            let used = layoutManager.usedRect(for: textContainer)
            tableWidth = used.size.width
            let textHeight = used.size.height > 0 ? used.size.height : 18.0
            contentHeight = textHeight + self.textContainerInset.height * 2
        } else {
            contentHeight = estimatedLineBasedHeight()
        }

        let targetWidth = max(viewportWidth, tableWidth + self.textContainerInset.width * 2 + 50.0)
        let targetHeight = max(viewportHeight, ceil(contentHeight))
        self.setFrameSize(NSSize(width: targetWidth, height: targetHeight))
        if self.frame.origin != .zero {
            self.setFrameOrigin(.zero)
        }
        if let session = self.session, session.cursorPosition.line == 1 && session.cursorPosition.byteCol <= 1 {
            resetScrollToTopLeft()
        }
    }

    @objc open func toggleWrapLines(_ sender: Any? = nil) {
        if let callback = onToggleWrapLines {
            callback()
        } else {
            self.wrapLines = !self.wrapLines
        }
    }

    @objc open func toggleFreezeFirstRow(_ sender: Any? = nil) {
        self.freezeFirstRow = !self.freezeFirstRow
    }

    @objc open func toggleFreezeFirstColumn(_ sender: Any? = nil) {
        self.freezeFirstColumn = !self.freezeFirstColumn
    }

    @objc open func toggleWrapTableCells(_ sender: Any? = nil) {
        self.wrapTableCells = !self.wrapTableCells
    }

    public func updateFrameHeightToFitText() {
        guard let layoutManager = self.layoutManager, let textContainer = self.textContainer else { return }
        if !wrapLines || isTabularDocument {
            updateFrameForUnwrappedLines()
            return
        }
        let contentWidth = availableContentWidth()
        if abs(self.frame.width - contentWidth) > 0.5 {
            self.setFrameSize(NSSize(width: contentWidth, height: self.frame.height))
        }
        layoutManager.ensureLayout(for: textContainer)
        let usedRect = layoutManager.usedRect(for: textContainer)
        let viewportHeight = availableViewportHeight()
        let targetHeight = max(viewportHeight, ceil(usedRect.size.height + self.textContainerInset.height * 2))
        if abs(self.frame.size.height - targetHeight) > 1.0 {
            self.setFrameSize(NSSize(width: self.frame.size.width, height: targetHeight))
            if self.frame.origin != .zero {
                self.setFrameOrigin(.zero)
            }
        }
    }

    override open func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - self.frame.size.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged && wrapLines && !isTabularDocument {
            updateFrameHeightToFitText()
        }
    }

    override open func scrollWheel(with event: NSEvent) {
        if let scrollView = self.enclosingScrollView {
            scrollView.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }

    public func updateSyntaxStyling(force: Bool = false) {
        invalidateColumnWidthsCache()
        invalidatePreviousCursorRect()
        clearDrawnCursorCharIndex()
        guard let storage = self.textStorage else { return }
        storage.beginEditing()
        performSyntaxStyling(in: storage, force: force)
        storage.endEditing()
        if isTabularDocument {
            enclosingScrollView?.horizontalRulerView?.needsDisplay = true
        }
    }

    private func performSyntaxStyling(in storage: NSTextStorage, force: Bool = false) {
        switch documentSyntaxType {
        case .csv:
            if !usesCustomTabularCellRendering {
                tabularResolver.renderTabularSyntax(in: storage, isTSV: false, wrapTableCells: wrapTableCells, customColumnWidths: customColumnWidths)
            }
        case .tsv:
            if !usesCustomTabularCellRendering {
                tabularResolver.renderTabularSyntax(in: storage, isTSV: true, wrapTableCells: wrapTableCells, customColumnWidths: customColumnWidths)
            }
        case .plainText:
            let fullRange = NSRange(location: 0, length: storage.length)
            let monoFont = VimMDFont.regular(size: 13)
            if storage.length > 0 {
                storage.setAttributes([
                    .font: monoFont,
                    .foregroundColor: NSColor.textColor
                ], range: fullRange)
            }
        case .markdown:
            let currentMode = session?.mode ?? VIM_MODE_NORMAL
            let isInsert = (currentMode == VIM_MODE_INSERT || currentMode == VIM_MODE_REPLACE)
            let activeLine = session?.cursorPosition.line

            syntaxResolver.renderSyntax(
                in: storage,
                activeLineIndex: activeLine,
                isInsertMode: isInsert
            )
        }
    }

    override open var acceptsFirstResponder: Bool {
        return true
    }

    override open func becomeFirstResponder() -> Bool {
        self.needsDisplay = true
        return true
    }

    override open func resignFirstResponder() -> Bool {
        self.needsDisplay = true
        return true
    }

    private func bindSession() {
        guard let session = session else { return }
        self.string = session.serializeBuffer()
        session.onLineDeltaWithRange = { [weak self] startLine, deletedCount, newLines, targetRange in
            self?.applyDelta(startLine: startLine, deletedCount: deletedCount, targetRange: targetRange, newLines: newLines)
        }
        session.onModeChanged = { [weak self] mode in
            self?.updateSyntaxStyling()
            self?.updateCaretAppearance()
            self?.enclosingScrollView?.verticalRulerView?.needsDisplay = true
            self?.onModeChanged?(mode)
        }
        session.onStatusChanged = { [weak self] in
            self?.onStatusChanged?()
        }
        updateSyntaxStyling(force: true)
        updateFrameHeightToFitText()
        synchronizeCaretWithSession()
        resetScrollToTopLeft()
    }

    public func applyDelta(startLine: Int = 0, deletedCount: Int = -1, targetRange: NSRange, newLines: [String]) {
        var replacement: String
        if newLines.count > 100 {
            var totalCount = newLines.count - 1
            for s in newLines {
                totalCount += s.utf8.count
            }
            var result = ""
            result.reserveCapacity(totalCount)
            for (i, s) in newLines.enumerated() {
                if i > 0 { result.append("\n") }
                result.append(s)
            }
            replacement = result
        } else {
            replacement = newLines.joined(separator: "\n")
        }
        let docLength = (self.textStorage?.length ?? (self.string as NSString).length)
        if deletedCount == 0 && !newLines.isEmpty && docLength > 0 {
            if targetRange.location < docLength {
                replacement += "\n"
            } else {
                let currentStr = (self.textStorage?.string ?? self.string) as NSString
                let prevChar = targetRange.location > 0 && targetRange.location <= currentStr.length
                    ? currentStr.character(at: targetRange.location - 1)
                    : (currentStr.length > 0 ? currentStr.character(at: currentStr.length - 1) : 0)
                if prevChar == 10 || prevChar == 13 {
                    replacement += "\n"
                } else {
                    replacement = "\n" + replacement
                }
            }
        }

        invalidateColumnWidthsCache()
        invalidatePreviousCursorRect()
        clearDrawnCursorCharIndex()
        if let storage = self.textStorage {
            storage.beginEditing()
            if targetRange.location <= storage.length && targetRange.location + targetRange.length <= storage.length {
                if documentSyntaxType == .plainText {
                    let monoFont = VimMDFont.regular(size: 13)
                    let attrRepl = NSAttributedString(string: replacement, attributes: [
                        .font: monoFont,
                        .foregroundColor: NSColor.textColor
                    ])
                    if targetRange.location == 0 && targetRange.length == storage.length {
                        storage.setAttributedString(attrRepl)
                    } else {
                        storage.replaceCharacters(in: targetRange, with: attrRepl)
                    }
                } else {
                    if targetRange.location == 0 && targetRange.length == storage.length {
                        storage.setAttributedString(NSAttributedString(string: replacement))
                    } else {
                        storage.replaceCharacters(in: targetRange, with: replacement)
                    }
                    performSyntaxStyling(in: storage, force: true)
                }
            }
            storage.endEditing()
            if isTabularDocument {
                enclosingScrollView?.horizontalRulerView?.needsDisplay = true
            }
        } else {
            let nsString = (self.string as NSString)
            if targetRange.location <= nsString.length && targetRange.location + targetRange.length <= nsString.length {
                self.string = nsString.replacingCharacters(in: targetRange, with: replacement)
            }
        }

        updateFrameHeightToFitText()
        if deletedCount != newLines.count {
            if let ruler = self.enclosingScrollView?.verticalRulerView as? LineNumberRulerView {
                ruler.updateThickness(for: self)
                ruler.needsDisplay = true
            }
        }
        synchronizeCaretWithSession()
    }

    public func applyDelta(targetRange: NSRange, newLines: [String]) {
        applyDelta(startLine: 0, deletedCount: -1, targetRange: targetRange, newLines: newLines)
    }

    public func applyDelta(startLine: Int, deletedCount: Int, newLines: [String]) {
        guard let session = session else { return }
        let targetRange = session.lineIndexTable.characterRange(startLine: startLine, count: deletedCount)
        applyDelta(startLine: startLine, deletedCount: deletedCount, targetRange: targetRange, newLines: newLines)
    }

    public func synchronizeCaretWithSession() {
        guard let session = session else { return }
        invalidatePreviousCursorRect()
        if session.mode == VIM_MODE_VISUAL, let visualRange = session.visualSelectionRange {
            self.currentSelectedRange = visualRange
            self.setSelectedRange(visualRange)
            self.scrollRangeToVisible(visualRange)
            keepTopRowVisibleIfNeeded(line: session.cursorPosition.line, caretLocation: visualRange.location)
        } else {
            let offset = session.cursorUtf16Offset
            let docLength = (self.string as NSString).length
            let clamped = max(0, min(docLength, offset))
            self.currentSelectedRange = NSRange(location: clamped, length: 0)
            self.setSelectedRange(self.currentSelectedRange)
            if (clamped == 0 || (session.cursorPosition.line == 1 && session.cursorPosition.byteCol <= 1)) && !freezeFirstRow && !freezeFirstColumn {
                resetScrollToTopLeft()
            } else {
                self.scrollRangeToVisible(self.currentSelectedRange)
                keepTopRowVisibleIfNeeded(line: session.cursorPosition.line, caretLocation: clamped)
            }
        }
        updateCaretAppearance()
        self.enclosingScrollView?.verticalRulerView?.needsDisplay = true
    }

    override open func scrollRangeToVisible(_ range: NSRange) {
        guard isTabularDocument else {
            super.scrollRangeToVisible(range)
            return
        }
        let docLength = (self.string as NSString).length
        guard docLength > 0 else {
            resetScrollToTopLeft()
            return
        }
        let startLoc = max(0, min(docLength, range.location))
        var targetRect = insertionBaseRect(at: startLoc)
        targetRect.size.width = max(targetRect.width, glyphCellWidth(at: startLoc))

        if range.length > 0 {
            let endLoc = max(startLoc, min(docLength, range.location + range.length - 1))
            if endLoc != startLoc {
                var endRect = insertionBaseRect(at: endLoc)
                endRect.size.width = max(endRect.width, glyphCellWidth(at: endLoc))
                targetRect = targetRect.union(endRect)
            }
        }

        let visible = self.visibleRect
        if let scrollView = self.enclosingScrollView {
            let clip = scrollView.contentView
            let mag = max(0.001, scrollView.magnification)
            let rulerLeft = clip.bounds.origin.x + verticalRulerThickness / mag
            let rulerTop = clip.bounds.origin.y + horizontalRulerThickness / mag
            var effectiveMinX = max(visible.minX, rulerLeft)
            var effectiveMinY = max(visible.minY, rulerTop)

            if isFirstRowFrozenActive, let headerRect = pinnedHeaderRect() {
                let row0MaxY = rowRect(for: 0)?.maxY ?? headerRect.height
                if targetRect.minY >= row0MaxY {
                    effectiveMinY = max(effectiveMinY, rulerTop + headerRect.height)
                }
            }
            if isFirstColumnFrozenActive, let colRect = pinnedColumnRect() {
                let col0MaxX = textContainerInset.width + colRect.width
                if targetRect.minX >= col0MaxX {
                    effectiveMinX = max(effectiveMinX, rulerLeft + colRect.width)
                }
            }

            var deltaX: CGFloat = 0
            var deltaY: CGFloat = 0
            if targetRect.minX < effectiveMinX {
                deltaX = targetRect.minX - effectiveMinX
            } else if targetRect.maxX > visible.maxX {
                deltaX = min(targetRect.maxX - visible.maxX, targetRect.minX - effectiveMinX)
            }
            if targetRect.minY < effectiveMinY {
                deltaY = targetRect.minY - effectiveMinY
            } else if targetRect.maxY > visible.maxY {
                deltaY = min(targetRect.maxY - visible.maxY, targetRect.minY - effectiveMinY)
            }
            if abs(deltaX) > 0.001 || abs(deltaY) > 0.001 {
                let minOriginX = verticalRulerOffset / mag
                let minOriginY = horizontalRulerOffset / mag
                let maxOriginX = max(minOriginX, self.bounds.maxX - clip.bounds.width)
                let maxOriginY = max(minOriginY, self.bounds.maxY - clip.bounds.height)
                let newX = min(maxOriginX, max(minOriginX, clip.bounds.origin.x + deltaX))
                let newY = min(maxOriginY, max(minOriginY, clip.bounds.origin.y + deltaY))
                clip.scroll(to: NSPoint(x: newX, y: newY))
                scrollView.reflectScrolledClipView(clip)
            }
        } else {
            self.scrollToVisible(targetRect)
        }
    }

    // MARK: - Caret Morphology & Geometry

    public var caretMorphology: CursorMorphology {
        let mode = session?.mode ?? VIM_MODE_NORMAL
        return VimModeTheme.cursorMorphology(for: mode)
    }

    public var currentCaretRect: NSRect {
        let charIndex = selectedRange().location
        let cellWidth = glyphCellWidth(at: charIndex)
        let baseRect = insertionBaseRect(at: charIndex)
        return VimModeTheme.calculateCursorRect(for: caretMorphology, proposedRect: baseRect, cellWidth: cellWidth)
    }

    private struct DrawnCursorState {
        let rect: NSRect
        let proposedRect: NSRect
        let charIndex: Int?
        let morphology: CursorMorphology
    }

    public var lastDrawnCursorRect: NSRect?
    private var lastDrawnCursorCharIndex: Int?
    private var lastDrawnCursorMorphology: CursorMorphology?
    private var lastDrawnCursorState: DrawnCursorState?
    private let tabularCellStack = TabularCellLayout.CellTextKitStack()

    private func invalidatePreviousCursorRect() {
        if let oldRect = lastDrawnCursorRect {
            self.setNeedsDisplay(oldRect.insetBy(dx: -2, dy: -2))
        }
    }

    private func clearDrawnCursorCharIndex() {
        lastDrawnCursorCharIndex = nil
        if let state = lastDrawnCursorState {
            lastDrawnCursorState = DrawnCursorState(
                rect: state.rect,
                proposedRect: state.proposedRect,
                charIndex: nil,
                morphology: state.morphology
            )
        }
    }

    private func rectMatches(_ candidate: NSRect, target: NSRect) -> Bool {
        let horizontalOverlap = candidate.minX <= target.maxX + 2.0 && target.minX <= candidate.maxX + 2.0
        guard horizontalOverlap else { return false }
        if abs(candidate.minY - target.minY) < 2.0 {
            return true
        }
        // Handle underline/half-block cursor rects sitting at the base of a full-height line rect.
        return target.minY <= candidate.minY + 2.0 && target.maxY >= candidate.maxY - 2.0
    }

    public func fontAt(characterIndex: Int) -> NSFont {
        if isTabularDocument {
            let fontSize = self.font?.pointSize ?? 13.0
            guard let storage = self.textStorage, storage.length > 0 else {
                return VimMDFont.regular(size: fontSize)
            }
            let fullString = storage.string as NSString
            let records = tabularRecordRanges()
            if records.isEmpty {
                return VimMDFont.regular(size: fontSize)
            }
            if characterIndex >= fullString.length {
                let lastChar = fullString.character(at: fullString.length - 1)
                if lastChar == 10 || lastChar == 13 {
                    return VimMDFont.regular(size: fontSize)
                }
            }
            let clamped = max(0, min(fullString.length - 1, characterIndex))
            let isHeader = clamped < NSMaxRange(records[0])
            return VimMDFont.mono(size: fontSize, weight: isHeader ? .bold : .regular)
        }
        let fallbackFont = self.font ?? VimMDFont.regular(size: 13)
        guard let storage = self.textStorage, storage.length > 0 else {
            return fallbackFont
        }
        let clamped = max(0, min(storage.length - 1, characterIndex))
        return (storage.attribute(.font, at: clamped, effectiveRange: nil) as? NSFont) ?? fallbackFont
    }

    public func glyphCellWidth(at charIndex: Int) -> CGFloat {
        let effectiveFont = fontAt(characterIndex: charIndex)
        let defaultWidth = VimMDFont.cellAdvanceWidth(for: effectiveFont)

        guard let layoutManager = self.layoutManager, let textContainer = self.textContainer else {
            return defaultWidth
        }
        let nsString = self.string as NSString
        guard nsString.length > 0 else {
            return defaultWidth
        }
        guard charIndex >= 0 && charIndex < nsString.length else {
            return defaultWidth
        }
        let charRange = nsString.rangeOfComposedCharacterSequence(at: charIndex)
        layoutManager.ensureLayout(forCharacterRange: charRange)
        guard layoutManager.numberOfGlyphs > 0 else {
            return defaultWidth
        }
        let sub = nsString.substring(with: charRange)
        if sub.contains("\n") || sub.contains("\r") {
            return defaultWidth
        }
        if isTabularDocument {
            if sub == "," || sub == "\t" {
                return defaultWidth
            }
            if effectiveFont.isFixedPitch && sub.utf16.count == 1 && (sub.utf16.first ?? 0) < 0x1100 {
                return defaultWidth
            }
            let measured = (sub as NSString).size(withAttributes: [.font: effectiveFont]).width
            if effectiveFont.isFixedPitch && measured <= defaultWidth * 1.15 {
                return defaultWidth
            }
            return (measured > 0 && measured < 200) ? measured : defaultWidth
        }
        if effectiveFont.isFixedPitch && sub.utf16.count == 1 && (sub.utf16.first ?? 0) < 0x1100 {
            return defaultWidth
        }
        let glyphRange = layoutManager.glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
        guard glyphRange.location != NSNotFound && glyphRange.location + glyphRange.length <= layoutManager.numberOfGlyphs else {
            return defaultWidth
        }
        let rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        if effectiveFont.isFixedPitch && rect.width <= defaultWidth * 1.15 {
            return defaultWidth
        }
        return (rect.width > 0 && rect.width < 200) ? rect.width : defaultWidth
    }

    public func insertionBaseRect(at charIndex: Int) -> NSRect {
        if isTabularDocument, let storage = self.textStorage {
            let fullString = storage.string as NSString
            let records = tabularRecordRanges()
            let metrics = rowMetrics()
            let widths = columnWidths()
            return TabularCellLayout.insertionBaseRect(
                at: charIndex,
                in: fullString,
                recordRanges: records,
                rowOriginsY: metrics.rowOriginsY,
                rowHeights: metrics.rowHeights,
                colWidths: widths,
                textContainerInset: self.textContainerInset,
                isTSV: isTSV,
                wrapTableCells: wrapTableCells,
                fontSize: self.font?.pointSize ?? 13.0,
                resolver: tabularResolver,
                stack: tabularCellStack
            )
        }
        let effectiveFont = fontAt(characterIndex: charIndex)
        let defaultHeight = effectiveFont.pointSize + 3.0

        guard let layoutManager = self.layoutManager, let textContainer = self.textContainer else {
            return NSRect(x: textContainerInset.width, y: textContainerInset.height, width: 2.0, height: defaultHeight)
        }
        let nsString = self.string as NSString
        guard nsString.length > 0 else {
            return NSRect(x: textContainerInset.width, y: textContainerInset.height, width: 2.0, height: defaultHeight)
        }

        let clampedIndex = max(0, min(nsString.length, charIndex))
        let targetCharRange = NSRange(location: max(0, min(nsString.length > 0 ? nsString.length - 1 : 0, clampedIndex)), length: nsString.length > 0 ? 1 : 0)
        layoutManager.ensureLayout(forCharacterRange: targetCharRange)
        guard layoutManager.numberOfGlyphs > 0 else {
            return NSRect(x: textContainerInset.width, y: textContainerInset.height, width: 2.0, height: defaultHeight)
        }

        if clampedIndex == nsString.length {
            let lastChar = nsString.character(at: nsString.length - 1)
            if lastChar == 10 || lastChar == 13 {
                let extraRect = layoutManager.extraLineFragmentRect
                if extraRect.height > 0 {
                    return NSRect(
                        x: textContainerInset.width,
                        y: extraRect.origin.y + textContainerInset.height,
                        width: 2.0,
                        height: extraRect.height
                    )
                } else {
                    let lastGlyph = layoutManager.numberOfGlyphs - 1
                    let lineRect = layoutManager.lineFragmentRect(forGlyphAt: lastGlyph, effectiveRange: nil)
                    return NSRect(
                        x: textContainerInset.width,
                        y: lineRect.maxY + textContainerInset.height,
                        width: 2.0,
                        height: lineRect.height > 0 ? lineRect.height : defaultHeight
                    )
                }
            } else {
                let lastGlyph = layoutManager.numberOfGlyphs - 1
                let lineRect = layoutManager.lineFragmentRect(forGlyphAt: lastGlyph, effectiveRange: nil)
                let lastGlyphRect = layoutManager.boundingRect(forGlyphRange: NSRange(location: lastGlyph, length: 1), in: textContainer)
                return NSRect(
                    x: lastGlyphRect.maxX + textContainerInset.width,
                    y: lineRect.origin.y + textContainerInset.height,
                    width: 2.0,
                    height: lineRect.height > 0 ? lineRect.height : defaultHeight
                )
            }
        }

        let glyphIndex = layoutManager.glyphIndexForCharacter(at: clampedIndex)
        guard glyphIndex < layoutManager.numberOfGlyphs else {
            return NSRect(x: textContainerInset.width, y: textContainerInset.height, width: 2.0, height: defaultHeight)
        }
        let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
        let point = layoutManager.location(forGlyphAt: glyphIndex)
        let originX = point.x + textContainerInset.width
        let originY = lineRect.origin.y + textContainerInset.height
        let height = lineRect.height > 0 ? lineRect.height : defaultHeight
        return NSRect(x: originX, y: originY, width: 2.0, height: height)
    }

    public func updateCaretAppearance() {
        let mode = session?.mode ?? VIM_MODE_NORMAL
        self.insertionPointColor = VimModeTheme.color(for: mode)
        invalidatePreviousCursorRect()
        let newRect = self.currentCaretRect
        self.setNeedsDisplay(newRect.insetBy(dx: -2, dy: -2))
        self.updateInsertionPointStateAndRestartTimer(true)
    }

    override open func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        let mode = session?.mode ?? VIM_MODE_NORMAL
        let morph = VimModeTheme.cursorMorphology(for: mode)
        let modeColor = VimModeTheme.color(for: mode)
        let charIndex = selectedRange().location
        let cellWidth = glyphCellWidth(at: charIndex)
        let proposedRect = isTabularDocument ? insertionBaseRect(at: charIndex) : rect
        let cursorRect = VimModeTheme.calculateCursorRect(for: morph, proposedRect: proposedRect, cellWidth: cellWidth)

        let nsStr = self.string as NSString
        let hasValidChar = charIndex >= 0 && charIndex < nsStr.length

        let targetRect: NSRect
        let eraseCharIndex: Int?
        let targetMorph: CursorMorphology?

        if flag {
            targetRect = cursorRect
            eraseCharIndex = nil
            targetMorph = morph
        } else if let prev = lastDrawnCursorRect {
            let matchesPrevRect = rectMatches(prev, target: rect)
            let matchesPrevProposed: Bool = {
                guard isTabularDocument, let state = lastDrawnCursorState, state.rect == prev else { return false }
                return rectMatches(state.proposedRect, target: rect)
            }()
            guard matchesPrevRect || matchesPrevProposed else {
                // Stale late erase after cursor moved and redrew elsewhere: do not erase the live
                // cursor, do not slice a background stripe through old text, and preserve state.
                return
            }
            targetRect = prev
            if let state = lastDrawnCursorState, state.rect == prev {
                eraseCharIndex = state.charIndex
                targetMorph = state.morphology
            } else {
                eraseCharIndex = lastDrawnCursorCharIndex
                targetMorph = lastDrawnCursorMorphology ?? morph
            }
        } else {
            targetRect = cursorRect
            eraseCharIndex = hasValidChar ? charIndex : nil
            targetMorph = morph
        }

        var isHeaderRow = false
        var clipCellRect: NSRect?
        if isTabularDocument {
            let probe = NSPoint(x: targetRect.midX, y: targetRect.midY)
            if let rIdx = rowIndex(at: probe, clamped: true),
               let rRect = rowRect(for: rIdx) {
                isHeaderRow = (rIdx == 0)
                if let cIdx = columnIndex(at: probe, clamped: true),
                   let cRect = columnRect(for: cIdx) {
                    clipCellRect = NSRect(x: cRect.minX, y: rRect.minY, width: cRect.width, height: rRect.height)
                }
            }
        }

        NSGraphicsContext.saveGraphicsState()
        if let cellClip = clipCellRect {
            NSBezierPath(rect: cellClip).addClip()
        }

        if flag {
            modeColor.setFill()
            targetRect.fill()
        } else {
            self.backgroundColor.setFill()
            targetRect.fill()
            if isHeaderRow {
                TabularSyntaxResolver.headerBackgroundColor.setFill()
                targetRect.fill()
            }
        }

        // Only draw character inside a block cursor (inverted when on, restored when off).
        // Never draw characters inside the 2pt vertical bar or underline, or for hidden tabular delimiters.
        if targetMorph == .block {
            let drawIndex = flag ? charIndex : eraseCharIndex
            if let idx = drawIndex, idx >= 0 && idx < nsStr.length {
                let charRange = nsStr.rangeOfComposedCharacterSequence(at: idx)
                let sub = nsStr.substring(with: charRange)
                let isHiddenDelim = isTabularDocument && (sub == (isTSV ? "\t" : ","))
                if !isHiddenDelim && !sub.contains("\n") && !sub.contains("\r") && !sub.trimmingCharacters(in: .whitespaces).isEmpty {
                    let effectiveFont = fontAt(characterIndex: idx)
                    let fgColor: NSColor
                    if flag {
                        fgColor = NSColor.textBackgroundColor
                    } else if isTabularDocument {
                        fgColor = NSColor.labelColor
                    } else {
                        let storedFgColor: NSColor? = {
                            guard let storage = self.textStorage, idx < storage.length else { return nil }
                            return storage.attribute(.foregroundColor, at: idx, effectiveRange: nil) as? NSColor
                        }()
                        fgColor = storedFgColor ?? self.textColor ?? NSColor.textColor
                    }
                    let attr: [NSAttributedString.Key: Any] = [
                        .font: effectiveFont,
                        .foregroundColor: fgColor
                    ]
                    let textY: CGFloat
                    if !isTabularDocument, let lm = self.layoutManager {
                        let glyphIndex = lm.glyphIndexForCharacter(at: idx)
                        if glyphIndex < lm.numberOfGlyphs {
                            let lineRect = lm.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
                            let glyphLoc = lm.location(forGlyphAt: glyphIndex)
                            let baselineY = lineRect.origin.y + glyphLoc.y + textContainerInset.height
                            textY = baselineY - lm.defaultBaselineOffset(for: effectiveFont)
                        } else {
                            let strSize = (sub as NSString).size(withAttributes: attr)
                            textY = targetRect.origin.y + max(0, (targetRect.height - strSize.height) / 2.0)
                        }
                    } else {
                        let strSize = (sub as NSString).size(withAttributes: attr)
                        textY = targetRect.origin.y + max(0, (targetRect.height - strSize.height) / 2.0)
                    }
                    (sub as NSString).draw(at: NSPoint(x: targetRect.origin.x, y: textY), withAttributes: attr)
                }
            }
        }

        NSGraphicsContext.restoreGraphicsState()
        lastDrawnCursorRect = targetRect
        if flag {
            let drawnCharIndex = hasValidChar ? charIndex : nil
            lastDrawnCursorCharIndex = drawnCharIndex
            lastDrawnCursorMorphology = morph
            lastDrawnCursorState = DrawnCursorState(
                rect: targetRect,
                proposedRect: rect,
                charIndex: drawnCharIndex,
                morphology: morph
            )
        }
    }

    override open func setSelectedRange(_ charRange: NSRange, affinity: NSSelectionAffinity, stillSelecting stillSelectingFlag: Bool) {
        if charRange != self.selectedRange() {
            invalidatePreviousCursorRect()
        }
        super.setSelectedRange(charRange, affinity: affinity, stillSelecting: stillSelectingFlag)
        self.currentSelectedRange = charRange
    }

    // MARK: - Spreadsheet Geometry & Calculations

    public func columnWidths() -> [CGFloat] {
        if let cached = cachedColumnWidths {
            return cached
        }
        guard let storage = self.textStorage else { return [] }
        let widths = tabularResolver.calculateColumnWidths(in: storage, isTSV: isTSV, wrapTableCells: wrapTableCells, customColumnWidths: customColumnWidths)
        cachedColumnWidths = widths
        return widths
    }

    public func isPointInHeaderRow(_ point: NSPoint) -> Bool {
        guard isTabularDocument else { return false }
        let r0 = rowRect(for: 0)
        let r0Height = r0?.height ?? 18.0
        let inNormalHeader = (rowIndex(at: point) == 0) || (point.y >= 0 && point.y <= (r0?.maxY ?? r0Height))
        if inNormalHeader {
            return true
        }
        let vRect = self.visibleRect
        if freezeFirstRow && vRect.origin.y > 0 {
            if point.y >= vRect.origin.y && point.y <= vRect.origin.y + r0Height {
                return true
            }
        }
        return false
    }

    public func dividerColumnIndex(at point: NSPoint, hitTolerance: CGFloat = 4.0) -> Int? {
        return nil
    }

    public func rowRect(for rowIndex: Int, recordRanges: [NSRange]? = nil) -> NSRect? {
        guard let storage = self.textStorage else { return nil }
        let fullString = storage.string as NSString
        guard fullString.length > 0 else {
            return NSRect(x: textContainerInset.width, y: textContainerInset.height, width: bounds.width, height: 18.0)
        }

        if isTabularDocument {
            let metrics = rowMetrics()
            let widths = columnWidths()
            let tableWidth = max(bounds.width, widths.reduce(0, +) + textContainerInset.width * 2)
            let baseHeight = TabularCellLayout.singleLineHeight(for: self.font?.pointSize ?? 13.0)
            if rowIndex >= 0 && rowIndex < metrics.rowHeights.count {
                return NSRect(
                    x: textContainerInset.width,
                    y: textContainerInset.height + metrics.rowOriginsY[rowIndex],
                    width: tableWidth,
                    height: metrics.rowHeights[rowIndex]
                )
            } else {
                let y = textContainerInset.height + metrics.totalHeight + CGFloat(max(0, rowIndex - metrics.rowHeights.count)) * baseHeight
                return NSRect(x: textContainerInset.width, y: y, width: tableWidth, height: baseHeight)
            }
        }

        guard let layoutManager = self.layoutManager, let textContainer = self.textContainer else { return nil }
        layoutManager.ensureLayout(for: textContainer)

        let records = recordRanges ?? tabularResolver.parseRecordRanges(in: fullString, isTSV: isTSV)
        guard rowIndex >= 0 && rowIndex < records.count else {
            let y = CGFloat(rowIndex) * 18.0 + textContainerInset.height
            return NSRect(x: textContainerInset.width, y: y, width: bounds.width, height: 18.0)
        }

        let recordRange = records[rowIndex]
        let glyphRange = layoutManager.glyphRange(forCharacterRange: recordRange, actualCharacterRange: nil)
        var rowBoundingRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        if rowBoundingRect.height == 0 {
            rowBoundingRect = layoutManager.lineFragmentRect(forGlyphAt: glyphRange.location, effectiveRange: nil)
        }
        rowBoundingRect.origin.x = textContainerInset.width
        rowBoundingRect.origin.y += textContainerInset.height
        rowBoundingRect.size.width = max(bounds.width, layoutManager.usedRect(for: textContainer).width)
        if rowBoundingRect.height == 0 { rowBoundingRect.size.height = 18.0 }
        return rowBoundingRect
    }

    public func columnRect(for colIndex: Int) -> NSRect? {
        let widths = columnWidths()
        guard colIndex >= 0 && colIndex < widths.count else { return nil }

        var startX = textContainerInset.width
        for i in 0..<colIndex {
            startX += widths[i]
        }
        let colWidth = widths[colIndex]
        let totalHeight: CGFloat
        if isTabularDocument {
            totalHeight = max(bounds.height, rowMetrics().totalHeight + textContainerInset.height * 2)
        } else {
            totalHeight = max(bounds.height, layoutManager?.usedRect(for: textContainer ?? NSTextContainer()).height ?? bounds.height)
        }
        return NSRect(x: startX, y: textContainerInset.height, width: colWidth, height: totalHeight)
    }

    public func rowIndex(at point: NSPoint, clamped: Bool = false) -> Int? {
        guard point.y.isFinite else { return nil }
        guard let storage = self.textStorage else { return clamped ? 0 : nil }
        let fullString = storage.string as NSString
        guard fullString.length > 0 else { return clamped ? 0 : nil }

        let recordRanges = tabularResolver.parseRecordRanges(in: fullString, isTSV: isTSV)
        guard !recordRanges.isEmpty else { return clamped ? 0 : nil }

        if let pinnedHeader = pinnedHeaderRect() {
            if point.y >= pinnedHeader.minY && point.y <= pinnedHeader.maxY {
                return 0
            }
            if clamped && point.y < pinnedHeader.minY {
                return 0
            }
        }

        guard let layoutManager = self.layoutManager, let textContainer = self.textContainer else {
            return clamped ? 0 : nil
        }
        layoutManager.ensureLayout(for: textContainer)

        if let firstRect = rowRect(for: 0, recordRanges: recordRanges) {
            if point.y < firstRect.minY {
                return clamped ? 0 : nil
            }
        }

        var low = 0
        var high = recordRanges.count - 1

        if let lastRect = rowRect(for: high, recordRanges: recordRanges) {
            if point.y > lastRect.maxY {
                return clamped ? high : nil
            }
        }

        while low <= high {
            let mid = (low + high) / 2
            guard let rect = rowRect(for: mid, recordRanges: recordRanges) else { break }

            if point.y < rect.minY {
                high = mid - 1
            } else if point.y > rect.maxY {
                low = mid + 1
            } else {
                return mid
            }
        }

        if clamped {
            return max(0, min(recordRanges.count - 1, low))
        }
        return nil
    }

    public func columnIndex(at point: NSPoint, clamped: Bool = false) -> Int? {
        let widths = columnWidths()
        guard !widths.isEmpty else { return clamped ? 0 : nil }

        if let pinnedCol = pinnedColumnRect() {
            if point.x >= pinnedCol.minX && point.x <= pinnedCol.maxX {
                return 0
            }
            if clamped && point.x < pinnedCol.minX {
                return 0
            }
        }

        let startX = textContainerInset.width
        if point.x < startX {
            return clamped ? 0 : nil
        }

        var currentX = startX
        for (i, w) in widths.enumerated() {
            let nextX = currentX + w
            if point.x >= currentX && point.x <= nextX {
                return i
            }
            currentX = nextX
        }

        if clamped {
            return widths.count - 1
        }
        return nil
    }

    public func positionCaret(atRow r: Int, column c: Int, intraCellOffset: Int = 0) {
        guard let storage = self.textStorage else { return }
        let fullString = storage.string as NSString
        guard fullString.length > 0 else {
            self.setSelectedRange(NSRange(location: 0, length: 0))
            if let session = self.session {
                session.setCursor(line: 1, byteCol: 1)
                synchronizeCaretWithSession()
                onCursorMoved?()
            }
            return
        }

        let recordRanges = tabularResolver.parseRecordRanges(in: fullString, isTSV: isTSV)
        guard !recordRanges.isEmpty else { return }
        let clampedRow = max(0, min(recordRanges.count - 1, r))
        let lr = recordRanges[clampedRow]

        var contentLength = lr.length
        while contentLength > 0 {
            let char = fullString.character(at: lr.location + contentLength - 1)
            if char == 10 || char == 13 {
                contentLength -= 1
            } else {
                break
            }
        }
        let contentRange = NSRange(location: lr.location, length: contentLength)
        let (fields, _) = tabularResolver.parseLine(in: fullString, range: contentRange, isTSV: isTSV)

        let targetOffset: Int
        if fields.isEmpty {
            targetOffset = contentRange.location
        } else {
            let clampedCol = max(0, min(fields.count - 1, c))
            let targetField = fields[clampedCol]
            let clampedIntra = max(0, min(targetField.range.length, intraCellOffset))
            targetOffset = targetField.range.location + clampedIntra
        }

        self.setSelectedRange(NSRange(location: targetOffset, length: 0))
        if let session = self.session {
            let vimPos = session.lineIndexTable.vimPosition(fromDocumentUtf16Offset: targetOffset)
            session.setCursor(line: vimPos.line, byteCol: vimPos.byteCol)
            synchronizeCaretWithSession()
            onCursorMoved?()
        }
    }

    public func positionCaret(at point: NSPoint) {
        let r = rowIndex(at: point, clamped: true) ?? 0
        let c = columnIndex(at: point, clamped: true) ?? 0
        positionCaret(atRow: r, column: c)
    }

    public func totalTabularRows() -> Int {
        guard let storage = self.textStorage else { return 0 }
        let fullString = storage.string as NSString
        guard fullString.length > 0 else { return 0 }
        return tabularResolver.parseRecordRanges(in: fullString, isTSV: isTSV).count
    }

    public func currentTabularCellDetails() -> (row: Int, column: Int, intraCellOffset: Int)? {
        guard isTabularDocument, let storage = self.textStorage else { return nil }
        let fullString = storage.string as NSString
        guard fullString.length > 0 else { return (row: 0, column: 0, intraCellOffset: 0) }

        let recordRanges = tabularResolver.parseRecordRanges(in: fullString, isTSV: isTSV)
        guard !recordRanges.isEmpty else { return (row: 0, column: 0, intraCellOffset: 0) }

        let offset = session?.cursorUtf16Offset ?? selectedRange().location

        var foundRow = 0
        for (r, lr) in recordRanges.enumerated() {
            if offset >= lr.location && offset < (lr.location + lr.length) {
                foundRow = r
                break
            } else if offset == (lr.location + lr.length) && r == recordRanges.count - 1 {
                foundRow = r
                break
            }
        }
        if offset >= fullString.length {
            foundRow = recordRanges.count - 1
        }

        let lr = recordRanges[foundRow]
        var contentLength = lr.length
        while contentLength > 0 {
            let char = fullString.character(at: lr.location + contentLength - 1)
            if char == 10 || char == 13 {
                contentLength -= 1
            } else {
                break
            }
        }
        let contentRange = NSRange(location: lr.location, length: contentLength)
        let (fields, _) = tabularResolver.parseLine(in: fullString, range: contentRange, isTSV: isTSV)

        guard !fields.isEmpty else {
            return (row: foundRow, column: 0, intraCellOffset: 0)
        }

        var foundCol = 0
        for i in 0..<fields.count {
            if i < fields.count - 1 {
                let nextFieldStart = fields[i + 1].range.location
                if offset >= fields[i].range.location && offset < nextFieldStart {
                    foundCol = i
                    break
                }
            } else {
                if offset >= fields[i].range.location {
                    foundCol = i
                    break
                }
            }
        }
        let currentField = fields[foundCol]
        let intraCellOffset = max(0, offset - currentField.range.location)
        return (row: foundRow, column: foundCol, intraCellOffset: intraCellOffset)
    }

    public func currentTabularCell() -> (row: Int, column: Int)? {
        guard let details = currentTabularCellDetails() else { return nil }
        return (row: details.row, column: details.column)
    }

    public func updateStatusDisplay() {
        onStatusChanged?()
    }

    // MARK: - Spreadsheet Cursors & Hover Gestures

    public static func makeDownwardArrowCursor() -> NSCursor {
        let size = NSSize(width: 20, height: 20)
        let img = NSImage(size: size, flipped: true) { _ in
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 7, y: 2))
            path.line(to: NSPoint(x: 13, y: 2))
            path.line(to: NSPoint(x: 13, y: 10))
            path.line(to: NSPoint(x: 18, y: 10))
            path.line(to: NSPoint(x: 10, y: 18))
            path.line(to: NSPoint(x: 2, y: 10))
            path.line(to: NSPoint(x: 7, y: 10))
            path.close()

            NSColor.white.setFill()
            path.fill()
            NSColor.black.setStroke()
            path.lineWidth = 1.5
            path.lineJoinStyle = .round
            path.stroke()
            return true
        }
        return NSCursor(image: img, hotSpot: NSPoint(x: 10, y: 18))
    }

    public static func makeRightwardArrowCursor() -> NSCursor {
        let size = NSSize(width: 20, height: 20)
        let img = NSImage(size: size, flipped: true) { _ in
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 2, y: 7))
            path.line(to: NSPoint(x: 10, y: 7))
            path.line(to: NSPoint(x: 10, y: 2))
            path.line(to: NSPoint(x: 18, y: 10))
            path.line(to: NSPoint(x: 10, y: 18))
            path.line(to: NSPoint(x: 10, y: 13))
            path.line(to: NSPoint(x: 2, y: 13))
            path.close()

            NSColor.white.setFill()
            path.fill()
            NSColor.black.setStroke()
            path.lineWidth = 1.5
            path.lineJoinStyle = .round
            path.stroke()
            return true
        }
        return NSCursor(image: img, hotSpot: NSPoint(x: 18, y: 10))
    }

    public static var downwardArrowCursor: NSCursor = makeDownwardArrowCursor()

    public static var rightwardArrowCursor: NSCursor = makeRightwardArrowCursor()

    public func cursorForPoint(_ point: NSPoint) -> NSCursor? {
        guard isTabularDocument else { return nil }
        if isResizingColumn {
            return NSCursor.resizeLeftRight
        }
        return nil
    }

    override open func cursorUpdate(with event: NSEvent) {
        if isTabularDocument {
            let pt = convert(event.locationInWindow, from: nil)
            if let cursor = cursorForPoint(pt) {
                cursor.set()
                return
            }
        }
        super.cursorUpdate(with: event)
    }

    override open func mouseMoved(with event: NSEvent) {
        if isTabularDocument {
            let pt = convert(event.locationInWindow, from: nil)
            if let cursor = cursorForPoint(pt) {
                cursor.set()
                return
            } else {
                NSCursor.iBeam.set()
            }
        }
        super.mouseMoved(with: event)
    }

    // MARK: - Spreadsheet Click & Drag Selection

    public func handleTabularMouseDown(at point: NSPoint, clickCount: Int = 1) -> Bool {
        guard isTabularDocument else { return false }
        self.window?.makeFirstResponder(self)
        return false
    }

    public func handleTabularMouseDragged(to point: NSPoint) {
        guard isTabularDocument else { return }
        if isResizingColumn, let i = resizingColumnIndex {
            let deltaX = point.x - resizeStartX
            let newWidth = max(30.0, initialColumnWidth + deltaX)
            if newWidth.isFinite && !newWidth.isNaN {
                customColumnWidths[i] = newWidth
                updateSyntaxStyling(force: true)
                if !wrapTableCells {
                    updateFrameForUnwrappedLines()
                }
                needsDisplay = true
            }
            return
        }
        if isDraggingCol, let start = dragStartColIndex {
            if let current = columnIndex(at: point) {
                let minC = min(start, current)
                let maxC = max(start, current)
                activeColDragRange = minC...maxC
                needsDisplay = true
            }
        } else if isDraggingRow, let start = dragStartRowIndex {
            if let current = rowIndex(at: point), current > 0 {
                let minR = min(start, current)
                let maxR = max(start, current)
                activeRowDragRange = minR...maxR
                needsDisplay = true
            }
        }
    }

    public func handleTabularMouseUp(at point: NSPoint) {
        guard isTabularDocument else { return }
        if isResizingColumn {
            isResizingColumn = false
            resizingColumnIndex = nil
            needsDisplay = true
            return
        }
        if isDraggingCol, let range = activeColDragRange {
            _ = copyColumnRange(from: range.lowerBound, to: range.upperBound)
            isDraggingCol = false
            dragStartColIndex = nil
            activeColDragRange = nil
            flashHighlight()
        } else if isDraggingRow, let range = activeRowDragRange {
            _ = copyRowRange(from: range.lowerBound, to: range.upperBound)
            isDraggingRow = false
            dragStartRowIndex = nil
            activeRowDragRange = nil
            flashHighlight()
        }
    }

    @discardableResult
    public func copyColumnRange(from startCol: Int, to endCol: Int) -> String {
        guard let storage = self.textStorage else { return "" }
        let minCol = min(startCol, endCol)
        let maxCol = max(startCol, endCol)
        let fullString = storage.string as NSString
        guard fullString.length > 0 else { return "" }

        let recordRanges = tabularResolver.parseRecordRanges(in: fullString, isTSV: isTSV)

        var resultLines: [String] = []
        let delimStr = isTSV ? "\t" : ","
        var firstColHeaderTitle = ""

        for (lIdx, lr) in recordRanges.enumerated() {
            var contentLength = lr.length
            while contentLength > 0 {
                let char = fullString.character(at: lr.location + contentLength - 1)
                if char == 10 || char == 13 {
                    contentLength -= 1
                } else {
                    break
                }
            }
            let cr = NSRange(location: lr.location, length: contentLength)
            let (fields, _) = tabularResolver.parseLine(in: fullString, range: cr, isTSV: isTSV)

            var rowCols: [String] = []
            for c in minCol...maxCol {
                if c < fields.count {
                    let fr = fields[c].range
                    let cellVal = fullString.substring(with: fr)
                    rowCols.append(cellVal)
                    if lIdx == 0 && c == minCol {
                        firstColHeaderTitle = cellVal
                    }
                } else {
                    rowCols.append("")
                }
            }
            resultLines.append(rowCols.joined(separator: delimStr))
        }

        let joined = resultLines.joined(separator: "\n")
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(joined, forType: .string)

        if let colStartRect = columnRect(for: minCol), let colEndRect = columnRect(for: maxCol) {
            self.transientFlashRect = NSRect(x: colStartRect.minX, y: 0, width: colEndRect.maxX - colStartRect.minX, height: bounds.height)
        }

        let feedback: String
        if minCol == maxCol {
            if !firstColHeaderTitle.isEmpty {
                feedback = "Column '\(firstColHeaderTitle)' copied to clipboard"
            } else {
                let letter = ColumnLetterRulerView.columnLetter(for: minCol)
                feedback = "Column \(letter) copied to clipboard"
            }
        } else {
            let startLetter = ColumnLetterRulerView.columnLetter(for: minCol)
            let endLetter = ColumnLetterRulerView.columnLetter(for: maxCol)
            feedback = "Columns \(startLetter)–\(endLetter) copied to clipboard"
        }
        onFlashFeedback?(feedback)
        needsDisplay = true
        return joined
    }

    @discardableResult
    public func copyRowRange(from startRow: Int, to endRow: Int) -> String {
        guard let storage = self.textStorage else { return "" }
        let minR = min(startRow, endRow)
        let maxR = max(startRow, endRow)
        let fullString = storage.string as NSString
        guard fullString.length > 0 else { return "" }

        let recordRanges = tabularResolver.parseRecordRanges(in: fullString, isTSV: isTSV)

        var selectedLines: [String] = []
        for r in minR...maxR {
            guard r < recordRanges.count else { continue }
            let lr = recordRanges[r]
            var contentLength = lr.length
            while contentLength > 0 {
                let char = fullString.character(at: lr.location + contentLength - 1)
                if char == 10 || char == 13 {
                    contentLength -= 1
                } else {
                    break
                }
            }
            let cr = NSRange(location: lr.location, length: contentLength)
            let lineText = fullString.substring(with: cr)
            selectedLines.append(lineText)
        }

        let joined = selectedLines.joined(separator: "\n")
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(joined, forType: .string)

        if let rowStartRect = rowRect(for: minR), let rowEndRect = rowRect(for: maxR) {
            self.transientFlashRect = NSRect(x: 0, y: rowStartRect.minY, width: bounds.width, height: rowEndRect.maxY - rowStartRect.minY)
        }

        let feedback: String
        if minR == maxR {
            feedback = "Row \(minR + 1) copied to clipboard"
        } else {
            feedback = "Rows \(minR + 1)–\(maxR + 1) copied to clipboard"
        }
        onFlashFeedback?(feedback)
        needsDisplay = true
        return joined
    }

    public func flashHighlight() {
        needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.transientFlashRect = nil
            self?.needsDisplay = true
        }
    }

    // MARK: - Dynamic Row Schema Alignment

    public func alignNewRowSchemaIfNeeded() {
        guard isTabularDocument, let session = session, let storage = self.textStorage else { return }
        let fullString = storage.string as NSString
        guard fullString.length > 0, session.lineIndexTable.lineCount > 1 else { return }

        let records = tabularRecordRanges()
        guard !records.isEmpty else { return }

        let headerRecord = records[0]
        var headerLen = headerRecord.length
        while headerLen > 0 {
            let c = fullString.character(at: headerRecord.location + headerLen - 1)
            if c == 10 || c == 13 {
                headerLen -= 1
            } else {
                break
            }
        }
        let headerContentRange = NSRange(location: headerRecord.location, length: headerLen)
        let (headerFields, _) = tabularResolver.parseLine(in: fullString, range: headerContentRange, isTSV: isTSV)
        let headerCols = headerFields.count
        guard headerCols > 1 else { return }

        let curLine = session.cursorPosition.line
        guard curLine >= 1 && curLine <= session.lineIndexTable.lineCount else { return }
        let curLineRange = session.lineIndexTable.characterRange(startLine: curLine, count: 1)
        guard curLineRange.location <= fullString.length && NSMaxRange(curLineRange) <= fullString.length else { return }
        guard curLineRange.length == 0 else { return }

        // Avoid inserting delimiters on a blank physical line inside the header or an open multiline quoted record.
        guard curLineRange.location >= NSMaxRange(headerRecord) else { return }
        var isAtRecordBoundary = (curLineRange.location == fullString.length)
        if !isAtRecordBoundary {
            var low = 1
            var high = records.count - 1
            while low <= high {
                let mid = (low + high) / 2
                let loc = records[mid].location
                if loc == curLineRange.location {
                    isAtRecordBoundary = true
                    break
                } else if loc < curLineRange.location {
                    low = mid + 1
                } else {
                    high = mid - 1
                }
            }
        }
        guard isAtRecordBoundary else { return }

        let delimChar: Character = isTSV ? "\t" : ","
        let placeholders = String(repeating: delimChar, count: headerCols - 1)
        session.feedKeys(placeholders)
        session.feedKeys("\u{1b}0i")
        synchronizeCaretWithSession()
    }

    // MARK: - Drawing: Gridlines & Frozen Panes

    override open func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if isTabularDocument {
            drawTabularCells(in: dirtyRect)
            drawGridlines(in: dirtyRect)
            drawSelectionAndFlash(in: dirtyRect)
            drawFrozenPanes(in: dirtyRect)
            drawResizeGuide(in: dirtyRect)
        }
    }

    public func drawTabularCells(in dirtyRect: NSRect) {
        guard isTabularDocument, let storage = self.textStorage else { return }
        let fullString = storage.string as NSString
        guard fullString.length > 0 else { return }

        let widths = columnWidths()
        guard !widths.isEmpty else { return }
        let recordRanges = tabularRecordRanges()
        guard !recordRanges.isEmpty else { return }

        let fontSize = self.font?.pointSize ?? 13.0
        let regularFont = VimMDFont.regular(size: fontSize)
        let boldFont = VimMDFont.bold(size: fontSize)
        let selection = selectedRange()

        // Precompute column X offsets
        var colXOffsets = [CGFloat]()
        colXOffsets.reserveCapacity(widths.count)
        var runningX = textContainerInset.width
        for w in widths {
            colXOffsets.append(runningX)
            runningX += w
        }

        let startRow = max(0, rowIndex(at: NSPoint(x: 0, y: dirtyRect.minY), clamped: true) ?? 0)
        var r = startRow
        while r < recordRanges.count {
            guard let rRect = rowRect(for: r, recordRanges: recordRanges) else { break }
            if rRect.minY > dirtyRect.maxY { break }

            if r == 0 && rRect.intersects(dirtyRect) {
                TabularSyntaxResolver.headerBackgroundColor.setFill()
                NSRect(x: 0, y: rRect.minY, width: max(bounds.width, runningX), height: rRect.height).fill()
            }

            let lr = recordRanges[r]
            var contentLen = lr.length
            while contentLen > 0 {
                let c = fullString.character(at: lr.location + contentLen - 1)
                if c == 10 || c == 13 { contentLen -= 1 } else { break }
            }

            if contentLen > 0 {
                let contentRange = NSRange(location: lr.location, length: contentLen)
                let (fields, _) = tabularResolver.parseLine(in: fullString, range: contentRange, isTSV: isTSV)
                let font = (r == 0) ? boldFont : regularFont

                for field in fields {
                    let col = field.columnIndex
                    guard col < widths.count, field.range.length > 0 else { continue }
                    let colX = colXOffsets[col]
                    let colW = widths[col]
                    if colX + colW < dirtyRect.minX || colX > dirtyRect.maxX {
                        continue
                    }
                    let cellRect = NSRect(x: colX, y: rRect.minY, width: colW, height: rRect.height)
                    let cellText = fullString.substring(with: field.range)
                    TabularCellLayout.drawCell(
                        text: cellText,
                        font: font,
                        color: NSColor.labelColor,
                        cellRect: cellRect,
                        wrap: wrapTableCells,
                        selectedRange: TabularCellLayout.localSelectionRange(selection: selection, fieldRange: field.range),
                        stack: tabularCellStack
                    )
                }
            }

            r += 1
        }
    }

    public func drawGridlines(in dirtyRect: NSRect) {
        let widths = columnWidths()
        guard !widths.isEmpty else { return }

        NSGraphicsContext.saveGraphicsState()
        NSColor.separatorColor.setStroke()
        let path = NSBezierPath()
        path.lineWidth = 1.0

        // Vertical column dividers
        var x = textContainerInset.width
        let totalHeight = max(bounds.height, rowMetrics().totalHeight + textContainerInset.height * 2)
        for w in widths {
            x += w
            if x >= dirtyRect.minX - 5 && x <= dirtyRect.maxX + 5 {
                path.move(to: NSPoint(x: floor(x) + 0.5, y: 0))
                path.line(to: NSPoint(x: floor(x) + 0.5, y: totalHeight))
            }
        }

        // Horizontal row dividers (only iterate rows intersecting dirtyRect)
        let recordRanges = tabularRecordRanges()
        if !recordRanges.isEmpty {
            let startRow = max(0, rowIndex(at: NSPoint(x: 0, y: dirtyRect.minY - 5), clamped: true) ?? 0)
            var r = startRow
            while r < recordRanges.count {
                guard let rect = rowRect(for: r, recordRanges: recordRanges) else { break }
                if rect.minY > dirtyRect.maxY + 5 { break }
                let y = rect.maxY
                if y >= dirtyRect.minY - 5 && y <= dirtyRect.maxY + 5 {
                    path.move(to: NSPoint(x: 0, y: floor(y) + 0.5))
                    path.line(to: NSPoint(x: bounds.width, y: floor(y) + 0.5))
                }
                r += 1
            }
        }

        path.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }

    public func drawSelectionAndFlash(in dirtyRect: NSRect) {
        if let rRange = activeRowDragRange {
            if let rStart = rowRect(for: rRange.lowerBound), let rEnd = rowRect(for: rRange.upperBound) {
                let highlightRect = NSRect(x: 0, y: rStart.minY, width: bounds.width, height: rEnd.maxY - rStart.minY)
                NSColor.selectedTextBackgroundColor.withAlphaComponent(0.25).setFill()
                highlightRect.fill()
            }
        }
        if let cRange = activeColDragRange {
            if let cStart = columnRect(for: cRange.lowerBound), let cEnd = columnRect(for: cRange.upperBound) {
                let highlightRect = NSRect(x: cStart.minX, y: 0, width: cEnd.maxX - cStart.minX, height: bounds.height)
                NSColor.selectedTextBackgroundColor.withAlphaComponent(0.25).setFill()
                highlightRect.fill()
            }
        }
        if let flash = transientFlashRect {
            NSColor.systemBlue.withAlphaComponent(0.2).setFill()
            flash.fill()
        }
    }

    public func drawResizeGuide(in dirtyRect: NSRect) {
        guard isResizingColumn, let resizingCol = resizingColumnIndex else { return }
        let widths = columnWidths()
        guard resizingCol >= 0 && resizingCol < widths.count else { return }
        var x = textContainerInset.width
        for k in 0...resizingCol {
            x += widths[k]
        }
        NSGraphicsContext.saveGraphicsState()
        NSColor.controlAccentColor.setStroke()
        let guidePath = NSBezierPath()
        guidePath.lineWidth = 2.0
        let totalHeight = max(bounds.height, rowMetrics().totalHeight + textContainerInset.height * 2)
        guidePath.move(to: NSPoint(x: floor(x), y: 0))
        guidePath.line(to: NSPoint(x: floor(x), y: totalHeight))
        guidePath.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }

    public func drawFrozenPanes(in dirtyRect: NSRect) {
        guard isTabularDocument else { return }
        guard let storage = self.textStorage else { return }
        let fullString = storage.string as NSString
        guard fullString.length > 0 else { return }

        let widths = columnWidths()
        guard !widths.isEmpty else { return }
        let col0Width = widths[0]

        let recordRanges = tabularRecordRanges()
        guard !recordRanges.isEmpty else { return }

        let regularFont = VimMDFont.regular(size: self.font?.pointSize ?? 13.0)
        let boldFont = VimMDFont.bold(size: self.font?.pointSize ?? 13.0)

        let headerRect = pinnedHeaderRect()
        let colRect = pinnedColumnRect()
        let cornerRect = pinnedCornerRect()
        let selection = selectedRange()

        func extractCellField(row: Int, col: Int) -> (text: String, range: NSRange)? {
            guard row >= 0 && row < recordRanges.count else { return nil }
            let lr = recordRanges[row]
            var len = lr.length
            while len > 0 {
                let c = fullString.character(at: lr.location + len - 1)
                if c == 10 || c == 13 { len -= 1 } else { break }
            }
            let (fields, _) = tabularResolver.parseLine(in: fullString, range: NSRange(location: lr.location, length: len), isTSV: isTSV)
            guard let field = fields.first(where: { $0.columnIndex == col }), field.range.length > 0 else { return nil }
            return (fullString.substring(with: field.range), field.range)
        }

        func localSelection(for fieldRange: NSRange) -> NSRange? {
            return TabularCellLayout.localSelectionRange(selection: selection, fieldRange: fieldRange)
        }

        // 1. Frozen First Column
        if let pinnedCol = colRect {
            var startRow = 0
            var low = 0, high = recordRanges.count - 1
            while low <= high {
                let mid = (low + high) / 2
                if let rRect = rowRect(for: mid, recordRanges: recordRanges) {
                    if rRect.maxY < pinnedCol.minY {
                        low = mid + 1
                    } else {
                        startRow = mid
                        high = mid - 1
                    }
                } else {
                    break
                }
            }

            var r = startRow
            while r < recordRanges.count {
                guard let rRect = rowRect(for: r, recordRanges: recordRanges) else { break }
                if rRect.minY > pinnedCol.maxY { break }

                let cellRect = NSRect(x: pinnedCol.origin.x, y: rRect.origin.y, width: col0Width, height: rRect.height)

                // Draw cell background
                NSColor.windowBackgroundColor.setFill()
                cellRect.fill()
                if r == 0 {
                    TabularSyntaxResolver.headerBackgroundColor.setFill()
                    cellRect.fill()
                }

                // Draw cell text
                if let cell = extractCellField(row: r, col: 0) {
                    TabularCellLayout.drawCell(
                        text: cell.text,
                        font: r == 0 ? boldFont : regularFont,
                        color: NSColor.labelColor,
                        cellRect: cellRect,
                        wrap: wrapTableCells,
                        selectedRange: localSelection(for: cell.range),
                        stack: tabularCellStack
                    )
                }

                // Draw horizontal row gridline at bottom of cell
                NSColor.separatorColor.setStroke()
                let hLine = NSBezierPath()
                hLine.lineWidth = 1.0
                let lineY = floor(rRect.maxY) + 0.5
                hLine.move(to: NSPoint(x: pinnedCol.origin.x, y: lineY))
                hLine.line(to: NSPoint(x: pinnedCol.maxX, y: lineY))
                hLine.stroke()

                r += 1
            }

            // Stroke right vertical separator line at pinnedCol.maxX
            NSColor.separatorColor.setStroke()
            let vLine = NSBezierPath()
            vLine.lineWidth = 1.0
            let lineX = floor(pinnedCol.maxX) + 0.5
            vLine.move(to: NSPoint(x: lineX, y: pinnedCol.minY))
            vLine.line(to: NSPoint(x: lineX, y: pinnedCol.maxY))
            vLine.stroke()
        }

        // 2. Frozen Top Row
        if let pinnedHeader = headerRect {
            NSColor.windowBackgroundColor.setFill()
            pinnedHeader.fill()
            TabularSyntaxResolver.headerBackgroundColor.setFill()
            pinnedHeader.fill()

            var currentX = textContainerInset.width
            for (colIdx, colW) in widths.enumerated() {
                let nextX = currentX + colW
                if nextX >= pinnedHeader.minX && currentX <= pinnedHeader.maxX {
                    let cellRect = NSRect(x: currentX, y: pinnedHeader.origin.y, width: colW, height: pinnedHeader.height)

                    if let cell = extractCellField(row: 0, col: colIdx) {
                        TabularCellLayout.drawCell(
                            text: cell.text,
                            font: boldFont,
                            color: NSColor.labelColor,
                            cellRect: cellRect,
                            wrap: wrapTableCells,
                            selectedRange: localSelection(for: cell.range),
                            stack: tabularCellStack
                        )
                    }

                    NSColor.separatorColor.setStroke()
                    let colSep = NSBezierPath()
                    colSep.lineWidth = 1.0
                    let dividerX = floor(nextX) + 0.5
                    colSep.move(to: NSPoint(x: dividerX, y: pinnedHeader.minY))
                    colSep.line(to: NSPoint(x: dividerX, y: pinnedHeader.maxY))
                    colSep.stroke()
                }
                currentX = nextX
            }

            NSColor.separatorColor.setStroke()
            let bLine = NSBezierPath()
            bLine.lineWidth = 1.0
            let bottomY = floor(pinnedHeader.maxY) + 0.5
            bLine.move(to: NSPoint(x: pinnedHeader.minX, y: bottomY))
            bLine.line(to: NSPoint(x: pinnedHeader.maxX, y: bottomY))
            bLine.stroke()
        }

        // 3. Top-Left Corner Anchor (Both frozen)
        if let pinnedCorner = cornerRect {
            NSColor.windowBackgroundColor.setFill()
            pinnedCorner.fill()
            TabularSyntaxResolver.headerBackgroundColor.setFill()
            pinnedCorner.fill()

            if let cell = extractCellField(row: 0, col: 0) {
                TabularCellLayout.drawCell(
                    text: cell.text,
                    font: boldFont,
                    color: NSColor.labelColor,
                    cellRect: pinnedCorner,
                    wrap: wrapTableCells,
                    selectedRange: localSelection(for: cell.range),
                    stack: tabularCellStack
                )
            }

            NSColor.separatorColor.setStroke()
            let vLine = NSBezierPath()
            vLine.lineWidth = 1.0
            let lineX = floor(pinnedCorner.maxX) + 0.5
            vLine.move(to: NSPoint(x: lineX, y: pinnedCorner.minY))
            vLine.line(to: NSPoint(x: lineX, y: pinnedCorner.maxY))
            vLine.stroke()

            let hLine = NSBezierPath()
            hLine.lineWidth = 1.0
            let lineY = floor(pinnedCorner.maxY) + 0.5
            hLine.move(to: NSPoint(x: pinnedCorner.minX, y: lineY))
            hLine.line(to: NSPoint(x: pinnedCorner.maxX, y: lineY))
            hLine.stroke()
        }
    }

    public func pinnedHeaderRect() -> NSRect? {
        guard isFirstRowFrozenActive else { return nil }
        guard let row0 = rowRect(for: 0) else { return nil }
        let origin = clipBoundsOrigin
        let hThick = horizontalRulerThickness
        let vThick = verticalRulerThickness
        let x = origin.x + vThick
        let y = origin.y + hThick
        let w = max(0, (enclosingScrollView?.contentView.bounds.width ?? visibleRect.width) - vThick)
        let h = row0.height
        return NSRect(x: x, y: y, width: w, height: h)
    }

    public func pinnedColumnRect() -> NSRect? {
        guard isFirstColumnFrozenActive else { return nil }
        let widths = columnWidths()
        guard !widths.isEmpty else { return nil }
        let col0Width = widths[0]
        let origin = clipBoundsOrigin
        let hThick = horizontalRulerThickness
        let vThick = verticalRulerThickness
        let x = origin.x + vThick
        let y = origin.y + hThick
        let w = col0Width
        let h = max(0, (enclosingScrollView?.contentView.bounds.height ?? visibleRect.height) - hThick)
        return NSRect(x: x, y: y, width: w, height: h)
    }

    public func pinnedCornerRect() -> NSRect? {
        guard isFirstRowFrozenActive && isFirstColumnFrozenActive else { return nil }
        guard let row0 = rowRect(for: 0) else { return nil }
        let widths = columnWidths()
        guard !widths.isEmpty else { return nil }
        let col0Width = widths[0]
        let origin = clipBoundsOrigin
        let hThick = horizontalRulerThickness
        let vThick = verticalRulerThickness
        let x = origin.x + vThick
        let y = origin.y + hThick
        return NSRect(x: x, y: y, width: col0Width, height: row0.height)
    }

    public func frozenColumnCellContent(row: Int) -> String? {
        guard let storage = self.textStorage else { return nil }
        let fullString = storage.string as NSString
        guard fullString.length > 0 else { return nil }
        let records = tabularRecordRanges()
        guard row >= 0 && row < records.count else { return nil }
        let lr = records[row]
        var len = lr.length
        while len > 0 {
            let c = fullString.character(at: lr.location + len - 1)
            if c == 10 || c == 13 { len -= 1 } else { break }
        }
        let (fields, _) = tabularResolver.parseLine(in: fullString, range: NSRange(location: lr.location, length: len), isTSV: isTSV)
        guard !fields.isEmpty else { return "" }
        return fullString.substring(with: fields[0].range)
    }

    public func frozenHeaderCellContent(column: Int) -> String? {
        guard let storage = self.textStorage else { return nil }
        let fullString = storage.string as NSString
        guard fullString.length > 0 else { return nil }
        let records = tabularRecordRanges()
        guard !records.isEmpty else { return nil }
        let lr = records[0]
        var len = lr.length
        while len > 0 {
            let c = fullString.character(at: lr.location + len - 1)
            if c == 10 || c == 13 { len -= 1 } else { break }
        }
        let (fields, _) = tabularResolver.parseLine(in: fullString, range: NSRange(location: lr.location, length: len), isTSV: isTSV)
        guard let field = fields.first(where: { $0.columnIndex == column }) else { return "" }
        return fullString.substring(with: field.range)
    }

    public func frozenCornerCellContent() -> String? {
        return frozenHeaderCellContent(column: 0)
    }

    public func caretCellCoordinates() -> (row: Int, col: Int) {
        if let details = currentTabularCellDetails() {
            return (details.row, details.column)
        }
        return (0, 0)
    }

    // MARK: - Mouse & Keyboard Event Handling

    override open func mouseDown(with event: NSEvent) {
        self.window?.makeFirstResponder(self)
        if isTabularDocument {
            let pt = convert(event.locationInWindow, from: nil)
            if handleTabularMouseDown(at: pt, clickCount: event.clickCount) {
                return
            }

            let savedScrollOrigin = enclosingScrollView?.contentView.bounds.origin

            let hitCorner = pinnedCornerRect()?.contains(pt) == true
            let hitHeader = !hitCorner && (pinnedHeaderRect()?.contains(pt) == true)
            let hitCol = !hitCorner && (pinnedColumnRect()?.contains(pt) == true)

            var r = rowIndex(at: pt, clamped: true) ?? 0
            var c = columnIndex(at: pt, clamped: true) ?? 0
            if hitCorner {
                r = 0
                c = 0
            } else if hitHeader {
                r = 0
            } else if hitCol {
                c = 0
            }

            positionCaret(atRow: r, column: c)

            if let sv = enclosingScrollView, let saved = savedScrollOrigin {
                if hitCorner {
                    sv.contentView.scroll(to: saved)
                    sv.reflectScrolledClipView(sv.contentView)
                } else if hitHeader {
                    let curX = sv.contentView.bounds.origin.x
                    sv.contentView.scroll(to: NSPoint(x: curX, y: saved.y))
                    sv.reflectScrolledClipView(sv.contentView)
                } else if hitCol {
                    let curY = sv.contentView.bounds.origin.y
                    sv.contentView.scroll(to: NSPoint(x: saved.x, y: curY))
                    sv.reflectScrolledClipView(sv.contentView)
                }
            }
            return
        }

        super.mouseDown(with: event)
        guard let session = session else { return }
        let charIndex = self.selectedRange().location
        if charIndex != NSNotFound {
            let vimPos = session.lineIndexTable.vimPosition(fromDocumentUtf16Offset: charIndex)
            session.setCursor(line: vimPos.line, byteCol: vimPos.byteCol)
            synchronizeCaretWithSession()
            onCursorMoved?()
        }
    }

    override open func mouseDragged(with event: NSEvent) {
        if isTabularDocument && (isDraggingCol || isDraggingRow || isResizingColumn) {
            let pt = convert(event.locationInWindow, from: nil)
            handleTabularMouseDragged(to: pt)
            return
        }
        super.mouseDragged(with: event)
    }

    override open func mouseUp(with event: NSEvent) {
        if isTabularDocument && (isDraggingCol || isDraggingRow || isResizingColumn) {
            let pt = convert(event.locationInWindow, from: nil)
            handleTabularMouseUp(at: pt)
            return
        }
        super.mouseUp(with: event)
    }

    override open func keyDown(with event: NSEvent) {
        guard let session = session else {
            super.keyDown(with: event)
            return
        }

        // Intercept macOS Cmd shortcuts
        if event.modifierFlags.contains(.command) {
            let key = event.charactersIgnoringModifiers ?? ""
            if key == "=" || key == "+" {
                zoomIn(nil)
                return
            } else if key == "-" {
                zoomOut(nil)
                return
            } else if key == "0" {
                actualSize(nil)
                return
            }
            if key == "z" {
                if event.modifierFlags.contains(.shift) {
                    session.redo()
                } else {
                    session.undo()
                }
                synchronizeCaretWithSession()
                updateSyntaxStyling(force: true)
                if let ruler = self.enclosingScrollView?.verticalRulerView as? LineNumberRulerView {
                    ruler.updateThickness(for: self)
                    ruler.needsDisplay = true
                }
                onCursorMoved?()
                return
            }
            super.keyDown(with: event)
            return
        }

        if session.mode == VIM_MODE_NORMAL || session.mode == VIM_MODE_VISUAL || session.mode == VIM_MODE_COMMAND {
            let wasCommand = (session.mode == VIM_MODE_COMMAND)
            let isNormal = (session.mode == VIM_MODE_NORMAL)

            // Cell-relative vertical navigation in spreadsheets for Normal mode
            if isNormal && isTabularDocument && !session.hasPendingCommand {
                let chars = event.characters ?? ""
                let isDown = (chars == "j" || event.keyCode == 125 || chars == "\u{F701}")
                let isUp = (chars == "k" || event.keyCode == 126 || chars == "\u{F700}")

                var parsedCount: Int? = nil
                var isDownCount = false
                var isUpCount = false
                if !isDown && !isUp && chars.count > 1 {
                    if let lastChar = chars.last, (lastChar == "j" || lastChar == "k") {
                        let prefix = chars.dropLast()
                        if let c = Int(prefix), c > 0 {
                            parsedCount = c
                            if lastChar == "j" { isDownCount = true }
                            if lastChar == "k" { isUpCount = true }
                        }
                    }
                }

                if isDown || isUp || isDownCount || isUpCount {
                    if let currentCell = currentTabularCellDetails() {
                        let count = parsedCount ?? max(1, session.commandCount)
                        session.clearCommandCount()
                        let direction = (isDown || isDownCount) ? 1 : -1
                        let totalRows = totalTabularRows()
                        let targetRow = max(0, min(totalRows - 1, currentCell.row + direction * count))
                        onUserAction?()
                        positionCaret(atRow: targetRow, column: currentCell.column, intraCellOffset: currentCell.intraCellOffset)
                        updateStatusDisplay()
                        return
                    }
                }
            }

            if let chars = event.characters, !chars.isEmpty {
                let isSearchNav = isNormal && (chars == "n" || chars == "N")
                let isSearchCR = wasCommand && (chars == "\r" || chars == "\n")
                let searchBuf = wasCommand ? session.commandLineBuffer : ""
                let isSearchCmd = searchBuf.hasPrefix("/") || searchBuf.hasPrefix("?")
                let searchPrefix = searchBuf.hasPrefix("?") ? "?" : "/"
                let searchPat = isSearchCmd ? String(searchBuf.dropFirst()) : ""

                // Dismiss previous transient status messages before feeding the new keystroke
                // so any fresh echo/feedback emitted below survives trailing status syncs.
                onUserAction?()
                session.feedKeys(chars)

                if isNormal && (chars == "o" || chars == "O") && isTabularDocument {
                    alignNewRowSchemaIfNeeded()
                }

                if isSearchCR && isSearchCmd && session.lastError == nil {
                    let activePat = searchPat.isEmpty ? (session.lastSearchPattern ?? "") : searchPat
                    if !activePat.isEmpty {
                        onSearchNavigated?("\(searchPrefix)\(activePat)")
                    }
                } else if isSearchNav && session.lastError == nil, let pat = session.lastSearchPattern {
                    onSearchNavigated?("/\(pat)")
                }

                if wasCommand && (chars == "\u{1b}") {
                    onCommandCancelled?()
                }

                synchronizeCaretWithSession()
                onCursorMoved?()
                onStatusChanged?()
                if session.shouldQuit {
                    onQuitRequested?()
                }
                return
            }
            if session.mode == VIM_MODE_COMMAND {
                if event.keyCode == 51 { // Backspace
                    session.feedKeys("\u{7f}")
                    synchronizeCaretWithSession()
                    onCursorMoved?()
                    onStatusChanged?()
                    return
                } else if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
                    let searchBuf = session.commandLineBuffer
                    let isSearchCmd = searchBuf.hasPrefix("/") || searchBuf.hasPrefix("?")
                    let searchPrefix = searchBuf.hasPrefix("?") ? "?" : "/"
                    let searchPat = isSearchCmd ? String(searchBuf.dropFirst()) : ""

                    onUserAction?()
                    session.feedKeys("\r")

                    if isSearchCmd && session.lastError == nil {
                        let activePat = searchPat.isEmpty ? (session.lastSearchPattern ?? "") : searchPat
                        if !activePat.isEmpty {
                            onSearchNavigated?("\(searchPrefix)\(activePat)")
                        }
                    }

                    synchronizeCaretWithSession()
                    onCursorMoved?()
                    onStatusChanged?()
                    if session.shouldQuit {
                        onQuitRequested?()
                    }
                    return
                } else if event.keyCode == 53 { // Escape
                    onCommandCancelled?()
                    session.feedKeys("\u{1b}")
                    synchronizeCaretWithSession()
                    onCursorMoved?()
                    onStatusChanged?()
                    return
                }
            }
            return
        }

        // Insert mode
        onUserAction?()
        // 1. Escape key
        if event.keyCode == 53 || event.characters == "\u{1b}" {
            session.feedKeys("\u{1b}")
            unmarkText()
            synchronizeCaretWithSession()
            onCursorMoved?()
            onStatusChanged?()
            return
        }

        // 1b. Spreadsheet cell-relative arrow keys
        if isTabularDocument {
            let chars = event.characters ?? ""
            let isDown = (event.keyCode == 125 || chars == "\u{F701}")
            let isUp = (event.keyCode == 126 || chars == "\u{F700}")
            if isDown || isUp {
                if let currentCell = currentTabularCellDetails() {
                    let direction = isDown ? 1 : -1
                    let totalRows = totalTabularRows()
                    let targetRow = max(0, min(totalRows - 1, currentCell.row + direction))
                    positionCaret(atRow: targetRow, column: currentCell.column, intraCellOffset: currentCell.intraCellOffset)
                    updateStatusDisplay()
                    return
                }
            }
        }

        // 2. Active IME composition
        if hasMarkedText() {
            if inputContext?.handleEvent(event) == true {
                return
            }
        }

        // 3. Direct Vim editing keys: Backspace, Return, Tab
        if event.keyCode == 51 { // Backspace
            session.feedKeys("\u{7f}")
            synchronizeCaretWithSession()
            onCursorMoved?()
            return
        } else if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
            session.feedKeys("\r")
            if isTabularDocument {
                alignNewRowSchemaIfNeeded()
            }
            synchronizeCaretWithSession()
            onCursorMoved?()
            return
        } else if event.keyCode == 48 { // Tab
            session.feedKeys("\t")
            synchronizeCaretWithSession()
            if isTabularDocument {
                updateSyntaxStyling(force: true)
                if !wrapTableCells {
                    updateFrameForUnwrappedLines()
                }
            }
            onCursorMoved?()
            return
        }

        // 4. Delegate to inputContext if it handles the event
        if let inputContext = self.inputContext, inputContext.handleEvent(event) {
            return
        }

        // 5. Normal typing fallback
        if let chars = event.characters, !chars.isEmpty {
            session.feedKeys(chars)
            synchronizeCaretWithSession()
            if isTabularDocument && (chars.contains(",") || chars.contains("\t")) {
                updateSyntaxStyling(force: true)
                if !wrapTableCells {
                    updateFrameForUnwrappedLines()
                }
            }
            onCursorMoved?()
        }
    }

    override open func deleteBackward(_ sender: Any?) {
        guard let session = session, session.mode == VIM_MODE_INSERT || session.mode == VIM_MODE_COMMAND || session.mode == VIM_MODE_REPLACE else { return }
        session.feedKeys("\u{7f}")
        synchronizeCaretWithSession()
        onCursorMoved?()
    }

    // MARK: - Viewport Zoom Controls

    @objc @IBAction open func zoomIn(_ sender: Any?) {
        guard let sv = enclosingScrollView else { return }
        let current = sv.magnification
        let target = min(3.0, current + 0.1)
        sv.magnification = target
        onMagnificationChanged?(target)
    }

    @objc @IBAction open func zoomOut(_ sender: Any?) {
        guard let sv = enclosingScrollView else { return }
        let current = sv.magnification
        let target = max(0.5, current - 0.1)
        sv.magnification = target
        onMagnificationChanged?(target)
    }

    @objc @IBAction open func actualSize(_ sender: Any?) {
        guard let sv = enclosingScrollView else { return }
        let target: CGFloat = 1.0
        sv.magnification = target
        onMagnificationChanged?(target)
    }

    // MARK: - Undo & Redo Integration

    private var customUndoManager: UndoManager?

    override open var undoManager: UndoManager? {
        if customUndoManager == nil {
            customUndoManager = VimUndoManagerProxy(sessionProvider: { [weak self] in self?.session })
        }
        return customUndoManager
    }

    @objc @IBAction open func undo(_ sender: Any?) {
        guard let session = session else { return }
        session.undo()
        synchronizeCaretWithSession()
        updateSyntaxStyling(force: true)
        if let ruler = self.enclosingScrollView?.verticalRulerView as? LineNumberRulerView {
            ruler.updateThickness(for: self)
            ruler.needsDisplay = true
        }
        onCursorMoved?()
    }

    @objc @IBAction open func redo(_ sender: Any?) {
        guard let session = session else { return }
        session.redo()
        synchronizeCaretWithSession()
        updateSyntaxStyling(force: true)
        if let ruler = self.enclosingScrollView?.verticalRulerView as? LineNumberRulerView {
            ruler.updateThickness(for: self)
            ruler.needsDisplay = true
        }
        onCursorMoved?()
    }

    override open func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(toggleWrapLines(_:)) {
            if let menuItem = item as? NSMenuItem {
                menuItem.state = self.wrapLines ? .on : .off
            }
            return true
        }
        if item.action == #selector(toggleFreezeFirstRow(_:)) {
            guard isTabularDocument else { return false }
            if let menuItem = item as? NSMenuItem {
                menuItem.state = self.freezeFirstRow ? .on : .off
            }
            return true
        }
        if item.action == #selector(toggleFreezeFirstColumn(_:)) {
            guard isTabularDocument else { return false }
            if let menuItem = item as? NSMenuItem {
                menuItem.state = self.freezeFirstColumn ? .on : .off
            }
            return true
        }
        if item.action == #selector(toggleWrapTableCells(_:)) {
            guard isTabularDocument else { return false }
            if let menuItem = item as? NSMenuItem {
                menuItem.state = self.wrapTableCells ? .on : .off
            }
            return true
        }
        if item.action == #selector(VimMDTextView.undo(_:)) {
            return session?.canUndo ?? false
        }
        if item.action == #selector(VimMDTextView.redo(_:)) {
            return session?.canRedo ?? false
        }
        if item.action == #selector(VimMDTextView.zoomIn(_:)) ||
           item.action == #selector(VimMDTextView.zoomOut(_:)) ||
           item.action == #selector(VimMDTextView.actualSize(_:)) {
            return enclosingScrollView?.allowsMagnification ?? true
        }
        return super.validateUserInterfaceItem(item)
    }

    // MARK: - Clipboard Synchronization

    override open func copy(_ sender: Any?) {
        guard let session = session else {
            super.copy(sender)
            return
        }

        if session.mode == VIM_MODE_VISUAL {
            session.feedKeys("y")
            synchronizeCaretWithSession()
            onCursorMoved?()
        } else {
            let range = self.selectedRange()
            if range.length > 0 {
                let nsStr = self.string as NSString
                if range.location + range.length <= nsStr.length {
                    let sub = nsStr.substring(with: range)
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(sub, forType: .string)
                    session.setYankBuffer(text: sub, linewise: false)
                }
            } else {
                session.feedKeys("yy")
                synchronizeCaretWithSession()
                onCursorMoved?()
            }
        }
    }

    override open func paste(_ sender: Any?) {
        guard let session = session else {
            super.paste(sender)
            return
        }

        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            return
        }

        if session.mode == VIM_MODE_INSERT || session.mode == VIM_MODE_REPLACE {
            session.insertText(text)
            synchronizeCaretWithSession()
            onCursorMoved?()
        } else if session.mode == VIM_MODE_VISUAL {
            session.setYankBuffer(text: text, linewise: text.hasSuffix("\n"))
            session.feedKeys("p")
            synchronizeCaretWithSession()
            onCursorMoved?()
        } else {
            session.setYankBuffer(text: text, linewise: text.hasSuffix("\n"))
            session.feedKeys("p")
            synchronizeCaretWithSession()
            onCursorMoved?()
        }
    }

    // MARK: - NSTextInputClient overrides

    override open func insertText(_ string: Any, replacementRange: NSRange) {
        let text: String
        if let attr = string as? NSAttributedString {
            text = attr.string
        } else if let str = string as? String {
            text = str
        } else {
            return
        }

        if session?.mode == VIM_MODE_INSERT || session?.mode == VIM_MODE_REPLACE {
            if text.count > 1 {
                session?.insertText(text)
            } else {
                session?.feedKeys(text)
            }
            synchronizeCaretWithSession()
        }
    }

    public var modeLabelText: String {
        guard let session = session else { return "" }
        return VimModeTheme.statusLabelText(for: session.mode)
    }

    override open func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let text: String
        if let attr = string as? NSAttributedString {
            text = attr.string
        } else if let str = string as? String {
            text = str
        } else {
            return
        }
        let loc = self.selectedRange().location
        self.activeMarkedRange = NSRange(location: loc, length: (text as NSString).length)
    }

    override open func unmarkText() {
        self.activeMarkedRange = NSRange(location: NSNotFound, length: 0)
    }

    override open func selectedRange() -> NSRange {
        return currentSelectedRange
    }

    override open func markedRange() -> NSRange {
        return activeMarkedRange
    }

    override open func hasMarkedText() -> Bool {
        return activeMarkedRange.location != NSNotFound
    }

    override open func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        let nsString = self.string as NSString
        guard range.location < nsString.length else { return nil }
        let length = min(range.length, nsString.length - range.location)
        let sub = nsString.substring(with: NSRange(location: range.location, length: length))
        actualRange?.pointee = NSRange(location: range.location, length: length)
        return NSAttributedString(string: sub)
    }

    override open func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        return [.underlineStyle, .foregroundColor]
    }

    override open func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        return self.frame
    }

    override open func characterIndex(for point: NSPoint) -> Int {
        return 0
    }
}

private class VimUndoManagerProxy: UndoManager {
    private let sessionProvider: () -> VimSession?

    init(sessionProvider: @escaping () -> VimSession?) {
        self.sessionProvider = sessionProvider
        super.init()
    }

    override var canUndo: Bool {
        return sessionProvider()?.canUndo ?? false
    }

    override var canRedo: Bool {
        return sessionProvider()?.canRedo ?? false
    }

    override func undo() {
        sessionProvider()?.undo()
    }

    override func redo() {
        sessionProvider()?.redo()
    }
}
