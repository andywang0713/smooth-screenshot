import AppKit
import SmoothScreenshotKit
import UniformTypeIdentifiers

@MainActor
final class EditorController: NSObject, AnnotateToolbarDelegate, NSWindowDelegate {
    static func open(
        image: CGImage,
        pin: PinWindow? = nil,
        appendRect: CGRect? = nil,
        annotations: [Markup] = [],
        sourceFrame: CGRect? = nil,
        longImage: LongImageInfo? = nil,
        opensTextTool: Bool = false
    ) {
        let editor = EditorController(
            image: image,
            pin: pin,
            appendRect: appendRect,
            annotations: annotations,
            sourceFrame: sourceFrame,
            longImage: longImage
        )
        AppController.shared.hold(editor)
        editor.show()
        if opensTextTool { editor.beginTextInVisibleImage() }
    }

    private let annotator: Annotator
    private let pin: PinWindow?
    private let appendRect: CGRect?
    private let sourceFrame: CGRect?
    private let longImage: LongImageInfo?
    private var gaps: [ScrollGap] = []
    private let toolbar = AnnotateToolbar()
    private let textInserter = TextInserter()
    private let canvas = MarkupHostView()
    private let scroll = NSScrollView()
    fileprivate let inlineTranslation = InlineTranslation()
    private var window: NSWindow?
    private var normalSubtitle = ""
    private var pointScale: CGFloat = 2

    private init(
        image: CGImage,
        pin: PinWindow?,
        appendRect: CGRect?,
        annotations: [Markup],
        sourceFrame: CGRect?,
        longImage: LongImageInfo?
    ) {
        annotator = Annotator(image: image)
        annotator.annotations = annotations
        self.pin = pin
        self.appendRect = appendRect
        self.sourceFrame = sourceFrame ?? pin?.frame
        self.longImage = longImage
        self.gaps = longImage?.gaps ?? []
        super.init()
        toolbar.showsScrollCapture = false
        if pin != nil { toolbar.completionTitle = "应用到贴图" }
        toolbar.delegate = self
        annotator.onChange = { [weak self] in
            self?.inlineTranslation.cancel()
            self?.canvas.needsDisplay = true
        }
        annotator.onInteractiveChange = { [weak self] pixels in
            guard let self else { return }
            let dirty = self.layout().viewBounds(for: pixels).insetBy(dx: -9, dy: -9).intersection(self.canvas.bounds)
            if !dirty.isEmpty { self.canvas.setNeedsDisplay(dirty) }
        }
        textInserter.onCommit = { [weak self] text, pixel, width, size in
            self?.annotator.addText(text, at: pixel, width: width, fontSize: size)
            self?.refreshToolbar()
        }
        textInserter.onReplace = { [weak self] id, text, size in
            self?.annotator.updateText(id: id, text: text, fontSize: size)
            self?.refreshToolbar()
        }
        textInserter.onCancelEdit = { [weak self] id in
            self?.annotator.cancelTextEditing(id: id)
            self?.refreshToolbar()
        }
        canvas.annotator = annotator
        canvas.host = self
    }

