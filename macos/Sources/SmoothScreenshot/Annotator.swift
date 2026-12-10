import AppKit
import CoreGraphics
import SmoothScreenshotKit

@MainActor
final class Annotator {
    var baseImage: CGImage
    var image: CGImage
    var annotations: [Markup] = []
    var draft: Markup?
    private(set) var tool: AnnotTool?
    var color: AnnotColor = .red
    var lineWidth: CGFloat = 3
    private(set) var textFontSize: CGFloat = 18
    var dashed = false
    var textBackground = false
    var selectedID: UUID?
    private(set) var editingTextID: UUID?
    var previewAnnotations: [Markup] {
        guard let editingTextID else { return annotations }
        return annotations.filter { $0.id != editingTextID }
    }
    var number = 1
    var onChange: () -> Void = {}
    var onInteractiveChange: ((CGRect) -> Void)?

    private var colors: [AnnotTool: AnnotColor] = [:]
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    private var drag: Drag?
    private var shapeClipboard: Markup?
    private var lastTextScale = Date.distantPast

    init(image: CGImage) {
        baseImage = image
        self.image = image
        for item in AnnotTool.allCases {
            colors[item] = item == .marker ? .yellow : .red
        }
    }

    func setTool(_ tool: AnnotTool?) {
        self.tool = tool
        if let tool, let saved = colors[tool] { color = saved }
        selectedID = nil
        draft = nil
        drag = nil
        onChange()
    }

    func setColor(_ color: AnnotColor) {
        if let index = selectedTextIndex, annotations[index].color != color {
            pushUndo()
            annotations[index].color = color
        }
        self.color = color
        if let tool { colors[tool] = color }
        onChange()
    }

    func adjustWidth(by delta: CGFloat) {
        lineWidth = min(48, max(1, lineWidth + delta))
        onChange()
    }

    func adjustAlpha(by delta: CGFloat) {
        var next = color
        next.a = min(1, max(0.12, next.a + delta))
        setColor(next)
    }

    /// 返回非空表示要在这个像素位置开始输入文字。
    func mouseDown(at point: CGPoint, flags: NSEvent.ModifierFlags, viewScale: CGFloat = 1) -> CGPoint? {
        if let textHit = selectedTextScaleHandle(at: point, viewScale: viewScale) {
            beginScale(textHit, at: point)
            return nil
        }
        if let textHit = textMarkup(at: point, viewScale: viewScale) {
            beginMove(textHit, flags: flags, at: point)
            return nil
        }
        guard let tool else { return nil }
        if tool == .text {
            selectedID = nil
            return point
        }
        if tool == .number {
            pushUndo()
            annotations.append(make(tool: tool, points: [point], text: "\(number)"))
            number += 1
            onChange()
            return nil
        }
        if tool == .eraser {
            drag = .eraser
            draft = make(tool: tool, points: [point])
            onChange()
            return nil
        }
        if !tool.bakesIntoImage, let hit = hitTest(point) {
            beginMove(hit, flags: flags, at: point)
            return nil
        }
        selectedID = nil
        var markup = make(tool: tool, points: tool == .pen || tool == .marker ? [point] : [point, point])
        markup.ellipse = flags.contains(.shift) && (tool == .mosaic || tool == .blur)
        draft = markup
        drag = .create
        onChange()
        return nil
    }

    func mouseDragged(to point: CGPoint) {
        switch drag {
        case .create:
            guard let tool = draft?.tool else { return }
            switch tool {
            case .pen, .marker:
                appendStrokePoint(point)
            default:
                guard draft?.points.last != point, let old = draft?.repaintBounds(), let count = draft?.points.count else { return }
                if count < 2 { draft?.points.append(point) }
                else { draft?.points[count - 1] = point }
                if let new = draft?.repaintBounds() { updatePreview(in: old.union(new)) }
            }
        case .move(let id, let origin, let base):
            let delta = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
            guard let index = annotations.firstIndex(where: { $0.id == id }),
                  let old = annotations[index].repaintBounds() else { return }
            annotations[index].points = base.map { CGPoint(x: $0.x + delta.x, y: $0.y + delta.y) }
            if let new = annotations[index].repaintBounds() { updatePreview(in: old.union(new)) }
        case .scaleText(let id, let originFont, let originWidth, let anchor, let startDistance):
            guard let index = annotations.firstIndex(where: { $0.id == id }),
                  let old = annotations[index].repaintBounds() else { return }
            let distance = max(8, hypot(point.x - anchor.x, point.y - anchor.y))
            annotations[index].fontSize = min(240, max(12, originFont * distance / startDistance))
            annotations[index].textWidth = originWidth.map { $0 * annotations[index].fontSize / originFont }
            if let new = annotations[index].repaintBounds() { updatePreview(in: old.union(new)) }
        case .eraser:
            appendStrokePoint(point)
        case nil:
            break
        }
    }

    private func appendStrokePoint(_ point: CGPoint) {
        guard let last = draft?.points.last, hypot(last.x - point.x, last.y - point.y) >= 1.2,
              let width = draft?.lineWidth else { return }
        draft?.points.append(point)
        let change = CGRect(x: min(last.x, point.x), y: min(last.y, point.y),
                            width: abs(last.x - point.x), height: abs(last.y - point.y))
        updatePreview(in: change.insetBy(dx: -max(6, width * 2), dy: -max(6, width * 2)))
    }

