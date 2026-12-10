import AppKit
import XCTest
@testable import SmoothScreenshot

final class StickyNotesTests: XCTestCase {
    @MainActor
    func testShowingANewNoteKeepsItsWidthAndVisibleEditor() async throws {
        _ = NSApplication.shared
        XCTAssertFalse(NSScreen.screens.isEmpty)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = StickyLibrary(file: root.appendingPathComponent("notes.json"))
        let store = StickyStore(library: library)
        let coordinator = StickyCoordinator(store: store)
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        coordinator.create()
        let window = try XCTUnwrap(NSApp.windows.first {
            !existing.contains(ObjectIdentifier($0)) && $0.title.hasSuffix(" · 贴纸")
        })
        window.alphaValue = 0
        defer { window.orderOut(nil) }
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.frame.width, 360, accuracy: 1)
        XCTAssertEqual(window.frame.height, 330, accuracy: 1)
        let editor = try XCTUnwrap(window.contentView?.subviews.compactMap {
            ($0 as? NSScrollView)?.documentView as? NSTextView
        }.first)
        XCTAssertGreaterThan(editor.visibleRect.width, 200)
        XCTAssertGreaterThan(editor.visibleRect.height, 100)
        XCTAssertEqual(try XCTUnwrap(store.notes.first).frame.width, 360, accuracy: 1)
        XCTAssertTrue(window.firstResponder === editor)
        let toolbar = try XCTUnwrap(window.contentView?.subviews.first { $0 is StickyTextToolbar })
        let controls = toolbar.subviews.filter { $0 is NSControl }
        XCTAssertEqual(controls.count, 5)
        XCTAssertTrue(controls.allSatisfy { $0.frame.width >= 20 && toolbar.bounds.contains($0.frame) })
        coordinator.prepareForTermination()
        window.close()
        XCTAssertEqual(try library.load().first?.visible, true)
    }

    @MainActor
    func testReopeningAOnePointStickyRestoresAndSavesItsWidth() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.last)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = StickyLibrary(file: root.appendingPathComponent("notes.json"))
        let frame = CGRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY - 130, width: 1, height: 262)
        let style = StickyTextStyle(size: 24, face: .monospaced, ink: .blue)
        let narrow = StickyNote(text: "保留已有贴纸", frame: frame, textStyle: style)
        try library.save([narrow])
        let store = StickyStore(library: library)
        let controller = StickyWindowController(note: narrow, store: store)
        controller.window.alphaValue = 0
        defer { controller.window.orderOut(nil) }
        controller.show(focus: false)
        controller.window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        store.flush()
        let recovered = try XCTUnwrap(library.load().first)
        XCTAssertEqual(controller.window.frame.width, 360, accuracy: 1)
        XCTAssertEqual(recovered.frame.width, 360, accuracy: 1)
        XCTAssertEqual(recovered.frame.height, 262, accuracy: 1)
        XCTAssertEqual(recovered.id, narrow.id)
        XCTAssertEqual(recovered.text, narrow.text)
        XCTAssertEqual(recovered.textStyle, style)
    }

    @MainActor
    func testNativeEditorSupportsNewlinesSpacesAndReopeningSavedContent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = StickyLibrary(file: root.appendingPathComponent("notes.json"))
        let store = StickyStore(library: library)
        let note = store.create(frame: CGRect(x: 1600, y: 300, width: 360, height: 330))
        let controller = StickyWindowController(note: note, store: store)
        defer { controller.window.orderOut(nil) }
        let text = "我的贴纸  English  words\n第二行保留  两个空格\n第三行😀"
        controller.textView.insertText("我的贴纸  English  words", replacementRange: NSRange(location: NSNotFound, length: 0))
        controller.textView.insertNewline(nil)
        controller.textView.insertText("第二行保留  两个空格\n第三行😀", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(controller.textView.string, text)
        controller.textDidChange(Notification(name: NSText.didChangeNotification))
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        let restored = try XCTUnwrap(library.load().first)
        XCTAssertEqual(restored.text, text)
        XCTAssertFalse(restored.visible, "Closing a sticky hides it but retains its contents")
        let reopened = StickyWindowController(note: restored, store: store)
        XCTAssertEqual(reopened.textView.string, text)
        XCTAssertTrue(reopened.textView.isVerticallyResizable)
        XCTAssertFalse(reopened.textView.isRichText)
        reopened.window.orderOut(nil)
    }

    @MainActor
    func testLegacyStickyCanChangeFontSizeAndColorWithoutLosingTextOrSelection() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = StickyLibrary(file: root.appendingPathComponent("notes.json"))
        let original = StickyNote(text: "保留原来的文字\nSecond line", frame: CGRect(x: 100, y: 200, width: 270, height: 230))
        try library.save([original])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: library.file)) as? [[String: Any]])
        XCTAssertNil(json.first?["textStyle"])
        let store = StickyStore(library: library)
        let note = try XCTUnwrap(store.notes.first)
        let controller = StickyWindowController(note: note, store: store)
        let window = controller.window
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        XCTAssertEqual(controller.textView.font?.pointSize, 17)
        let selection = NSRange(location: 1, length: 4)
        controller.textView.setSelectedRange(selection)

        let toolbar = try XCTUnwrap(window.contentView?.subviews.first(where: { $0 is StickyTextToolbar }))
        let views = descendants(toolbar)
        let larger = try XCTUnwrap(views.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "增大贴纸字号" })
        larger.performClick(nil)
        XCTAssertEqual(controller.textView.font?.pointSize, 18)

        let numeric = try XCTUnwrap(views.compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "贴纸字号" })
        window.makeKey()
        XCTAssertTrue(window.makeFirstResponder(numeric))
        let field = try XCTUnwrap(numeric.currentEditor())
        field.string = "32"
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(numeric.action), to: numeric.target, from: numeric))
        XCTAssertEqual(controller.textView.font?.pointSize, 32)
        XCTAssertTrue(window.firstResponder === controller.textView)

        let color = try XCTUnwrap(views.compactMap { $0 as? NSPopUpButton }.first { $0.accessibilityLabel() == "贴纸文字颜色" })
        color.selectItem(withTitle: "深蓝")
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(color.action), to: color.target, from: color))
        let face = try XCTUnwrap(views.compactMap { $0 as? NSPopUpButton }.first { $0.accessibilityLabel() == "贴纸字体" })
        face.selectItem(withTitle: "等宽字体")
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(face.action), to: face.target, from: face))
        XCTAssertEqual(controller.textView.selectedRange(), selection)
        XCTAssertEqual(controller.textView.string, original.text)
        let remaining = try XCTUnwrap(controller.textView.textStorage)
        for index in [0, 3, remaining.length - 1] {
            XCTAssertEqual((remaining.attribute(.font, at: index, effectiveRange: nil) as? NSFont)?.pointSize, 32)
            XCTAssertEqual(remaining.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor, StickyTextStyle.Ink.blue.color)
        }

        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        let restored = try XCTUnwrap(library.load().first)
        XCTAssertEqual(restored.textStyle, StickyTextStyle(size: 32, face: .monospaced, ink: .blue))
        let reopened = StickyWindowController(note: restored, store: store)
        defer { reopened.window.orderOut(nil) }
        XCTAssertEqual(reopened.textView.string, original.text)
        XCTAssertEqual(reopened.textView.font?.pointSize, 32)
        XCTAssertEqual(reopened.textView.textColor, StickyTextStyle.Ink.blue.color)
    }

    @MainActor
    func testAutosaveCoalescesEditsAndKeepsMultipleNotesAndDragPositions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = StickyLibrary(file: root.appendingPathComponent("notes.json"))
        let store = StickyStore(library: library)
        let first = store.create(frame: CGRect(x: 100, y: 200, width: 360, height: 330))
        let second = store.create(frame: CGRect(x: 1600, y: 200, width: 360, height: 330))
        store.update(first.id, text: "draft")
        store.update(first.id, text: "完成的内容\n  indentation")
        let moved = CGRect(x: -1200, y: 100, width: 420, height: 450)
        store.update(first.id, frame: moved)
        store.update(first.id, textStyle: StickyTextStyle(size: 22, face: .serif, ink: .red))
        store.update(second.id, text: "另一张贴纸")
        try await Task.sleep(for: .milliseconds(500))
        let notes = try library.load()
        XCTAssertEqual(notes.count, 2)
        XCTAssertEqual(notes.first { $0.id == first.id }?.text, "完成的内容\n  indentation")
        XCTAssertEqual(notes.first { $0.id == first.id }?.frame, moved)
        XCTAssertEqual(notes.first { $0.id == first.id }?.textStyle?.size, 22)
        XCTAssertEqual(notes.first { $0.id == second.id }?.text, "另一张贴纸")
        XCTAssertNil(notes.first { $0.id == second.id }?.textStyle)
        XCTAssertFalse(store.isSaving)
        XCTAssertNil(store.saveError)
    }

    @MainActor
    private func descendants(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants($0) } }
}
