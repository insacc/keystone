import AppKit
import BrowserCore

/// A note in the page area: a native rich-text editor (fonts, bold, italic,
/// underline, lists, links, find) that saves itself half a second after typing
/// stops, and when it leaves the screen.
@MainActor
final class NoteEditorView: NSView, NSTextViewDelegate {
    static let saveDelay: Duration = .milliseconds(500)

    let noteID: SidebarItemID
    let textView: NSTextView
    private let scroll = NSScrollView()
    private let save: (NoteContent) -> Void
    private var pending: Task<Void, Never>?
    private(set) var isDirty = false

    init(noteID: SidebarItemID, content: NoteContent, save: @escaping (NoteContent) -> Void) {
        self.noteID = noteID
        self.save = save
        let textView = NoteTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        self.textView = textView
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        textView.isRichText = true
        textView.allowsUndo = true
        textView.usesFontPanel = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticLinkDetectionEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = true
        textView.importsGraphics = false
        textView.allowsImageEditing = false
        textView.font = NoteTextView.bodyFont
        textView.textContainerInset = NoteTextView.inset
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textStorage?.setAttributedString(content.attributed)
        // A new note starts with its title line, like Arc's notes.
        textView.typingAttributes[.font] = textView.string.isEmpty ? NoteTextView.titleFont : NoteTextView.bodyFont
        textView.delegate = self
        textView.setAccessibilityLabel("Note")
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autoresizingMask = [.width, .height]
        addSubview(scroll)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        scroll.frame = bounds
    }

    /// Layer colours are resolved once; re-resolve them when light/dark changes,
    /// or the old colour shows around the text (the scroller's gutter).
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            flush()
        } else {
            window?.makeFirstResponder(textView)
        }
    }

    /// Return at the end of the title line continues in body text.
    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)),
              let font = textView.typingAttributes[.font] as? NSFont,
              font.pointSize == NoteTextView.titleFont.pointSize else { return false }
        textView.insertNewline(nil)
        textView.typingAttributes[.font] = NoteTextView.bodyFont
        return true
    }

    func textDidChange(_ notification: Notification) {
        isDirty = true
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Saves now if anything changed.
    func flush() {
        pending?.cancel()
        pending = nil
        guard isDirty, let storage = textView.textStorage else { return }
        isDirty = false
        save(NoteContent(storage))
    }

    /// Whether this note's editor is where the user is typing.
    var isEditing: Bool { window?.firstResponder === textView }

    // MARK: Formatting (⌘B / ⌘I / ⌘U)

    func toggleTrait(_ trait: NSFontTraitMask) {
        let manager = NSFontManager.shared
        let range = textView.selectedRange()
        // The selection's first character decides whether the trait goes on or off.
        let selectedFont = range.length > 0 ? textView.textStorage?.attribute(.font, at: range.location, effectiveRange: nil)
            as? NSFont : nil
        let current = selectedFont ?? textView.typingAttributes[.font] as? NSFont ?? NoteTextView.bodyFont
        let hasTrait = manager.traits(of: current).contains(trait)
        func convert(_ font: NSFont) -> NSFont {
            hasTrait ? manager.convert(font, toNotHaveTrait: trait) : manager.convert(font, toHaveTrait: trait)
        }
        if range.length > 0, let storage = textView.textStorage, textView.shouldChangeText(in: range, replacementString: nil) {
            storage.beginEditing()
            storage.enumerateAttribute(.font, in: range) { value, subrange, _ in
                storage.addAttribute(.font, value: convert(value as? NSFont ?? current), range: subrange)
            }
            storage.endEditing()
            textView.didChangeText()
        }
        textView.typingAttributes[.font] = convert(current)
    }

    func toggleUnderline() {
        textView.underline(nil)
    }
}

/// The note's text view: a large title line, then body text; an empty note shows
/// a placeholder title and hint instead of a bare caret.
@MainActor
final class NoteTextView: NSTextView {
    static let titleFont = NSFont.systemFont(ofSize: 28, weight: .bold)
    static let bodyFont = NSFont.systemFont(ofSize: 15)
    static let inset = NSSize(width: 56, height: 44)

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty else { return }
        let origin = NSPoint(x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0),
                             y: textContainerInset.height)
        let title = NSAttributedString(string: "Untitled", attributes: [
            .font: Self.titleFont, .foregroundColor: NSColor.placeholderTextColor,
        ])
        title.draw(at: origin)
        let hint = NSAttributedString(string: "Write anything. Notes save as you type.", attributes: [
            .font: Self.bodyFont, .foregroundColor: NSColor.placeholderTextColor,
        ])
        hint.draw(at: NSPoint(x: origin.x, y: origin.y + title.size().height + 10))
    }

    override func didChangeText() {
        super.didChangeText()
        // The placeholder comes and goes with the first character.
        if string.count <= 1 { needsDisplay = true }
    }
}