    private func updatePreview(in pixels: CGRect) {
        if let onInteractiveChange { onInteractiveChange(pixels) } else { onChange() }
    }

    func mouseUp(at point: CGPoint) {
        switch drag {
        case .create:
            mouseDragged(to: point)
            guard let draft else { break }
            self.draft = nil
            if draft.tool == .mosaic || draft.tool == .blur {
                applyRegion(draft)
            } else if shouldKeep(draft) {
                pushUndo()
                var committed = draft
                committed.id = UUID()
                annotations.append(committed)
            }
        case .eraser:
            appendStrokePoint(point)
            guard let points = draft?.points else { break }
            draft = nil
            let radius = max(8, lineWidth * 2)
            pushUndo()
            annotations.removeAll { markup in points.contains { markup.hit($0, tolerance: radius) } }
            if let next = ImageEffects.erase(image, points: points, radius: radius) {
                image = next
            }
        case .move, .scaleText, nil:
            break
        }
        drag = nil
        onChange()
    }

    func cancelDraft() {
        draft = nil
        drag = nil
        onChange()
    }

    func addText(_ text: String, at point: CGPoint, width: CGFloat? = nil, fontSize: CGFloat? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pushUndo()
        var markup = make(tool: .text, points: [point], text: trimmed)
        if let fontSize {
            textFontSize = fontSize
            markup.fontSize = fontSize
        }
        markup.textWidth = width.map { max(1, $0) }
        annotations.append(markup)
        selectedID = markup.id
        onChange()
    }

    func beginTextEditing(id: UUID) -> Markup? {
        guard let markup = annotations.first(where: { $0.id == id && $0.tool == .text }) else { return nil }
        draft = nil
        drag = nil
        selectedID = id
        editingTextID = id
        onChange()
        return markup
    }

    func cancelTextEditing(id: UUID) {
        guard editingTextID == id else { return }
        editingTextID = nil
        onChange()
    }

    func updateText(id: UUID, text: String, fontSize: CGFloat? = nil) {
        if editingTextID == id { editingTextID = nil }
        guard let index = annotations.firstIndex(where: { $0.id == id && $0.tool == .text }) else { onChange(); return }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let size = fontSize ?? annotations[index].fontSize
        guard text != annotations[index].text || size != annotations[index].fontSize else { onChange(); return }
        pushUndo()
        if text.isEmpty {
            annotations.remove(at: index)
            if selectedID == id { selectedID = nil }
        } else {
            annotations[index].text = text
            resizeText(at: index, to: size)
            selectedID = id
        }
        onChange()
    }

    func beginHistory() { pushUndo() }

    func installCrop(_ image: CGImage, annotations: [Markup]) {
        editingTextID = nil
        self.image = image
        baseImage = image
        self.annotations = annotations
        draft = nil
        drag = nil
        onChange()
    }

    func textMarkup(at point: CGPoint, viewScale: CGFloat = 1) -> Markup? {
        selectedTextScaleHandle(at: point, viewScale: viewScale)
            ?? annotations.reversed().first { $0.tool == .text && $0.hit(point, tolerance: 12) }
    }

    func selectedTextScaleHandle(at point: CGPoint, viewScale: CGFloat) -> Markup? {
        annotations.first { $0.id == selectedID && $0.scaleHandleContains(point, viewScale: viewScale) }
    }

    private var selectedTextIndex: Int? {
        annotations.firstIndex { $0.id == selectedID && $0.tool == .text }
    }

    var displayedFontSize: CGFloat? {
        if let index = selectedTextIndex { return annotations[index].fontSize }
        return tool == .text ? textFontSize : nil
    }

    var displayedColor: AnnotColor {
        if let index = selectedTextIndex { return annotations[index].color }
        return color
    }

    var displayedTextBackground: Bool {
        if let index = selectedTextIndex { return annotations[index].textBackground }
        return textBackground
    }

    func toggleTextBackground() {
        let newValue = !displayedTextBackground
        if let index = selectedTextIndex {
            pushUndo()
            annotations[index].textBackground = newValue
        }
        textBackground = newValue
        onChange()
    }

    static func boundedFontSize(_ size: CGFloat) -> CGFloat { min(240, max(12, size)) }

    func adjustFontSize(by delta: CGFloat) {
        if let index = selectedTextIndex {
            let size = Self.boundedFontSize(annotations[index].fontSize + delta)
            guard size != annotations[index].fontSize else { return }
            pushUndo()
            resizeText(at: index, to: size)
        } else {
            textFontSize = Self.boundedFontSize(textFontSize + delta)
        }
        onChange()
    }

    private func resizeText(at index: Int, to size: CGFloat) {
        let oldSize = annotations[index].fontSize
        guard oldSize != size else { return }
        annotations[index].textWidth = annotations[index].textWidth.map { $0 * size / oldSize }
        annotations[index].fontSize = size
    }

