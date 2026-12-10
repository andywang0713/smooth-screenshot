import AppKit
import SmoothScreenshotKit
import QuartzCore

final class SnipWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class SnipBackdropView: NSView {
    private let screenLayer = CALayer()
    private let shadeLayers = (0..<4).map { _ in CALayer() }
    private var selection: CGRect?

    init(frame: CGRect, image: CGImage, scale: CGFloat) {
        super.init(frame: frame)
        screenLayer.contents = image
        screenLayer.contentsScale = scale
        screenLayer.contentsGravity = .resize
        screenLayer.minificationFilter = .nearest
        screenLayer.magnificationFilter = .nearest
        screenLayer.backgroundColor = CGColor(gray: 0, alpha: 1)
        for shade in shadeLayers {
            shade.backgroundColor = CGColor(gray: 0, alpha: 0.42)
            screenLayer.addSublayer(shade)
        }
        layer = screenLayer
        wantsLayer = true
        resizeBackdrop()
    }

    required init?(coder: NSCoder) { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        resizeBackdrop()
    }

    func setSelection(_ selection: CGRect?) {
        guard self.selection != selection else { return }
        self.selection = selection
        resizeBackdrop()
    }

    private func resizeBackdrop() {
        let outside = ScreenPreview.outsideRects(bounds: bounds, selection: selection)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        screenLayer.frame = bounds
        for (index, shade) in shadeLayers.enumerated() {
            shade.isHidden = index >= outside.count
            if index < outside.count { shade.frame = outside[index] }
        }
        CATransaction.commit()
    }
}

final class SnipCanvasView: NSView {
    weak var session: SnipSession?
    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        MainActor.assumeIsolated { session?.draw(in: self, dirtyRect: dirtyRect) }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseMoved, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) { send(.move, event) }
    override func mouseDown(with event: NSEvent) { send(.down, event) }
    override func mouseDragged(with event: NSEvent) { send(.drag, event) }
    override func mouseUp(with event: NSEvent) { send(.up, event) }
    override func rightMouseDown(with event: NSEvent) { MainActor.assumeIsolated { session?.rightClick() } }
    override func keyDown(with event: NSEvent) { MainActor.assumeIsolated { session?.keyDown(event) } }
    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        let flags = event.modifierFlags
        MainActor.assumeIsolated { session?.scroll(delta, flags: flags) }
    }
    override func flagsChanged(with event: NSEvent) {
        let flags = event.modifierFlags
        MainActor.assumeIsolated { session?.flagsChanged(flags) }
    }

    private enum Kind { case move, down, drag, up }

    private func send(_ kind: Kind, _ event: NSEvent) {
        let cocoa = window?.convertToScreen(NSRect(origin: event.locationInWindow, size: .zero)).origin ?? .zero
        let flags = event.modifierFlags
        let clicks = event.clickCount
        MainActor.assumeIsolated {
            switch kind {
            case .move: session?.mouseMoved(cocoa, flags: flags)
            case .down: session?.mouseDown(cocoa, flags: flags, clicks: clicks)
            case .drag: session?.mouseDragged(cocoa, flags: flags)
            case .up: session?.mouseUp(cocoa, flags: flags)
            }
        }
    }
}

@MainActor
final class TextInserter: NSObject {
    var onCommit: ((String, CGPoint, CGFloat, CGFloat) -> Void)?
    var onReplace: ((UUID, String, CGFloat) -> Void)?
    var onCancelEdit: ((UUID) -> Void)?
    private var input: MultilineTextInput?
    private var host: NSView?
    private var pixel: CGPoint = .zero
    private var viewPoint: CGPoint = .zero
    private var scale: CGFloat = 1
    private var available: CGRect = .zero
    private var top: CGFloat = 0
    private var original: Markup?
    private let footerHeight: CGFloat = 30
    private var footer: NSView?
    private var hasBackdrop = false
    var isEditing: Bool { input != nil }
    private(set) var fontSize: CGFloat?

