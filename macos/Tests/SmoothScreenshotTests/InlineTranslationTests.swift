import AppKit
import XCTest
@testable import SmoothScreenshot

final class InlineTranslationTests: XCTestCase {
    func testNavigationAndContentsStaySeparateButWrappedLabelsAndListItemsJoin() {
        func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> OCRService.Line {
            OCRService.Line(text: text, rect: CGRect(x: x, y: y, width: w, height: h))
        }
        let result = TranslationParagraph.assemble([
            line("In this article", 1275, 183, 164, 28),
            line("Overview", 1275, 227, 75, 23),
            line("Attribution link parameters", 1275, 258, 192, 22),
            line("Levels of data granularity", 1275, 286, 186, 25),
            line("Frequently asked questions", 1275, 317, 201, 27),
            line("Traits and limitations", 1275, 348, 153, 25),
            line("Marketer onboarding", 214, 130, 159, 22),
            line("Manage your account", 214, 172, 167, 22),
            line("Manage your apps", 214, 213, 142, 19),
            line("About Enriched Engagement", 237, 512, 206, 17),
            line("Types", 240, 531, 44, 19),
            line("Description and when to", 580, 495, 164, 16),
            line("use", 580, 517, 30, 11),
            line("• You want to use Android App Links or iOS Universal Links to", 784, 573, 410, 16),
            line("open the app.", 800, 595, 92, 14),
        ]).map(\.text)
        XCTAssertTrue(result.contains("In this article"))
        XCTAssertTrue(result.contains("Overview"))
        XCTAssertTrue(result.contains("Attribution link parameters"))
        XCTAssertTrue(result.contains("Levels of data granularity"))
        XCTAssertTrue(result.contains("Frequently asked questions"))
        XCTAssertTrue(result.contains("Traits and limitations"))
        XCTAssertTrue(result.contains("Marketer onboarding"))
        XCTAssertTrue(result.contains("Manage your account"))
        XCTAssertTrue(result.contains("Manage your apps"))
        XCTAssertTrue(result.contains("About Enriched Engagement Types"))
        XCTAssertTrue(result.contains("Description and when to use"))
        XCTAssertTrue(result.contains("• You want to use Android App Links or iOS Universal Links to open the app."))
    }

