import AppKit
import CoreGraphics
import SmoothScreenshotKit

struct PinAnnotationContent {
    let image: CGImage
    let annotations: [Markup]
}

@MainActor
final class PinBoard {
    static let shared = PinBoard()
    private(set) var pins: [PinWindow] = []
    private var closed: [PinWindow] = []
    private var pasteboardChange = -1
    private var allHidden = false
    private var selection: [PinWindow] = []

    func toggleSelected(_ pin: PinWindow) {
        if let index = selection.firstIndex(where: { $0 === pin }) {
            selection.remove(at: index)
            pin.groupSelected = false
        } else {
            selection.append(pin)
            pin.groupSelected = true
        }
        pin.contentView?.needsDisplay = true
    }

    func companions(of pin: PinWindow) -> [PinWindow] {
        let group = selection.filter { !$0.isClosed && $0 !== pin }
        guard selection.contains(where: { $0 === pin }) else { return [] }
        return group
    }

    func clearSelection() {
        selection.forEach { $0.groupSelected = false; $0.contentView?.needsDisplay = true }
        selection.removeAll()
    }

    func pin(_ image: CGImage, at frame: CGRect?, editable: PinAnnotationContent? = nil) {
        show(PinWindow(image: image, editable: editable), at: frame)
    }

    func pinText(_ text: String) {
        let style = PinTextStyle(text: text)
        guard let image = PinArtwork.textCard(style) else { return }
        show(PinWindow(image: image, textStyle: style), at: nil)
    }

    private func show(_ window: PinWindow, at frame: CGRect?) {
        pins.append(window)
        window.place(at: frame)
        window.orderFrontRegardless()
        window.makeKey()
        window.makeFirstResponder(window.contentView)
    }

    func paste() {
        let pasteboard = NSPasteboard.general
        if pasteboard.changeCount == pasteboardChange {
            if let pin = closed.popLast() {
                pin.reopen()
                pins.append(pin)
                return
            }
            if let pin = pins.last(where: { !$0.isClosed }) {
                pin.orderFrontRegardless()
                pin.makeKey()
                return
            }
        }
        pasteboardChange = pasteboard.changeCount
        switch ClipboardReader.read() {
        case .image(let image):
            pin(image, at: nil)
        case .text(let text):
            pinText(text)
        case .color(let color, let label):
            if let image = PinArtwork.colorCard(color, label: label) { pin(image, at: nil) }
        case .remote(let url):
            Task { @MainActor in
                if let image = await PinArtwork.download(url) {
                    self.pin(image, at: nil)
                } else {
                    AppLog.write("网页图片下载失败")
                }
            }
        case nil:
            break
        }
    }

    func toggleHidden() {
        allHidden.toggle()
        for pin in pins where !pin.isClosed {
            if allHidden { pin.orderOut(nil) } else { pin.orderFrontRegardless() }
        }
    }

    func toggleClickThrough() {
        let mouse = NSEvent.mouseLocation
        if let pin = pins.first(where: { !$0.isClosed && $0.frame.contains(mouse) }) {
            pin.clickThrough.toggle()
        } else {
            restoreMouseInteraction()
        }
    }

    func restoreMouseInteraction() { (pins + closed).forEach { $0.clickThrough = false } }

    func hideForCapture() -> [PinWindow] {
        let visible = pins.filter { !$0.isClosed && $0.isVisible }
        visible.forEach { $0.orderOut(nil) }
        return visible
    }

    func restoreAfterCapture(_ hidden: [PinWindow]) {
        guard !allHidden else { return }
        hidden.forEach { $0.orderFrontRegardless() }
    }

    func noteClosed(_ pin: PinWindow) {
        pins.removeAll { $0 === pin }
        closed.removeAll { $0 === pin }
        closed.append(pin)
        while closed.count > 3 {
            closed.removeFirst().destroy()
        }
    }

    func noteDestroyed(_ pin: PinWindow) {
        pins.removeAll { $0 === pin }
        closed.removeAll { $0 === pin }
    }
}

