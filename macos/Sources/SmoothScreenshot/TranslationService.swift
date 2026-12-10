import AppKit
import Foundation

enum TranslationFailure: LocalizedError {
    case rateLimited(Int)
    case server(Int)
    case parse
    case empty
    case network(String)
    case unavailable(String)
    case quotaExceeded
    case allFailed(String)

    var errorDescription: String? {
        switch self {
        case .rateLimited(let code):
            "翻译服务返回 \(code)（出口 IP 被限流）"
        case .server(let code):
            "翻译服务返回 \(code)"
        case .parse:
            "翻译结果无法解析"
        case .empty:
            "翻译结果是空的"
        case .network(let message):
            "翻译网络请求失败：\(message)"
        case .unavailable(let message):
            message
        case .quotaExceeded:
            "免费翻译额度已用完"
        case .allFailed(let message):
            message
        }
    }
}

@MainActor
protocol TextTranslator {
    var name: String { get }
    func translate(_ text: String, to target: String) async throws -> String
}

/// Tries the translation providers in order and sticks to the first one that
/// works. A provider that fails once is skipped for the rest of the job, so a
/// screenshot with 40 OCR lines does not pay the 429 timeout 40 times.
@MainActor
final class TranslationService {
    private let providers: [any TextTranslator]
    private var index = 0
    private var loggedIndex = -1
    private var lastError: Error?
    private var rateLimited = false
    private var dictionaryBatchAvailable = true

    init(providers: [any TextTranslator]) {
        self.providers = providers
    }

    static func live(source: String?) -> TranslationService {
        var providers: [any TextTranslator] = [GoogleDictTranslator(), GoogleSingleTranslator()]
        if let source {
            if ["en", "zh-CN", "zh-TW"].contains(source) {
                providers.append(ConfiguredTranslator(source: source.hasPrefix("zh") ? "zh" : "en"))
            }
            providers.append(MyMemoryTranslator(source: source))
        }
        return TranslationService(providers: providers)
    }

    func translateTogether(_ texts: [String], to target: String, context: TranslationDocumentWords.Context? = nil) async throws -> [String]? {
        guard texts.count > 1, dictionaryBatchAvailable, providers.indices.contains(index),
              let dictionary = providers[index] as? GoogleDictTranslator else { return nil }
        let attempted = index
        logProvider(attempted, target: target)
        do {
            let prepared = texts.map { TranslationWording.prepare($0, target: target, context: context) }
            let translations = try await dictionary.translateBatch(prepared, to: target)
            return zip(texts, translations).map { TranslationWording.finish($1, source: $0, target: target, context: context) }
        } catch {
            try Task.checkCancellation()
            if let failure = error as? TranslationFailure, case .parse = failure {
                // An unexpected batch response can still support ordinary requests.
                dictionaryBatchAvailable = false
            } else {
                recordFailure(error, at: attempted)
            }
            return nil
        }
    }

    func translate(_ text: String, to target: String, context: TranslationDocumentWords.Context? = nil) async throws -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        let prepared = TranslationWording.prepare(text, target: target, context: context)
        while index < providers.count {
            try Task.checkCancellation()
            let attempted = index
            let provider = providers[attempted]
            logProvider(attempted, target: target)
            do {
                let result = try await provider.translate(prepared, to: target).trimmingCharacters(in: .whitespacesAndNewlines)
                try Task.checkCancellation()
                guard !result.isEmpty else { throw TranslationFailure.empty }
                return TranslationWording.finish(result, source: text, target: target, context: context)
            } catch {
                try Task.checkCancellation()
                recordFailure(error, at: attempted)
            }
        }

