import AppKit

/// Shared by selection bounds and image export so wrapped lines have the same extent.
struct AnnotationTextLayout {
    let text: NSAttributedString
    let width: CGFloat
    let size: CGSize
    static let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    init(text: String, fontSize: CGFloat, width: CGFloat? = nil, color: NSColor = .black) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        self.text = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: max(12, fontSize), weight: .semibold),
            .foregroundColor: color, .paragraphStyle: style,
        ])
        self.width = max(1, width ?? 1_000_000)
        let measured = self.text.boundingRect(with: NSSize(width: self.width, height: 1_000_000), options: Self.options)
        size = NSSize(width: ceil(measured.width), height: ceil(measured.height))
    }
}