@MainActor
final class PinWindow: NSPanel {
    private var source: CGImage
    private var displayImage: CGImage
    private var quarters = 0
    private var flipH = false
    private var flipV = false
    private var grayscale = false
    private var invertColors = false
    private var userScale: CGFloat = 1
    // Capture density is fixed for the life of the pin. Moving between 1x and 2x
    // displays must not change its size in points on the next zoom event.
    private var pixelsPerPoint: CGFloat = 1
    private var magnifying = false
    private var logicalFrame: CGRect?
    private var appliedFrame: CGRect?
    private var opacity: CGFloat = 1
    private var thumbnail = false
    private var savedScale: CGFloat = 1
    private var dragStart: CGPoint?
    private var dragFrame: CGRect = .zero
    private var dragScale: CGFloat = 1
    private var resizing = false
    private var didDrag = false
    private var rubber: CGRect?
    private var rightOrigin: CGPoint?
    private var rightDragged = false
    private var cropArmed = false
    private var appliedDrag = CGPoint.zero
    private let inlineTranslation = InlineTranslation()
    private var translationMessage: String?
    private var translationNotice: Task<Void, Never>?
    private(set) var textStyle: PinTextStyle?
    private var textToolbar: PinTextToolbar?
    private var editable: PinAnnotationContent?
    private(set) var isClosed = false
    var groupSelected = false

    var clickThrough = false {
        didSet {
            ignoresMouseEvents = clickThrough
            contentView?.needsDisplay = true
        }
    }

    override var canBecomeKey: Bool { !clickThrough }
    override var canBecomeMain: Bool { false }

    init(image: CGImage, textStyle: PinTextStyle? = nil, editable: PinAnnotationContent? = nil) {
        source = image
        displayImage = image
        self.textStyle = textStyle
        self.editable = editable
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovableByWindowBackground = false
        let view = PinContentView(frame: .zero)
        view.pin = self
        contentView = view
        view.registerForDraggedTypes([.fileURL, .URL, .png, .tiff, .string])
        view.updateTextButton()
    }

    func place(at cocoaFrame: CGRect?) {
        let mouse = NSEvent.mouseLocation
        let screens = NSScreen.screens
        let index = PinGeometry.screenIndex(for: cocoaFrame, pointer: mouse, screens: screens.map(\.frame))
        let target = index.map { screens[$0] }
        pixelsPerPoint = PinGeometry.pixelsPerPoint(
            image: CGSize(width: displayImage.width, height: displayImage.height),
            source: cocoaFrame, fallback: target?.backingScaleFactor ?? 1
        )
        userScale = 1
        // A captured selection already has the size the user chose. Only fit
        // clipboard images that have no source rectangle.
        if cocoaFrame == nil, let visible = target?.visibleFrame {
            let natural = pointSize(scale: 1)
            userScale = min(1, visible.width * 0.9 / natural.width, visible.height * 0.9 / natural.height)
        }
        let size = pointSize()
        let frame: CGRect
        if let cocoaFrame {
            frame = CGRect(x: cocoaFrame.minX, y: cocoaFrame.maxY - size.height, width: size.width, height: size.height)
        } else {
            frame = CGRect(x: mouse.x, y: mouse.y - size.height, width: size.width, height: size.height)
        }
        let bounds = cocoaFrame == nil ? target?.visibleFrame : target?.frame
        applyFrame(bounds.map { PinGeometry.positioned(frame, in: $0, fullyVisible: true) } ?? frame)
        contentView?.needsDisplay = true
        AppLog.write("贴图 原选区=\(cocoaFrame.map(AppLog.box) ?? "剪贴板") 显示=\(AppLog.box(self.frame)) 像素比例=\(pixelsPerPoint)")
    }

    func replaceSource(_ image: CGImage) {
        if textStyle != nil { installTextStyle(nil) }
        editable = nil
        source = image
        rerender(keepCenter: true)
    }

    func replaceDisplayedImage(_ image: CGImage, editable: PinAnnotationContent? = nil) {
        self.editable = editable
        source = image
        quarters = 0
        flipH = false
        flipV = false
        grayscale = false
        invertColors = false
        rerender(keepCenter: true)
    }

    func annotationContent() -> PinAnnotationContent {
        if displayImage === source, let editable { return editable }
        return PinAnnotationContent(image: displayImage, annotations: [])
    }

