import AppKit

@MainActor
protocol AnnotateToolbarDelegate: AnyObject {
    func toolbarPick(tool: AnnotTool?)
    func toolbarPick(color: AnnotColor)
    func toolbarAdjustSize(by step: CGFloat, text: Bool)
    func toolbarToggleDash()
    func toolbarToggleTextBackground()
    func toolbarUndo()
    func toolbarRedo()
    func toolbarCopy()
    func toolbarComplete()
    func toolbarMoveToOppositeEdge()
    func toolbarScrollCapture()
    func toolbarRecording()
    func toolbarSave()
    func toolbarPin()
    func toolbarOCR()
    func toolbarTranslate()
    func toolbarQR()
    func toolbarClose()
}

extension AnnotateToolbarDelegate {
    func toolbarComplete() { toolbarCopy() }
    func toolbarMoveToOppositeEdge() {}
    func toolbarScrollCapture() {}
    func toolbarRecording() { RecordingPanel.shared.show() }
}

@MainActor
final class AnnotateToolbar: NSVisualEffectView, NSPopoverDelegate {
    private struct Presentation: Equatable {
        let tool: AnnotTool?
        let color: AnnotColor
        let dashed: Bool
        let textBackground: Bool
        let lineWidth: CGFloat
        let fontSize: CGFloat?
    }

    weak var delegate: AnnotateToolbarDelegate?
    var showsScrollCapture = true
    var canMoveToOppositeEdge = false
    var completionTitle = "完成并复制" {
        didSet { registerHover(complete, name: completionTitle) }
    }

    private let scroll = AnnotationToolbarScrollView()
    private let row = NSView()
    private let colorPicker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let format = NSButton()
    private let sizeControl = AnnotationSizeControl()
    private let more = NSButton()
    private let complete = NSButton()
    private let extras = NSPopover()
    private var toolButtons: [(tool: AnnotTool?, button: NSButton)] = []
    private var mainTools: [(tool: AnnotTool?, button: NSButton)] = []
    private var namedControls: [ObjectIdentifier: String] = [:]
    private var hoverTargets: [NSView] = []
    private var selectedControls: Set<ObjectIdentifier> = []
    private var current: Presentation?
    private let hoverHint = ToolbarHoverHint()
    private weak var hovered: NSView?
    private var hoverTracking: NSTrackingArea?

