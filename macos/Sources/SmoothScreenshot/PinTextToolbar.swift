import AppKit

enum TextFace: String, CaseIterable, Codable, Sendable {
    case system, serif, monospaced

    var title: String {
        switch self {
        case .system: "系统字体"
        case .serif: "衬线字体"
        case .monospaced: "等宽字体"
        }
    }

    func font(size: CGFloat) -> NSFont {
        switch self {
        case .system: .systemFont(ofSize: size)
        case .serif: NSFont(name: "NewYork-Regular", size: size) ?? NSFont(name: "Times New Roman", size: size) ?? .systemFont(ofSize: size)
        case .monospaced: .monospacedSystemFont(ofSize: size, weight: .regular)
        }
    }
}

struct PinTextStyle: Equatable {
    var text: String
    var size: CGFloat = 16
    var face: TextFace = .system
    var color: AnnotColor = .black

    var foreground: NSColor { color.ns }
    var background: NSColor {
        color.isBright ? NSColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 1) : .white
    }
}

@MainActor
final class PinTextToolbar: NSObject, NSPopoverDelegate, NSTextFieldDelegate {
    private let popover = NSPopover()
    private let input = MultilineTextInput(frame: CGRect(x: 12, y: 54, width: 324, height: 120))
    private let sizeField = NSTextField()
    private let facePicker = NSPopUpButton()
    private let colorPicker = NSPopUpButton()
    private var style: PinTextStyle
    private let original: PinTextStyle
    private let onChange: (PinTextStyle) -> Void

    init(style: PinTextStyle, onChange: @escaping (PinTextStyle) -> Void) {
        self.style = style
        original = style
        self.onChange = onChange
        super.init()

        let container = NSView(frame: CGRect(x: 0, y: 0, width: 348, height: 186))
        let controller = NSViewController()
        controller.view = container
        popover.contentViewController = controller
        popover.contentSize = container.frame.size
        popover.behavior = .transient
        popover.delegate = self

        input.string = style.text
        input.onChange = { [weak self] in self?.applyStyle() }
        input.textView.onSubmit = { [weak self] in self?.close() }
        input.textView.onCancel = { [weak self] in self?.cancel() }
        container.addSubview(input)

        facePicker.frame = CGRect(x: 12, y: 14, width: 99, height: 28)
        facePicker.addItems(withTitles: TextFace.allCases.map(\.title))
        facePicker.selectItem(withTitle: style.face.title)
        facePicker.setAccessibilityLabel("字体")
        facePicker.target = self
        facePicker.action = #selector(changeFace)
        container.addSubview(facePicker)

        let smaller = button("−", at: 118, width: 27, action: #selector(decreaseSize))
        smaller.setAccessibilityLabel("减小字号")
        container.addSubview(smaller)
        sizeField.frame = CGRect(x: 147, y: 17, width: 37, height: 23)
        sizeField.alignment = .center
        sizeField.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        sizeField.setAccessibilityLabel("字号")
        sizeField.delegate = self
        sizeField.target = self
        sizeField.action = #selector(commitSize)
        container.addSubview(sizeField)
        let larger = button("+", at: 186, width: 27, action: #selector(increaseSize))
        larger.setAccessibilityLabel("增大字号")
        container.addSubview(larger)

        colorPicker.frame = CGRect(x: 217, y: 14, width: 65, height: 28)
        colorPicker.setAccessibilityLabel("文字颜色")
        let names = ["红色", "橙色", "黄色", "绿色", "蓝色", "紫色", "白色", "黑色"]
        for (index, color) in AnnotColor.palette.enumerated() {
            colorPicker.addItem(withTitle: names[index])
            let swatch = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
                color.ns.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
                return true
            }
            colorPicker.lastItem?.image = swatch
        }
        colorPicker.selectItem(at: AnnotColor.palette.firstIndex(of: style.color) ?? names.count - 1)
        colorPicker.target = self
        colorPicker.action = #selector(changeColor)
        container.addSubview(colorPicker)
        container.addSubview(button("完成", at: 287, width: 49, action: #selector(close)))
        refreshStyle()
    }

    func show(relativeTo view: NSView) {
        if popover.isShown { input.focus(); return }
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
    }

    func popoverDidShow(_ notification: Notification) {
        input.window?.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        input.window?.makeKey()
        input.focus()
    }

    @objc func close() {
        commitSize()
        popover.close()
    }

    var isShown: Bool { popover.isShown }

    func dismiss() { popover.close() }

    private func cancel() {
        onChange(original)
        popover.close()
    }

    func controlTextDidEndEditing(_ notification: Notification) { commitSize() }

    private func button(_ title: String, at x: CGFloat, width: CGFloat, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.frame = CGRect(x: x, y: 14, width: width, height: 28)
        button.bezelStyle = .rounded
        return button
    }

    @objc private func increaseSize() { setSize(style.size + 2) }
    @objc private func decreaseSize() { setSize(style.size - 2) }
    @objc private func commitSize() { setSize(Double(sizeField.stringValue) ?? style.size) }

    private func setSize(_ size: CGFloat) {
        style.size = size.isFinite ? min(120, max(8, size.rounded())) : 16
        refreshStyle()
        applyStyle()
    }

    @objc private func changeFace() {
        let index = facePicker.indexOfSelectedItem
        guard TextFace.allCases.indices.contains(index) else { return }
        style.face = TextFace.allCases[index]
        refreshStyle()
        applyStyle()
    }

    @objc private func changeColor() {
        let index = colorPicker.indexOfSelectedItem
        guard AnnotColor.palette.indices.contains(index) else { return }
        style.color = AnnotColor.palette[index]
        refreshStyle()
        applyStyle()
    }

    private func refreshStyle() {
        sizeField.stringValue = String(Int(style.size))
        input.textView.font = style.face.font(size: min(style.size, 36))
        input.textView.textColor = style.foreground
        input.textView.insertionPointColor = style.foreground
        input.textView.backgroundColor = style.background
        input.backgroundColor = style.background
        input.needsLayout = true
    }

    private func applyStyle() {
        style.text = input.string
        onChange(style)
    }
}