    func reopen() {
        isClosed = false
        orderFrontRegardless()
        makeKey()
        makeFirstResponder(contentView)
    }

    func destroy() {
        inlineTranslation.cancel()
        textToolbar?.close()
        isClosed = true
        orderOut(nil)
        PinBoard.shared.noteDestroyed(self)
        close()
    }

    func currentImage() -> CGImage { displayImage }

    fileprivate func handle(_ event: NSEvent) {
        let flags = event.modifierFlags
        let chars = event.charactersIgnoringModifiers ?? ""
        if event.keyCode == 53, inlineTranslation.isRunning {
            inlineTranslation.cancel()
            return
        }
        if flags.contains(.command) {
            switch chars {
            case "c": ImageFiles.copy(displayImage)
            case "s": save()
            case "w": closeToStack()
            case "=", "+": changeOpacity(0.08)
            case "-", "_": changeOpacity(-0.08)
            default: break
            }
            return
        }
        switch chars {
        case "1": quarters += 1
        case "2": quarters -= 1
        case "3": flipH.toggle()
        case "4": flipV.toggle()
        case "5": grayscale.toggle()
        case "6": invertColors.toggle()
        case "+", "=": zoom(to: userScale * 1.08); return
        case "-", "_": zoom(to: userScale / 1.08); return
        case "0": resetAppearance(); return
        case " ":
            edit()
            return
        default:
            if event.keyCode == 53 {
                if flags.contains(.shift) { destroy() } else { closeToStack() }
            }
            return
        }
        rerender(keepCenter: true)
    }

    fileprivate func mouseDown(at local: CGPoint, clickCount: Int, flags: NSEvent.ModifierFlags) {
        if flags.contains(.command) {
            PinBoard.shared.toggleSelected(self)
            return
        }
        if !groupSelected { PinBoard.shared.clearSelection() }
        didDrag = false
        appliedDrag = .zero
        if cropArmed {
            rightOrigin = local
            rubber = CGRect(origin: local, size: .zero)
            return
        }
        resizing = local.x > (contentView?.bounds.width ?? 0) - 14 || local.y < 14
        dragStart = NSEvent.mouseLocation
        dragFrame = frame
        dragScale = userScale
        if clickCount == 1 { makeKey(); makeFirstResponder(contentView) }
    }

    fileprivate func mouseDragged() {
        guard let dragStart else { return }
        let mouse = NSEvent.mouseLocation
        let dx = mouse.x - dragStart.x
        let dy = mouse.y - dragStart.y
        if abs(dx) + abs(dy) > 3 { didDrag = true }
        if resizing {
            let base = max(dragFrame.width, 1)
            userScale = PinGeometry.boundedScale(dragScale * max(32, dragFrame.width + dx) / base, natural: pointSize(scale: 1))
            var next = dragFrame
            next.size = pointSize()
            applyFrame(next)
        } else if cropArmed, rightOrigin != nil {
            return
        } else {
            let step = CGPoint(x: dx - appliedDrag.x, y: dy - appliedDrag.y)
            appliedDrag = CGPoint(x: dx, y: dy)
            setFrameOrigin(CGPoint(x: frame.origin.x + step.x, y: frame.origin.y + step.y))
            for other in PinBoard.shared.companions(of: self) {
                other.setFrameOrigin(CGPoint(x: other.frame.origin.x + step.x, y: other.frame.origin.y + step.y))
            }
        }
    }

    fileprivate func updateCropDrag(to local: CGPoint) {
        guard let rightOrigin else { return }
        rubber = CGRect(
            x: min(rightOrigin.x, local.x),
            y: min(rightOrigin.y, local.y),
            width: abs(local.x - rightOrigin.x),
            height: abs(local.y - rightOrigin.y)
        )
        contentView?.needsDisplay = true
    }

    fileprivate func finishCropDrag() {
        let rect = rubber
        let wasThumbnail = thumbnail
        rubber = nil
        rightOrigin = nil
        cropArmed = false
        contentView?.needsDisplay = true
        guard let rect, rect.width > 8, rect.height > 8 else { return }
        cropImage(to: rect, makeThumbnail: !wasThumbnail)
    }