    /// Combine successive scroll events into a single undo step.
    func scaleSelectedText(by delta: CGFloat) -> Bool {
        guard let index = selectedTextIndex else { return false }
        let step = min(28, max(-28, delta * 0.25))
        let size = Self.boundedFontSize(annotations[index].fontSize + step)
        guard size != annotations[index].fontSize else { return true }
        let now = Date()
        if now.timeIntervalSince(lastTextScale) > 0.45 {
            pushUndo()
        }
        lastTextScale = now
        resizeText(at: index, to: size)
        onChange()
        return true
    }

    func deleteSelected() {
        guard let selectedID else { return }
        pushUndo()
        annotations.removeAll { $0.id == selectedID }
        self.selectedID = nil
        onChange()
    }

    func copyShape() {
        guard let selectedID, let item = annotations.first(where: { $0.id == selectedID }) else { return }
        shapeClipboard = item
    }

    func pasteShape() {
        guard var item = shapeClipboard else { return }
        pushUndo()
        item.id = UUID()
        item.points = item.points.map { CGPoint(x: $0.x + 16, y: $0.y + 16) }
        annotations.append(item)
        selectedID = item.id
        shapeClipboard = item
        onChange()
    }

    func clearAnnotations() {
        guard !annotations.isEmpty else { return }
        pushUndo()
        annotations.removeAll()
        selectedID = nil
        draft = nil
        onChange()
    }

    func undo() {
        guard let snapshot = undoStack.popLast() else { return }
        redoStack.append(currentSnapshot())
        restore(snapshot)
    }

    func redo() {
        guard let snapshot = redoStack.popLast() else { return }
        undoStack.append(currentSnapshot())
        restore(snapshot)
    }

    func replaceImage(_ image: CGImage) {
        pushUndo()
        self.image = image
        baseImage = image
        onChange()
    }

    func flattened() -> CGImage? {
        MarkupRenderer.flatten(base: baseImage, image: image, annotations: annotations)
    }

    private func beginMove(_ hit: Markup, flags: NSEvent.ModifierFlags, at point: CGPoint) {
        pushUndo()
        var item = hit
        if flags.contains(.command) {
            item.id = UUID()
            annotations.append(item)
        }
        selectedID = item.id
        drag = .move(id: item.id, origin: point, base: item.points)
        onChange()
    }

    private func beginScale(_ hit: Markup, at point: CGPoint) {
        pushUndo()
        selectedID = hit.id
        let anchor = hit.points.first ?? point
        let distance = max(24, hypot(point.x - anchor.x, point.y - anchor.y))
        drag = .scaleText(id: hit.id, originFont: hit.fontSize, originWidth: hit.textWidth, anchor: anchor, startDistance: distance)
        onChange()
    }

    private func applyRegion(_ markup: Markup) {
        guard let rect = Markup.box(from: markup.points) else { return }
        pushUndo()
        let next: CGImage?
        if markup.tool == .mosaic {
            next = ImageEffects.mosaic(image, rect: rect, ellipse: markup.ellipse, block: Int(max(8, lineWidth * 4)))
        } else {
            next = ImageEffects.blur(image, rect: rect, ellipse: markup.ellipse, radius: 16)
        }
        if let next { image = next }
        onChange()
    }

    private func shouldKeep(_ markup: Markup) -> Bool {
        switch markup.tool {
        case .pen, .marker:
            return markup.points.count >= 2
        case .rectangle, .roundRect, .ellipse, .line, .arrow, .mosaic, .blur:
            guard markup.points.count >= 2 else { return false }
            let a = markup.points[0]
            let b = markup.points[1]
            return hypot(a.x - b.x, a.y - b.y) >= 2
        default:
            return !markup.points.isEmpty
        }
    }

    private func hitTest(_ point: CGPoint) -> Markup? {
        annotations.reversed().first { $0.tool == tool && $0.hit(point, tolerance: max(8, lineWidth)) }
    }

    private func make(tool: AnnotTool, points: [CGPoint], text: String = "") -> Markup {
        Markup(
            tool: tool,
            points: points,
            color: color,
            lineWidth: lineWidth,
            dashed: dashed,
            ellipse: false,
            text: text,
            fontSize: textFontSize,
            textBackground: textBackground
        )
    }

    private struct Snapshot {
        var image: CGImage
        var base: CGImage
        var annotations: [Markup]
        var number: Int
    }

    private enum Drag {
        case create
        case move(id: UUID, origin: CGPoint, base: [CGPoint])
        case scaleText(id: UUID, originFont: CGFloat, originWidth: CGFloat?, anchor: CGPoint, startDistance: CGFloat)
        case eraser
    }

    private func currentSnapshot() -> Snapshot {
        Snapshot(image: image, base: baseImage, annotations: annotations, number: number)
    }

    private func pushUndo() {
        undoStack.append(currentSnapshot())
        if undoStack.count > 12 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    private func restore(_ snapshot: Snapshot) {
        editingTextID = nil
        image = snapshot.image
        baseImage = snapshot.base
        annotations = snapshot.annotations
        number = snapshot.number
        draft = nil
        selectedID = nil
        onChange()
    }
}
