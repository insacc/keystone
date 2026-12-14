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
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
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
        textView.font = .systemFont(ofSize: 15)
        textView.textContainerInset = NSSize(width: 48, height: 36)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.typingAttributes[.font] = NSFont.systemFont(ofSize: 15)
        textView.textStorage?.setAttributedString(content.attributed)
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
        let current = selectedFont ?? textView.typingAttributes[.font] as? NSFont ?? .systemFont(ofSize: 15)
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