    private func show() {
        let screens = NSScreen.screens
        let screen = screens[PinGeometry.screenIndex(for: sourceFrame, pointer: NSEvent.mouseLocation, screens: screens.map(\.frame)) ?? 0]
        pointScale = PinGeometry.pixelsPerPoint(image: CGSize(width: annotator.image.width, height: annotator.image.height),
                                              source: sourceFrame, fallback: screen.backingScaleFactor)
        let point = pointSize(of: annotator.image)
        let visible = screen.visibleFrame
        let windowSize = NSSize(
            width: min(max(point.width, 720), visible.width * 0.9),
            height: min(max(point.height + 90, 520), visible.height * 0.9)
        )
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: windowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        if let longImage {
            window.title = "最丝滑的开源截屏软件标注 · 长图"
            let suffix = longImage.gaps.isEmpty ? "" : " · \(longImage.gaps.count) 处可能缺失"
            window.subtitle = "\(longImage.screens) 屏 · \(annotator.image.width) × \(annotator.image.height) 像素\(suffix)"
        } else {
            window.title = appendRect == nil ? "最丝滑的开源截屏软件标注" : "最丝滑的开源截屏软件标注  ·  可继续拼接"
        }
        window.delegate = self
        normalSubtitle = window.subtitle
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(origin: .zero, size: windowSize))
        let barHeight = toolbar.preferredSize.height
        toolbar.frame = NSRect(x: 0, y: 0, width: windowSize.width, height: barHeight)
        toolbar.autoresizingMask = [.width, .maxYMargin]
        scroll.frame = NSRect(x: 0, y: barHeight, width: windowSize.width, height: windowSize.height - barHeight)
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        canvas.frame = NSRect(origin: .zero, size: point)
        scroll.documentView = canvas
        content.addSubview(scroll)
        content.addSubview(toolbar)
        if appendRect != nil {
            let button = NSButton(title: "拼接下一屏", target: self, action: #selector(appendNext))
            button.bezelStyle = .rounded
            let accessory = NSTitlebarAccessoryViewController()
            accessory.layoutAttribute = .right
            button.frame = NSRect(x: 0, y: 0, width: 120, height: 24)
            accessory.view = button
            window.addTitlebarAccessoryViewController(accessory)
        }
        if longImage?.gaps.isEmpty == false {
            let button = NSButton(title: "⚠︎ \(gaps.count) 处可能缺失", target: self, action: #selector(showGaps))
            button.bezelStyle = .rounded
            button.frame = NSRect(x: 0, y: 0, width: 150, height: 24)
            let accessory = NSTitlebarAccessoryViewController()
            accessory.layoutAttribute = .right
            accessory.view = button
            window.addTitlebarAccessoryViewController(accessory)
        }
        window.contentView = content
        window.setFrameOrigin(CGPoint(x: visible.midX - window.frame.width / 2, y: visible.midY - window.frame.height / 2))
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvas)
        self.window = window
        refreshToolbar()
        NSApp.activate(ignoringOtherApps: true)
        scrollToTop()
        // The clip view can settle its final height one run loop later.
        DispatchQueue.main.async { [weak self] in self?.scrollToTop() }
    }

    func windowWillClose(_ notification: Notification) {
        inlineTranslation.cancel()
        AppController.shared.release(self)
    }

