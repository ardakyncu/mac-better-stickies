import AppKit

protocol PadTextOwner: AnyObject {
    func textWillEdit(_ view: PadTextView, inserting text: String?, range: NSRange)
    func textDidEdit(_ view: PadTextView)
    func textDidSelect(_ view: PadTextView)
    /// Return pressed. Answer true when handled.
    func textReturn(_ view: PadTextView) -> Bool
    /// The cursor tries to go past the first or last line.
    func textLeave(_ view: PadTextView, up: Bool)
    func textEmptyBackspace(_ view: PadTextView)
    func textPaste(image file: ImageFile, _ view: PadTextView)
    func textPaste(table: Table, _ view: PadTextView)
    func textEscape()
    func textUndo(redo: Bool)
    /// ⌘Return: ticks the box on this line.
    func textTick()
    func canUndo(redo: Bool) -> Bool
}

/// The text view used for every piece of text in a note.
final class PadTextView: NSTextView, Restyled {
    enum Mode { case note, source, code, cell }
    /// Keys that move between the cells of a table.
    enum Step { case up, down, left, right, tab, backTab, enter, emptyBackspace, leave }
    /// For cells: answer false when the cursor should leave the table.
    var onStep: ((Step) -> Bool)?
    var onPasteTable: ((Table) -> Void)?
    weak var owner: PadTextOwner?
    var mode = Mode.note

    static func make(_ mode: Mode, owner: PadTextOwner) -> PadTextView {
        let v = PadTextView(usingTextLayoutManager: true)
        v.mode = mode; v.owner = owner
        v.isRichText = false; v.importsGraphics = false; v.allowsUndo = false
        v.drawsBackground = false
        v.textContainerInset = .zero
        v.textContainer?.lineFragmentPadding = 0
        v.textContainer?.widthTracksTextView = false
        v.isVerticallyResizable = false; v.isHorizontallyResizable = false
        v.isAutomaticQuoteSubstitutionEnabled = false; v.isAutomaticDashSubstitutionEnabled = false
        v.isAutomaticSpellingCorrectionEnabled = false; v.isContinuousSpellCheckingEnabled = false
        v.isAutomaticLinkDetectionEnabled = false; v.isAutomaticDataDetectionEnabled = false
        v.isAutomaticTextReplacementEnabled = mode == .note; v.smartInsertDeleteEnabled = false
        v.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        v.insertionPointColor = Look.text
        v.restyle()
        v.delegate = v
        v.setAccessibilityLabel(mode == .code ? "Code" : mode == .source ? "Note as Markdown" : "Note text")
        return v
    }

    func restyle() { selectedTextAttributes = [.backgroundColor: Look.selection] }

    var ns: NSString { string as NSString }
    var caret: Int { selectedRange().location }
    func lineRange(at location: Int) -> NSRange {
        var start = 0, end = 0
        ns.getLineStart(&start, end: nil, contentsEnd: &end, for: NSRange(location: min(location, ns.length), length: 0))
        return NSRange(location: start, length: end - start)
    }
    /// The hidden list start on the line at `location`, in whole-text positions.
    func hiddenPrefix(at location: Int) -> (range: NSRange, prefix: Markdown.Prefix)? {
        guard mode == .note else { return nil }
        let line = lineRange(at: location)
        guard let p = Markdown.prefix(of: ns.substring(with: line)), p.isHidden else { return nil }
        return (NSRange(location: line.location, length: p.length), p)
    }

