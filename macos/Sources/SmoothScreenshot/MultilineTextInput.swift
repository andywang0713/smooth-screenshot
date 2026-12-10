import AppKit

@MainActor
final class AnnotationTextView: NSTextView {
    var onSubmit: () -> Void = {}
    var onCancel: () -> Void = {}

    private func isSubmit(_ event: NSEvent) -> Bool {
        (event.keyCode == 36 || event.keyCode == 76) && event.modifierFlags.contains(.command) && !hasMarkedText()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isSubmit(event) { onSubmit(); return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if isSubmit(event) { onSubmit(); return }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) { onCancel() }
}

@MainActor
final class MultilineTextInput: NSScrollView, NSTextViewDelegate {
    let textView: AnnotationTextView
    var preferredTextWidth: CGFloat? { didSet { if oldValue != preferredTextWidth { needsLayout = true } } }
    var onChange: () -> Void = {}
    var string: String {
        get { textView.string }
        set { textView.string = newValue; updateDocument(); onChange() }
    }
    var textWidth: CGFloat { max(1, textView.textContainer?.containerSize.width ?? contentSize.width) }
    var textHeight: CGFloat {
        guard let manager = textView.layoutManager, let container = textView.textContainer else { return 24 }
        manager.ensureLayout(for: container)
        return ceil(manager.usedRect(for: container).height + textView.textContainerInset.height * 2 + 4)
    }

    override init(frame frameRect: NSRect) {
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: max(1, frameRect.width - 12), height: .greatestFiniteMagnitude))
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        textView = AnnotationTextView(frame: .zero, textContainer: container)
        super.init(frame: frameRect)
        borderType = .lineBorder
        hasVerticalScroller = true
        hasHorizontalScroller = false
        autohidesScrollers = true
        scrollerStyle = .overlay
        drawsBackground = true
        backgroundColor = .white
        appearance = NSAppearance(named: .aqua)
        textView.font = .systemFont(ofSize: 13, weight: .semibold)
        textView.textColor = .black
        textView.insertionPointColor = .black
        textView.backgroundColor = .white
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.delegate = self
        documentView = textView
        textView.setAccessibilityLabel("输入文字")
    }

    required init?(coder: NSCoder) { nil }

    override func layout() { super.layout(); updateDocument() }

    func textDidChange(_ notification: Notification) {
        updateDocument()
        onChange()
        textView.scrollRangeToVisible(textView.selectedRange())
    }

    func focus() {
        window?.makeFirstResponder(textView)
        textView.scrollRangeToVisible(textView.selectedRange())
    }

    private func updateDocument() {
        let textWidth = max(1, preferredTextWidth ?? contentSize.width - textView.textContainerInset.width * 2)
        let width = max(1, contentSize.width, textWidth + textView.textContainerInset.width * 2)
        let horizontal = preferredTextWidth != nil && width > contentSize.width + 1
        if hasHorizontalScroller != horizontal { hasHorizontalScroller = horizontal }
        if textView.textContainer?.containerSize.width != textWidth { textView.textContainer?.containerSize.width = textWidth }
        let next = NSSize(width: width, height: max(contentSize.height, textHeight))
        if textView.frame.size != next { textView.setFrameSize(next) }
    }
}
