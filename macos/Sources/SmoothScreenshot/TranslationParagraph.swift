import CoreGraphics
import Foundation

struct TranslationParagraph: Sendable {
    let lines: [OCRService.Line]
    let bounds: CGRect
    let text: String
    let isLiteral: Bool

    var lineHeight: CGFloat {
        let heights = lines.map { $0.rect.height }.sorted()
        return heights[heights.count / 2]
    }

    private init(lines: [OCRService.Line], preservePaperMarks: Bool) {
        self.lines = lines
        self.bounds = lines.reduce(CGRect.null) { $0.union($1.contentRect ?? $1.rect) }
        text = Self.join(lines.map(\.contentText))
        isLiteral = lines.allSatisfy(TranslationLiteral.shouldPreserve) ||
            (preservePaperMarks && lines.count == 1 &&
             text.range(of: #"^\p{L}(?:\s+\d{1,3})?$"#, options: .regularExpression) != nil)
    }

    static func assemble(_ lines: [OCRService.Line]) -> [TranslationParagraph] {
        let ordered = lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { lhs, rhs in
                lhs.rect.minY == rhs.rect.minY ? lhs.rect.minX < rhs.rect.minX : lhs.rect.minY < rhs.rect.minY
            }
        struct Run {
            var indices: [Int]
            var bounds: CGRect
        }

        var runs: [Run] = []
        for (index, line) in ordered.enumerated() {
            var best: (index: Int, score: CGFloat)?
            for i in runs.indices.reversed() {
                let run = runs[i]
                let first = ordered[run.indices[0]]
                let last = ordered[run.indices[run.indices.count - 1]]
                let height = max(last.rect.height, line.rect.height)
                let gap = line.rect.minY - last.rect.maxY
                guard gap >= -height * 0.24, gap <= height * 0.95,
                      abs(line.rect.height - last.rect.height) <= height * 0.38 else { continue }
                let alignment = abs(line.rect.minX - min(first.rect.minX, last.rect.minX))
                let hangingIndent = Self.startsBullet(first.text) &&
                    line.rect.minX >= first.rect.minX && line.text.first?.isLowercase == true
                let firstLineIndent = run.indices.count == 1 &&
                    line.rect.minX < first.rect.minX &&
                    alignment <= height * 1.6 &&
                    abs(line.rect.maxX - first.rect.maxX) <= height * 0.9 &&
                    first.rect.width >= height * 9
                guard alignment <= max(5, height * (hangingIndent ? 1.4 : 0.62)) || firstLineIndent,
                      mayWrap(last, into: line, gap: gap, height: height) else { continue }

                // A merged block must not cover another column, control label or heading.
                let area = run.bounds.union(line.rect)
                let members = Set(run.indices)
                guard !ordered.indices.contains(where: { other in
                    guard other != index, !members.contains(other) else { return false }
                    let overlap = area.intersection(ordered[other].rect)
                    return !overlap.isEmpty && overlap.width > 2 && overlap.height > 2
                }) else { continue }
                let score = abs(gap) + alignment
                if score < (best?.score ?? .infinity) { best = (i, score) }
            }
            if let best {
                runs[best.index].indices.append(index)
                runs[best.index].bounds = runs[best.index].bounds.union(line.rect)
            } else {
                runs.append(Run(indices: [index], bounds: line.rect))
            }
        }
        let paper = TranslationDocumentWords.Context(texts: ordered.map(\.text)).isPaper
        return runs.map { run in
            TranslationParagraph(lines: run.indices.map { ordered[$0] }, preservePaperMarks: paper)
        }
    }

    private static func mayWrap(_ previous: OCRService.Line, into next: OCRService.Line, gap: CGFloat, height: CGFloat) -> Bool {
        let text = previous.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let following = next.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if startsBullet(following) || TranslationLiteral.shouldPreserve(previous) || TranslationLiteral.shouldPreserve(next) {
            return false
        }
        // A right-indented, full-length line after a complete sentence
        // starts a new paragraph in a typeset column.
        if text.last.map({ ".?!。！？".contains($0) }) == true,
           next.rect.minX > previous.rect.minX + height * 0.42,
           next.rect.width > height * 9 { return false }
        if text.last.map({ ".?!。！？".contains($0) }) == true, gap > height * 0.56 { return false }
        let wrapMark = text.last.map { "-\u{00AD},，—".contains($0) } ?? false
        let connector = text.split(whereSeparator: \.isWhitespace).last.map { $0.lowercased() } ?? ""
        let unfinished = ["a", "an", "the", "to", "of", "and", "or", "for", "with", "by", "in", "is", "are"].contains(connector)
        if !wrapMark, !unfinished, following.first?.isUppercase == true,
           text.split(whereSeparator: \.isWhitespace).count <= 7,
           following.split(whereSeparator: \.isWhitespace).count <= 7 {
            // Independently capitalized labels form navigation or table rows.
            // A tightly wrapped last word still belongs to its original label.
            let wrappedTail = following.split(whereSeparator: \.isWhitespace).count == 1 &&
                gap <= height * 0.22 && next.rect.width < previous.rect.width * 0.55
            if !wrappedTail { return false }
        }
        let minimumLength = text.unicodeScalars.contains(where: isCJK) ? 5 : 12
        let likelyProse = text.count >= minimumLength && following.count >= 2
        return wrapMark || (likelyProse && previous.rect.width >= next.rect.width * 0.72)
    }

    static func startsBullet(_ text: String) -> Bool {
        text.range(of: #"^\s*(?:[•●▪◦]|[-–—]\s|\d+[.)、]\s)"#, options: .regularExpression) != nil
    }

    private static func join(_ lines: [String]) -> String {
        var paragraph = ""
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let first = trimmed.unicodeScalars.first else { continue }
            if let last = paragraph.unicodeScalars.last {
                switch last.value {
                case 0x00AD:
                    paragraph.removeLast()
                case 0x2D, 0x2010:
                    break
                default:
                    if !isCJK(last) || !isCJK(first) {
                        if !",.;:?!，。！？；：、)]）】".unicodeScalars.contains(first) {
                            paragraph.append(" ")
                        }
                    }
                }
            }
            // Vision sometimes emits a newline inside a single OCR observation.
            paragraph.append(trimmed.split(whereSeparator: \.isNewline).joined(separator: " "))
        }
        return paragraph.replacingOccurrences(of: "\u{00AD}", with: "")
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3000...0x30FF, 0x3400...0x9FFF, 0xAC00...0xD7AF, 0xFF00...0xFFEF: true
        default: false
        }
    }
}

enum TranslationLiteral {
    static func shouldPreserve(_ line: OCRService.Line) -> Bool {
        (line.text.count > 2 && line.rect.height > line.rect.width * 3) || isStandalone(line.text)
    }

    static func isStandalone(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        // Also accept the URL shapes Vision can produce when it misreads one
        // or more letters or splits a template at a visual line break.
        return text.range(
            of: #"(?i)^(?:(?:[a-z][a-z0-9+.-]{1,10}\s*:\s*/\s*/|www\.)\S|[?&]\s*[a-z][\w -]*=|\{[^{}]*\}\s*(?:[?&./]|$)|[a-z][a-z0-9]*(?:_[a-z0-9]+)+$|(?:[a-z0-9-]+\.)+[a-z]{2,12}(?:$|/\S*)|(?:arxiv|doi)\s*:\s*\S+\s*$|[\d\s/]+$)"#,
            options: .regularExpression
        ) != nil
    }
}
