import Foundation

struct TranslationSection: Encodable, Sendable {
    struct Block: Encodable, Sendable {
        let id: Int
        let column: Int
        let text: String
        let translate: Bool
    }

    struct Result: Decodable, Sendable {
        let id: Int
        let text: String
    }

    let blocks: [Block]
    let targetLanguage: String

    static func make(paragraphs: [TranslationParagraph], pending: [Int],
                     target: String, context: TranslationDocumentWords.Context) -> TranslationSection? {
        let indices = paragraphs.indices.filter { !paragraphs[$0].isLiteral }
        guard (2...64).contains(indices.count), !pending.isEmpty else { return nil }
        let prose = indices.filter { paragraphs[$0].lines.count >= 3 || paragraphs[$0].text.count >= 140 }
        guard prose.count >= 2 || (prose.count == 1 && (context.isPaper || indices.count >= 4)) else { return nil }

        // Infer a gutter only from full body paragraphs, so narrow menus and
        // isolated labels do not create a new reading column.
        let bodies = prose.map { paragraphs[$0].bounds }.sorted { $0.minX < $1.minX }
        let widest = bodies.map(\.width).max() ?? 0
        let broad = bodies.filter { $0.width >= widest * 0.55 }
        var gutter: CGFloat?
        if let left = broad.first,
           let right = broad.first(where: { $0.minX > left.maxX && $0.minY < left.maxY && $0.maxY > left.minY }) {
            gutter = (left.maxX + right.minX) / 2
        }
        let requested = Set(pending)
        let blocks: [Block] = indices.map { index in
            let paragraph = paragraphs[index]
            var column = 1
            if let gutter, paragraph.bounds.maxX > gutter {
                column = paragraph.bounds.minX >= gutter ? 2 : 0
            }
            let text = TranslationWording.prepare(paragraph.text, target: target, context: context)
            return Block(id: index, column: column, text: text, translate: requested.contains(index))
        }
        let ordered = blocks.sorted { lhs, rhs in
            lhs.column == rhs.column ? lhs.id < rhs.id : lhs.column < rhs.column
        }
        guard blocks.reduce(0, { $0 + $1.text.utf8.count }) <= 16_000 else { return nil }
        return TranslationSection(blocks: ordered, targetLanguage: target)
    }

    func validated(_ results: [Result]) -> [Int: String]? {
        var expected = Set(blocks.filter(\.translate).map(\.id))
        guard results.count == expected.count else { return nil }
        var translations: [Int: String] = [:]
        for result in results {
            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard expected.remove(result.id) != nil, !text.isEmpty else { return nil }
            translations[result.id] = text
        }
        return translations
    }

    static func translate(_ section: TranslationSection) async throws -> [Result]? {
        let endpoint = UserDefaults.standard.string(forKey: "recordingEndpoint")
            ?? (Bundle.main.object(forInfoDictionaryKey: "SmoothScreenshotRecordingEndpoint") as? String ?? "")
        guard let url = URL(string: endpoint), url.scheme == "https" else { return nil }
        let token = RecordingCredential.load(allowInteraction: false)
        guard !token.isEmpty else { return nil }
        return try await RecordingAPI(endpoint: url, token: token).translateSection(section)
    }
}
