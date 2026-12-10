import AppKit
import XCTest
@testable import SmoothScreenshot

final class AnnotatorTests: XCTestCase {
    @MainActor
    func testDraggingSelectionInteriorMovesUntilAToolIsSelected() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let image = try XCTUnwrap(CGContext(data: nil, width: Int(screen.frame.width), height: Int(screen.frame.height),
                                           bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let session = SnipSession(shots: [ScreenShot(screen: screen, image: image)])
        defer { session.toolbarClose() }
        func drag(from start: CGPoint, to end: CGPoint) {
            session.mouseDown(start, flags: [], clicks: 1)
            session.mouseDragged(end, flags: [])
            session.mouseUp(end, flags: [])
        }
        let origin = CGPoint(x: screen.frame.minX + 80, y: screen.frame.minY + 80)
        drag(from: origin, to: CGPoint(x: origin.x + 240, y: origin.y + 180))
        let initial = try XCTUnwrap(session.selection)
        let center = CGPoint(x: initial.midX, y: initial.midY)
        drag(from: center, to: CGPoint(x: center.x + 24, y: center.y + 12))
        let moved = initial.offsetBy(dx: 24, dy: 12)
        XCTAssertEqual(session.selection, moved)

        session.toolbarPick(tool: .rectangle)
        drag(from: center, to: CGPoint(x: center.x + 40, y: center.y + 24))
        XCTAssertEqual(session.selection, moved)

        session.toolbarPick(tool: nil)
        drag(from: center, to: CGPoint(x: center.x - 24, y: center.y - 12))
        XCTAssertEqual(session.selection, initial)
    }

    @MainActor
    func testRectangleStartsNextToAllFourEdgesAtRetinaScale() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(screen.frame.width) * 2, height: Int(screen.frame.height) * 2,
                                             bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let session = SnipSession(shots: [ScreenShot(screen: screen, image: try XCTUnwrap(context.makeImage()))])
        defer { session.toolbarClose() }
        func drag(from start: CGPoint, to end: CGPoint) {
            session.mouseDown(start, flags: [], clicks: 1)
            session.mouseDragged(end, flags: [])
            session.mouseUp(end, flags: [])
        }
        let start = CGPoint(x: screen.frame.minX + 100, y: screen.frame.minY + 100)
        drag(from: start, to: CGPoint(x: start.x + 320, y: start.y + 260))
        let rect = try XCTUnwrap(session.selection)
        session.toolbarPick(tool: .rectangle)
        let edges = [
            (CGPoint(x: rect.minX + 1, y: rect.midY), CGPoint(x: 22, y: 25)),
            (CGPoint(x: rect.maxX - 1, y: rect.midY), CGPoint(x: -25, y: -24)),
            (CGPoint(x: rect.midX, y: rect.minY + 1), CGPoint(x: -25, y: 22)),
            (CGPoint(x: rect.midX, y: rect.maxY - 1), CGPoint(x: 25, y: -22)),
            (CGPoint(x: rect.midX + 80, y: rect.maxY - 17), CGPoint(x: 22, y: -25)),
        ]
        for (point, offset) in edges {
            drag(from: point, to: CGPoint(x: point.x + offset.x, y: point.y + offset.y))
            XCTAssertEqual(session.selection, rect)
        }
        session.toolbarPin()
        let pin = try XCTUnwrap(PinBoard.shared.pins.last)
        pin.alphaValue = 0
        defer { pin.destroy() }
        let annotations = pin.annotationContent().annotations
        XCTAssertEqual(annotations.map(\.tool), Array(repeating: .rectangle, count: edges.count))
        XCTAssertEqual(annotations.compactMap { $0.points.first }, edges.map {
            CGPoint(x: ($0.0.x - rect.minX) * 2, y: (rect.maxY - $0.0.y) * 2)
        })
    }

