import AppKit

struct TranslationTypeset {
    let fontSize: CGFloat
    let height: CGFloat
    private let attributed: NSAttributedString
    private static let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    static func fit(_ text: String, in size: CGSize, lineHeight: CGFloat, foreground: NSColor) -> TranslationTypeset? {
        guard size.width > 0, size.height > 0 else { return nil }
        let text = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard !text.isEmpty else { return nil }
        func measure(_ fontSize: CGFloat) -> TranslationTypeset {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byWordWrapping
            style.lineSpacing = min(4, fontSize * 0.12)
            let attributed = NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .regular),
                .foregroundColor: foreground,
                .paragraphStyle: style,
            ])
            let height = attributed.boundingRect(with: NSSize(width: size.width, height: 100_000),
                                                  options: options).height
            return TranslationTypeset(fontSize: fontSize, height: ceil(height), attributed: attributed)
        }
        let naturalSize = max(2, lineHeight * 0.9)
        let natural = measure(naturalSize)
        if natural.height <= size.height { return natural }
        var low: CGFloat = 1
        var high = naturalSize
        var best = measure(low)
        for _ in 0..<10 {
            let candidate = measure((low + high) / 2)
            if candidate.height <= size.height {
                best = candidate
                low = candidate.fontSize
            } else {
                high = candidate.fontSize
            }
        }
        return best
    }

    func draw(width: CGFloat, height boxHeight: CGFloat, centered: Bool) {
        let offset = centered ? max(1, (boxHeight - height) / 2) : 1
        attributed.draw(with: CGRect(x: 2, y: -offset - height, width: max(0, width - 4), height: height),
                        options: Self.options)
    }
}
