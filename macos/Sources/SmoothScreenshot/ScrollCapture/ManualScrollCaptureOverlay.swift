import AppKit
import SmoothScreenshotKit

/// The mask and preview pass mouse events through to the live page. Only the
/// toolbar receives clicks. The capture filter excludes all three windows.
@MainActor
final class ManualScrollCaptureOverlay {
    private let mask: NSPanel
    private let toolbar: ManualCaptureToolbarWindow
    private let preview: NSPanel
    private let previewImage = NSImageView()

    init(screen: NSScreen, selection: CGRect, target: AnyObject, cancel: Selector, finish: Selector) {
        let screenFrame = screen.frame
        let selectionOnScreen = screenFrame.intersection(selection)
        mask = NSPanel(contentRect: screenFrame, styleMask: [.borderless, .nonactivatingPanel],
                       backing: .buffered, defer: false)
        Self.configure(mask, level: .floating, ignoresMouseEvents: true)
        mask.hasShadow = false
        let bounds = CGRect(origin: .zero, size: screenFrame.size)
        let hole = selectionOnScreen.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY)
        let backdrop = NSView(frame: bounds)
        backdrop.wantsLayer = true
        for rect in ScreenPreview.outsideRects(bounds: bounds, selection: hole) {
            let shade = CALayer()
            shade.frame = rect
            shade.backgroundColor = NSColor.black.withAlphaComponent(0.42).cgColor
            backdrop.layer?.addSublayer(shade)
        }
        if !hole.isEmpty {
            let outline = CALayer()
            outline.frame = hole
            outline.borderWidth = 1
            outline.borderColor = NSColor.systemBlue.cgColor
            backdrop.layer?.addSublayer(outline)
        }
        mask.contentView = backdrop
        mask.setFrame(screenFrame, display: false)

        let visible = screen.visibleFrame
        let toolbarSize = CGSize(width: 84, height: 38)
        let safe = visible.insetBy(dx: 8, dy: 8)
        let above = selectionOnScreen.maxY + 6
        let below = selectionOnScreen.minY - toolbarSize.height - 6
        let y: CGFloat
        let highest = safe.maxY - toolbarSize.height
        if above <= highest {
            y = above
        } else if below >= safe.minY {
            y = below
        } else {
            y = highest
        }
        let toolbarFrame = CGRect(x: min(max(safe.minX, selectionOnScreen.maxX - toolbarSize.width),
                                         safe.maxX - toolbarSize.width),
                                  y: max(safe.minY, y), width: toolbarSize.width, height: toolbarSize.height)
        let controlsLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        toolbar = ManualCaptureToolbarWindow(contentRect: toolbarFrame, styleMask: [.borderless, .nonactivatingPanel],
                                             backing: .buffered, defer: false)
        Self.configure(toolbar, level: controlsLevel, ignoresMouseEvents: false)
        let controls = NSVisualEffectView(frame: CGRect(origin: .zero, size: toolbarSize))
        controls.material = .hudWindow
        controls.blendingMode = .behindWindow
        controls.state = .active
        controls.appearance = NSAppearance(named: .darkAqua)
        controls.wantsLayer = true
        controls.layer?.cornerRadius = 10
        controls.layer?.masksToBounds = true
        controls.addSubview(Self.button("xmark", title: "取消手动长图", tint: .systemRed, key: "\u{1b}",
                                        x: 5, target: target, action: cancel))
        controls.addSubview(Self.button("checkmark", title: "完成手动长图", tint: .systemGreen, key: "\r",
                                        x: 44, target: target, action: finish))
        toolbar.contentView = controls
        toolbar.setFrame(toolbarFrame, display: false)

        let previewWidth: CGFloat = 244
        let previewFrame = CGRect(x: visible.maxX - previewWidth - 18, y: visible.minY + 18,
                                  width: previewWidth, height: min(344, visible.height * 0.45))
        preview = NSPanel(contentRect: previewFrame, styleMask: [.borderless, .nonactivatingPanel],
                          backing: .buffered, defer: false)
        Self.configure(preview, level: controlsLevel, ignoresMouseEvents: true)
        let background = NSView(frame: CGRect(origin: .zero, size: previewFrame.size))
        background.wantsLayer = true
        background.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        background.layer?.borderColor = NSColor.separatorColor.cgColor
        background.layer?.borderWidth = 1
        background.layer?.cornerRadius = 10
        previewImage.imageScaling = .scaleProportionallyUpOrDown
        previewImage.frame = background.bounds.insetBy(dx: 7, dy: 7)
        previewImage.setAccessibilityLabel("已拼接长图预览")
        background.addSubview(previewImage)
        preview.contentView = background
        preview.setFrame(previewFrame, display: false)
    }

    func show() {
        mask.orderFrontRegardless()
        toolbar.orderFrontRegardless()
    }

    func makeKey() { toolbar.makeKey() }

    func updatePreview(_ image: CGImage) {
        previewImage.image = NSImage(cgImage: image, size: .zero)
        if !preview.isVisible {
            preview.orderFrontRegardless()
            toolbar.orderFrontRegardless()
        }
    }

    func close() {
        toolbar.orderOut(nil)
        preview.orderOut(nil)
        mask.orderOut(nil)
    }

    private static func configure(_ panel: NSPanel, level: NSWindow.Level, ignoresMouseEvents: Bool) {
        panel.level = level
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = ignoresMouseEvents
    }

    private static func button(_ symbol: String, title: String, tint: NSColor, key: String,
                               x: CGFloat, target: AnyObject, action: Selector) -> NSButton {
        let button = NSButton(title: "", target: target, action: action)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold))
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.contentTintColor = tint
        button.frame = CGRect(x: x, y: 4, width: 35, height: 30)
        button.keyEquivalent = key
        button.keyEquivalentModifierMask = []
        button.setAccessibilityLabel(title)
        button.toolTip = title
        return button
    }
}

private final class ManualCaptureToolbarWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
