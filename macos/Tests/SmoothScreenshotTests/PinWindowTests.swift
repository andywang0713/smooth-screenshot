import AppKit
import XCTest
@testable import SmoothScreenshot

final class PinWindowTests: XCTestCase {
    func testSourceScreenWinsOverPointerAndSupportsEveryScreenArrangement() {
        let primary = CGRect(x: 0, y: 0, width: 1470, height: 956)
        let right = CGRect(x: 1280, y: 120, width: 1920, height: 1080)
        let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let above = CGRect(x: 0, y: 956, width: 1920, height: 1080)
        let below = CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        let screens = [primary, right, left, above, below]
        for index in 1..<screens.count {
            let source = screens[index].insetBy(dx: 100, dy: 100)
            XCTAssertEqual(PinGeometry.screenIndex(for: source, pointer: CGPoint(x: 100, y: 100), screens: screens), index)
            XCTAssertEqual(PinGeometry.positioned(source, in: screens[index], fullyVisible: true), source)
        }
        XCTAssertEqual(PinGeometry.screenIndex(for: nil, pointer: CGPoint(x: 1900, y: 300), screens: screens), 1)
    }

    func testFullscreenAndOversizedImagesAreNeverStretchedToScreenBounds() {
        let screen = CGRect(x: 1280, y: 120, width: 1920, height: 1080)
        XCTAssertEqual(PinGeometry.positioned(screen, in: screen, fullyVisible: true), screen)
        let large = CGRect(x: 1370, y: -960, width: 3840, height: 2160)
        let placed = PinGeometry.positioned(large, in: screen, fullyVisible: false)
        XCTAssertEqual(placed.size, large.size)
        XCTAssertTrue(placed.intersects(screen))
        XCTAssertEqual(PinGeometry.pixelsPerPoint(image: CGSize(width: 1286, height: 624),
                                                source: CGRect(x: 1360, y: 240, width: 1286, height: 624), fallback: 2), 1)
    }

    @MainActor
    func testPinRetainsOriginalSizeAndLocationOnActualExternalDisplay() throws {
        let screens = NSScreen.screens
        guard screens.count > 1 else { throw XCTSkip("Requires a connected second display") }
        let target = screens[1]
        let source = target.frame.insetBy(dx: 60, dy: 100)
        let density = target.backingScaleFactor
        let image = try makeImage(width: Int(source.width * density), height: Int(source.height * density))
        let pin = PinWindow(image: image)
        defer { pin.destroy() }
        pin.place(at: source)
        assertFrame(pin.frame, equals: source)
        XCTAssertEqual(pin.screen, target)
    }

    @MainActor
    func testPinchKeepsPointerAnchoredAndReusesImagePixelsEvenBeyondScreenSize() throws {
        let target = try XCTUnwrap(NSScreen.screens.last)
        let source = CGRect(x: target.frame.midX - 200, y: target.frame.midY - 100, width: 400, height: 200)
        let image = try makeImage(width: 400, height: 200)
        let pin = PinWindow(image: image)
        defer { pin.destroy() }
        pin.place(at: source)
        let anchor = CGPoint(x: source.minX + 150, y: source.minY + 75)
        for _ in 0..<6 {
            pin.handleMagnify(0.5, at: CGPoint(x: anchor.x - pin.frame.minX, y: anchor.y - pin.frame.minY))
            XCTAssertEqual(pin.frame.minX + pin.frame.width * 0.375, anchor.x, accuracy: 1)
            XCTAssertEqual(pin.frame.minY + pin.frame.height * 0.375, anchor.y, accuracy: 1)
            XCTAssertEqual(pin.frame.width, pin.frame.height * 2, accuracy: 1)
            XCTAssertTrue(pin.currentImage() === image, "Zoom must not rerender/copy the full-resolution image")
        }
        XCTAssertEqual(pin.frame.width, 3200, accuracy: 0.01)
        pin.handleMagnify(-0.5, at: CGPoint(x: anchor.x - pin.frame.minX, y: anchor.y - pin.frame.minY))
        XCTAssertEqual(pin.frame.width, 1600, accuracy: 0.01, "Reversing the gesture must respond immediately at the zoom limit")
    }

    @MainActor
    func testMovingToADifferentDensityScreenDoesNotChangeTheNextZoom() throws {
        let screens = NSScreen.screens
        guard screens.count > 1 else { throw XCTSkip("Requires a connected second display") }
        let source = CGRect(x: screens[1].frame.midX - 200, y: screens[1].frame.midY - 100, width: 400, height: 200)
        let pin = PinWindow(image: try makeImage(width: 400, height: 200))
        defer { pin.destroy() }
        pin.place(at: source)
        pin.setFrameOrigin(CGPoint(x: screens[0].frame.midX - 200, y: screens[0].frame.midY - 100))
        pin.handleMagnify(0.1, at: CGPoint(x: 200, y: 100))
        XCTAssertEqual(pin.frame.width, 440, accuracy: 0.01)
        XCTAssertEqual(pin.frame.height, 220, accuracy: 0.01)
    }

    @MainActor
    func testScrollZoomIsReversibleAndDoesNotFightPinch() throws {
        let target = try XCTUnwrap(NSScreen.screens.last)
        let source = CGRect(x: target.frame.midX - 200, y: target.frame.midY - 100, width: 400, height: 200)
        let pin = PinWindow(image: try makeImage(width: 400, height: 200))
        defer { pin.destroy() }
        pin.place(at: source)
        for _ in 0..<20 {
            pin.handleScrollZoom(30, precise: true, at: CGPoint(x: pin.frame.width / 2, y: pin.frame.height / 2))
            pin.handleScrollZoom(-30, precise: true, at: CGPoint(x: pin.frame.width / 2, y: pin.frame.height / 2))
        }
        assertFrame(pin.frame, equals: source)
        pin.handleMagnify(0.1, at: CGPoint(x: 200, y: 100), phase: .began)
        let magnified = pin.frame
        pin.handleScrollZoom(60, precise: true, at: CGPoint(x: 200, y: 100))
        assertFrame(pin.frame, equals: magnified)
        pin.handleMagnify(0, at: CGPoint(x: 200, y: 100), phase: .ended)
        pin.handleScrollZoom(-30, precise: true, at: CGPoint(x: 200, y: 100))
        XCTAssertLessThan(pin.frame.width, magnified.width)
    }