    fileprivate var isCropping: Bool { cropArmed && rightOrigin != nil }

    fileprivate func acceptDrop(_ pasteboard: NSPasteboard) {
        switch ClipboardReader.read(pasteboard) {
        case .image(let image):
            replaceSource(image)
        case .text(let text):
            applyTextStyle(PinTextStyle(text: text))
        case .remote(let url):
            Task { @MainActor in
                if let image = await PinArtwork.download(url) {
                    self.replaceSource(image)
                } else {
                    AppLog.write("拖拽图片失败")
                }
            }
        default:
            break
        }
    }

    fileprivate func beginRightDrag(at local: CGPoint) {
        rightOrigin = local
        rightDragged = false
        rubber = nil
    }

    fileprivate func updateRightDrag(to local: CGPoint) {
        guard let rightOrigin else { return }
        if hypot(local.x - rightOrigin.x, local.y - rightOrigin.y) > 4 { rightDragged = true }
        rubber = CGRect(
            x: min(rightOrigin.x, local.x),
            y: min(rightOrigin.y, local.y),
            width: abs(local.x - rightOrigin.x),
            height: abs(local.y - rightOrigin.y)
        )
        contentView?.needsDisplay = true
    }

    fileprivate func endRightDrag(with event: NSEvent) {
        let dragged = rightDragged
        let rect = rubber
        rubber = nil
        rightOrigin = nil
        rightDragged = false
        contentView?.needsDisplay = true
        if dragged, let rect, rect.width > 8, rect.height > 8 {
            cropImage(to: rect, makeThumbnail: !thumbnail)
        } else {
            showMenu(with: event)
        }
    }

    fileprivate func mouseUp(clickCount: Int, flags: NSEvent.ModifierFlags) {
        guard clickCount == 2, !didDrag else { return }
        if flags.contains(.shift) { toggleThumbnail() } else { closeToStack() }
    }

    fileprivate func resetAppearance() {
        opacity = 1
        alphaValue = 1
        thumbnail = false
        zoom(to: 1)
    }

