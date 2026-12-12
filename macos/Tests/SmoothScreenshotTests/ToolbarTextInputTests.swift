import AppKit
import XCTest
@testable import SmoothScreenshot

final class ToolbarTextInputTests: XCTestCase {
    @MainActor
    func testTextButtonSelectsTheToolWithoutOpeningAnInputWindow() async throws {
        let host = ToolbarTestWindow(contentRect: NSRect(x: 100, y: 100, width: 920, height: 180),
                                     styleMask: .borderless, backing: .buffered, defer: false)
        let toolbar = AnnotateToolbar()
        let recipient = ToolbarRecipient(toolbar: toolbar)
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 920, height: 180))
        host.contentView = root
        host.alphaValue = 0
        toolbar.frame = CGRect(origin: CGPoint(x: 12, y: 60), size: toolbar.preferredSize)
        toolbar.delegate = recipient
        root.addSubview(toolbar)
        root.layoutSubtreeIfNeeded()
        host.orderFrontRegardless()
        defer { host.orderOut(nil) }
        recipient.refresh()

        let textTools = descendants(toolbar).compactMap { $0 as? NSButton }.filter { $0.accessibilityLabel() == "文字" }
        XCTAssertEqual(textTools.count, 1)
        let text = try XCTUnwrap(textTools.first)
        XCTAssertEqual(text.title, "文字")
        let existingWindows = NSApp.windows.count
        text.performClick(nil)
        XCTAssertEqual(recipient.tool, .text)
        XCTAssertEqual(NSApp.windows.count, existingWindows)
        XCTAssertFalse(toolbar.isShowingOptions)

        let value = try XCTUnwrap(descendants(toolbar).compactMap { $0 as? NSTextField }
            .first { $0.accessibilityLabel() == "输入字号" })
        let point = value.convert(CGPoint(x: value.bounds.midX, y: value.bounds.midY), to: root)
        let hit = try XCTUnwrap(root.hitTest(point))
        XCTAssertTrue(hit === value || hit.isDescendant(of: value))
        host.makeKey()
        host.makeFirstResponder(value)
        let field = try XCTUnwrap(value.currentEditor())
        field.string = "48"
        let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                   windowNumber: host.windowNumber, context: nil, characters: "\r",
                                                   charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        field.keyDown(with: enter)
        XCTAssertEqual(recipient.fontSize, 48)
        XCTAssertEqual(value.stringValue, "48")
        let complete = try XCTUnwrap(descendants(toolbar).compactMap { $0 as? NSButton }
            .first { $0.accessibilityLabel() == "完成并复制" })
        complete.performClick(nil)
        XCTAssertEqual(recipient.completions, 1)
    }

    @MainActor
    func testNarrowCaptureToolbarKeepsMenuAndScrollingScreenshotReachable() throws {
        let host = SnipWindow(contentRect: CGRect(x: 100, y: 100, width: 350, height: 290),
                              styleMask: .borderless, backing: .buffered, defer: false)
        host.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
        host.alphaValue = 0
        let root = SnipCanvasView(frame: CGRect(x: 0, y: 0, width: 350, height: 290))
        host.contentView = root
        let toolbar = AnnotateToolbar(frame: CGRect(x: 8, y: 225, width: 330, height: 44))
        let recipient = ToolbarRecipient(toolbar: toolbar)
        toolbar.delegate = recipient
        recipient.refresh()
        root.addSubview(toolbar)
        host.orderFrontRegardless()
        defer { toolbar.closeOptions(); host.orderOut(nil) }
        root.layoutSubtreeIfNeeded()
        let buttons = descendants(toolbar).compactMap { $0 as? NSButton }
        let more = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == "更多工具和操作" })
        let complete = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == "完成并复制" })
        let autoCapture = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == "自动长图" })
        let manualCapture = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == "手动长图" })
        for button in [more, complete, autoCapture, manualCapture] {
            let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: root)
            XCTAssertTrue(root.hitTest(point) === button)
        }
        XCTAssertEqual(autoCapture.title, "自动长图")
        XCTAssertEqual(manualCapture.title, "手动长图")
        XCTAssertNotNil(autoCapture.image)
        XCTAssertNotNil(manualCapture.image)
        let existingWindows = NSApp.windows.count
        more.performClick(nil)
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(toolbar.isShowingOptions)
        XCTAssertEqual(NSApp.windows.count, existingWindows)
        let panel = try XCTUnwrap(root.subviews.compactMap { $0 as? NSScrollView }.first)
        XCTAssertTrue(panel.window === host)
        XCTAssertTrue(root.bounds.contains(panel.frame))
        XCTAssertLessThanOrEqual(panel.frame.maxY, toolbar.frame.minY)
        XCTAssertTrue(panel.hasVerticalScroller)
        let entries = descendants(panel).compactMap { $0 as? NSButton }
        XCTAssertTrue(entries.contains { $0.title == "退出标注" })
        XCTAssertTrue(entries.contains { $0.title == "文字" })
        XCTAssertTrue(entries.contains { $0.title == "翻译" })
        XCTAssertFalse(entries.contains { $0.title == "自动长图" || $0.title == "手动长图" })
        let roundRect = try XCTUnwrap(entries.first { $0.title == "圆角矩形" })
        let point = roundRect.convert(CGPoint(x: roundRect.bounds.midX, y: roundRect.bounds.midY), to: root)
        XCTAssertTrue(root.hitTest(point) === roundRect)
        roundRect.performClick(nil)
        XCTAssertEqual(recipient.tool, .roundRect)
        XCTAssertFalse(toolbar.isShowingOptions)
        XCTAssertNil(panel.superview)

        autoCapture.performClick(nil)
        manualCapture.performClick(nil)
        XCTAssertEqual(recipient.scrollCaptures, [.automatic, .manual])
        toolbar.showsScrollCapture = false
        XCTAssertTrue(autoCapture.isHidden)
        XCTAssertTrue(manualCapture.isHidden)
    }

    @MainActor
    private func descendants(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants($0) } }
}

private final class ToolbarTestWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

@MainActor
private final class ToolbarRecipient: AnnotateToolbarDelegate {
    let toolbar: AnnotateToolbar
    var tool: AnnotTool?
    var fontSize: CGFloat = 18
    var completions = 0
    var scrollCaptures: [ScrollCaptureMode] = []

    init(toolbar: AnnotateToolbar) { self.toolbar = toolbar }

    func refresh() {
        toolbar.refresh(tool: tool, color: .red, dashed: false, textBackground: false,
                        lineWidth: 3, fontSize: tool == .text ? fontSize : nil)
    }
    func toolbarPick(tool: AnnotTool?) { self.tool = tool; refresh() }
    func toolbarAdjustSize(by step: CGFloat, text: Bool) { if text { fontSize += step * 2 }; refresh() }
    func toolbarComplete() { completions += 1 }
    func toolbarScrollCapture(mode: ScrollCaptureMode) { scrollCaptures.append(mode) }
    func toolbarPick(color: AnnotColor) {}
    func toolbarToggleDash() {}
    func toolbarToggleTextBackground() {}
    func toolbarUndo() {}
    func toolbarRedo() {}
    func toolbarCopy() {}
    func toolbarSave() {}
    func toolbarPin() {}
    func toolbarOCR() {}
    func toolbarTranslate() {}
    func toolbarQR() {}
    func toolbarClose() {}
}
