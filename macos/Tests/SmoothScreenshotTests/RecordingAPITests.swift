import Foundation
import XCTest
@testable import SmoothScreenshot

final class RecordingAPITests: XCTestCase {
    private func api() -> RecordingAPI {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RecordingURLProtocol.self]
        return RecordingAPI(endpoint: URL(string: "https://recording.example.test")!, token: "test-only-token", session: URLSession(configuration: configuration))
    }

    func testClientSendsAuthAndAudioLanguageAndRequiresCleanupAcknowledgement() async throws {
        RecordingURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/v1/transcribe")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-only-token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Audio-Language"), "en")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "audio/wav")
            XCTAssertTrue(request.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("SmoothScreenshot/") == true)
            return (200, Data(#"{"text":"Hello","language":"en","temporaryAudioDeleted":false}"#.utf8))
        }
        do {
            _ = try await api().transcribe(Data([1, 2, 3]), language: "en")
            XCTFail("Must not report success before cloud audio is cleaned")
        } catch { XCTAssertTrue(error.localizedDescription.contains("清理")) }
    }

    func testClientReturnsReadableServiceFailuresAndSimplifiesChineseTranslation() async throws {
        RecordingURLProtocol.handler = { _ in (503, Data(#"{"error":"临时音频清理失败，请稍后重试"}"#.utf8)) }
        do { _ = try await api().transcribe(Data([1]), language: "auto"); XCTFail("Expected service failure") }
        catch { XCTAssertTrue(error.localizedDescription.contains("清理失败")) }
        RecordingURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/v1/translate")
            return (200, Data(#"{"translatedText":"這是錄音翻譯"}"#.utf8))
        }
        let translated = try await api().translate("A recording", source: "en", target: "zh")
        XCTAssertEqual(translated, "这是录音翻译")
    }
}

private final class RecordingURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let handler = Self.handler else { return }
        let (status, data) = handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