    var preferredSize: NSSize { NSSize(width: row.frame.width + 90, height: 44) }
    var isEditingSize: Bool { sizeControl.isEditing }
    var isShowingOptions: Bool { extras.isShown }

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        appearance = NSAppearance(named: .darkAqua)
        build()
    }

    required init?(coder: NSCoder) { nil }

    override var isHidden: Bool {
        didSet { if isHidden { closeOptions() } }
    }

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        closeOptions()
        super.viewWillMove(toSuperview: newSuperview)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTracking = area
    }

    override func mouseEntered(with event: NSEvent) { updateHover(at: event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { updateHover(at: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { setHovered(nil) }

    func refresh(tool: AnnotTool?, color: AnnotColor, dashed: Bool, textBackground: Bool, lineWidth: CGFloat, fontSize: CGFloat?) {
        let next = Presentation(tool: tool, color: color, dashed: dashed, textBackground: textBackground,
                                lineWidth: lineWidth, fontSize: fontSize)
        guard current != next else { return }
        let previous = current
        current = next
        if previous == nil || previous?.tool != tool {
            for item in toolButtons where previous == nil || item.tool == tool || item.tool == previous?.tool {
                select(item.button, item.tool == tool)
            }
        }
        if previous?.color != color, let index = AnnotColor.palette.firstIndex(where: { $0.sameRGB(as: color) }) {
            if colorPicker.indexOfSelectedItem != index { colorPicker.selectItem(at: index) }
        }
        let editingText = fontSize != nil
        if previous == nil || (previous?.fontSize != nil) != editingText {
            format.title = editingText ? "底色" : "虚线"
            registerHover(format, name: editingText ? "文字底色" : "虚线描边")
            registerHover(sizeControl, name: editingText ? "字号" : "笔宽")
        }
        select(format, editingText ? textBackground : dashed)
        sizeControl.show(fontSize ?? lineWidth, text: editingText)
    }

    override func layout() {
        super.layout()
        scroll.frame = CGRect(x: 6, y: 6, width: max(0, bounds.width - 90), height: max(0, bounds.height - 12))
        more.frame = CGRect(x: max(3, bounds.maxX - 80), y: bounds.midY - 15, width: 40, height: 30)
        complete.frame = CGRect(x: max(45, bounds.maxX - 36), y: bounds.midY - 15, width: 30, height: 30)
        if hovered != nil { positionHint() }
    }

    func closeOptions() {
        setHovered(nil)
        if extras.isShown { extras.close() }
    }

    private func build() {
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = row
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        addSubview(scroll)

        var x: CGFloat = 0
        func append(_ view: NSView, width: CGFloat = 30) {
            view.frame = CGRect(x: x, y: 1, width: width, height: 30)
            row.addSubview(view)
            x += width + 2
        }
        let main: [AnnotTool?] = [nil, .rectangle, .ellipse, .arrow, .pen, .marker, .text, .mosaic]
        for tool in main {
            let label = tool?.title ?? "移动选区"
            let button = makeButton(symbol: tool?.symbol ?? "cursorarrow", title: tool == .text ? "文字" : "",
                                    label: label, action: #selector(pickTool(_:)))
            button.tag = tool?.rawValue ?? -1
            append(button, width: tool == .text ? 57 : 30)
            toolButtons.append((tool, button))
            mainTools.append((tool, button))
        }
        x += 8
        let names = ["红色", "橙色", "黄色", "绿色", "蓝色", "紫色", "白色", "黑色"]
        for (index, color) in AnnotColor.palette.enumerated() {
            colorPicker.addItem(withTitle: names[index])
            colorPicker.lastItem?.image = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
                color.ns.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
                return true
            }
        }
        colorPicker.target = self
        colorPicker.action = #selector(pickColor)
        colorPicker.imagePosition = .imageOnly
        registerHover(colorPicker, name: "标注颜色")
        append(colorPicker, width: 37)
        setup(format, symbol: nil, title: "虚线", action: #selector(toggleFormat))
        registerHover(format, name: "虚线描边")
        append(format, width: 38)
        sizeControl.onStep = { [weak self] step, text in self?.delegate?.toolbarAdjustSize(by: step, text: text) }
        registerHover(sizeControl, name: "笔宽")
        append(sizeControl, width: 110)
        x += 8
        append(makeButton(symbol: "arrow.uturn.backward", label: "撤销 ⌘Z", action: #selector(undo)))
        append(makeButton(symbol: "arrow.uturn.forward", label: "重做 ⌘Y", action: #selector(redo)))
        append(makeButton(symbol: "character.bubble", label: "翻译", action: #selector(translate)))
        append(makeButton(symbol: "pin", label: "贴到屏幕", action: #selector(pin)))
        append(makeButton(symbol: "square.and.arrow.down", label: "保存", action: #selector(save)))
        row.frame = CGRect(x: 0, y: 0, width: x, height: 32)

        setup(more, symbol: nil, title: "更多", action: #selector(openOptions))
        registerHover(more, name: "更多工具和操作")
        addSubview(more)
        setup(complete, symbol: "checkmark", title: "", action: #selector(finish))
        registerHover(complete, name: completionTitle)
        complete.contentTintColor = .systemGreen
        addSubview(complete)
    }

    @objc private func openOptions() {
        if extras.isShown { closeOptions(); return }
        setHovered(nil)
        let controller = NSViewController()
        var entries: [(String, String, Selector, AnnotTool?)] = []
        let isCompact = scroll.documentVisibleRect.width < row.bounds.width
        for tool in AnnotTool.allCases where isCompact || !mainTools.contains(where: { $0.tool == tool }) {
            entries.append((tool.symbol, tool.title, #selector(pickTool(_:)), tool))
        }
        entries += [
            ("doc.on.clipboard", "复制", #selector(copyImage), nil),
            ("text.viewfinder", "提取文字", #selector(ocr), nil),
            ("qrcode", "二维码", #selector(qr), nil),
            ("mic", "录音工作台", #selector(record), nil),
            ("xmark", "退出标注", #selector(close), nil),
        ]
        if showsScrollCapture { entries.insert(("rectangle.expand.vertical", "截长图", #selector(longCapture), nil), at: 5) }
        if canMoveToOppositeEdge {
            entries.append(("arrow.up.arrow.down", "工具栏换边", #selector(moveToolbar), nil))
        }
        if isCompact {
            entries += [
                ("character.bubble", "翻译", #selector(translateFromOptions), nil),
                ("pin", "贴到屏幕", #selector(pinFromOptions), nil),
                ("square.and.arrow.down", "保存", #selector(saveFromOptions), nil),
            ]
        }
        let width: CGFloat = 246
        let height = CGFloat((entries.count + 1) / 2) * 34 + 16
        let content = NSView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        content.appearance = NSAppearance(named: .darkAqua)
        toolButtons = mainTools
        for (index, entry) in entries.enumerated() {
            let button = NSButton()
            setup(button, symbol: entry.0, title: entry.1, action: entry.2)
            button.setAccessibilityLabel(entry.1)
            button.frame = CGRect(x: 8 + CGFloat(index % 2) * 116, y: height - 38 - CGFloat(index / 2) * 34, width: 110, height: 29)
            button.alignment = .left
            if let tool = entry.3 {
                button.tag = tool.rawValue
                toolButtons.append((tool, button))
                select(button, current?.tool == tool)
            }
            content.addSubview(button)
        }
        controller.view = content
        extras.contentViewController = controller
        extras.contentSize = content.frame.size
        extras.behavior = .transient
        extras.animates = false
        extras.delegate = self
        extras.show(relativeTo: more.bounds, of: more, preferredEdge: .maxY)
    }

    func popoverDidShow(_ notification: Notification) {
        guard let host = window, let popup = extras.contentViewController?.view.window else { return }
        popup.level = NSWindow.Level(rawValue: host.level.rawValue + 1)
        popup.orderFrontRegardless()
    }

    func popoverDidClose(_ notification: Notification) {
        for entry in toolButtons where !mainTools.contains(where: { $0.button === entry.button }) {
            selectedControls.remove(ObjectIdentifier(entry.button))
        }
        toolButtons = mainTools
        extras.contentViewController = nil
    }

    private func makeButton(symbol: String, title: String = "", label: String, action: Selector) -> NSButton {
        let button = NSButton()
        setup(button, symbol: symbol, title: title, action: action)
        registerHover(button, name: label)
        return button
    }

    private func setup(_ button: NSButton, symbol: String?, title: String, action: Selector) {
        if let symbol {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        }
        button.title = title
        button.imagePosition = title.isEmpty ? .imageOnly : symbol == nil ? .noImage : .imageLeading
        button.imageScaling = .scaleProportionallyDown
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.isBordered = false
        button.contentTintColor = .white
        button.target = self
        button.action = action
        button.wantsLayer = true
        button.layer?.cornerRadius = 6
    }

    private func registerHover(_ view: NSView, name: String) {
        let key = ObjectIdentifier(view)
        if namedControls[key] == nil { hoverTargets.append(view) }
        namedControls[key] = name
        view.setAccessibilityLabel(name)
        view.wantsLayer = true
        view.layer?.cornerRadius = 6
    }

    private func select(_ view: NSView, _ selected: Bool) {
        let key = ObjectIdentifier(view)
        guard selectedControls.contains(key) != selected else {
            if view.accessibilityValue() == nil { view.setAccessibilityValue(0) }
            return
        }
        if selected { selectedControls.insert(key) } else { selectedControls.remove(key) }
        view.setAccessibilityValue(selected ? 1 : 0)
        paint(view)
    }

    private func updateHover(at point: CGPoint) {
        guard !isShowingOptions, !isHiddenOrHasHiddenAncestor, visibleRect.contains(convert(point, from: nil)) else {
            setHovered(nil)
            return
        }
        if let hovered, hovered.visibleRect.contains(hovered.convert(point, from: nil)) { return }
        setHovered(hoverTargets.first { $0.visibleRect.contains($0.convert(point, from: nil)) })
    }

    private func setHovered(_ next: NSView?) {
        guard hovered !== next else { return }
        let previous = hovered
        hovered = next
        if let previous { paint(previous) }
        guard let next, let name = namedControls[ObjectIdentifier(next)] else { hoverHint.removeFromSuperview(); return }
        paint(next)
        hoverHint.setText(name)
        positionHint()
    }

    private func paint(_ view: NSView) {
        let active = selectedControls.contains(ObjectIdentifier(view))
        let fill = active ? NSColor.systemBlue.withAlphaComponent(0.8) : hovered === view ? NSColor.white.withAlphaComponent(0.17) : .clear
        view.layer?.backgroundColor = fill.cgColor
    }

    private func positionHint() {
        guard let hovered, let host = superview else { return }
        let bar = convert(bounds, to: host)
        let button = hovered.convert(hovered.bounds, to: host)
        let safe = host.bounds.insetBy(dx: 6, dy: 6)
        let size = hoverHint.frame.size
        let below = bar.minY - size.height - 5
        let y = below >= safe.minY ? below : bar.maxY + 5
        let origin = CGPoint(x: min(max(safe.minX, button.midX - size.width / 2), max(safe.minX, safe.maxX - size.width)),
                             y: min(max(safe.minY, y), max(safe.minY, safe.maxY - size.height)))
        if hoverHint.frame.origin != origin { hoverHint.frame.origin = origin }
        if hoverHint.superview !== host { host.addSubview(hoverHint, positioned: .above, relativeTo: self) }
    }

    @objc private func scrolled() {
        if let window { updateHover(at: window.mouseLocationOutsideOfEventStream) }
        if hovered != nil { positionHint() }
    }
    @objc private func pickTool(_ sender: NSButton) {
        let tool = AnnotTool(rawValue: sender.tag)
        closeOptions()
        delegate?.toolbarPick(tool: tool == current?.tool ? nil : tool)
    }
    @objc private func pickColor() {
        let index = colorPicker.indexOfSelectedItem
        if AnnotColor.palette.indices.contains(index) { delegate?.toolbarPick(color: AnnotColor.palette[index]) }
    }
    @objc private func toggleFormat() {
        if current?.fontSize != nil { delegate?.toolbarToggleTextBackground() } else { delegate?.toolbarToggleDash() }
    }
    @objc private func undo() { delegate?.toolbarUndo() }
    @objc private func redo() { delegate?.toolbarRedo() }
    @objc private func copyImage() { closeOptions(); delegate?.toolbarCopy() }
    @objc private func finish() { closeOptions(); delegate?.toolbarComplete() }
    @objc private func moveToolbar() { closeOptions(); delegate?.toolbarMoveToOppositeEdge() }
    @objc private func longCapture() { closeOptions(); delegate?.toolbarScrollCapture() }
    @objc private func save() { delegate?.toolbarSave() }
    @objc private func pin() { delegate?.toolbarPin() }
    @objc private func record() { closeOptions(); delegate?.toolbarRecording() }
    @objc private func ocr() { closeOptions(); delegate?.toolbarOCR() }
    @objc private func translate() { delegate?.toolbarTranslate() }
    @objc private func translateFromOptions() { closeOptions(); translate() }
    @objc private func pinFromOptions() { closeOptions(); pin() }
    @objc private func saveFromOptions() { closeOptions(); save() }
    @objc private func qr() { closeOptions(); delegate?.toolbarQR() }
    @objc private func close() { closeOptions(); delegate?.toolbarClose() }
}

private final class AnnotationToolbarScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        guard let documentView, documentView.bounds.width > contentSize.width,
              abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else {
            super.scrollWheel(with: event)
            return
        }
        let offset = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 16)
        let limit = documentView.bounds.width - contentSize.width
        let x = min(limit, max(0, contentView.bounds.minX - offset))
        contentView.scroll(to: CGPoint(x: x, y: contentView.bounds.minY))
        reflectScrolledClipView(contentView)
    }
}

@MainActor
private final class AnnotationSizeControl: NSView {
    var onStep: (CGFloat, Bool) -> Void = { _, _ in }
    private let smaller = NSButton()
    private let larger = NSButton()
    private let name = NSTextField(labelWithString: "")
    private let value = NSTextField()
    private var size: CGFloat = 18
    private var text = true
    var isEditing: Bool { value.currentEditor() != nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for (button, symbol, action) in [
            (smaller, "minus", #selector(decrease)),
            (larger, "plus", #selector(increase))
        ] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
            button.imagePosition = .imageOnly
            button.isBordered = false
            button.target = self
            button.action = action
            addSubview(button)
        }
        name.font = .systemFont(ofSize: 10, weight: .medium)
        name.alignment = .center
        addSubview(name)
        value.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        value.alignment = .center
        value.isEditable = true
        value.isSelectable = true
        value.isBezeled = true
        value.bezelStyle = .roundedBezel
        value.target = self
        value.action = #selector(applyValue)
        value.toolTip = "点击输入数字，回车应用"
        addSubview(value)
        show(18, text: true)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ size: CGFloat, text: Bool) {
        self.size = size
        self.text = text
        let title = text ? "字号" : "笔宽"
        if name.stringValue != title {
            name.stringValue = title
            value.setAccessibilityLabel("输入\(title)")
            smaller.setAccessibilityLabel("减小\(title)")
            larger.setAccessibilityLabel("增大\(title)")
        }
        let display = String(Int(size.rounded()))
        if !isEditing, value.stringValue != display { value.stringValue = display }
    }

    override func layout() {
        super.layout()
        name.frame = NSRect(x: 0, y: bounds.midY - 7, width: 25, height: 14)
        smaller.frame = NSRect(x: 25, y: 0, width: 20, height: bounds.height)
        value.frame = NSRect(x: 45, y: bounds.midY - 10, width: bounds.width - 65, height: 20)
        larger.frame = NSRect(x: bounds.maxX - 20, y: 0, width: 20, height: bounds.height)
    }

    @objc private func decrease() { onStep(-1, text) }
    @objc private func increase() { onStep(1, text) }

    @objc private func applyValue() {
        let entry = value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let requested = Int(entry) {
            let difference = CGFloat(requested) - size
            if difference != 0 { onStep(difference / (text ? 2 : 1), text) }
        }
        value.stringValue = String(Int(size.rounded()))
    }
}
