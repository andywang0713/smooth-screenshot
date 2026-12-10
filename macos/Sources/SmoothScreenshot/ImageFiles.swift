import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ImageFiles {
    private static let exportQueue = DispatchQueue(label: "org.smooth-screenshot.macos.image-export", qos: .userInitiated)
    @MainActor private static weak var clipboardProvider: ImagePasteboardProvider?
    @MainActor private static var clipboardChangeCount: Int?

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }

    static func read(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    static func timestampName() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "最丝滑的开源截屏软件-\(formatter.string(from: Date()))"
    }

    static func picturesDirectory() -> URL {
        let base = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Pictures")
        let dir = base.appendingPathComponent("最丝滑的开源截屏软件", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 删掉以前自动留下的截图目录。只有用户主动保存才写文件。
    static func removeSupportDirectory(_ name: String) {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let dir = base.appendingPathComponent("最丝滑的开源截屏软件", isDirectory: true).appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
    }

    static func save(_ image: CGImage, to url: URL? = nil) {
        exportQueue.async {
            do {
                let destination = url ?? availableQuickSaveURL()
                try writePNG(image, to: destination)
                if url == nil {
                    Task { @MainActor in
                        let hud = HUD()
                        hud.show("已保存到图片/最丝滑的开源截屏软件")
                        try? await Task.sleep(for: .seconds(1.3))
                        hud.hide()
                    }
                }
            } catch {
                Task { @MainActor in
                    let alert = NSAlert(error: error)
                    alert.messageText = "截图保存失败"
                    alert.runModal()
                }
            }
        }
    }

    static func finishPendingExports() { exportQueue.sync {} }

    private static func availableQuickSaveURL() -> URL {
        let directory = picturesDirectory()
        let name = timestampName()
        var url = directory.appendingPathComponent(name + ".png")
        var suffix = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("\(name)-\(suffix).png")
            suffix += 1
        }
        return url
    }

    private static func encoded(_ image: CGImage, as type: UTType) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    @MainActor
    static func copy(_ image: CGImage, to pasteboard: NSPasteboard = .general) {
        let provider = ImagePasteboardProvider(image: image)
        let item = NSPasteboardItem()
        guard item.setDataProvider(provider, forTypes: ImagePasteboardProvider.types) else { return }
        let changeCount = pasteboard.clearContents()
        guard pasteboard.writeObjects([item]), pasteboard.name == .general else { return }
        clipboardProvider = provider
        clipboardChangeCount = changeCount
    }

    @MainActor
    static func localClipboardImage(on pasteboard: NSPasteboard) -> CGImage? {
        guard pasteboard.name == .general, pasteboard.changeCount == clipboardChangeCount else { return nil }
        return clipboardProvider?.image
    }

    @MainActor
    static func finishClipboardCopy() {
        guard clipboardChangeCount != nil else { return }
        let pasteboard = NSPasteboard.general
        for type in ImagePasteboardProvider.types {
            guard pasteboard.changeCount == clipboardChangeCount else { return }
            _ = pasteboard.data(forType: type)
        }
    }

    private final class ImagePasteboardProvider: NSObject, NSPasteboardItemDataProvider {
        static let types: [NSPasteboard.PasteboardType] = [.png, .tiff]
        let image: CGImage

        init(image: CGImage) { self.image = image }

        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            if let data = ImageFiles.encoded(image, as: type == .tiff ? .tiff : .png) {
                item.setData(data, forType: type)
            }
        }
    }
}

enum ClipboardReader {
    enum Content {
        case image(CGImage)
        case remote(URL)
        case text(String)
        case color(NSColor, String)
    }

