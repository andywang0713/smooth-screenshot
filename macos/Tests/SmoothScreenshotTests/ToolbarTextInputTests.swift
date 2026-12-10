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
    func testNarrowToolbarKeepsCompleteAndToolMenuReachable() throws {
        let host = ToolbarTestWindow(contentRect: CGRect(x: 100, y: 100, width: 350, height: 86),
                                     styleMask: .borderless, backing: .buffered, defer: false)
        host.alphaValue = 0
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 350, height: 86))
        host.contentView = root
        let toolbar = AnnotateToolbar(frame: CGRect(x: 8, y: 12, width: 330, height: 44))
        toolbar.frame = CGRect(x: 8, y: 12, width: 330, height: 44)
        root.addSubview(toolbar)
        host.orderFrontRegardless()
        defer { toolbar.closeOptions(); host.orderOut(nil) }
        root.layoutSubtreeIfNeeded()
        for label in ["更多工具和操作", "完成并复制"] {
            let button = try XCTUnwrap(descendants(toolbar).compactMap { $0 as? NSButton }
                .first { $0.accessibilityLabel() == label })
            let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: root)
            XCTAssertTrue(root.hitTest(point) === button)
        }
        let more = try XCTUnwrap(descendants(toolbar).compactMap { $0 as? NSButton }
            .first { $0.accessibilityLabel() == "更多工具和操作" })
        more.performClick(nil)
        XCTAssertTrue(toolbar.isShowingOptions)
        let panel = try XCTUnwrap(NSApp.windows.first { window in
            guard window !== host, let content = window.contentView, window.isVisible else { return false }
            return descendants(content).compactMap { $0 as? NSButton }.contains { $0.title == "退出标注" }
        })
        panel.alphaValue = 0
        let entries = descendants(try XCTUnwrap(panel.contentView)).compactMap { $0 as? NSButton }.map(\.title)
        XCTAssertTrue(entries.contains("文字"))
        XCTAssertTrue(entries.contains("翻译"))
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

    init(toolbar: AnnotateToolbar) { self.toolbar = toolbar }

    func refresh() {
        toolbar.refresh(tool: tool, color: .red, dashed: false, textBackground: false,
                        lineWidth: 3, fontSize: tool == .text ? fontSize : nil)
    }
    func toolbarPick(tool: AnnotTool?) { self.tool = tool; refresh() }
    func toolbarAdjustSize(by step: CGFloat, text: Bool) { if text { fontSize += step * 2 }; refresh() }
    func toolbarComplete() { completions += 1 }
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