    @MainActor
    func testDocumentLiteralsNeverReachTheProviderAndKeepTheirPixels() async throws {
        let context = try context(width: 140, height: 105)
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 140, height: 105))
        context.setFillColor(NSColor.blue.cgColor)
        context.fill(CGRect(x: 12, y: 12, width: 101, height: 14))
        let image = try XCTUnwrap(context.makeImage())
        let lines = [
            OCRService.Line(text: "Document heading", rect: CGRect(x: 10, y: 8, width: 105, height: 15)),
            OCRService.Line(text: "httns://suhdomain&_example_test/", rect: CGRect(x: 10, y: 62, width: 110, height: 10)),
            OCRService.Line(text: "＆af siteid=｛ApplicationIDY", rect: CGRect(x: 10, y: 79, width: 84, height: 14)),
        ]
        let workflow = InlineTranslation()
        let translator = PreviewTranslator()
        let rendered: CGImage? = await withCheckedContinuation { continuation in
            workflow.start(image: image, recognize: { _ in lines },
                           makeService: { _ in TranslationService(providers: [translator]) },
                           onChange: {}, onFinish: { image, _, _ in continuation.resume(returning: image) })
        }
        let output = try XCTUnwrap(rendered)
        XCTAssertEqual(translator.calls, ["Document heading"])
        XCTAssertTrue(TranslationLiteral.isStandalone("app_id"))
        XCTAssertTrue(TranslationLiteral.isStandalone("api.example.test"))
        XCTAssertTrue(TranslationLiteral.isStandalone("｛templateid｝？pid=｛media_source｝"))
        XCTAssertFalse(TranslationLiteral.isStandalone("The URL is sent to the vendor."))
        for line in lines.dropFirst() {
            for y in Int(line.rect.minY)..<Int(line.rect.maxY) {
                XCTAssertEqual(pixel(on: image, x: 20, y: y), pixel(on: output, x: 20, y: y))
            }
        }
    }

    func testPaletteKeepsWhiteHeaderTextAndBlueLinkInk() throws {
        let context = try context(width: 130, height: 70)
        context.setFillColor(CGColor(red: 0.24, green: 0.72, blue: 0.94, alpha: 1))
        context.fill(CGRect(x: 0, y: 40, width: 130, height: 30))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 130, height: 40))
        context.fill(CGRect(x: 25, y: 51, width: 20, height: 5))
        context.setFillColor(CGColor(red: 0.1, green: 0.35, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 25, y: 13, width: 20, height: 5))
        let image = try XCTUnwrap(context.makeImage())
        let paragraphs = TranslationParagraph.assemble([
            OCRService.Line(text: "Header", rect: CGRect(x: 15, y: 9, width: 90, height: 20)),
            OCRService.Line(text: "Blue text link", rect: CGRect(x: 15, y: 42, width: 90, height: 20)),
        ])
        let palette = TranslationPalette.sample(paragraphs, image: image)
        let header = try XCTUnwrap(palette[0][0].ink.components)
        let link = try XCTUnwrap(palette[1][0].ink.components)
        XCTAssertGreaterThan(header[0], 0.97)
        XCTAssertGreaterThan(header[1], 0.97)
        XCTAssertLessThan(link[0], 0.22)
        XCTAssertGreaterThan(link[2], 0.8)
    }

    func testParagraphRecoversWrappedAuctionTermsAndSeparatesColumns() {
        func line(_ text: String, x: CGFloat = 20, y: CGFloat, width: CGFloat = 460) -> OCRService.Line {
            OCRService.Line(text: text, rect: CGRect(x: x, y: y, width: width, height: 24))
        }
        let result = TranslationParagraph.assemble([
            line("Auction report", y: 3, width: 170),
            line("We sent bid responses, but our bid-to-", y: 50),
            line("Release notes belong to a different", x: 530, y: 50, width: 440),
            line("impression rate was around 2%–3%. Could you check if we are", y: 88),
            line("column, and the version goes live next week.", x: 530, y: 88, width: 375),
            line("mainly getting outbid on price or seeing other publisher-side limits?", y: 126, width: 426),
        ])
        XCTAssertEqual(result.count, 3)
        XCTAssertEqual(result[0].text, "Auction report")
        XCTAssertEqual(result[1].lines.count, 3)
        XCTAssertEqual(result[1].text,
            "We sent bid responses, but our bid-to-impression rate was around 2%–3%. Could you check if we are mainly getting outbid on price or seeing other publisher-side limits?")
        XCTAssertEqual(result[2].lines.count, 2)
        XCTAssertFalse(result[1].bounds.intersects(result[2].bounds))
    }

    func testParagraphKeepsCJKWrappingAndDoesNotBridgeListRows() {
        let result = TranslationParagraph.assemble([
            OCRService.Line(text: "这段话接着上一行继续", rect: CGRect(x: 4, y: 4, width: 140, height: 16)),
            OCRService.Line(text: "一直排到句号。", rect: CGRect(x: 4, y: 27, width: 91, height: 16)),
            OCRService.Line(text: "• 另一项列表文字", rect: CGRect(x: 4, y: 50, width: 120, height: 16)),
        ])
        XCTAssertEqual(result.map(\.text), ["这段话接着上一行继续一直排到句号。", "• 另一项列表文字"])
    }

    func testIndentedPaperParagraphJoinsItsBodyAndPreservesRotatedIdentifier() {
        func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat = 34) -> OCRService.Line {
            OCRService.Line(text: text, rect: CGRect(x: x, y: y, width: width, height: height))
        }
        let result = TranslationParagraph.assemble([
            line("Earlier work treats the two tasks independently.", 940, 100, 750),
            line("Reconstruction and generation have historically been", 975, 140, 715),
            line("treated as separate tasks, each with its own subcommunity", 940, 180, 750),
            line("and specialized approaches.", 940, 220, 430),
            line("arXiv:0000.00000v1", 18, 80, 37, 430),
            line("1/73", 1760, 5, 60),
            line("A", 1840, 5, 30),
        ])
        XCTAssertEqual(result.filter(\.isLiteral).count, 3)
        XCTAssertEqual(result.filter { !$0.isLiteral }.map { $0.lines.count }, [1, 3])
        XCTAssertEqual(result.last?.text, "Reconstruction and generation have historically been treated as separate tasks, each with its own subcommunity and specialized approaches.")
    }

    @MainActor
    func testSectionTranslationUsesContextAndMapsResultsByRegionID() async throws {
        let image = try makeImage()
        let lines = [
            OCRService.Line(text: "Abstract", rect: CGRect(x: 5, y: 5, width: 38, height: 10)),
            OCRService.Line(text: "1. Introduction", rect: CGRect(x: 70, y: 5, width: 60, height: 10)),
            OCRService.Line(text: String(repeating: "The left column describes the original task. ", count: 4),
                            rect: CGRect(x: 5, y: 25, width: 56, height: 10)),
            OCRService.Line(text: String(repeating: "The right column explains the new approach. ", count: 4),
                            rect: CGRect(x: 70, y: 25, width: 62, height: 10)),
            OCRService.Line(text: "arXiv:0000.00000v1", rect: CGRect(x: 3, y: 39, width: 45, height: 10)),
        ]
        for valid in [true, false] {
            let workflow = InlineTranslation()
            let translator = PreviewTranslator()
            let output: String? = await withCheckedContinuation { continuation in
                workflow.start(image: image, recognize: { _ in lines },
                               makeService: { _ in TranslationService(providers: [translator]) },
                               translateSection: { section in
                    XCTAssertEqual(section.blocks.map(\.id), [0, 2, 1, 3])
                    XCTAssertEqual(section.blocks.filter(\.translate).map(\.id), [2, 3])
                    XCTAssertEqual(section.blocks.map(\.column), [1, 1, 2, 2])
                    return [.init(id: 3, text: "右栏"), .init(id: valid ? 2 : 3, text: "左栏")]
                }, onChange: {}, onFinish: { _, _, text in continuation.resume(returning: text) })
            }
            XCTAssertEqual(output, valid ? "摘要\n1. 引言\n左栏\n右栏\narXiv:0000.00000v1"
                                         : "摘要\n1. 引言\n你好\n你好\narXiv:0000.00000v1")
            XCTAssertEqual(translator.calls.count, valid ? 0 : 2)
        }
    }

    @MainActor
    func testTypesettingWrapsTheTranslationWithOneReadableSize() throws {
        let text = "我们发出了大量竞价响应，但实际展示量偏低。能帮忙确认是其他买家出价更高，还是媒体方有其他限制吗？"
        let typeset = try XCTUnwrap(TranslationTypeset.fit(text, in: CGSize(width: 286, height: 84),
                                                  lineHeight: 24, foreground: .black))
        XCTAssertGreaterThanOrEqual(typeset.fontSize, 16)
        XCTAssertGreaterThan(typeset.height, typeset.fontSize * 1.5)
        XCTAssertLessThanOrEqual(typeset.height, 84)
    }

    @MainActor
    func testSendsAWrappedSentenceAsOneRequestAndKeepsItsContext() async throws {
        let image = try makeImage()
        let lines = [
            OCRService.Line(text: "The buyer wants to know if we are", rect: CGRect(x: 5, y: 4, width: 68, height: 10)),
            OCRService.Line(text: "getting outbid on price in this round.", rect: CGRect(x: 5, y: 19, width: 69, height: 10)),
        ]
        let workflow = InlineTranslation()
        let translator = PreviewTranslator()
        let translated: String? = await withCheckedContinuation { continuation in
            workflow.start(image: image, recognize: { _ in lines }, makeService: { _ in
                TranslationService(providers: [translator])
            }, onChange: {}, onFinish: { _, _, translated in
                continuation.resume(returning: translated)
            })
        }
        XCTAssertEqual(translator.calls, ["The buyer wants to know if we are getting beaten by higher bids in this round."])
        XCTAssertEqual(translated, "你好")
    }

    @MainActor
    func testShowsSkeletonsThenDrawsTranslatedRegionsAndKeepsOutsidePixels() async throws {
        let image = try makeImage()
        let workflow = InlineTranslation()
        let translator = PreviewTranslator()
        let lines = [
            OCRService.Line(text: "Hello", rect: CGRect(x: 10, y: 8, width: 38, height: 12)),
            OCRService.Line(text: "Hello", rect: CGRect(x: 10, y: 30, width: 38, height: 12)),
        ]
        var skeleton: CGImage?
        let result: (CGImage?, String?) = await withCheckedContinuation { continuation in
            workflow.start(image: image, recognize: { _ in lines }, makeService: { _ in
                TranslationService(providers: [translator])
            }, onChange: {
                if workflow.regions.count == 2, workflow.regions.allSatisfy({ $0.translation == nil && !$0.failed }) {
                    skeleton = try? self.drawPreview(workflow, over: image)
                }
            }, onFinish: { result, _, text in
                continuation.resume(returning: (result, text))
            })
        }
        let preview = try XCTUnwrap(skeleton)
        let rendered = try XCTUnwrap(result.0)
        XCTAssertEqual(result.1, "你好\n你好")
        XCTAssertEqual(translator.calls, ["Hello"])
        XCTAssertEqual(pixel(on: image, x: 70, y: 4), pixel(on: preview, x: 70, y: 4))
        XCTAssertEqual(pixel(on: image, x: 70, y: 4), pixel(on: rendered, x: 70, y: 4))
        XCTAssertNotEqual(pixel(on: image, x: 20, y: 12), pixel(on: preview, x: 20, y: 12))
        XCTAssertFalse(workflow.isRunning)
        XCTAssertTrue(workflow.regions.isEmpty)
    }

    @MainActor
    func testFailedLineKeepsOriginalAndEarlierTranslationSurvives() async throws {
        let image = try makeImage()
        let workflow = InlineTranslation()
        let translator = PreviewTranslator(failing: "Error line")
        let lines = [
            OCRService.Line(text: "Hello", rect: CGRect(x: 10, y: 8, width: 38, height: 12)),
            OCRService.Line(text: "Error line", rect: CGRect(x: 10, y: 30, width: 38, height: 12)),
        ]
        let result: (CGImage?, String, String?) = await withCheckedContinuation { continuation in
            workflow.start(image: image, recognize: { _ in lines }, makeService: { _ in
                TranslationService(providers: [translator])
            }, onChange: {}, onFinish: { result, status, text in
                continuation.resume(returning: (result, status, text))
            })
        }
        let rendered = try XCTUnwrap(result.0)
        XCTAssertTrue(result.1.contains("1 处保留原文"))
        XCTAssertEqual(result.2, "你好\nError line")
        XCTAssertEqual(pixel(on: image, x: 20, y: 34), pixel(on: rendered, x: 20, y: 34))
    }

    @MainActor
    func testCancellationClearsTheOriginalViewAndDropsLateResults() async throws {
        let workflow = InlineTranslation()
        let image = try makeImage()
        let translator = PreviewTranslator(delay: .seconds(1))
        let line = OCRService.Line(text: "Hello", rect: CGRect(x: 10, y: 8, width: 38, height: 12))
        var finished = false
        workflow.start(image: image, recognize: { _ in [line] }, makeService: { _ in
            TranslationService(providers: [translator])
        }, onChange: {}, onFinish: { _, _, _ in finished = true })
        for _ in 0..<100 {
            if !translator.calls.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(translator.calls, ["Hello"])
        workflow.cancel()
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertFalse(finished)
        XCTAssertNil(workflow.status)
        XCTAssertTrue(workflow.regions.isEmpty)
    }

    @MainActor
    func testBatchesKeepOrderAndBoundURLSize() {
        let texts = (1...27).map { "Line \($0)" }
        XCTAssertEqual(InlineTranslation.requestBatches(texts).map(\.count), [12, 12, 3])
        XCTAssertEqual(InlineTranslation.requestBatches(texts).flatMap { $0 }, texts)
        let chinese = String(repeating: "译", count: 300)
        XCTAssertEqual(InlineTranslation.requestBatches([chinese, chinese]), [[chinese], [chinese]])
    }

    @MainActor
    private func drawPreview(_ workflow: InlineTranslation, over image: CGImage) throws -> CGImage {
        let context = try context(width: image.width, height: image.height)
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.draw(image, in: bounds)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        workflow.draw(in: ImageLayout(viewRect: bounds, pixelSize: bounds.size))
        return try XCTUnwrap(context.makeImage())
    }

    private func makeImage() throws -> CGImage {
        let context = try context(width: 80, height: 50)
        context.setFillColor(red: 0.14, green: 0.21, blue: 0.29, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 50))
        return try XCTUnwrap(context.makeImage())
    }

    private func context(width: Int, height: Int) throws -> CGContext {
        try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }

    private func pixel(on image: CGImage, x: Int, y: Int) -> [UInt8] {
        guard let crop = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
              let context = try? context(width: 1, height: 1), let data = context.data else { return [] }
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: 4))
    }
}

@MainActor
private final class PreviewTranslator: TextTranslator {
    let name = "测试译文"
    var calls: [String] = []
    let failing: String?
    let delay: Duration

    init(failing: String? = nil, delay: Duration = .milliseconds(20)) {
        self.failing = failing
        self.delay = delay
    }

    func translate(_ text: String, to target: String) async throws -> String {
        calls.append(text)
        try await Task.sleep(for: delay)
        if text == failing { throw TranslationFailure.server(503) }
        return "你好"
    }
}