    /// Every change goes through here, so undo and saving always see it.
    func replace(_ range: NSRange, _ text: String, select: NSRange? = nil) {
        guard shouldChangeText(in: range, replacementString: text) else { return }
        textStorage?.replaceCharacters(in: range, with: text)
        setSelectedRange(select ?? NSRange(location: range.location + (text as NSString).length, length: 0))
        didChangeText()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: VoiceOver

    /// The hidden symbols of a list are read as what you see. Every position in the text stays the same.
    private func spoken(_ range: NSRange) -> String {
        guard mode == .note, NSMaxRange(range) <= ns.length else { return NSMaxRange(range) <= ns.length ? ns.substring(with: range) : "" }
        let all = NSMutableString(string: string)
        var at = 0
        while at <= ns.length {
            let line = lineRange(at: at)
            if let p = hiddenPrefix(at: at) {
                let sign: String
                switch p.prefix.kind { case .check(let done): sign = done ? "☑" : "☐"; case .bullet: sign = "•"; default: sign = " " }
                all.replaceCharacters(in: p.range, with: sign.padding(toLength: p.range.length, withPad: " ", startingAt: 0))
            }
            at = NSMaxRange(line) + 1
        }
        return all.substring(with: range)
    }
    override func accessibilityValue() -> String? { spoken(NSRange(location: 0, length: ns.length)) }
    override func accessibilityString(for range: NSRange) -> String? { spoken(range) }
    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        guard let old = super.accessibilityAttributedString(for: range), old.length == range.length else { return NSAttributedString(string: spoken(range)) }
        let new = NSMutableAttributedString(attributedString: old)
        new.mutableString.setString(spoken(range))
        return new
    }

    // MARK: Keys

    /// Moves within the table, or out of it.
    private func go(_ step: Step) {
        if onStep?(step) != true, step != .backTab { owner?.textLeave(self, up: step == .up || step == .left) }
    }

    override func insertNewline(_ sender: Any?) {
        if mode == .cell { return go(NSApp.currentEvent?.modifierFlags.contains(.command) == true ? .leave : .enter) }
        if NSApp.currentEvent?.modifierFlags.contains(.command) == true { owner?.textTick(); return }
        if owner?.textReturn(self) == true { return }
        guard mode == .note, selectedRange().length == 0 else { return super.insertNewline(sender) }
        let line = lineRange(at: caret)
        guard let p = Markdown.prefix(of: ns.substring(with: line)), caret >= line.location + p.length else { return super.insertNewline(sender) }
        if line.length == p.length {
            replace(line, "") // Return on an empty item ends the list.
        } else {
            replace(selectedRange(), "\n" + p.next)
        }
    }

    override func insertTab(_ sender: Any?) {
        if mode == .cell { return go(.tab) }
        if mode == .code { return replace(selectedRange(), "  ") }
        let line = lineRange(at: caret)
        if mode == .note, Markdown.prefix(of: ns.substring(with: line)) != nil {
            let at = selectedRange()
            replace(NSRange(location: line.location, length: 0), "  ", select: NSRange(location: at.location + 2, length: at.length))
        } else { super.insertTab(sender) }
    }

    override func insertBacktab(_ sender: Any?) {
        if mode == .cell { return go(.backTab) }
        let line = lineRange(at: caret), spaces = ns.substring(with: line).prefix(2).prefix { $0 == " " }.count
        guard mode != .source, spaces > 0 else { return }
        let at = selectedRange()
        replace(NSRange(location: line.location, length: spaces), "", select: NSRange(location: max(line.location, at.location - spaces), length: at.length))
    }

