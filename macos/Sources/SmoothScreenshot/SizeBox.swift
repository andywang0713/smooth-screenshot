import AppKit

@MainActor
final class SizeBox: NSObject, NSWindowDelegate {
    var onSubmit: (Int, Int) -> Void = { _, _ in }
    var onClose: () -> Void = {}
    private let widthField = NSTextField(string: "")
    private let heightField = NSTextField(string: "")
    private let feedback = NSTextField(labelWithString: "")
    private let minimum: Int
    private var panel: SizePanel?

    init(width: Int, height: Int, minimum: Int = 2) {
        self.minimum = minimum
        super.init()
        widthField.stringValue = String(width)
        heightField.stringValue = String(height)
        widthField.setAccessibilityLabel("选区宽度")
        heightField.setAccessibilityLabel("选区高度")
    }

    func show(at point: CGPoint, attachedTo owner: NSWindow? = nil) {
        if panel != nil { focus(); return }
        let contentRect = CGRect(x: 0, y: 0, width: 280, height: 104)
        let panel = SizePanel(contentRect: contentRect, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = "选区尺寸（像素）"
        panel.level = owner.map { NSWindow.Level(rawValue: $0.level.rawValue + 1) } ?? .floating
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.hidesOnDeactivate = owner == nil
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.onEscape = { [weak self] in self?.dismiss() }

        let widthLabel = NSTextField(labelWithString: "宽")
        let heightLabel = NSTextField(labelWithString: "高")
        widthLabel.frame = CGRect(x: 16, y: 61, width: 24, height: 22)
        widthField.frame = CGRect(x: 42, y: 59, width: 80, height: 24)
        heightLabel.frame = CGRect(x: 136, y: 61, width: 24, height: 22)
        heightField.frame = CGRect(x: 162, y: 59, width: 80, height: 24)
        feedback.frame = CGRect(x: 16, y: 39, width: 248, height: 16)
        feedback.font = .systemFont(ofSize: 11)
        feedback.textColor = .systemRed
        feedback.stringValue = ""

        let cancel = NSButton(title: "取消", target: self, action: #selector(cancelClicked))
        cancel.frame = CGRect(x: 92, y: 9, width: 80, height: 28)
        cancel.bezelStyle = .rounded
        cancel.keyEquivalent = "\u{1b}"
        let ok = NSButton(title: "确定", target: self, action: #selector(submit))
        ok.frame = CGRect(x: 176, y: 9, width: 80, height: 28)
        ok.bezelStyle = .rounded
        ok.keyEquivalent = "\r"
        let content = NSView(frame: contentRect)
        [widthLabel, widthField, heightLabel, heightField, feedback, cancel, ok].forEach(content.addSubview)
        panel.contentView = content

        let screen = owner?.screen ?? NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        let size = panel.frame.size
        var frame = CGRect(x: point.x, y: point.y + 12, width: size.width, height: size.height)
        if let screen {
            let bounds = screen.visibleFrame.insetBy(dx: 8, dy: 8)
            if frame.maxY > bounds.maxY { frame.origin.y = point.y - size.height - 12 }
            frame = PinGeometry.positioned(frame, in: bounds, fullyVisible: true)
        }
        self.panel = panel
        panel.setFrameOrigin(frame.origin)
        owner?.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(widthField)
    }

    func focus() { panel?.makeKeyAndOrderFront(nil) }
    func dismiss() { panel?.close() }

    func windowWillClose(_ notification: Notification) {
        guard let panel, notification.object as? NSWindow === panel else { return }
        panel.parent?.removeChildWindow(panel)
        self.panel = nil
        onClose()
    }

    @objc private func cancelClicked() { dismiss() }

    @objc private func submit() {
        // Read the live field editor as well as committed field values.
        func number(_ field: NSTextField) -> Int? {
            Int((field.currentEditor()?.string ?? field.stringValue).trimmingCharacters(in: .whitespaces))
        }
        guard let width = number(widthField), width >= minimum else {
            feedback.stringValue = "宽度请输入不小于 \(minimum) 的整数"
            panel?.makeFirstResponder(widthField)
            return
        }
        guard let height = number(heightField), height >= minimum else {
            feedback.stringValue = "高度请输入不小于 \(minimum) 的整数"
            panel?.makeFirstResponder(heightField)
            return
        }
        dismiss()
        onSubmit(width, height)
    }
}

private final class SizePanel: NSPanel {
    var onEscape: () -> Void = {}

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53 {
            onEscape()
        } else {
            super.sendEvent(event)
        }
    }
}
