import Foundation
import XCTest
@testable import SmoothScreenshot

final class TranslationServiceTests: XCTestCase {
    @MainActor
    func testFallsBackAndSticksToFallbackForTheRestOfTheJob() async throws {
        let primary = FakeTranslator(name: "primary", result: .failure(.rateLimited(429)))
        let fallback = FakeTranslator(name: "fallback", result: .success("ok"))
        let service = TranslationService(providers: [primary, fallback])

        let first = try await service.translate("one", to: "zh-CN")
        XCTAssertEqual(first, "ok")
        XCTAssertEqual(primary.calls, 1)
        XCTAssertEqual(fallback.calls, 1)

        let second = try await service.translate("two", to: "zh-CN")
        XCTAssertEqual(second, "ok")
        XCTAssertEqual(primary.calls, 1, "A failed provider must not be retried for every line")
        XCTAssertEqual(fallback.calls, 2)
    }

    @MainActor
    func testAllFailuresMentionRateLimitAndDirectRule() async {
        let primary = FakeTranslator(name: "primary", result: .failure(.rateLimited(429)))
        let fallback = FakeTranslator(name: "fallback", result: .failure(.quotaExceeded))
        let service = TranslationService(providers: [primary, fallback])
        do {
            _ = try await service.translate("one", to: "zh-CN")
            XCTFail("Expected all providers to fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("429"), error.localizedDescription)
            XCTAssertTrue(error.localizedDescription.contains("直连"), error.localizedDescription)
        }
    }

    @MainActor
    func testEmptyTextIsNotSentToProviders() async throws {
        let primary = FakeTranslator(name: "primary", result: .success("unused"))
        let service = TranslationService(providers: [primary])
        let value = try await service.translate("   \n ", to: "en")
        XCTAssertEqual(value, "")
        XCTAssertEqual(primary.calls, 0)
    }

    @MainActor
    func testGoogleDictParserAcceptsDictionaryLaneResponse() throws {
        let data = Data(#"[["你好世界","en"]]"#.utf8)
        XCTAssertEqual(try GoogleDictTranslator.parse(data), "你好世界")
    }

    @MainActor
    func testGoogleDictionaryBatchRequiresOneNonemptyTranslationPerInput() throws {
        let data = Data(#"[["第一段","en"],["第二段","en"]]"#.utf8)
        XCTAssertEqual(try GoogleDictTranslator.parseBatch(data, expectedCount: 2), ["第一段", "第二段"])
        XCTAssertThrowsError(try GoogleDictTranslator.parseBatch(data, expectedCount: 3))
        XCTAssertThrowsError(try GoogleDictTranslator.parseBatch(Data(#"[["","en"]]"#.utf8), expectedCount: 1))
        XCTAssertEqual(try GoogleDictTranslator.parseBatch(Data(#"["第一段","第二段"]"#.utf8), expectedCount: 2), ["第一段", "第二段"])
    }

    @MainActor
    func testDisambiguatesPassiveOutbidAndPreservesActiveAndNegatedPhrases() async throws {
        let provider = FakeTranslator(name: "test", result: .success("媒体发行商的出价响应影响了胜率。"))
        let service = TranslationService(providers: [provider])
        let source = "Impressions are low. We are not getting outbid on price. Check the publisher's bid responses and win rate."
        let result = try await service.translate(source, to: "zh-CN")
        XCTAssertEqual(provider.inputs, ["Impressions are low. We are not getting beaten by higher bids. Check the publisher's bid responses and win rate."])
        XCTAssertEqual(result, "媒体方的竞价响应影响了中标率。")
        XCTAssertEqual(TranslationWording.prepare("We outbid the other buyer on price.", target: "zh-CN"), "We outbid the other buyer on price.")
        XCTAssertEqual(TranslationWording.prepare("We were outbid on price by Acme.", target: "zh-CN"), "We were outbid on price by Acme.")
        XCTAssertEqual(TranslationWording.finish("这家出版社的发行商", source: "publisher submitted a new novel", target: "zh-CN"), "这家出版社的发行商")
    }

    func testPaperContextFixesPolysemyAndOCRWithoutChangingOrdinaryText() {
        let paper = TranslationDocumentWords.Context(texts: ["Abstract", "1. Introduction", "Computer vision", "View synthesis"])
        let normal = TranslationDocumentWords.Context(texts: ["Paper", "Office inventory"])
        XCTAssertEqual(TranslationDocumentWords.localTranslation("Abstract", context: paper, target: "zh-CN"), "摘要")
        XCTAssertEqual(TranslationDocumentWords.localTranslation("Paper", context: paper, target: "zh-CN"), "论文")
        XCTAssertNil(TranslationDocumentWords.localTranslation("Paper", context: normal, target: "zh-CN"))
        let source = "Computer vision and Al prob-lems in large-scale view synthesis. DemoModel is aframewise autoregressive model."
        XCTAssertEqual(TranslationWording.prepare(source, target: "zh-CN", context: paper),
                       "Computer vision and AI problems in large-scale view synthesis. DemoModel is a frame-by-frame autoregressive model.")
        XCTAssertEqual(TranslationWording.prepare(source, target: "zh-CN", context: normal), source)
        let draft = "重建和发电是单一光谱的两端。逐帧自回归模型，采用视图综合。"
        let english = "Reconstruction and generation are endpoints of one spectrum. A framewise autoregressive model uses view synthesis."
        XCTAssertEqual(TranslationWording.finish(draft, source: english, target: "zh-CN", context: paper),
                       "重建和生成是同一连续谱的两端。逐帧自回归模型，采用视角合成。")
        XCTAssertEqual(TranslationWording.finish("单一光谱", source: "single spectrum", target: "zh-CN", context: normal), "单一光谱")
        XCTAssertEqual(TranslationWording.prepare("We measured a spectrum for each camera pose.", target: "zh-CN", context: paper),
                       "We measured a spectrum for each camera pose.")
    }

    func testLongProviderRequestsPreferCompleteSentences() {
        let first = "Other bidders offered a higher price."
        let source = first + " The next sentence explains how this affected impressions."
        let chunks = TranslationChunks.split(source, maxBytes: 54)
        XCTAssertEqual(chunks.first?.text, first)
        XCTAssertTrue(chunks.allSatisfy { $0.text.utf8.count <= 54 })
        XCTAssertEqual(chunks.map { $0.text + $0.separator }.joined(), source)
    }

    @MainActor
    func testGoogleSingleParserJoinsSentenceParts() throws {
        let data = Data(#"[[["你好","hello",null,null,10],["世界"," world",null,null,3]],null,"en"]"#.utf8)
        XCTAssertEqual(try GoogleSingleTranslator.parse(data), "你好世界")
    }

    @MainActor
    func testMyMemoryParserAndQuota() throws {
        let ok = Data(#"{"responseData":{"translatedText":"你好 世界"},"quotaFinished":false,"responseStatus":200}"#.utf8)
        XCTAssertEqual(try MyMemoryTranslator.parse(ok), "你好 世界")
        let quota = Data(#"{"responseData":{"translatedText":"x"},"quotaFinished":true,"responseStatus":200}"#.utf8)
        XCTAssertThrowsError(try MyMemoryTranslator.parse(quota))
    }

    @MainActor
    func testMyMemoryUnescapesEntities() {
        XCTAssertEqual(MyMemoryTranslator.unescape("&quot;你好&quot;"), "\"你好\"")
        XCTAssertEqual(MyMemoryTranslator.unescape("&#65;&#x42; &lt;例&gt; &amp;quot;"), "AB <例> &quot;")
    }
}

@MainActor
private final class FakeTranslator: TextTranslator {
    let name: String
    let result: Result<String, TranslationFailure>
    private(set) var calls = 0
    private(set) var inputs: [String] = []

    init(name: String, result: Result<String, TranslationFailure>) {
        self.name = name
        self.result = result
    }

    func translate(_ text: String, to target: String) async throws -> String {
        calls += 1
        inputs.append(text)
        return try result.get()
    }
}