    @MainActor
    func testPenDragInvalidatesOnlyTheChangedSegmentAndCleanImageIsReused() throws {
        let annotator = try makeAnnotator()
        XCTAssertTrue(annotator.flattened() === annotator.image)
        annotator.setTool(.pen)
        var dirty: [CGRect] = []
        var full = 0
        annotator.onInteractiveChange = { dirty.append($0) }
        annotator.onChange = { full += 1 }
        _ = annotator.mouseDown(at: CGPoint(x: 25, y: 25), flags: [])
        for x in 26...325 { annotator.mouseDragged(to: CGPoint(x: x, y: 25)) }
        XCTAssertEqual(full, 1)
        XCTAssertFalse(dirty.isEmpty)
        XCTAssertLessThan(dirty.map { $0.width * $0.height }.max() ?? .infinity, 250)
        XCTAssertEqual(annotator.draft?.points.first, CGPoint(x: 25, y: 25))
        XCTAssertGreaterThan(try XCTUnwrap(annotator.draft?.points.last?.x), 320)
    }

    @MainActor
    func testDraggingTextBodyOnlyTranslatesIt() async throws {
        let annotator = try makeAnnotator()
        annotator.addText("移动文字", at: CGPoint(x: 40, y: 50))
        let original = try XCTUnwrap(annotator.annotations.first)
        let bounds = try XCTUnwrap(original.pixelBounds())
        // This was inside the old resize hit box, even though it is part of the text body.
        let start = CGPoint(x: bounds.maxX - 18, y: bounds.maxY - 18)
        XCTAssertNil(annotator.mouseDown(at: start, flags: []))
        annotator.mouseDragged(to: CGPoint(x: start.x + 27, y: start.y - 15))
        annotator.mouseUp(at: CGPoint(x: start.x + 27, y: start.y - 15))
        let moved = try XCTUnwrap(annotator.annotations.first)
        XCTAssertEqual(moved.fontSize, original.fontSize)
        XCTAssertEqual(moved.text, original.text)
        XCTAssertEqual(moved.points, original.points.map { CGPoint(x: $0.x + 27, y: $0.y - 15) })
        XCTAssertEqual(moved.pixelBounds()?.size, original.pixelBounds()?.size)
    }

    @MainActor
    func testUnselectedTextHasNoInvisibleResizeHandle() async throws {
        let annotator = try makeAnnotator()
        annotator.addText("文字", at: CGPoint(x: 40, y: 50))
        let original = try XCTUnwrap(annotator.annotations.first)
        let bounds = try XCTUnwrap(original.pixelBounds())
        annotator.selectedID = nil
        let start = CGPoint(x: bounds.maxX - 4, y: bounds.maxY - 4)
        _ = annotator.mouseDown(at: start, flags: [])
        annotator.mouseDragged(to: CGPoint(x: start.x + 30, y: start.y + 20))
        XCTAssertEqual(annotator.annotations.first?.fontSize, original.fontSize)
        XCTAssertEqual(annotator.annotations.first?.points.first, CGPoint(x: 70, y: 70))
    }

    @MainActor
    func testVisibleResizeKnobStillResizesAtBothScreenScales() async throws {
        for viewScale: CGFloat in [1, 0.5] {
            let annotator = try makeAnnotator()
            annotator.addText("文字", at: CGPoint(x: 40, y: 50))
            let original = try XCTUnwrap(annotator.annotations.first)
            let bounds = try XCTUnwrap(original.pixelBounds())
            let start = CGPoint(x: bounds.maxX + 5 / viewScale, y: bounds.maxY)
            XCTAssertEqual(annotator.textMarkup(at: start, viewScale: viewScale)?.id, original.id)
            _ = annotator.mouseDown(at: start, flags: [], viewScale: viewScale)
            annotator.mouseDragged(to: CGPoint(x: start.x + 30, y: start.y + 20))
            annotator.mouseUp(at: CGPoint(x: start.x + 30, y: start.y + 20))
            XCTAssertGreaterThan(try XCTUnwrap(annotator.annotations.first?.fontSize), original.fontSize)
            XCTAssertEqual(annotator.annotations.first?.points, original.points)
            annotator.undo()
            XCTAssertEqual(annotator.annotations.first?.fontSize, original.fontSize)
        }
    }

    @MainActor
    private func makeAnnotator() throws -> Annotator {
        let context = try XCTUnwrap(CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return Annotator(image: try XCTUnwrap(context.makeImage()))
    }
}