    @MainActor
    static func read(_ pasteboard: NSPasteboard = .general) -> Content? {
        if let image = ImageFiles.localClipboardImage(on: pasteboard) {
            return .image(image)
        }
        if let data = pasteboard.data(forType: .png), let image = NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return .image(image)
        }
        if let images = pasteboard.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
           let image = images.first,
           let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return .image(cg)
        }
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL], let url = urls.first {
            if url.isFileURL, let image = ImageFiles.read(url) { return .image(image) }
            if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                return .remote(url)
            }
        }
        guard let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        if let color = parseColor(text) { return .color(color.0, color.1) }
        return .text(text)
    }

    static func parseColor(_ raw: String) -> (NSColor, String)? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") {
            let hex = String(text.dropFirst())
            guard let value = UInt32(hex, radix: 16) else { return nil }
            switch hex.count {
            case 3:
                let r = CGFloat((value >> 8) & 0xF) / 15
                let g = CGFloat((value >> 4) & 0xF) / 15
                let b = CGFloat(value & 0xF) / 15
                return (NSColor(srgbRed: r, green: g, blue: b, alpha: 1), text.uppercased())
            case 6:
                let r = CGFloat((value >> 16) & 0xFF) / 255
                let g = CGFloat((value >> 8) & 0xFF) / 255
                let b = CGFloat(value & 0xFF) / 255
                return (NSColor(srgbRed: r, green: g, blue: b, alpha: 1), text.uppercased())
            case 8:
                let r = CGFloat((value >> 24) & 0xFF) / 255
                let g = CGFloat((value >> 16) & 0xFF) / 255
                let b = CGFloat((value >> 8) & 0xFF) / 255
                let a = CGFloat(value & 0xFF) / 255
                return (NSColor(srgbRed: r, green: g, blue: b, alpha: a), text.uppercased())
            default:
                return nil
            }
        }
        let numbers = text
            .replacingOccurrences(of: "rgb(", with: "")
            .replacingOccurrences(of: ")", with: "")
            .split(whereSeparator: { !$0.isNumber && $0 != "." })
            .compactMap { Double($0) }
        guard numbers.count >= 3 else { return nil }
        let scale: CGFloat = numbers.prefix(3).contains(where: { $0 > 1 }) ? 255 : 1
        let color = NSColor(
            srgbRed: CGFloat(numbers[0]) / scale,
            green: CGFloat(numbers[1]) / scale,
            blue: CGFloat(numbers[2]) / scale,
            alpha: 1
        )
        return (color, text)
    }
}

enum PinArtwork {
    static func textCard(_ content: PinTextStyle) -> CGImage? {
        let text = content.text.isEmpty ? " " : content.text
        let maxWidth: CGFloat = max(420, content.size * 9)
        let font = content.face.font(size: content.size)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: content.foreground,
            .paragraphStyle: style,
        ]
        let bounds = (text as NSString).boundingRect(
            with: NSSize(width: maxWidth, height: 2400),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attributes
        )
        let pad: CGFloat = 18
        let size = NSSize(width: ceil(max(bounds.width, 52)) + pad * 2, height: ceil(max(bounds.height, 24)) + pad + 27)
        return draw(size: size) { _ in
            content.background.setFill()
            NSBezierPath(roundedRect: NSRect(origin: .zero, size: size), xRadius: 12, yRadius: 12).fill()
            (text as NSString).draw(
                with: NSRect(x: pad, y: pad, width: bounds.width, height: bounds.height),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attributes
            )
        }
    }

    static func colorCard(_ color: NSColor, label: String) -> CGImage? {
        let size = NSSize(width: 220, height: 88)
        let resolved = color.usingColorSpace(.sRGB) ?? color
        let bright = resolved.redComponent * 0.3 + resolved.greenComponent * 0.59 + resolved.blueComponent * 0.11 > 0.62
        return draw(size: size) { _ in
            color.setFill()
            NSBezierPath(roundedRect: NSRect(origin: .zero, size: size), xRadius: 12, yRadius: 12).fill()
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 18, weight: .semibold),
                .foregroundColor: bright ? NSColor.black : NSColor.white,
            ]
            (label as NSString).draw(at: NSPoint(x: 16, y: 34), withAttributes: attributes)
        }
    }

    private static func draw(size: NSSize, body: (NSRect) -> Void) -> CGImage? {
        let image = NSImage(size: size)
        image.lockFocus()
        body(NSRect(origin: .zero, size: size))
        image.unlockFocus()
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    static func download(_ url: URL) async -> CGImage? {
        guard let (data, response) = try? await URLSession.shared.data(from: url) else { return nil }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { return nil }
        return NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}