    override func deleteBackward(_ sender: Any?) {
        if selectedRange().length == 0 {
            if ns.length == 0, mode == .cell, onStep?(.emptyBackspace) == true { return }
            if ns.length == 0 { owner?.textEmptyBackspace(self); return }
            if stripPrefix() { return }
        }
        super.deleteBackward(sender)
    }
    override func deleteWordBackward(_ sender: Any?) {
        if selectedRange().length == 0, stripPrefix() { return }
        super.deleteWordBackward(sender)
    }
    override func deleteToBeginningOfLine(_ sender: Any?) {
        if selectedRange().length == 0 {
            if stripPrefix() { return }
            if let p = hiddenPrefix(at: caret) { return replace(NSRange(location: NSMaxRange(p.range), length: caret - NSMaxRange(p.range)), "") }
        }
        super.deleteToBeginningOfLine(sender)
    }
    /// Backspace at the start of an item turns it into plain text.
    private func stripPrefix() -> Bool {
        guard let p = hiddenPrefix(at: caret), caret == NSMaxRange(p.range) else { return false }
        replace(p.range, "")
        return true
    }
    override func deleteForward(_ sender: Any?) {
        // Joining with the next item must not leave its hidden symbols in the middle of a line.
        if selectedRange().length == 0, caret < ns.length, caret == NSMaxRange(lineRange(at: caret)), let p = hiddenPrefix(at: caret + 1) {
            return replace(NSRange(location: caret, length: 1 + p.range.length), "", select: selectedRange())
        }
        super.deleteForward(sender)
    }

    private func move(_ up: Bool, _ key: Step, _ step: () -> Void) {
        let before = selectedRange()
        // In a cell with one line, Up and Down go straight to the next row.
        if mode == .cell, key == .up || key == .down, frame.height < 1.5 * Look.line { return go(key) }
        step()
        if mode == .cell { if before.length == 0, selectedRange() == before { go(key) }; return }
        if before.length == 0, selectedRange() == before { owner?.textLeave(self, up: up) }
    }
    override func moveUp(_ sender: Any?) { move(true, .up) { super.moveUp(sender) } }
    override func moveDown(_ sender: Any?) { move(false, .down) { super.moveDown(sender) } }
    override func moveLeft(_ sender: Any?) { move(true, .left) { super.moveLeft(sender) } }
    override func moveRight(_ sender: Any?) { move(false, .right) { super.moveRight(sender) } }
    override func cancelOperation(_ sender: Any?) { owner?.textEscape() }

    @objc func toggleBold(_ sender: Any?) { wrap("**") }
    @objc func toggleItalic(_ sender: Any?) { wrap("_") }
    private func wrap(_ mark: String) {
        guard mode != .code else { return }
        let r = selectedRange(), n = (mark as NSString).length
        let outer = NSRange(location: r.location - n, length: r.length + 2 * n)
        if outer.location >= 0, NSMaxRange(outer) <= ns.length {
            let s = ns.substring(with: outer)
            if s.hasPrefix(mark) && s.hasSuffix(mark) && s.count >= 2 * n {
                return replace(outer, ns.substring(with: r), select: NSRange(location: outer.location, length: r.length))
            }
        }
        replace(r, mark + ns.substring(with: r) + mark, select: NSRange(location: r.location + n, length: r.length))
    }

    // MARK: Undo, kept per note

    @objc func undo(_ sender: Any?) { owner?.textUndo(redo: false) }
    @objc func redo(_ sender: Any?) { owner?.textUndo(redo: true) }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): return owner?.canUndo(redo: false) ?? false
        case #selector(redo(_:)): return owner?.canUndo(redo: true) ?? false
        case #selector(toggleBold(_:)), #selector(toggleItalic(_:)): return mode != .code
        case #selector(paste(_:)) where mode == .note && ImageFile(Clipboard.board) != nil: return true
        default: return super.validateUserInterfaceItem(item)
        }
    }

    // MARK: Paste and drop

    override func paste(_ sender: Any?) { insert(from: Clipboard.board) }
    override func pasteAsPlainText(_ sender: Any?) { insert(from: Clipboard.board) }
    private func insert(from board: NSPasteboard) {
        if mode == .note, let file = ImageFile(board) { owner?.textPaste(image: file, self); return }
        if mode == .note, let table = Table(board) { owner?.textPaste(table: table, self); return }
        if mode == .cell, let table = Table(board) { onPasteTable?(table); return }
        guard var text = board.string(forType: .string) else { return }
        text = PadTextView.clean(text)
        if mode == .cell { text = Table.oneLine(text.trimmingCharacters(in: .newlines)) }
        replace(selectedRange(), mode == .note ? Markdown.tidyChecks(text) : text)
    }
    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{2029}", with: "\n").replacingOccurrences(of: "\u{fffc}", with: "")
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { mode == .note ? super.acceptableDragTypes + ImageFile.types : super.acceptableDragTypes }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        mode == .note && ImageFile.canRead(sender.draggingPasteboard) ? .copy : super.draggingEntered(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        mode == .note && ImageFile.canRead(sender.draggingPasteboard) ? .copy : super.draggingUpdated(sender)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if mode == .note, let file = ImageFile(sender.draggingPasteboard) { owner?.textPaste(image: file, self); return true }
        return super.performDragOperation(sender)
    }
}