    func toolbarPick(tool: AnnotTool?) {
        textInserter.commit()
        annotator.setTool(tool)
        refreshToolbar()
    }
    func toolbarAdjustSize(by step: CGFloat, text: Bool) {
        if text {
            if !textInserter.adjustFontSize(by: step * 2) { annotator.adjustFontSize(by: step * 2) }
        } else {
            annotator.adjustWidth(by: step)
        }
        refreshToolbar()
    }
    func toolbarPick(color: AnnotColor) {
        annotator.setColor(color)
        textInserter.updateColor(color.ns)
        refreshToolbar()
    }
    func toolbarToggleDash() { annotator.dashed.toggle(); refreshToolbar() }
    func toolbarToggleTextBackground() {
        annotator.toggleTextBackground()
        textInserter.updateBackground(annotator.displayedTextBackground)
        refreshToolbar()
    }
    func toolbarUndo() { textInserter.commit(); annotator.undo(); refreshToolbar() }
    func toolbarRedo() { textInserter.commit(); annotator.redo(); refreshToolbar() }
    func toolbarCopy() { copyImage() }
    func toolbarComplete() {
        guard !inlineTranslation.isRunning else { return }
        if pin != nil {
            pinImage()
        } else {
            copyImage()
            window?.close()
        }
    }
    func toolbarSave() { save() }
    func toolbarPin() { pinImage() }
    func toolbarOCR() {
        if let image = outputImage() { TextWorkflow.extract(image: image) }
    }
    func toolbarTranslate() {
        if inlineTranslation.isRunning { inlineTranslation.cancel(); return }
        textInserter.commit()
        inlineTranslation.start(image: annotator.image, onChange: { [weak self] in
            guard let self else { return }
            self.canvas.needsDisplay = true
            if let status = self.inlineTranslation.status { self.window?.subtitle = status }
            else if self.window?.subtitle.contains("Esc 取消") == true { self.window?.subtitle = self.normalSubtitle }
        }) { [weak self] image, message, _ in
            guard let self else { return }
            if let image { self.annotator.replaceImage(image) }
            self.window?.subtitle = image == nil ? message : [self.normalSubtitle, message].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }
    func toolbarQR() { readCode() }
    func toolbarClose() { window?.close() }

    fileprivate func mouseDown(at viewPoint: CGPoint, flags: NSEvent.ModifierFlags, clicks: Int) {
        if toolbar.isShowingOptions { toolbar.closeOptions(); return }
        textInserter.commit()
        let layout = layout()
        let pixel = layout.pixelPoint(viewPoint)
        if clicks == 2, let markup = annotator.textMarkup(at: pixel, viewScale: layout.scale) {
            editText(markup)
            return
        }
        if clicks == 2, annotator.tool != .text {
            copyImage()
            return
        }
        if annotator.textMarkup(at: pixel, viewScale: layout.scale) != nil {
            _ = annotator.mouseDown(at: pixel, flags: flags, viewScale: layout.scale)
            return
        }
        if let point = annotator.mouseDown(at: pixel, flags: flags, viewScale: layout.scale) {
            showText(at: point)
        }
    }

    private func beginTextInVisibleImage() {
        toolbarPick(tool: .text)
        let visible = canvas.visibleRect.intersection(canvas.bounds)
        guard !visible.isEmpty else { return }
        let location = CGPoint(x: visible.minX + min(20, visible.width / 4),
                               y: visible.maxY - min(20, visible.height / 4))
        showText(at: layout().pixelPoint(location))
    }

    private func showText(at pixel: CGPoint) {
        let layout = layout()
        textInserter.show(in: canvas, viewPoint: layout.viewPoint(pixel), pixel: pixel,
                          color: annotator.color.ns, fontSize: annotator.textFontSize * layout.scale,
                          background: annotator.textBackground, scale: layout.scale, bounds: canvas.visibleRect)
    }

    fileprivate func mouseDragged(to viewPoint: CGPoint) { annotator.mouseDragged(to: layout().pixelPoint(viewPoint)) }
    fileprivate func mouseUp(at viewPoint: CGPoint) {
        annotator.mouseUp(at: layout().pixelPoint(viewPoint))
        refreshToolbar()
    }
    fileprivate func rightClick() {
        if toolbar.isShowingOptions { toolbar.closeOptions(); return }
        annotator.cancelDraft()
    }

    private func editText(_ markup: Markup) {
        guard let original = annotator.beginTextEditing(id: markup.id), let pixel = original.points.first else { return }
        let layout = layout()
        textInserter.show(in: canvas, viewPoint: layout.viewPoint(pixel), pixel: pixel,
                          color: original.color.ns, fontSize: max(12, original.fontSize) * layout.scale,
                          background: original.textBackground, scale: layout.scale, bounds: canvas.visibleRect, editing: original)
        refreshToolbar()
    }

    fileprivate func keyDown(_ event: NSEvent) {
        if event.keyCode == 53, toolbar.isShowingOptions { toolbar.closeOptions(); return }
        if window?.firstResponder is NSTextView { return }
        let flags = event.modifierFlags
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags.contains(.command) {
            switch chars {
            case "z" where flags.contains(.shift): annotator.clearAnnotations()
            case "z": annotator.undo()
            case "y": annotator.redo()
            case "c" where flags.contains(.shift): annotator.copyShape()
            case "v" where flags.contains(.shift): annotator.pasteShape()
            case "c": copyImage()
            case "s" where flags.contains(.shift): quickSave()
            case "s": save()
            case "t": pinImage()
            case "l" where flags.contains(.shift): appendNext()
            default: break
            }
            refreshToolbar()
            return
        }
        switch event.keyCode {
        case 53:
            if inlineTranslation.isRunning { inlineTranslation.cancel() } else { window?.close() }
        case 51: annotator.deleteSelected()
        default:
            if chars == "t" { toolbarPick(tool: annotator.tool == .text ? nil : .text) }
            if chars == "1" { toolbarAdjustSize(by: -1, text: annotator.displayedFontSize != nil) }
            if chars == "2" { toolbarAdjustSize(by: 1, text: annotator.displayedFontSize != nil) }
        }
    }

    fileprivate func scroll(_ delta: CGFloat, flags: NSEvent.ModifierFlags) {
        if flags.contains(.option) { annotator.adjustAlpha(by: delta * 0.003) }
        else if !annotator.scaleSelectedText(by: delta) { annotator.adjustWidth(by: delta * 0.04) }
        refreshToolbar()
    }

    private func scrollToTop() {
        let clipHeight = scroll.contentView.bounds.height
        let origin = EditorScrollMath.topOrigin(documentHeight: canvas.bounds.height, clipHeight: clipHeight)
        scroll.contentView.scroll(to: origin)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    @objc private func showGaps() {
        let alert = NSAlert()
        alert.messageText = "长图有 \(gaps.count) 处可能缺失"
        alert.informativeText = gaps.map { "第 \($0.screen) 屏：\($0.reason)" }.joined(separator: "\n")
            + "\n\n可以重新截取，或用「拼接下一屏」补齐。"
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    @objc private func appendNext() {
        guard let appendRect, let window else { return }
        Task { @MainActor in
            window.orderOut(nil)
            try? await Task.sleep(for: .milliseconds(160))
            do {
                let shots = try await ScreenGrabber.grab(includeCursor: false)
                guard let shot = shots.max(by: { overlap($0, appendRect) < overlap($1, appendRect) }),
                      let crop = ScreenGrabber.crop(shot, selection: appendRect) else {
                    window.makeKeyAndOrderFront(nil)
                    return
                }
                if let stitched = ImageStitcher.append(self.annotator.image, crop), stitched.addedRows > 0 {
                    self.annotator.replaceImage(stitched.image)
                    self.canvas.frame = NSRect(origin: .zero, size: self.pointSize(of: stitched.image))
                    window.title = "已拼接 \(stitched.addedRows) 行"
                } else {
                    window.title = "没有新内容，先滚动页面再拼接"
                }
            } catch {
                window.title = error.localizedDescription
            }
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func overlap(_ shot: ScreenShot, _ rect: CGRect) -> CGFloat {
        let hit = shot.screen.frame.intersection(rect)
        return hit.width * hit.height
    }

    private func outputImage() -> CGImage? {
        guard !inlineTranslation.isRunning else { return nil }
        textInserter.commit()
        return annotator.flattened()
    }

    private func copyImage() {
        guard let image = outputImage() else { return }
        ImageFiles.copy(image)
        HistoryStore.shared.add(image)
    }

    private func pinImage() {
        guard let image = outputImage() else { return }
        HistoryStore.shared.add(image)
        let editable = PinAnnotationContent(image: annotator.image, annotations: annotator.annotations)
        if let pin {
            pin.replaceDisplayedImage(image, editable: editable)
        } else {
            let imageFrame = window.map { $0.convertToScreen(canvas.convert(canvas.bounds, to: nil)) }
            PinBoard.shared.pin(image, at: sourceFrame ?? imageFrame, editable: editable)
        }
        window?.close()
    }

    private func save() {
        guard let image = outputImage() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = ImageFiles.timestampName()
        if panel.runModal() == .OK, let url = panel.url {
            ImageFiles.save(image, to: url)
            HistoryStore.shared.add(image)
        }
    }

    private func quickSave() {
        guard let image = outputImage() else { return }
        ImageFiles.save(image)
        HistoryStore.shared.add(image)
    }

    private func readCode() {
        guard let image = outputImage() else { return }
        let codes = (try? BarcodeService.read(image)) ?? []
        ResultPanel.show(title: "二维码", text: codes.isEmpty ? "没有识别到二维码或条形码" : codes.joined(separator: "\n"))
    }

    private func refreshToolbar() {
        toolbar.refresh(tool: annotator.tool, color: annotator.displayedColor, dashed: annotator.dashed,
                        textBackground: annotator.displayedTextBackground, lineWidth: annotator.lineWidth,
                        fontSize: textInserter.fontSize ?? annotator.displayedFontSize)
        canvas.needsDisplay = true
    }

    private func layout() -> ImageLayout {
        ImageLayout(
            viewRect: canvas.bounds,
            pixelSize: CGSize(width: annotator.image.width, height: annotator.image.height)
        )
    }

    private func pointSize(of image: CGImage) -> NSSize {
        NSSize(width: CGFloat(image.width) / pointScale, height: CGFloat(image.height) / pointScale)
    }
}

final class MarkupHostView: NSView {
    var annotator: Annotator?
    weak var host: EditorController?
    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        MainActor.assumeIsolated {
            NSColor.windowBackgroundColor.setFill()
            dirtyRect.fill()
            guard let annotator else { return }
            NSImage(cgImage: annotator.image, size: bounds.size).draw(in: bounds)
            let layout = ImageLayout(viewRect: bounds, pixelSize: CGSize(width: annotator.image.width, height: annotator.image.height))
            host?.inlineTranslation.draw(in: layout)
            MarkupRenderer.draw(annotator.previewAnnotations, scale: layout.scale, transform: layout.viewPoint, selected: annotator.selectedID)
            if let draft = annotator.draft {
                MarkupRenderer.draw([draft], scale: layout.scale, transform: layout.viewPoint, selected: nil)
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let flags = event.modifierFlags
        let clicks = event.clickCount
        MainActor.assumeIsolated { host?.mouseDown(at: point, flags: flags, clicks: clicks) }
    }
    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        MainActor.assumeIsolated { host?.mouseDragged(to: point) }
    }
    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        MainActor.assumeIsolated { host?.mouseUp(at: point) }
    }
    override func rightMouseDown(with event: NSEvent) { MainActor.assumeIsolated { host?.rightClick() } }
    override func keyDown(with event: NSEvent) { MainActor.assumeIsolated { host?.keyDown(event) } }
    override func scrollWheel(with event: NSEvent) {
        // A long screenshot must be scrollable. Only use the wheel for
        // annotation width/opacity when the canvas fits, or when a modifier is
        // held; consuming every wheel event made long images feel frozen.
        let visible = enclosingScrollView?.documentVisibleRect ?? bounds
        let canScroll = EditorScrollMath.canScroll(visible: visible, content: bounds.size)
        let flags = event.modifierFlags
        if canScroll, !flags.contains(.option), !flags.contains(.command) {
            super.scrollWheel(with: event)
            return
        }
        let delta = event.scrollingDeltaY
        MainActor.assumeIsolated { host?.scroll(delta, flags: flags) }
    }
}


struct LongImageInfo {
    let screens: Int
    let gaps: [ScrollGap]
}

/// The editor canvas is not flipped, so the top of a tall document is at
/// `documentHeight - clipHeight`, not at zero. Keeping the math in one place
/// prevents the scroll view from opening at the bottom of a long screenshot.
enum EditorScrollMath {
    static func topOrigin(documentHeight: CGFloat, clipHeight: CGFloat) -> NSPoint {
        NSPoint(x: 0, y: max(0, documentHeight - clipHeight))
    }

    static func canScroll(visible: CGRect, content: CGSize) -> Bool {
        visible.height + 1 < content.height || visible.width + 1 < content.width
    }
}
