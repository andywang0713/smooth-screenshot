import AppKit

enum ScrollCaptureMode {
    case automatic
    case manual
}

@MainActor
final class ScrollCaptureHUD: NSObject {
    private var automaticPanel: NSPanel?
    private let label = NSTextField(wrappingLabelWithString: "自动滚动准备中…")
    private var manual: ManualScrollCaptureOverlay?
    var onFinish: () -> Void = {}
    var onCancel: () -> Void = {}

    private func makeAutomaticPanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 96),
            styleMask: [.titled, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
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
        return panel
    }

    func show(on screen: NSScreen, selection: CGRect, mode: ScrollCaptureMode) {
        if mode == .manual {
            showManual(on: screen, selection: selection)
            return
        }
        let visible = screen.visibleFrame
        let panel = makeAutomaticPanel()
        automaticPanel = panel
        panel.setFrameOrigin(NSPoint(x: visible.midX - panel.frame.width / 2, y: visible.minY + 24))
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func showManual(on screen: NSScreen, selection: CGRect) {
        automaticPanel?.orderOut(nil)
        automaticPanel = nil
        let overlay = ManualScrollCaptureOverlay(
            screen: screen, selection: selection, target: self,
            cancel: #selector(cancelClicked), finish: #selector(finishClicked)
        )
        manual = overlay
        overlay.show()
    }

    func makeKey() {
        manual?.makeKey()
        automaticPanel?.makeKey()
    }

    func update(_ status: String) {
        label.stringValue = status
    }

    func updatePreview(_ image: CGImage) {
        manual?.updatePreview(image)
    }

    func close() {
        manual?.close()
        manual = nil
        automaticPanel?.orderOut(nil)
        automaticPanel = nil
    }

    @objc private func finishClicked() { onFinish() }
    @objc private func cancelClicked() { onCancel() }
}