    func show(in parent: NSView, viewPoint: CGPoint, pixel: CGPoint, color: NSColor, fontSize: CGFloat, background: Bool, scale: CGFloat = 1, bounds: CGRect? = nil, editing: Markup? = nil) {
        commit()
        original = editing
        self.pixel = pixel
        self.viewPoint = viewPoint
        self.scale = max(0.01, scale)
        self.fontSize = editing?.fontSize ?? fontSize / self.scale
        hasBackdrop = background
        available = (bounds ?? parent.visibleRect).intersection(parent.visibleRect).intersection(parent.bounds)
        if available.isEmpty || available.width < 100 || available.height < 72 { available = parent.visibleRect.intersection(parent.bounds) }
        if available.isEmpty { available = parent.bounds }
        let desiredWidth = editing.map { max(140, ($0.textWidth ?? AnnotationTextLayout(text: $0.text, fontSize: $0.fontSize).size.width + 8) * self.scale + 14) }
        let width = min(available.width, desiredWidth ?? min(320, max(100, available.maxX - viewPoint.x + 7)))
        top = min(available.maxY, max(available.minY + 72, viewPoint.y + 7))
        let host = NSView(frame: NSRect(x: min(max(available.minX, viewPoint.x - 7), available.maxX - width), y: top - 72, width: width, height: 72))
        host.wantsLayer = true
        host.layer?.cornerRadius = 8
        host.layer?.borderWidth = 1
        host.layer?.borderColor = NSColor.systemBlue.cgColor
        host.layer?.masksToBounds = true
        let input = MultilineTextInput(frame: NSRect(x: 0, y: footerHeight, width: width, height: 44))
        input.borderType = .noBorder
        input.textView.font = .systemFont(ofSize: fontSize, weight: .semibold)
        input.textView.onSubmit = { [weak self] in self?.commit() }
        input.textView.onCancel = { [weak self] in self?.cancel() }
        input.onChange = { [weak self] in self?.resize() }
        host.addSubview(input)
        let footer = NSView(frame: CGRect(x: 0, y: 0, width: width, height: footerHeight))
        footer.wantsLayer = true
        let help = NSTextField(labelWithString: "Esc 取消")
        help.font = .systemFont(ofSize: 11)
        help.frame = NSRect(x: 8, y: 7, width: max(0, width - 94), height: 15)
        help.tag = 1
        footer.addSubview(help)
        let done = NSButton(title: "完成 ⌘↩", target: self, action: #selector(confirm))
        done.bezelStyle = .accessoryBarAction
        done.font = .systemFont(ofSize: 11, weight: .medium)
        done.frame = NSRect(x: max(2, width - 82), y: 3, width: min(78, width - 4), height: 24)
        done.setAccessibilityLabel("完成文字")
        footer.addSubview(done)
        host.addSubview(footer)
        parent.addSubview(host)
        self.input = input
        self.host = host
        self.footer = footer
        updateColor(color, focus: false)
        if let editing {
            input.preferredTextWidth = editing.textWidth.map { $0 * self.scale }
            input.string = editing.text
        }
        resize()
        input.focus()
    }

    func updateColor(_ color: NSColor, focus: Bool = true) {
        guard let input, let host else { return }
        let bright = color.usingColorSpace(.sRGB).map {
            $0.redComponent * 0.2126 + $0.greenComponent * 0.7152 + $0.blueComponent * 0.0722 > 0.52
        } ?? false
        let surface = NSColor(white: bright ? 0.135 : 0.985, alpha: 1)
        footer?.layer?.backgroundColor = surface.withAlphaComponent(0.92).cgColor
        input.textView.textColor = color
        input.textView.insertionPointColor = color
        input.drawsBackground = hasBackdrop
        input.textView.drawsBackground = hasBackdrop
        input.backgroundColor = surface
        input.textView.backgroundColor = surface
        (host.viewWithTag(1) as? NSTextField)?.textColor = NSColor(white: bright ? 0.76 : 0.35, alpha: 1)
        host.appearance = NSAppearance(named: bright ? .darkAqua : .aqua)
        if focus { input.focus() }
    }

    func updateBackground(_ isOn: Bool) {
        guard let color = input?.textView.textColor else { return }
        hasBackdrop = isOn
        updateColor(color)
    }

    func adjustFontSize(by delta: CGFloat) -> Bool {
        guard let input, let fontSize else { return false }
        let size = Annotator.boundedFontSize(fontSize + delta)
        self.fontSize = size
        input.textView.font = .systemFont(ofSize: size * scale, weight: .semibold)
        input.preferredTextWidth = original.flatMap { original in
            original.textWidth.map { $0 * size / original.fontSize * scale }
        }
        resize()
        input.focus()
        return true
    }

    func cancel() {
        let id = original?.id
        detach()
        if let id { onCancelEdit?(id) }
    }

    private func detach() {
        let parent = host?.superview
        if let input, parent?.window?.firstResponder === input.textView { parent?.window?.makeFirstResponder(parent) }
        host?.removeFromSuperview()
        input = nil
        host = nil
        footer = nil
        original = nil
        fontSize = nil
    }

    func commit() {
        guard let input, let host, let fontSize else { return }
        let text = input.string
        let id = original?.id
        let width = input.textWidth / scale
        let anchor = CGPoint(x: pixel.x + (host.frame.minX + 7 - viewPoint.x) / scale,
                             y: pixel.y + (viewPoint.y - host.frame.maxY + 7) / scale)
        detach()
        if let id { onReplace?(id, text, fontSize) }
        else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { onCommit?(text, anchor, width, fontSize) }
    }

    private func resize() {
        guard let input, let host else { return }
        if let original, original.textWidth == nil, let fontSize {
            input.preferredTextWidth = (AnnotationTextLayout(text: input.string, fontSize: fontSize).size.width + 8) * scale
        }
        input.layoutSubtreeIfNeeded()
        let height = min(max(32, available.height - footerHeight), max(44, min(280, input.textHeight)))
        let next = NSRect(x: host.frame.minX, y: max(available.minY, top - height - footerHeight),
                          width: host.frame.width, height: height + footerHeight)
        if host.frame != next {
            host.frame = next
            input.frame = NSRect(x: 0, y: footerHeight, width: next.width, height: height)
        }
    }

    @objc private func confirm() { commit() }
}
