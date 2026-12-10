import AppKit

enum ScrollCaptureMode {
    case automatic
    case manual
}

/// Small non-activating progress panel. It is excluded from the capture because
/// ScreenCaptureKit filters out every SmoothScreenshot window.
@MainActor
final class ScrollCaptureHUD: NSObject {
    private let panel: NSPanel
    private let label: NSTextField
    var onFinish: () -> Void = {}
    var onCancel: () -> Void = {}

    init(mode: ScrollCaptureMode) {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 96),
            styleMask: [.titled, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        label = NSTextField(wrappingLabelWithString: mode == .automatic
            ? "自动滚动准备中…"
            : "在选区内向下滚动，App 会自动拼接。完成后点「完成」。")
        super.init()

        panel.title = "滚动截图"
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true

        label.frame = NSRect(x: 16, y: 48, width: 428, height: 38)
        label.maximumNumberOfLines = 2
        label.font = .systemFont(ofSize: 12)

        let done = NSButton(title: "完成", target: self, action: #selector(finishClicked))
        done.frame = NSRect(x: 250, y: 12, width: 88, height: 28)
        done.bezelStyle = .rounded
        done.keyEquivalent = "\r"

        let cancel = NSButton(title: "取消", target: self, action: #selector(cancelClicked))
        cancel.frame = NSRect(x: 346, y: 12, width: 88, height: 28)
        cancel.bezelStyle = .rounded
        cancel.keyEquivalent = "\u{1b}"

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 96))
        content.addSubview(label)
        content.addSubview(done)
        content.addSubview(cancel)
        panel.contentView = content
    }

    func show(on screen: NSScreen) {
        let visible = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(
            x: visible.midX - panel.frame.width / 2,
            y: visible.minY + 24
        ))
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func makeKey() {
        panel.makeKey()
    }

    func update(_ status: String) {
        label.stringValue = status
    }

    func close() {
        panel.orderOut(nil)
    }

    @objc private func finishClicked() { onFinish() }
    @objc private func cancelClicked() { onCancel() }
}
