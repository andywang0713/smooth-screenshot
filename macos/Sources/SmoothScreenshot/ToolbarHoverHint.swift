import AppKit

@MainActor
final class ToolbarHoverHint: NSView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.1, alpha: 0.98).cgColor
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .white
        addSubview(label)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    func setText(_ text: String) {
        label.stringValue = text
        label.sizeToFit()
        label.frame.origin = NSPoint(x: 10, y: 6)
        frame.size = NSSize(width: label.frame.width + 20, height: label.frame.height + 12)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
