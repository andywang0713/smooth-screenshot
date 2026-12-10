import AppKit
import NaturalLanguage

@MainActor
final class InlineTranslation {
    struct Stroke {
        let bounds: CGRect
        let colors: TranslationColors
    }

    struct Region {
        let paragraph: TranslationParagraph
        let bounds: CGRect
        let strokes: [Stroke]
        var translation: String?
        fileprivate var typeset: TranslationTypeset?
        var failed = false

        mutating func setTranslation(_ text: String) {
            translation = text
            let ink = strokes.first.flatMap { NSColor(cgColor: $0.colors.ink) } ?? .black
            typeset = TranslationTypeset.fit(text,
                in: bounds.insetBy(dx: 2, dy: 1).size,
                lineHeight: paragraph.lineHeight, foreground: ink)
        }
    }

    private(set) var isRunning = false
    private(set) var status: String?
    private(set) var regions: [Region] = []
    private var task: Task<Void, Never>?
    private var onChange: () -> Void = {}

    func start(
        image: CGImage,
        recognize: @escaping @Sendable (CGImage) throws -> [OCRService.Line] = OCRService.translationLines,
        makeService: @escaping @MainActor (String?) -> TranslationService = TranslationService.live,
        translateSection: @escaping (TranslationSection) async throws -> [TranslationSection.Result]? = TranslationSection.translate,
        onChange: @escaping () -> Void,
        onFinish: @escaping (CGImage?, String, String?) -> Void
    ) {
        guard !isRunning else { return }
        self.onChange = onChange
        status = "识别文字… · Esc 取消"
        isRunning = true
        onChange()
        task = Task { [weak self] in
            let paragraphs: [TranslationParagraph]
            let palette: [[TranslationColors]]
            do {
                (paragraphs, palette) = try await Task.detached(priority: .userInitiated) {
                    let paragraphs = TranslationParagraph.assemble(try recognize(image))
                    return (paragraphs, TranslationPalette.sample(paragraphs, image: image))
                }.value
            } catch {
                guard !Task.isCancelled else { return }
                self?.finish(image: nil, message: "文字识别失败，请重试", onFinish: onFinish)
                return
            }
            guard !Task.isCancelled, let self else { return }
            guard !paragraphs.isEmpty else {
                self.finish(image: nil, message: "这里没有识别到可翻译的文字", onFinish: onFinish)
                return
            }
            let translatable = paragraphs.indices.filter { !paragraphs[$0].isLiteral }
            guard !translatable.isEmpty else {
                self.finish(image: nil, message: "这里是链接或参数，已保留原样", onFinish: onFinish)
                return
            }
            self.regions = Self.makeRegions(paragraphs, palette: palette, image: image)
            let texts = paragraphs.map(\.text)
            let languages = Self.languages(for: translatable.map { texts[$0] })
            let context = TranslationDocumentWords.Context(texts: texts)
            for index in translatable {
                if let local = TranslationDocumentWords.localTranslation(texts[index], context: context, target: languages.target) {
                    self.regions[index].setTranslation(local)
                }
            }
            self.reportProgress()
            let unresolved = translatable.filter { self.regions[$0].translation == nil }
            var usedContext = false
            if let section = TranslationSection.make(paragraphs: paragraphs, pending: unresolved,
                                                     target: languages.target, context: context) {
                self.status = "正在结合上下文翻译… · Esc 取消"
                onChange()
                do {
                    if let response = try await translateSection(section), let translated = section.validated(response) {
                        guard !Task.isCancelled else { return }
                        for (id, text) in translated {
                            let translation = TranslationWording.finish(text, source: texts[id], target: languages.target, context: context)
                            self.regions[id].setTranslation(translation)
                        }
                        usedContext = true
                        AppLog.write("翻译使用整节上下文（\(translated.count) 处）")
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    AppLog.write("整节上下文翻译不可用，继续逐段翻译")
                }
                guard !Task.isCancelled else { return }
                self.reportProgress()
            }
            let service = makeService(languages.source)
            let pendingIndices = usedContext ? [] : unresolved
            let groups = Dictionary(grouping: pendingIndices, by: { texts[$0] })
            var seen = Set<String>()
            let batches = pendingIndices.map { texts[$0] }.filter { seen.insert($0).inserted }

            // Repeated text shares a request but keeps its own position on the screenshot.
            var lastError: Error?
            @MainActor func consume(_ text: String, _ result: Result<String, Error>) {
                guard !Task.isCancelled, let positions = groups[text] else { return }
                for index in positions {
                    switch result {
                    case .success(let translation): self.regions[index].setTranslation(translation)
                    case .failure(let error):
                        self.regions[index].failed = true
                        lastError = error
                    }
                }
            }
            var pending = batches[...]
            for batch in Self.requestBatches(batches) {
                guard !Task.isCancelled else { return }
                guard let translations = try? await service.translateTogether(batch, to: languages.target, context: context) else { break }
                guard !Task.isCancelled else { return }
                for (text, translation) in zip(batch, translations) { consume(text, .success(translation)) }
                pending = pending.dropFirst(batch.count)
                self.reportProgress()
            }
            guard !Task.isCancelled else { return }
            // Establish a fallback with one request, then fill the remaining regions concurrently.
            if let first = pending.popFirst() {
                let result = await Self.request(first, target: languages.target, context: context, using: service)
                guard !Task.isCancelled else { return }
                consume(first, result)
                self.reportProgress()
            }
            await withTaskGroup(of: (String, Result<String, Error>).self) { group in
                var remaining = pending.makeIterator()
                func enqueue() {
                    guard !Task.isCancelled, let text = remaining.next() else { return }
                    group.addTask { (text, await Self.request(text, target: languages.target, context: context, using: service)) }
                }
                for _ in 0..<4 { enqueue() }
                for await (text, result) in group {
                    consume(text, result)
                    if !Task.isCancelled { self.reportProgress() }
                    enqueue()
                }
            }
            guard !Task.isCancelled else { return }
            let translatedCount = self.regions.count { $0.translation != nil }
            let missing = translatable.count - translatedCount
            if translatedCount == 0 {
                let limited = lastError?.localizedDescription.contains("429") == true
                let message = limited ? "翻译接口限流（429），请稍后再试" : "翻译未完成，请检查网络后重试"
                self.finish(image: nil, message: message, onFinish: onFinish)
            } else if let result = self.render(over: image) {
                let message = missing == 0 ? (usedContext ? "上下文翻译完成" : "翻译完成")
                    : "已翻译 \(translatedCount) 处，\(missing) 处保留原文"
                self.finish(image: result, message: message, onFinish: onFinish)
            } else {
                self.finish(image: nil, message: "无法绘制译文，请重试", onFinish: onFinish)
            }
        }
    }

    func cancel() {
        guard isRunning else { return }
        task?.cancel()
        reset()
        onChange()
    }

    private func reset() {
        task = nil
        isRunning = false
        regions = []
        status = nil
    }

    private func reportProgress() {
        let active = regions.filter { !$0.paragraph.isLiteral }
        let resolved = active.count { $0.translation != nil || $0.failed }
        status = "翻译 \(resolved)/\(active.count) · Esc 取消"
        onChange()
    }

    private func finish(image: CGImage?, message: String, onFinish: (CGImage?, String, String?) -> Void) {
        let text = image.map { _ in regions.map { $0.translation ?? $0.paragraph.text }.joined(separator: "\n") }
        reset()
        onFinish(image, message, text)
        onChange()
    }

    private static func request(_ text: String, target: String, context: TranslationDocumentWords.Context,
                                using service: TranslationService) async -> Result<String, Error> {
        do { return .success(try await service.translate(text, to: target, context: context)) }
        catch { return .failure(error) }
    }

    static func requestBatches(_ texts: [String]) -> [[String]] {
        var result: [[String]] = []
        var batch: [String] = []
        var bytes = 0
        for text in texts {
            let count = text.utf8.count
            if !batch.isEmpty, batch.count >= 12 || bytes + count > 1100 {
                result.append(batch)
                bytes = 0
                batch = []
            }
            batch.append(text)
            bytes += count
        }
        if !batch.isEmpty { result.append(batch) }
        return result
    }

    static func languages(for paragraphs: [String]) -> (source: String?, target: String) {
        let sample = paragraphs.joined(separator: "\n")
        let recognized = NLLanguageRecognizer.dominantLanguage(for: String(sample.prefix(3000)))
        let chinese = recognized == .simplifiedChinese || recognized == .traditionalChinese
        let hasChinese = sample.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) }
        let source: String? = switch recognized {
        case .simplifiedChinese: "zh-CN"
        case .traditionalChinese: "zh-TW"
        case .none, .undetermined: hasChinese ? "zh-CN" : nil
        default: recognized?.rawValue
        }
        return (source, chinese || (recognized == nil && hasChinese) ? "en" : "zh-CN")
    }

    func draw(in layout: ImageLayout) {
        Self.draw(regions, in: layout, skeletons: true)
    }

    static func drawBadge(_ message: String, in bounds: CGRect) {
        let maxWidth = bounds.width - 12
        guard maxWidth >= 25, bounds.height >= 25 else { return }
        let text = message as NSString
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
            .paragraphStyle: style,
        ]
        let width = min(maxWidth, text.size(withAttributes: attributes).width + 12)
        let frame = CGRect(x: bounds.minX + 6, y: bounds.minY + 5, width: width, height: 20)
        NSColor.black.withAlphaComponent(0.8).setFill()
        NSBezierPath(roundedRect: frame, xRadius: 5, yRadius: 5).fill()
        text.draw(in: frame.insetBy(dx: 6, dy: 3), withAttributes: attributes)
    }

    private func render(over image: CGImage) -> CGImage? {
        let size = CGSize(width: image.width, height: image.height)
        let bounds = CGRect(origin: .zero, size: size)
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ?? CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: bounds)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        Self.draw(regions, in: ImageLayout(viewRect: bounds, pixelSize: size), skeletons: false)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    private static func draw(_ regions: [Region], in layout: ImageLayout, skeletons: Bool) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        for region in regions where region.paragraph.isLiteral {
            let protected = layout.viewBounds(for: region.bounds).intersection(layout.viewRect)
            guard !protected.isEmpty else { continue }
            context.beginPath()
            context.addRect(layout.viewRect)
            context.addRect(protected)
            context.clip(using: .evenOdd)
        }
        for region in regions where !region.failed && !region.paragraph.isLiteral {
            guard region.typeset != nil || skeletons else { continue }
            for stroke in region.strokes {
                let rect = layout.viewBounds(for: stroke.bounds).intersection(layout.viewRect)
                guard rect.width > 3, rect.height > 2 else { continue }
                context.setFillColor(stroke.colors.background)
                context.fill(rect)
                if region.typeset == nil {
                    let ink = NSColor(cgColor: stroke.colors.ink) ?? .black
                    ink.withAlphaComponent(0.18).setFill()
                    let bar = rect.insetBy(dx: min(2, rect.width / 8), dy: rect.height * 0.22)
                    NSBezierPath(roundedRect: bar, xRadius: bar.height / 2, yRadius: bar.height / 2).fill()
                }
            }
            if let typeset = region.typeset {
                let rect = layout.viewBounds(for: region.bounds).intersection(layout.viewRect)
                guard !rect.isEmpty else { continue }
                context.saveGState()
                context.clip(to: rect)
                context.translateBy(x: rect.minX, y: rect.maxY)
                context.scaleBy(x: rect.width / region.bounds.width, y: rect.height / region.bounds.height)
                typeset.draw(width: region.bounds.width, height: region.bounds.height, centered: region.paragraph.lines.count == 1)
                context.restoreGState()
            }
        }
    }

    private static func makeRegions(_ paragraphs: [TranslationParagraph], palette: [[TranslationColors]], image: CGImage) -> [Region] {
        let imageBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        return zip(paragraphs, palette).map { paragraph, palette in
            let strokes = zip(paragraph.lines, palette).map { line, colors in
                let rect = line.contentRect ?? line.rect
                let padX: CGFloat = line.contentRect == nil ? 2 : 1
                return Stroke(bounds: rect.insetBy(dx: -padX, dy: -1).intersection(imageBounds), colors: colors)
            }
            return Region(paragraph: paragraph, bounds: paragraph.bounds.insetBy(dx: -2, dy: -1).intersection(imageBounds),
                          strokes: strokes)
        }
    }
}