    fileprivate func showMenu(with event: NSEvent) {
        let menu = NSMenu()
        menu.addItem(item("复制", #selector(copyImage)))
        menu.addItem(item("保存…", #selector(saveFromMenu)))
        menu.addItem(item("提取文字", #selector(ocr)))
        menu.addItem(item("翻译", #selector(translate)))
        if textStyle != nil {
            menu.addItem(item("编辑文字与样式…", #selector(edit)))
            menu.addItem(item("复制纯文本", #selector(copyText)))
        } else {
            menu.addItem(item("标注", #selector(edit)))
            menu.addItem(item("添加文字…", #selector(addText)))
        }
        menu.addItem(.separator())
        menu.addItem(item(clickThrough ? "取消鼠标穿透" : "鼠标穿透", #selector(togglePierce)))
        menu.addItem(item("灰度", #selector(toggleGray)))
        menu.addItem(item("反色", #selector(toggleInvert)))
        menu.addItem(item("裁剪", #selector(armCrop)))
        menu.addItem(item("缩略图", #selector(toggleThumbnailFromMenu)))
        menu.addItem(item("恢复原始大小（100%）", #selector(resetFromMenu)))
        menu.addItem(.separator())
        menu.addItem(item("关闭", #selector(closeFromMenu)))
        menu.addItem(item("销毁", #selector(destroyFromMenu)))
        if let view = contentView {
            NSMenu.popUpContextMenu(menu, with: event, for: view)
        }
    }

    fileprivate func drawImage(in rect: NSRect) {
        if let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.interpolationQuality = .high
            context.draw(displayImage, in: rect)
            context.restoreGState()
        }
        inlineTranslation.draw(in: ImageLayout(viewRect: rect, pixelSize: CGSize(width: displayImage.width, height: displayImage.height)))
        if let status = inlineTranslation.status ?? translationMessage {
            InlineTranslation.drawBadge(status, in: rect)
        }
        if clickThrough {
            NSColor.systemYellow.withAlphaComponent(0.9).setStroke()
            let path = NSBezierPath(rect: rect.insetBy(dx: 1, dy: 1))
            path.lineWidth = 2
            path.stroke()
        }
        if groupSelected {
            NSColor.systemBlue.setStroke()
            let path = NSBezierPath(rect: rect.insetBy(dx: 2, dy: 2))
            path.lineWidth = 3
            path.stroke()
        }
        if let rubber {
            NSColor.systemOrange.withAlphaComponent(0.25).setFill()
            rubber.fill()
            NSColor.systemOrange.setStroke()
            let path = NSBezierPath(rect: rubber)
            path.lineWidth = 2
            path.stroke()
        }
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func copyImage() { ImageFiles.copy(displayImage) }
    @objc private func saveFromMenu() { save() }
    @objc private func ocr() { TextWorkflow.extract(image: displayImage) }
    @objc private func translate() {
        if inlineTranslation.isRunning { inlineTranslation.cancel(); return }
        translationNotice?.cancel()
        translationMessage = nil
        inlineTranslation.start(image: displayImage, onChange: { [weak self] in self?.contentView?.needsDisplay = true }) { [weak self] image, message, translatedText in
            guard let self else { return }
            if var style = self.textStyle, let translatedText {
                style.text = translatedText
                self.applyTextStyle(style)
            } else if let image {
                self.replaceDisplayedImage(image)
            }
            self.translationMessage = message
            self.translationNotice = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                self?.translationMessage = nil
                self?.contentView?.needsDisplay = true
            }
        }
    }
    @objc fileprivate func edit() {
        if let style = textStyle, let view = contentView as? PinContentView {
            inlineTranslation.cancel()
            if let textToolbar, textToolbar.isShown {
                textToolbar.show(relativeTo: view.textButton)
                return
            }
            let toolbar = PinTextToolbar(style: style) { [weak self] in self?.applyTextStyle($0) }
            textToolbar = toolbar
            toolbar.show(relativeTo: view.textButton)
        } else {
            openImageEditor()
        }
    }
    @objc private func addText() { openImageEditor(opensTextTool: true) }

    private func openImageEditor(opensTextTool: Bool = false) {
        let content = annotationContent()
        EditorController.open(image: content.image, pin: self, annotations: content.annotations, opensTextTool: opensTextTool)
    }
    @objc private func copyText() {
        guard let text = textStyle?.text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    @objc private func togglePierce() { clickThrough.toggle() }
    @objc private func toggleGray() { grayscale.toggle(); rerender(keepCenter: true) }
    @objc private func toggleInvert() { invertColors.toggle(); rerender(keepCenter: true) }
    @objc private func resetFromMenu() { resetAppearance() }
    @objc private func armCrop() { cropArmed = true }
    @objc private func toggleThumbnailFromMenu() { toggleThumbnail() }
    @objc private func closeFromMenu() { closeToStack() }
    @objc private func destroyFromMenu() { destroy() }

    private func installTextStyle(_ style: PinTextStyle?) {
        textStyle = style
        if style == nil {
            textToolbar?.dismiss()
            textToolbar = nil
        }
        (contentView as? PinContentView)?.updateTextButton()
    }

    private func applyTextStyle(_ style: PinTextStyle) {
        guard style != textStyle, let image = PinArtwork.textCard(style) else { return }
        let top = frame.maxY
        let left = frame.minX
        installTextStyle(style)
        editable = nil
        source = image
        rerender(keepCenter: false)
        applyFrame(clamped(CGRect(x: left, y: top - frame.height, width: frame.width, height: frame.height)))
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = ImageFiles.timestampName()
        panel.level = .floating
        if panel.runModal() == .OK, let url = panel.url {
            ImageFiles.save(displayImage, to: url)
        }
    }

    private func closeToStack() {
        inlineTranslation.cancel()
        textToolbar?.close()
        textToolbar = nil
        isClosed = true
        orderOut(nil)
        PinBoard.shared.noteClosed(self)
    }

    private func toggleThumbnail() {
        thumbnail.toggle()
        if thumbnail {
            savedScale = userScale
            let longSide = max(pointSize(scale: 1).width, pointSize(scale: 1).height)
            zoom(to: longSide > 1 ? 180 / longSide : 1, exitThumbnail: false)
        } else {
            zoom(to: savedScale)
        }
    }

    private func changeOpacity(_ delta: CGFloat) {
        let targets = [self] + PinBoard.shared.companions(of: self)
        for pin in targets {
            pin.opacity = min(1, max(0.15, pin.opacity + delta))
            pin.alphaValue = pin.opacity
        }
    }

    private func cropImage(to viewRect: CGRect, makeThumbnail: Bool) {
        guard let bounds = contentView?.bounds, bounds.width > 1, bounds.height > 1 else { return }
        let scaleX = CGFloat(displayImage.width) / bounds.width
        let scaleY = CGFloat(displayImage.height) / bounds.height
        let pixels = CGRect(
            x: viewRect.minX * scaleX,
            y: (bounds.height - viewRect.maxY) * scaleY,
            width: viewRect.width * scaleX,
            height: viewRect.height * scaleY
        ).integral.intersection(CGRect(x: 0, y: 0, width: displayImage.width, height: displayImage.height))
        guard pixels.width > 4, pixels.height > 4, let cropped = displayImage.cropping(to: pixels) else { return }
        installTextStyle(nil)
        editable = nil
        source = cropped
        quarters = 0
        flipH = false
        flipV = false
        grayscale = false
        invertColors = false
        displayImage = cropped
        if makeThumbnail {
            thumbnail = true
            let longSide = max(pointSize(scale: 1).width, pointSize(scale: 1).height)
            userScale = longSide > 1 ? 180 / longSide : 1
        }
        rerender(keepCenter: true)
        AppLog.write("贴图裁剪 \(Int(pixels.width))x\(Int(pixels.height)) 缩略图=\(makeThumbnail)")
    }

    private func rerender(keepCenter: Bool) {
        inlineTranslation.cancel()
        displayImage = (quarters % 4 == 0 && !flipH && !flipV && !grayscale && !invertColors) ? source : ImageTransform.render(
            source,
            quarters: quarters,
            flipH: flipH,
            flipV: flipV,
            grayscale: grayscale,
            invert: invertColors
        ) ?? source
        let center = CGPoint(x: frame.midX, y: frame.midY)
        var next = frame
        next.size = pointSize()
        if keepCenter {
            next.origin = CGPoint(x: center.x - next.width / 2, y: center.y - next.height / 2)
        }
        applyFrame(clamped(next))
        alphaValue = opacity
        contentView?.needsDisplay = true
    }

    private func pointSize(scale: CGFloat? = nil) -> NSSize {
        let factor = (scale ?? userScale) / pixelsPerPoint
        return NSSize(width: CGFloat(displayImage.width) * factor, height: CGFloat(displayImage.height) * factor)
    }

    private func clamped(_ rect: CGRect) -> CGRect {
        let screens = NSScreen.screens
        guard let index = PinGeometry.screenIndex(for: rect, pointer: NSEvent.mouseLocation, screens: screens.map(\.frame)) else { return rect }
        return PinGeometry.positioned(rect, in: screens[index].visibleFrame, fullyVisible: false)
    }

    private func zoom(to scale: CGFloat, anchor: CGPoint? = nil, exitThumbnail: Bool = true) {
        guard scale.isFinite else { return }
        let nextScale = PinGeometry.boundedScale(scale, natural: pointSize(scale: 1))
        let current = appliedFrame == frame ? (logicalFrame ?? frame) : frame
        let fixedPoint = anchor ?? CGPoint(x: current.midX, y: current.midY)
        userScale = nextScale
        if exitThumbnail { thumbnail = false }
        // Resizing reuses displayImage. Pixel transforms here made trackpad
        // events copy the entire image on the main thread for every sample.
        applyFrame(clamped(PinGeometry.resized(current, to: pointSize(), anchor: fixedPoint)))
        contentView?.needsDisplay = true
    }

    private func applyFrame(_ next: CGRect) {
        logicalFrame = next
        // AppKit rounds outward. Values such as 440.00000000000006 otherwise
        // gain a point, and repeated zoom-in/out gestures gradually drift.
        let aligned = CGRect(x: next.minX.rounded(), y: next.minY.rounded(),
                             width: max(1, next.width.rounded()), height: max(1, next.height.rounded()))
        setFrame(aligned, display: true)
        appliedFrame = frame
    }
}

private final class PinContentView: NSView {
    weak var pin: PinWindow?
    let textButton = NSButton(title: "Aa", target: nil, action: nil)

    func updateTextButton() {
        if textButton.superview == nil {
            textButton.frame = CGRect(x: max(0, bounds.width - 34), y: max(0, bounds.height - 25), width: 30, height: 22)
            textButton.autoresizingMask = [.minXMargin, .minYMargin]
            textButton.bezelStyle = .rounded
            textButton.setAccessibilityLabel("编辑文字样式")
            textButton.toolTip = "编辑文字、字体、字号和颜色"
            addSubview(textButton)
        }
        textButton.target = pin
        textButton.action = #selector(PinWindow.edit)
        textButton.isHidden = pin?.textStyle == nil
    }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) { MainActor.assumeIsolated { pin?.drawImage(in: bounds) } }
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let clicks = event.clickCount
        let flags = event.modifierFlags
        MainActor.assumeIsolated { pin?.mouseDown(at: point, clickCount: clicks, flags: flags) }
    }
    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        MainActor.assumeIsolated {
            if pin?.isCropping == true { pin?.updateCropDrag(to: point) } else { pin?.mouseDragged() }
        }
    }
    override func mouseUp(with event: NSEvent) {
        let clicks = event.clickCount
        let flags = event.modifierFlags
        MainActor.assumeIsolated {
            if pin?.isCropping == true { pin?.finishCropDrag() }
            else { pin?.mouseUp(clickCount: clicks, flags: flags) }
        }
    }
    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        MainActor.assumeIsolated { pin?.beginRightDrag(at: point) }
    }
    override func rightMouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        MainActor.assumeIsolated { pin?.updateRightDrag(to: point) }
    }
    override func rightMouseUp(with event: NSEvent) {
        MainActor.assumeIsolated { pin?.endRightDrag(with: event) }
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pasteboard = sender.draggingPasteboard
        MainActor.assumeIsolated { pin?.acceptDrop(pasteboard) }
        return true
    }
    override func keyDown(with event: NSEvent) { MainActor.assumeIsolated { pin?.handle(event) } }
    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        let opacity = event.modifierFlags.contains(.command)
        let point = convert(event.locationInWindow, from: nil)
        MainActor.assumeIsolated {
            if !event.momentumPhase.isEmpty { return }
            if opacity { pin?.handleSyntheticOpacity(delta) }
            else { pin?.handleScrollZoom(delta, precise: event.hasPreciseScrollingDeltas, at: point) }
        }
    }

    override func magnify(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let magnification = event.magnification
        MainActor.assumeIsolated { pin?.handleMagnify(magnification, at: point, phase: event.phase) }
    }

    override func endGesture(with event: NSEvent) {
        MainActor.assumeIsolated { pin?.endMagnifying() }
    }
}

extension PinWindow {
    fileprivate func handleSyntheticOpacity(_ delta: CGFloat) {
        opacity = min(1, max(0.15, opacity + delta * 0.004))
        alphaValue = opacity
    }

    func handleScrollZoom(_ delta: CGFloat, precise: Bool, at local: CGPoint) {
        guard !magnifying, delta.isFinite else { return }
        zoom(to: userScale * PinGeometry.scrollFactor(delta: delta, precise: precise),
             anchor: CGPoint(x: frame.minX + local.x, y: frame.minY + local.y))
    }

    func handleMagnify(_ magnification: CGFloat, at local: CGPoint, phase: NSEvent.Phase = []) {
        guard magnification.isFinite else { return }
        magnifying = !phase.isEmpty && !phase.contains(.ended) && !phase.contains(.cancelled)
        zoom(to: userScale * max(0.01, 1 + magnification),
             anchor: CGPoint(x: frame.minX + local.x, y: frame.minY + local.y))
    }

    fileprivate func endMagnifying() { magnifying = false }
}
