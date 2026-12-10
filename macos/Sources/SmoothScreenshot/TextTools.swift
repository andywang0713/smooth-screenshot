import AppKit
import CoreGraphics
import Foundation
import Vision

enum OCRService {
    struct Line: Sendable {
        var text: String
        var rect: CGRect
        var contentRect: CGRect? = nil

        var contentText: String {
            guard contentRect != nil, let start = Self.contentStart(in: text) else { return text }
            return String(text[start...])
        }

        static func contentStart(in text: String) -> String.Index? {
            guard let start = text.firstIndex(where: { !$0.isWhitespace }), "•●▪◦".contains(text[start]) else { return nil }
            return text[text.index(after: start)...].firstIndex(where: { !$0.isWhitespace })
        }
    }

    static func recognize(_ image: CGImage) throws -> String {
        try lines(image).map(\.text).joined(separator: "\n")
    }

    static func lines(_ image: CGImage) throws -> [Line] {
        try lines(image, splitLinkLabels: false)
    }

    static func translationLines(_ image: CGImage) throws -> [Line] {
        try lines(image, splitLinkLabels: true)
    }

    private static func lines(_ image: CGImage, splitLinkLabels: Bool) throws -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: image)
        try handler.perform([request])
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        return (request.results ?? []).flatMap { observation -> [Line] in
            guard let candidate = observation.topCandidates(1).first, !candidate.string.isEmpty else { return [] }
            let text = candidate.string
            func pixels(_ box: CGRect) -> CGRect {
                CGRect(x: box.minX * width, y: (1 - box.maxY) * height, width: box.width * width, height: box.height * height)
            }
            let rect = pixels(observation.boundingBox)
            guard rect.width > 2, rect.height > 2 else { return [] }
            if splitLinkLabels,
               let colon = text.firstIndex(where: { ":：".contains($0) }),
               let link = text[text.index(after: colon)...].firstIndex(where: { !$0.isWhitespace }),
               TranslationLiteral.isStandalone(String(text[link...])),
               let labelBox = try? candidate.boundingBox(for: text.startIndex..<text.index(after: colon)),
               let linkBox = try? candidate.boundingBox(for: link..<text.endIndex) {
                let labelRect = pixels(labelBox.boundingBox)
                let linkRect = pixels(linkBox.boundingBox)
                if labelRect.width > 2, linkRect.width > 2, labelRect.maxX < linkRect.minX {
                    return [
                        Line(text: String(text[...colon]), rect: labelRect),
                        Line(text: String(text[link...]), rect: linkRect),
                    ]
                }
            }
            let contentRect = Line.contentStart(in: text).flatMap { start -> CGRect? in
                guard let content = try? candidate.boundingBox(for: start..<text.endIndex) else { return nil }
                let body = pixels(content.boundingBox)
                return body.minX > rect.minX + 3 && body.width > 2 ? body : nil
            }
            return [Line(text: text, rect: rect, contentRect: contentRect)]
        }
    }
}

enum BarcodeService {
    static func read(_ image: CGImage) throws -> [String] {
        let request = VNDetectBarcodesRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        try handler.perform([request])
        return (request.results ?? []).compactMap(\.payloadStringValue)
    }
}

@MainActor
enum TextWorkflow {
    static func extract(image: CGImage) {
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 360, height: 110),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = "提取文字"
        panel.isReleasedWhenClosed = false
        let label = NSTextField(labelWithString: "正在提取文字…")
        label.alignment = .center
        label.frame = CGRect(x: 20, y: 42, width: 320, height: 24)
        panel.contentView?.addSubview(label)
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        Task { @MainActor in
            let text = await Task.detached(priority: .userInitiated) {
                (try? OCRService.recognize(image)) ?? ""
            }.value
            guard panel.isVisible else { return }
            panel.close()
            ResultPanel.show(title: "提取文字", text: text.isEmpty ? "没有识别到文字" : text)
        }
    }
}

final class ImageBox: @unchecked Sendable {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}

@MainActor
enum ResultPanel {
    static func show(title: String, text: String, secondaryTitle: String? = nil, secondary: String? = nil) {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: secondary == nil ? 320 : 520),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.title = title
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
        panel.isReleasedWhenClosed = false
        let scroll = textView(text)
        let copy = NSButton(title: "复制文字", target: nil, action: nil)
        copy.bezelStyle = .rounded
        let pin = NSButton(title: "贴出文字", target: nil, action: nil)
        pin.bezelStyle = .rounded
        let box = ResultBox(text: text, secondary: secondary)
        copy.target = box
        copy.action = #selector(ResultBox.copyText)
        pin.target = box
        pin.action = #selector(ResultBox.pinText)
        let content = NSView(frame: panel.contentView?.bounds ?? .zero)
        scroll.frame = NSRect(x: 16, y: secondary == nil ? 56 : 250, width: 428, height: secondary == nil ? 240 : 200)
        copy.frame = NSRect(x: 16, y: 16, width: 100, height: 28)
        pin.frame = NSRect(x: 124, y: 16, width: 100, height: 28)
        content.addSubview(scroll)
        content.addSubview(copy)
        content.addSubview(pin)
        if let secondary, let secondaryTitle {
            let label = NSTextField(labelWithString: secondaryTitle)
            label.frame = NSRect(x: 16, y: 220, width: 200, height: 20)
            let extra = textView(secondary)
            extra.frame = NSRect(x: 16, y: 56, width: 428, height: 156)
            content.addSubview(label)
            content.addSubview(extra)
        }
        panel.contentView = content
        box.panel = panel
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        retain(box)
    }

    private static func textView(_ text: String) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let view = NSTextView()
        view.string = text
        view.isEditable = true
        view.font = .systemFont(ofSize: 13)
        view.isRichText = false
        scroll.documentView = view
        return scroll
    }

    private static var boxes: [ResultBox] = []
    private static func retain(_ box: ResultBox) { boxes.append(box) }
}

@MainActor
final class ResultBox: NSObject {
    var text: String
    var secondary: String?
    weak var panel: NSPanel?
    init(text: String, secondary: String?) {
        self.text = text
        self.secondary = secondary
    }

    @objc func copyText() {
        let value = [text, secondary].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    @objc func pinText() {
        PinBoard.shared.pinText(text)
        panel?.close()
    }
}