        let detail = lastError?.localizedDescription ?? "没有可用的翻译服务"
        if rateLimited {
            throw TranslationFailure.allFailed(
                "Google 翻译被当前网络出口限流（429）。可把 translate.googleapis.com 设为直连、切换节点或关闭 VPN。最后错误：\(detail)"
            )
        }
        throw TranslationFailure.allFailed("翻译没有完成：\(detail)")
    }

    private func logProvider(_ attempted: Int, target: String) {
        guard loggedIndex != attempted else { return }
        loggedIndex = attempted
        AppLog.write("翻译使用 \(providers[attempted].name) → \(target)")
    }

    private func recordFailure(_ error: Error, at attempted: Int) {
        if let failure = error as? TranslationFailure, case .rateLimited = failure { rateLimited = true }
        guard index == attempted else { return }
        AppLog.write("翻译服务 \(providers[attempted].name) 失败：\(error.localizedDescription)")
        lastError = error
        index += 1
    }
}

enum TranslationWording {
    // These engines can reverse this passive phrase in Chinese. Keep the
    // auxiliary and negation in place, and make the competing bid explicit.
    private static let passiveOutbid = #"(?i)\b((?:am|is|are|was|were|be|been|being|get|gets|got|getting)(?:\s+(?:not|[a-z]+ly)){0,2}\s+)outbid\s+on\s+price\b(?!\s+by\b)"#

    static func prepare(_ source: String, target: String, context: TranslationDocumentWords.Context? = nil) -> String {
        guard target == "zh-CN" else { return source }
        let text = context?.isComputerVision == true ? TranslationDocumentWords.preparePaperText(source) : source
        return text.replacingOccurrences(of: passiveOutbid, with: "$1beaten by higher bids", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\b(Android\s+and\s+)not\s*iOS\b"#, with: "$1not iOS", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\bsentto\b"#, with: "sent to", options: .regularExpression)
    }

    static func finish(_ translation: String, source: String, target: String, context: TranslationDocumentWords.Context? = nil) -> String {
        guard target == "zh-CN" else { return translation }
        var result = context?.isComputerVision == true ? TranslationDocumentWords.finishPaperText(translation, source: source) : translation
        let source = source.lowercased()
        guard source.contains("impression"), source.contains("bid") || source.contains("auction") else { return result }
        if source.contains("publisher") {
            for literal in ["媒体发行商", "媒体发布商", "发行商", "出版商", "发布商"] {
                result = result.replacingOccurrences(of: literal, with: "媒体方")
            }
        }
        if source.contains("bid response") {
            result = result.replacingOccurrences(of: "出价响应", with: "竞价响应")
        }
        if source.contains("win rate") {
            result = result.replacingOccurrences(of: #"(?:竞价|投标)?胜率"#, with: "中标率", options: .regularExpression)
        }
        return result
    }
}

enum TranslationHTTP {
    static func url(encoding components: URLComponents) -> URL? {
        var encoded = components
        encoded.percentEncodedQuery = encoded.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return encoded.url
    }

    static func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw TranslationFailure.network("没有返回有效响应")
            }
            if http.statusCode == 429 { throw TranslationFailure.rateLimited(429) }
            guard (200..<300).contains(http.statusCode) else {
                throw TranslationFailure.server(http.statusCode)
            }
            return data
        } catch let failure as TranslationFailure {
            throw failure
        } catch {
            try Task.checkCancellation()
            throw TranslationFailure.network(error.localizedDescription)
        }
    }
}

/// The endpoint used by Chrome's dictionary extension. It is the same Google
/// translation backend as the old `/translate_a/single?client=gtx` path, but
/// a different quota lane: the gtx path started returning 429 for VPN exit IPs
/// while this one still works. No key is required.
struct GoogleDictTranslator: TextTranslator {
    var name: String { "Google 词典接口" }

    func translate(_ text: String, to target: String) async throws -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count > 1 {
            var output: [String] = []
            for line in lines {
                let value = String(line)
                output.append(value.isEmpty ? "" : try await translate(value, to: target))
            }
            return output.joined(separator: "\n")
        }