extension PadTextView: NSTextViewDelegate {
    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString text: String?) -> Bool {
        if text != nil { owner?.textWillEdit(self, inserting: text, range: range) }
        return true
    }
    func textDidChange(_ notification: Notification) {
        if mode == .note, !hasMarkedText() { finishShortCheck() }
        owner?.textDidEdit(self)
    }
    /// Typing "[] " starts a checklist item.
    private func finishShortCheck() {
        let line = lineRange(at: caret), text = ns.substring(with: line)
        guard line.length < 16, caret == NSMaxRange(line), text.hasSuffix("] "), Markdown.prefix(of: text) == nil else { return }
        let tidy = Markdown.tidyChecks(text)
        if tidy != text {
            textStorage?.replaceCharacters(in: line, with: tidy)
            setSelectedRange(NSRange(location: line.location + (tidy as NSString).length, length: 0))
        }
    }
    func textViewDidChangeSelection(_ notification: Notification) { owner?.textDidSelect(self) }

    /// Keeps the cursor out of the hidden symbols at the start of list lines.
    func textView(_ textView: NSTextView, willChangeSelectionFromCharacterRange old: NSRange, toCharacterRange new: NSRange) -> NSRange {
        guard mode == .note, !hasMarkedText() else { return new }
        if new.length == 0 {
            guard let p = hiddenPrefix(at: new.location), new.location < NSMaxRange(p.range) else { return new }
            let end = NSMaxRange(p.range), steppedLeft = old.length == 0 && old.location == end && new.location == end - 1
            return NSRange(location: steppedLeft && p.range.location > 0 ? p.range.location - 1 : end, length: 0)
        }
        var start = new.location, end = NSMaxRange(new)
        if let p = hiddenPrefix(at: start), start > p.range.location, start < NSMaxRange(p.range) { start = p.range.location }
        if let p = hiddenPrefix(at: end), end > p.range.location, end < NSMaxRange(p.range) { end = p.range.location }
        return NSRange(location: start, length: max(0, end - start))
    }
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if let url = (link as? URL).flatMap({ Markdown.safeURL($0.absoluteString) }) { NSWorkspace.shared.open(url) }
        return true
    }
}

/// An image on the pasteboard, as a file or as raw pixels.
struct ImageFile {
    static let types: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff]
    private static let endings = ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff"]
    var data: Data
    var ending: String

    static func canRead(_ board: NSPasteboard) -> Bool {
        if let url = NSURL(from: board) as URL?, url.isFileURL { return endings.contains(url.pathExtension.lowercased()) }
        return board.string(forType: .string) == nil && board.availableType(from: [.png, .tiff]) != nil
    }
    init?(_ board: NSPasteboard) {
        guard Self.canRead(board) else { return nil }
        if let url = NSURL(from: board) as URL?, url.isFileURL {
            guard let data = try? Data(contentsOf: url), NSImage(data: data) != nil else { return nil }
            self.data = data; ending = url.pathExtension.lowercased()
        } else {
            guard let raw = board.data(forType: .png) ?? board.data(forType: .tiff).flatMap({ NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }) else { return nil }
            data = raw; ending = "png"
        }
    }
}