    @MainActor
    func testPresentedPinReceivesViewGesturesIgnoresMomentumAndResetsToOriginalSize() throws {
        let target = try XCTUnwrap(NSScreen.screens.last)
        let source = CGRect(x: target.frame.midX - 200, y: target.frame.midY - 100, width: 400, height: 200)
        PinBoard.shared.pin(try makeImage(width: 400, height: 200), at: source)
        let pin = try XCTUnwrap(PinBoard.shared.pins.last)
        pin.alphaValue = 0
        defer { pin.destroy() }
        let view = try XCTUnwrap(pin.contentView)
        XCTAssertTrue(pin.firstResponder === view, "The nonactivating pin must focus its content for gestures and keys")
        XCTAssertTrue(view.acceptsFirstMouse(for: nil))
        view.magnify(with: PinGestureEvent(magnification: 0.25, phase: .began))
        XCTAssertEqual(pin.frame.width, 500, accuracy: 0.01)
        view.magnify(with: PinGestureEvent(magnification: 0, phase: .ended))
        let beforeMomentum = pin.frame
        view.scrollWheel(with: PinGestureEvent(scroll: 100, momentum: .changed))
        assertFrame(pin.frame, equals: beforeMomentum)
        view.scrollWheel(with: PinGestureEvent(scroll: -20))
        XCTAssertLessThan(pin.frame.width, beforeMomentum.width)
        let reset = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: pin.windowNumber, context: nil, characters: "0",
                                                 charactersIgnoringModifiers: "0", isARepeat: false, keyCode: 29))
        view.keyDown(with: reset)
        XCTAssertEqual(pin.frame.size, source.size)
    }

    @MainActor
    func testImagePinKeepsTextAnnotationsAfterReplacingItsDisplayedImage() throws {
        let image = try makeImage(width: 200, height: 100)
        let annotator = Annotator(image: image)
        annotator.addText("可编辑的文字", at: CGPoint(x: 12, y: 14))
        let text = try XCTUnwrap(annotator.annotations.first)
        annotator.selectedID = text.id
        annotator.setColor(.blue)
        let finalImage = try XCTUnwrap(annotator.flattened())
        let pin = PinWindow(image: image)
        defer { pin.destroy() }
        pin.replaceDisplayedImage(finalImage, editable: PinAnnotationContent(image: image, annotations: annotator.annotations))
        XCTAssertTrue(pin.currentImage() === finalImage)
        let editable = pin.annotationContent()
        XCTAssertTrue(editable.image === image)
        XCTAssertEqual(editable.annotations.first?.text, "可编辑的文字")
        XCTAssertEqual(editable.annotations.first?.color, .blue)
        annotator.undo()
        XCTAssertEqual(annotator.annotations.first?.color, text.color)
    }

    @MainActor
    func testTextPinRendersAnEditableFontSizeAndContrast() throws {
        let small = PinTextStyle(text: "文字预览示例")
        var large = small
        large.size = 36
        large.face = .monospaced
        large.color = .white
        let smallImage = try XCTUnwrap(PinArtwork.textCard(small))
        let largeImage = try XCTUnwrap(PinArtwork.textCard(large))
        XCTAssertGreaterThan(largeImage.height, smallImage.height)
        XCTAssertGreaterThan(large.foreground.redComponent, large.background.redComponent)
        let pin = PinWindow(image: largeImage, textStyle: large)
        defer { pin.destroy() }
        XCTAssertEqual(pin.textStyle, large)
        XCTAssertTrue(pin.contentView?.subviews.compactMap { $0 as? NSButton }.contains { $0.title == "Aa" && !$0.isHidden } == true)
    }

    @MainActor
    private func makeImage(width: Int, height: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try XCTUnwrap(context.makeImage())
    }

    private func assertFrame(_ actual: CGRect, equals expected: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.minX, expected.minX, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(actual.minY, expected.minY, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(actual.width, expected.width, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(actual.height, expected.height, accuracy: 0.01, file: file, line: line)
    }
}

/// Local event delivery exercises the view's AppKit handlers without synthesizing
/// system input or touching the user's other applications.
private final class PinGestureEvent: NSEvent {
    private let amount: CGFloat
    private let scroll: CGFloat
    private let gesturePhase: NSEvent.Phase
    private let momentum: NSEvent.Phase

    init(magnification: CGFloat = 0, phase: NSEvent.Phase = [], scroll: CGFloat = 0, momentum: NSEvent.Phase = []) {
        amount = magnification
        self.scroll = scroll
        gesturePhase = phase
        self.momentum = momentum
        super.init()
    }

    required init?(coder: NSCoder) { fatalError("Not used") }
    override var locationInWindow: NSPoint { CGPoint(x: 150, y: 75) }
    override var magnification: CGFloat { amount }
    override var phase: NSEvent.Phase { gesturePhase }
    override var momentumPhase: NSEvent.Phase { momentum }
    override var scrollingDeltaY: CGFloat { scroll }
    override var hasPreciseScrollingDeltas: Bool { true }
    override var modifierFlags: NSEvent.ModifierFlags { [] }
}