        var output: [(text: String, separator: String)] = []
        for piece in TranslationChunks.split(text, maxBytes: 1200) {
            let data = try await request([piece.text], to: target)
            output.append((try Self.parse(data), piece.separator))
        }
        return output.map { $0.text + $0.separator }.joined()
    }

    func translateBatch(_ texts: [String], to target: String) async throws -> [String] {
        let data = try await request(texts, to: target)
        return try Self.parseBatch(data, expectedCount: texts.count)
    }

    private func request(_ texts: [String], to target: String) async throws -> Data {
        guard var components = URLComponents(string: "https://translate.googleapis.com/translate_a/t") else {
            throw TranslationFailure.parse
        }
        components.queryItems = [
            URLQueryItem(name: "client", value: "dict-chrome-ex"),
            URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: target),
        ] + texts.map { URLQueryItem(name: "q", value: $0) }
        guard let url = TranslationHTTP.url(encoding: components) else { throw TranslationFailure.parse }
        return try await TranslationHTTP.get(url)
    }

    static func parse(_ data: Data) throws -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [Any],
              let translated = root.first as? String ?? (root.first as? [Any])?.first as? String,
              !translated.isEmpty else {
            throw TranslationFailure.parse
        }
        return translated
    }

    static func parseBatch(_ data: Data, expectedCount: Int) throws -> [String] {
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [Any],
              rows.count == expectedCount else { throw TranslationFailure.parse }
        return try rows.map { row in
            guard let translation = row as? String ?? (row as? [Any])?.first as? String,
                  !translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TranslationFailure.parse }
            return translation
        }
    }
}

/// Original gtx endpoint, kept as a fallback for networks where the dictionary
/// lane is unavailable. It is the one that returns 429 on many VPN IPs.
struct GoogleSingleTranslator: TextTranslator {
    var name: String { "Google 翻译接口" }

    func translate(_ text: String, to target: String) async throws -> String {
        var translated: [String] = []
        for piece in TranslationChunks.split(text, maxBytes: 1200) {
            guard var components = URLComponents(string: "https://translate.googleapis.com/translate_a/single") else {
                throw TranslationFailure.parse
            }
            components.queryItems = [
                URLQueryItem(name: "client", value: "gtx"),
                URLQueryItem(name: "sl", value: "auto"),
                URLQueryItem(name: "tl", value: target),
                URLQueryItem(name: "dt", value: "t"),
                URLQueryItem(name: "q", value: piece.text),
            ]
            guard let url = TranslationHTTP.url(encoding: components) else { throw TranslationFailure.parse }
            let data = try await TranslationHTTP.get(url)
            translated.append(try Self.parse(data) + piece.separator)
        }
        let result = translated.joined()
        guard !result.isEmpty else { throw TranslationFailure.empty }
        return result
    }

    static func parse(_ data: Data) throws -> String {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [Any],
              let sentences = root.first as? [Any] else {
            throw TranslationFailure.parse
        }
        let parts = sentences.compactMap { item -> String? in
            (item as? [Any])?.first as? String
        }
        let text = parts.joined()
        guard !text.isEmpty else { throw TranslationFailure.empty }
        return text
    }

}

/// Optional fallback through the configured HTTPS translation service.
struct ConfiguredTranslator: TextTranslator {
    let source: String
    var name: String { "自建备用翻译" }

    func translate(_ text: String, to target: String) async throws -> String {
        let endpointString = UserDefaults.standard.string(forKey: "recordingEndpoint")
            ?? (Bundle.main.object(forInfoDictionaryKey: "SmoothScreenshotRecordingEndpoint") as? String ?? "")
        guard let endpoint = URL(string: endpointString), endpoint.scheme == "https" else {
            throw TranslationFailure.unavailable("备用翻译接口未配置")
        }
        let token = RecordingCredential.load(allowInteraction: false)
        guard !token.isEmpty else {
            throw TranslationFailure.unavailable("备用翻译凭据未配置")
        }
        let api = RecordingAPI(endpoint: endpoint, token: token)
        do {
            return try await api.translate(text, source: source, target: target == "en" ? "en" : "zh", timeout: 7)
        } catch {
            try Task.checkCancellation()
            throw TranslationFailure.network(error.localizedDescription)
        }
    }
}

