import AppKit

struct StickyTextStyle: Codable, Equatable, Sendable {
    enum Ink: String, Codable, CaseIterable, Sendable {
        case charcoal, red, brown, green, blue, purple

        var title: String {
            switch self {
            case .charcoal: "墨黑"
            case .red: "深红"
            case .brown: "棕色"
            case .green: "墨绿"
            case .blue: "深蓝"
            case .purple: "紫色"
            }
        }

        var color: NSColor {
            switch self {
            case .charcoal: NSColor(srgbRed: 0.18, green: 0.16, blue: 0.10, alpha: 1)
            case .red: NSColor(srgbRed: 0.61, green: 0.14, blue: 0.19, alpha: 1)
            case .brown: NSColor(srgbRed: 0.42, green: 0.23, blue: 0.12, alpha: 1)
            case .green: NSColor(srgbRed: 0.09, green: 0.33, blue: 0.23, alpha: 1)
            case .blue: NSColor(srgbRed: 0.13, green: 0.29, blue: 0.59, alpha: 1)
            case .purple: NSColor(srgbRed: 0.39, green: 0.20, blue: 0.54, alpha: 1)
            }
        }
    }

    var size = 17
    var face: TextFace = .system
    var ink: Ink = .charcoal

    static let sizeRange = 9...72
}

@MainActor
final class StickyTextToolbar: NSView, NSTextFieldDelegate {
    private let face = NSPopUpButton(frame: .zero, pullsDown: false)
    private let size = NSTextField()
    private let ink = NSPopUpButton(frame: .zero, pullsDown: false)
    private let smaller = NSButton()
    private let larger = NSButton()
    private let divider = NSBox()
    private var style: StickyTextStyle
    var onChange: (StickyTextStyle) -> Void = { _ in }
    var onConfirmSize: () -> Void = {}

    init(style: StickyTextStyle) {
        self.style = style
        super.init(frame: .zero)
        appearance = NSAppearance(named: .aqua)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.44, green: 0.33, blue: 0.09, alpha: 0.06).cgColor
        divider.boxType = .separator
        addSubview(divider)

        face.controlSize = .small
        face.font = .systemFont(ofSize: 11)
        face.addItems(withTitles: TextFace.allCases.map(\.title))
        face.target = self
        face.action = #selector(pickFace)
        face.setAccessibilityLabel("贴纸字体")
        face.toolTip = "字体"

        configure(smaller, symbol: "minus", label: "减小贴纸字号", action: #selector(decrease))
        configure(larger, symbol: "plus", label: "增大贴纸字号", action: #selector(increase))
        size.controlSize = .small
        size.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        size.alignment = .center
        size.bezelStyle = .roundedBezel
        size.target = self
        size.action = #selector(submitSize)
        size.delegate = self
        size.toolTip = "输入字号，回车应用"
        size.setAccessibilityLabel("贴纸字号")

        ink.controlSize = .small
        ink.imagePosition = .imageOnly
        ink.setAccessibilityLabel("贴纸文字颜色")
        ink.toolTip = "文字颜色"
        for color in StickyTextStyle.Ink.allCases {
            ink.addItem(withTitle: color.title)
            ink.lastItem?.image = NSImage(size: CGSize(width: 14, height: 14), flipped: false) { rect in
                color.color.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
                return true
            }
        }
        ink.target = self
        ink.action = #selector(pickInk)
        [face, smaller, size, larger, ink].forEach(addSubview)
        updateControls()
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        // The note owns the window size. Keep toolbar geometry local so AppKit
        // does not derive a window fitting size from constraints on this row.
        let y = floor(bounds.midY - 12)
        face.frame = CGRect(x: 10, y: y, width: 78, height: 24)
        smaller.frame = CGRect(x: 94, y: y, width: 20, height: 24)
        size.frame = CGRect(x: 115, y: y + 2, width: 34, height: 20)
        larger.frame = CGRect(x: 150, y: y, width: 20, height: 24)
        ink.frame = CGRect(x: 176, y: y, width: 45, height: 24)
        divider.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 1)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        applySize()
    }

    private func configure(_ button: NSButton, symbol: String, label: String, action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.target = self
        button.action = action
        button.toolTip = label
        button.setAccessibilityLabel(label)
    }

    private func updateControls() {
        if size.currentEditor() == nil { size.stringValue = String(style.size) }
        face.selectItem(withTitle: style.face.title)
        ink.selectItem(withTitle: style.ink.title)
        ink.setAccessibilityValue(style.ink.title)
        smaller.isEnabled = style.size > StickyTextStyle.sizeRange.lowerBound
        larger.isEnabled = style.size < StickyTextStyle.sizeRange.upperBound
    }

    private func change(_ next: StickyTextStyle) {
        guard next != style else { return }
        style = next
        updateControls()
        onChange(next)
    }

    private func setSize(_ value: Int) {
        var next = style
        next.size = min(StickyTextStyle.sizeRange.upperBound, max(StickyTextStyle.sizeRange.lowerBound, value))
        change(next)
        size.stringValue = String(style.size)
    }

    @objc private func decrease() { setSize(style.size - 1) }
    @objc private func increase() { setSize(style.size + 1) }
    @objc private func submitSize() {
        applySize()
        onConfirmSize()
    }

    private func applySize() {
        let raw = size.currentEditor()?.string ?? size.stringValue
        setSize(Int(raw.trimmingCharacters(in: .whitespaces)) ?? style.size)
    }

    @objc private func pickFace() {
        let index = face.indexOfSelectedItem
        guard TextFace.allCases.indices.contains(index) else { return }
        var next = style
        next.face = TextFace.allCases[index]
        change(next)
    }

    @objc private func pickInk() {
        let index = ink.indexOfSelectedItem
        guard StickyTextStyle.Ink.allCases.indices.contains(index) else { return }
        var next = style
        next.ink = StickyTextStyle.Ink.allCases[index]
        change(next)
    }
}
