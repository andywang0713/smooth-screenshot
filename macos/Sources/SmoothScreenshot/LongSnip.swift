import AppKit
import CoreGraphics
import SmoothScreenshotKit

@MainActor
enum LongSnip {
    static func run(frame: CGRect?, annotations: [Markup], mode: ScrollCaptureMode) async {
        let targetFrame: CGRect
        if let frame {
            targetFrame = frame
            AppLog.write("长图使用当前选区 \(AppLog.box(frame))")
        } else {
            guard let target = await WindowChooser().choose(mode: mode) else { return }
            targetFrame = target.frame
            AppLog.write("长图选定窗口 \(AppLog.box(target.frame))")
        }
        // The manual mask can replace the selection immediately because the
        // scrolling capture filter already excludes all of our windows.
        if mode == .automatic {
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
        }
        guard let result = await ScrollCaptureCoordinator.run(frame: targetFrame, mode: mode) else { return }
        AppLog.write("长图完成 \(result.screens) 屏 \(result.image.width)x\(result.image.height) 缺口 \(result.gaps.count)")
        EditorController.open(
            image: result.image,
            appendRect: result.targetFrame,
            annotations: annotations,
            sourceFrame: result.targetFrame,
            longImage: LongImageInfo(screens: result.screens, gaps: result.gaps)
        )
    }
}

@MainActor
private final class WindowChooser: NSObject {
    private var windows: [NSWindow] = []
    private var listed: [ListedWindow] = []
    private var hover: CGRect?
    private var continuation: CheckedContinuation<ListedWindow?, Never>?
    private var finished = false

    func choose(mode: ScrollCaptureMode) async -> ListedWindow? {
        let primaryHeight = (NSScreen.screens.first { $0.frame.origin == .zero } ?? NSScreen.screens[0]).frame.height
        listed = WindowProbe.windows(primaryHeight: primaryHeight)
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            for screen in NSScreen.screens {
                let window = SnipWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
                window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                window.isOpaque = false
                window.backgroundColor = .clear
                window.hasShadow = false
                window.ignoresMouseEvents = false
                window.isReleasedWhenClosed = false
                window.setFrame(screen.frame, display: true)
                let view = WindowChooseView(frame: NSRect(origin: .zero, size: screen.frame.size))
                view.chooser = self
                view.hint = mode == .automatic
                    ? "选取窗口后开始自动滚动 · 按 Esc 取消"
                    : "选取窗口后向下滚动，右下角可预览 · 按 Esc 取消"
                window.contentView = view
                window.makeKeyAndOrderFront(nil)
                windows.append(window)
            }
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func mouseMoved(_ cocoa: CGPoint) {
        hover = listed.first { $0.frame.contains(cocoa) }?.frame
        windows.forEach { $0.contentView?.needsDisplay = true }
    }

    func mouseDown(_ cocoa: CGPoint) {
        guard let window = listed.first(where: { $0.frame.contains(cocoa) }) else { return }
        complete(window)
    }

    func cancel() { complete(nil) }

    func hoverRect(in window: NSWindow) -> CGRect? {
        guard let hover else { return nil }
        return window.convertFromScreen(hover)
    }

    private func complete(_ window: ListedWindow?) {
        guard !finished else { return }
        finished = true
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        continuation?.resume(returning: window)
        continuation = nil
    }
}

private final class WindowChooseView: NSView {
    weak var chooser: WindowChooser?
    var hint = ""
    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseMoved, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(rect: bounds)
        let hole = MainActor.assumeIsolated { chooser.flatMap { self.window.map($0.hoverRect(in:)) } ?? nil }
        if let hole, hole.width > 2 { path.append(NSBezierPath(rect: hole)) }
        path.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.28).setFill()
        path.fill()
        if let hole {
            NSColor.systemBlue.setStroke()
            let border = NSBezierPath(rect: hole.insetBy(dx: 1, dy: 1))
            border.lineWidth = 3
            border.stroke()
        }
        let text = hint as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = text.size(withAttributes: attributes)
        let badge = NSRect(x: 24, y: bounds.height - 48, width: size.width + 16, height: size.height + 10)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 6, yRadius: 6).fill()
        text.draw(at: NSPoint(x: badge.minX + 8, y: badge.minY + 5), withAttributes: attributes)
    }

    override func mouseMoved(with event: NSEvent) {
        let cocoa = cocoaPoint(event)
        MainActor.assumeIsolated { chooser?.mouseMoved(cocoa) }
    }

    override func mouseDown(with event: NSEvent) {
        let cocoa = cocoaPoint(event)
        MainActor.assumeIsolated { chooser?.mouseDown(cocoa) }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { MainActor.assumeIsolated { chooser?.cancel() } }
    }

    private func cocoaPoint(_ event: NSEvent) -> CGPoint {
        window?.convertToScreen(NSRect(origin: event.locationInWindow, size: .zero)).origin ?? .zero
    }
}