/// Last-resort no-key endpoint. Anonymous quota is small (about 5000 chars a
/// day), so it is deliberately after the configured Worker.
struct MyMemoryTranslator: TextTranslator {
    let source: String
    var name: String { "MyMemory 备用翻译" }

    func translate(_ text: String, to target: String) async throws -> String {
        var output: [String] = []
        for piece in TranslationChunks.split(text, maxBytes: 450) {
            guard var components = URLComponents(string: "https://api.mymemory.translated.net/get") else {
                throw TranslationFailure.parse
            }
            components.queryItems = [
                URLQueryItem(name: "q", value: piece.text),
                URLQueryItem(name: "langpair", value: "\(source)|\(target)"),
            ]
            guard let url = TranslationHTTP.url(encoding: components) else { throw TranslationFailure.parse }
            let data = try await TranslationHTTP.get(url)
            output.append(try Self.parse(data) + piece.separator)
        }
        guard !output.isEmpty else { throw TranslationFailure.empty }
        return output.joined()
    }

    static func parse(_ data: Data) throws -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TranslationFailure.parse
        }
        if let quota = root["quotaFinished"] as? Bool, quota {
            throw TranslationFailure.quotaExceeded
        }
        if let status = root["responseStatus"] as? Int, status != 200 {
            throw TranslationFailure.server(status)
        }
        guard let responseData = root["responseData"] as? [String: Any],
              let translated = responseData["translatedText"] as? String,
              !translated.isEmpty else {
            throw TranslationFailure.parse
        }
        guard !translated.hasPrefix("MYMEMORY WARNING") else {
            throw TranslationFailure.quotaExceeded
        }
        return unescape(translated)
    }

    static func unescape(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let entities = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " "]
        var output = ""
        var rest = text[...]
        while let start = rest.firstIndex(of: "&") {
            output += rest[..<start]
            let after = rest.index(after: start)
            if let end = rest[after...].prefix(12).firstIndex(of: ";") {
                let name = rest[after..<end]
                let scalar: Unicode.Scalar?
                if name.hasPrefix("#x") || name.hasPrefix("#X") {
                    scalar = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init)
                } else if name.hasPrefix("#") {
                    scalar = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init)
                } else {
                    scalar = nil
                }
                if let decoded = entities[String(name)] ?? scalar.map(String.init) {
                    output += decoded
                    rest = rest[rest.index(after: end)...]
                    continue
                }
            }
            output += "&"
            rest = rest[after...]
        }
        return (output + rest).trimmingCharacters(in: .whitespacesAndNewlines)
    }

}

enum TranslationChunks {
    static func split(_ text: String, maxBytes: Int) -> [(text: String, separator: String)] {
        if text.utf8.count <= maxBytes { return [(text, "")] }
        var chunks: [(String, String)] = []
        var start = text.startIndex
        while start < text.endIndex {
            var cursor = start
            var bytes = 0
            var sentence: String.Index?
            var word: String.Index?
            while cursor < text.endIndex {
                let next = text.index(after: cursor)
                let length = text[cursor..<next].utf8.count
                if bytes + length > maxBytes, cursor > start { break }
                bytes += length
                let character = text[cursor]
                if bytes >= maxBytes / 2 {
                    if "。！？!?".contains(character) ||
                        (character == "." && (next == text.endIndex || text[next].isWhitespace)) {
                        sentence = next
                    }
                    if character.isWhitespace { word = next }
                }
                cursor = next
            }
            let end = cursor == text.endIndex ? cursor : sentence ?? word ?? cursor
            let piece = text[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { chunks.append((piece, end == text.endIndex ? "" : " ")) }
            start = end
        }
        return chunks
    }
}
