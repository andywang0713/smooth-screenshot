import AppKit
import XCTest
@testable import SmoothScreenshotKit
@testable import SmoothScreenshot

final class MultilineTextTests: XCTestCase {
    @MainActor
    func testInlineEditorGrowsScrollsAndCommitsAllLinesOnce() async throws {
        _ = NSApplication.shared
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 240))
        let window = SnipWindow(contentRect: host.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        let inserter = TextInserter()
        var commits: [(String, CGPoint, CGFloat, CGFloat)] = []
        inserter.onCommit = { commits.append(($0, $1, $2, $3)) }
        inserter.show(in: host, viewPoint: CGPoint(x: 40, y: 200), pixel: CGPoint(x: 80, y: 80), color: .red, fontSize: 18, background: false, scale: 0.5)
        let input = try XCTUnwrap(descendants(host).compactMap { $0 as? MultilineTextInput }.first)
        XCTAssertFalse(input.textView.drawsBackground, "The selected image stays visible under an ordinary text draft")
        inserter.updateBackground(true)
        XCTAssertTrue(input.textView.drawsBackground)
        inserter.updateColor(.blue)
        XCTAssertEqual(input.textView.textColor, .blue)
        inserter.updateBackground(false)
        let originalHeight = input.frame.height
        input.textView.insertText("第一行", replacementRange: NSRange(location: NSNotFound, length: 0))
        input.textView.insertNewline(nil)
        input.textView.insertText("第二行\nThird line", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(inserter.isEditing)
        XCTAssertTrue(commits.isEmpty, "Return must not submit the editor")
        XCTAssertGreaterThan(input.frame.height, originalHeight)
        let text = (1...30).map { "第\($0)行，需要完整保留的文本" }.joined(separator: "\n")
        input.string = text
        input.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(input.textView.frame.height, input.contentSize.height)
        input.textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        input.textView.scrollRangeToVisible(input.textView.selectedRange())
        XCTAssertGreaterThan(input.contentView.bounds.minY, 0)
        XCTAssertTrue(inserter.adjustFontSize(by: 4))
        XCTAssertEqual(input.textView.font?.pointSize, 20)
        inserter.commit()
        inserter.commit()
        XCTAssertEqual(commits.count, 1)
        XCTAssertEqual(commits.first?.0, text)
        XCTAssertGreaterThan(try XCTUnwrap(commits.first?.2), 200)
        XCTAssertEqual(commits.first?.3, 40)
        XCTAssertFalse(inserter.isEditing)
    }

    @MainActor
    func testExportIncludesAllThreeLinesAndWrappedTextBounds() async throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 400, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 400))
        let annotator = Annotator(image: try XCTUnwrap(context.makeImage()))
        annotator.addText("First line\n第二行\nThird line", at: CGPoint(x: 20, y: 30), width: 120)
        let markup = try XCTUnwrap(annotator.annotations.first)
        let bounds = try XCTUnwrap(markup.pixelBounds())
        let rendered = try XCTUnwrap(RGBAImage.from(try XCTUnwrap(annotator.flattened())))
        var bands = 0
        var lastHadInk = false
        var lastInkRow = 0
        for y in 0..<400 {
            var hasInk = false
            for x in 0..<400 {
                if let pixel = rendered.rgb(x: x, y: y), pixel.1 < 200 {
                    hasInk = true
                    XCTAssertTrue(bounds.contains(CGPoint(x: x, y: y)))
                }
            }
            if hasInk, !lastHadInk { bands += 1 }
            if hasInk { lastInkRow = y }
            lastHadInk = hasInk
        }
        XCTAssertEqual(bands, 3, "Export must include three separate text lines")
        XCTAssertGreaterThan(lastInkRow, 70)
        let wrapped = AnnotationTextLayout(text: String(repeating: "自动换行的长文本 ", count: 10), fontSize: 18, width: 120)
        XCTAssertGreaterThan(wrapped.size.height, 100)
        XCTAssertLessThanOrEqual(wrapped.size.width, 120)
        _ = annotator.scaleSelectedText(by: 20)
        let scaled = try XCTUnwrap(annotator.annotations.first)
        XCTAssertEqual(try XCTUnwrap(scaled.textWidth) / scaled.fontSize, 120 / markup.fontSize, accuracy: 0.001)
    }

    @MainActor
    func testReeditingReplacesOriginalPreservesStyleAndSupportsCancelUndoRedo() async throws {
        _ = NSApplication.shared
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 240))
        let window = SnipWindow(contentRect: host.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        let context = try XCTUnwrap(CGContext(data: nil, width: 720, height: 480, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let annotator = Annotator(image: try XCTUnwrap(context.makeImage()))
        annotator.color = .blue
        annotator.adjustFontSize(by: 12)
        annotator.textBackground = true
        annotator.addText("原始第一行\nSecond line", at: CGPoint(x: 64, y: 40), width: 240)
        let original = try XCTUnwrap(annotator.annotations.first)
        let inserter = TextInserter()
        var additions = 0
        inserter.onCommit = { _, _, _, _ in additions += 1 }
        inserter.onReplace = { annotator.updateText(id: $0, text: $1, fontSize: $2) }
        inserter.onCancelEdit = { annotator.cancelTextEditing(id: $0) }
        func open() throws -> MultilineTextInput {
            let markup = try XCTUnwrap(annotator.beginTextEditing(id: original.id))
            inserter.show(in: host, viewPoint: CGPoint(x: 32, y: 220), pixel: original.points[0], color: markup.color.ns,
                          fontSize: markup.fontSize * 0.5, background: markup.textBackground, scale: 0.5, editing: markup)
            return try XCTUnwrap(descendants(host).compactMap { $0 as? MultilineTextInput }.first)
        }
        let first = try open()
        XCTAssertEqual(first.string, original.text)
        XCTAssertEqual(first.textView.font?.pointSize, original.fontSize * 0.5)
        XCTAssertEqual(first.textWidth, 120, accuracy: 0.001)
        XCTAssertTrue(annotator.previewAnnotations.isEmpty, "Hide the original while its editor is visible")
        first.string = "修改后的内容\n保留换行\nThird line"
        inserter.commit()
        inserter.commit()
        let updated = try XCTUnwrap(annotator.annotations.first)
        XCTAssertEqual(annotator.annotations.count, 1)
        XCTAssertEqual(additions, 0)
        XCTAssertEqual(updated.id, original.id)
        XCTAssertEqual(updated.points, original.points)
        XCTAssertEqual(updated.fontSize, original.fontSize)
        XCTAssertEqual(updated.color, original.color)
        XCTAssertEqual(updated.textBackground, original.textBackground)
        XCTAssertEqual(updated.textWidth, original.textWidth)
        XCTAssertEqual(updated.text, "修改后的内容\n保留换行\nThird line")
        XCTAssertEqual(annotator.previewAnnotations.count, 1)
        annotator.undo()
        XCTAssertEqual(annotator.annotations.first?.text, original.text)
        annotator.redo()
        XCTAssertEqual(annotator.annotations.first?.text, updated.text)
        let second = try open()
        XCTAssertEqual(second.string, updated.text)
        XCTAssertTrue(inserter.adjustFontSize(by: 6))
        XCTAssertEqual(second.textView.font?.pointSize, 18)
        XCTAssertEqual(second.textWidth, 144, accuracy: 0.001)
        second.string = "这个修改应当丢弃"
        second.textView.cancelOperation(nil)
        XCTAssertFalse(inserter.isEditing)
        XCTAssertNil(annotator.editingTextID)
        XCTAssertEqual(annotator.previewAnnotations.first?.text, updated.text)
        XCTAssertEqual(annotator.previewAnnotations.first?.fontSize, updated.fontSize)
        let third = try open()
        third.string = ""
        inserter.commit()
        XCTAssertTrue(annotator.annotations.isEmpty)
        annotator.undo()
        XCTAssertEqual(annotator.annotations.first?.id, original.id)
        _ = try open()
        XCTAssertTrue(inserter.adjustFontSize(by: 6))
        inserter.commit()
        let resized = try XCTUnwrap(annotator.annotations.first)
        XCTAssertEqual(resized.fontSize, original.fontSize + 6)
        XCTAssertEqual(resized.points, original.points)
        XCTAssertEqual(resized.text, updated.text)
        annotator.undo()
        XCTAssertEqual(annotator.annotations.first?.fontSize, original.fontSize)
        XCTAssertEqual(annotator.annotations.first?.text, updated.text)
    }

    @MainActor
    func testReeditingWideTextScrollsWithoutChangingItsWrapWidth() async throws {
        _ = NSApplication.shared
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 240))
        let context = try XCTUnwrap(CGContext(data: nil, width: 800, height: 500, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let annotator = Annotator(image: try XCTUnwrap(context.makeImage()))
        annotator.addText("移动过的宽文本，不应因为编辑框变窄改变行宽", at: CGPoint(x: 40, y: 40), width: 600)
        let original = try XCTUnwrap(annotator.annotations.first)
        let inserter = TextInserter()
        inserter.show(in: host, viewPoint: CGPoint(x: 20, y: 200), pixel: original.points[0], color: original.color.ns,
                      fontSize: original.fontSize, background: false, editing: original)
        let input = try XCTUnwrap(descendants(host).compactMap { $0 as? MultilineTextInput }.first)
        input.layoutSubtreeIfNeeded()
        XCTAssertEqual(input.textWidth, 600, accuracy: 0.001)
        XCTAssertLessThanOrEqual(input.frame.width, host.bounds.width)
        XCTAssertGreaterThan(input.textView.frame.width, input.contentSize.width)
        XCTAssertTrue(input.hasHorizontalScroller)
        inserter.cancel()
    }

    @MainActor
    private func descendants(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants($0) } }
}
