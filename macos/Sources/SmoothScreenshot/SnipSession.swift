import AppKit
import CoreGraphics
import SmoothScreenshotKit

@MainActor
final class SnipSession: AnnotateToolbarDelegate {
    var onFinished: () -> Void = {}

    private struct Layer {
        var screen: NSScreen
        var fullImage: CGImage?
        var scaleX: CGFloat
        var scaleY: CGFloat
        var window: SnipWindow
        var backdrop: SnipBackdropView
        var canvas: SnipCanvasView
    }

    private enum Phase { case selecting, annotating }
    private enum SnapMode { case window, element }

    private var layers: [Layer] = []
    private var phase: Phase = .selecting
    private var snapMode: SnapMode = .window
    private(set) var selection: CGRect?
    private var dragStart: CGPoint?
    private var dragScreen: NSScreen?
    private var mouse = NSEvent.mouseLocation
    private var optionDown = false
    private var hoverRect: CGRect?
    private var hoverLabel: String?
    private var windows: [ListedWindow] = []
    private var currentElement: AXUIElement?
    private var annotator: Annotator?
    private var capturedCrop: CGImage?
    private let inlineTranslation = InlineTranslation()
    private var replay: CGImage?
    private var toolbarHidden = false
    private var toolbarAtTop = false
    private var toast: String?
    private var toastToken = 0
    private var lastDrawnCanvases: [SnipCanvasView] = []
    private var hoverTask: Task<Void, Never>?
    private var hoverWindow: ListedWindow?
    private weak var lastPointerScreen: NSScreen?
    private var sizeBadge: (canvas: SnipCanvasView, rect: CGRect)?
    private var pointerTimer: Timer?
    private var regionDrag: RegionDrag?
    private var lastSelectionScale = Date.distantPast
    private let toolbar = AnnotateToolbar()
    private let textInserter = TextInserter()
    private var sizeBox: SizeBox?
    private let primaryHeight: CGFloat

    init(shots: [ScreenShot]) {
        primaryHeight = (NSScreen.screens.first { $0.frame.origin == .zero } ?? shots.first?.screen)?.frame.height ?? 0
        windows = WindowProbe.windows(primaryHeight: primaryHeight)
        HistoryStore.shared.resetCursor()
        toolbar.delegate = self
        for shot in shots {
            let window = SnipWindow(
                contentRect: shot.screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false,
                screen: shot.screen
            )
            window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.isOpaque = true
            window.backgroundColor = .black
            window.hasShadow = false
            window.hidesOnDeactivate = false
            window.acceptsMouseMovedEvents = true
            window.ignoresMouseEvents = false
            window.isReleasedWhenClosed = false
            window.setFrame(shot.screen.frame, display: true)
            let bounds = NSRect(origin: .zero, size: shot.screen.frame.size)
            let canvas = SnipCanvasView(frame: bounds)
            canvas.autoresizingMask = [.width, .height]
            canvas.wantsLayer = true
            let content = NSView(frame: bounds)
            content.autoresizingMask = [.width, .height]
            let backdrop = SnipBackdropView(frame: bounds, image: shot.image, scale: shot.screen.backingScaleFactor)
            backdrop.autoresizingMask = [.width, .height]
            content.addSubview(backdrop)
            content.addSubview(canvas)
            window.contentView = content
            canvas.session = self
            let scaleX = CGFloat(shot.image.width) / max(shot.screen.frame.width, 1)
            let scaleY = CGFloat(shot.image.height) / max(shot.screen.frame.height, 1)
            layers.append(Layer(
                screen: shot.screen,
                fullImage: shot.image,
                scaleX: scaleX,
                scaleY: scaleY,
                window: window,
                backdrop: backdrop,
                canvas: canvas
            ))
        }
        textInserter.onCommit = { [weak self] text, pixel, width, size in
            self?.annotator?.addText(text, at: pixel, width: width, fontSize: size)
            self?.refreshToolbar()
        }
        textInserter.onReplace = { [weak self] id, text, size in
            self?.annotator?.updateText(id: id, text: text, fontSize: size)
            self?.refreshToolbar()
        }
        textInserter.onCancelEdit = { [weak self] id in
            self?.annotator?.cancelTextEditing(id: id)
            self?.refreshToolbar()
        }
    }

    func begin(preset: CGRect?, immediate: Bool) {
        NSApp.activate(ignoringOtherApps: true)
        for layer in layers {
            layer.window.orderFrontRegardless()
        }
        let host = layers.first { $0.screen.frame.contains(mouse) } ?? layers.first
        host?.window.makeKeyAndOrderFront(nil)
        host?.window.makeFirstResponder(host?.canvas)
        lastPointerScreen = host?.screen
        if let preset, immediate {
            selection = preset
            dragScreen = screen(containing: CGPoint(x: preset.midX, y: preset.midY))
            enterAnnotate()
        } else {
            updateHover(at: mouse)
        }
        redraw()
        let summary = layers.map { layer in
            let aligned = layer.window.frame.equalTo(layer.screen.frame) ? "对齐" : "窗口\(AppLog.box(layer.window.frame))"
            return "\(AppLog.box(layer.screen.frame)) \(aligned)"
        }.joined(separator: " | ")
        AppLog.write("遮罩已打开 \(layers.count) 块 \(summary)")
        if layers.count > 1 {
            pointerTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.followPointer() }
            }
        }
    }

    private func followPointer() {
        guard sizeBox == nil, !toolbar.isShowingOptions, !toolbar.isEditingSize, !textInserter.isEditing else { return }
        let location = NSEvent.mouseLocation
        guard let layer = layers.first(where: { $0.screen.frame.contains(location) }) else { return }
        guard lastPointerScreen !== layer.screen else { return }
        lastPointerScreen = layer.screen
        AppLog.write("光标所在 \(AppLog.box(layer.screen.frame)) 可见=\(layer.window.isVisible)")
        layer.window.setFrame(layer.screen.frame, display: true)
        layer.window.orderFrontRegardless()
        layer.window.makeKey()
        layer.window.makeFirstResponder(layer.canvas)
    }

    func draw(in canvas: SnipCanvasView, dirtyRect: NSRect) {
        guard let layer = layers.first(where: { $0.canvas === canvas }) else { return }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let bounds = canvas.bounds
        if sizeBadge?.canvas === canvas { sizeBadge = nil }
        let hole = phase == .selecting ? (selection ?? hoverRect) : selection

        if let replay, phase == .selecting {
            let size = NSSize(width: CGFloat(replay.width) / layer.screen.backingScaleFactor, height: CGFloat(replay.height) / layer.screen.backingScaleFactor)
            let rect = NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            ScreenPreview.draw(replay, in: rect, context: context)
        }

        if phase == .annotating, let annotator, let selection, let local = viewRect(selection, in: layer),
           dirtyRect.intersects(local) {
            context.saveGState()
            context.clip(to: local)
            // The unedited capture is already underneath at its screen position.
            // Redrawing a rounded crop into a fractional frame can stretch text as it moves.
            if annotator.image !== capturedCrop {
                ScreenPreview.draw(annotator.image, in: local, context: context)
            }
            let layout = ImageLayout(
                viewRect: local,
                pixelSize: CGSize(width: annotator.image.width, height: annotator.image.height)
            )
            inlineTranslation.draw(in: layout)
            MarkupRenderer.draw(annotator.previewAnnotations, scale: layout.scale, transform: layout.viewPoint, selected: annotator.selectedID)
            if let draft = annotator.draft {
                MarkupRenderer.draw([draft], scale: layout.scale, transform: layout.viewPoint, selected: nil)
            }
            context.restoreGState()
        }

        if let selection, let local = viewRect(selection, in: layer) {
            NSColor.white.setStroke()
            let border = NSBezierPath(rect: local.insetBy(dx: 0.5, dy: 0.5))
            border.lineWidth = 1.5
            border.stroke()
            if phase == .annotating, annotator?.tool == nil { drawHandles(around: local) }
            if annotator?.tool == nil, let label = sizeLabel(for: selection, on: layer),
               layer.screen.frame.contains(CGPoint(x: selection.midX, y: selection.midY)) {
                sizeBadge = (canvas, drawBadge(label, at: NSPoint(x: local.minX, y: min(bounds.height - 28, local.maxY + 8)), in: bounds))
            }
        } else if phase == .selecting, selection == nil, let hole, let local = viewRect(hole, in: layer) {
            NSColor.systemBlue.setStroke()
            let border = NSBezierPath(rect: local.insetBy(dx: 0.5, dy: 0.5))
            border.lineWidth = 2
            border.stroke()
            if let hoverLabel {
                drawBadge(hoverLabel, at: NSPoint(x: local.minX, y: min(bounds.height - 28, local.maxY + 8)), in: bounds)
            }
        }

        if phase == .selecting, dragStart == nil, replay == nil {
            drawBadge("拖拽选区。滚轮选父/子元素。点尺寸数字可改大小。双击复制", at: NSPoint(x: 24, y: bounds.height - 42), in: bounds)
        }
        if let status = inlineTranslation.status, layer.canvas === activeLayer?.canvas {
            drawBadge(status, at: NSPoint(x: 24, y: bounds.height - 42), in: bounds)
        } else if let toast {
            drawBadge(toast, at: NSPoint(x: 24, y: bounds.height - 78), in: bounds)
        }
        if shouldShowMagnifier, layer.screen.frame.contains(mouse),
           let localMouse = viewPoint(mouse, in: layer) {
            let frame = magnifierFrame(near: localMouse, in: bounds)
            if dirtyRect.intersects(frame), let magnifier = magnifierImage() {
                drawMagnifier(magnifier, in: frame)
            }
        }
    }

    func mouseMoved(_ cocoa: CGPoint, flags: NSEvent.ModifierFlags) {
        let previousMouse = mouse
        let hadMagnifier = shouldShowMagnifier
        let previousHover = hoverRect
        let previousHoverLabel = hoverLabel
        mouse = cocoa
        optionDown = flags.contains(.option)
        guard sizeBox == nil, !toolbar.isShowingOptions, !toolbar.isEditingSize, !textInserter.isEditing else { return }
        if let layer = layers.first(where: { $0.screen.frame.contains(cocoa) }) {
            if lastPointerScreen !== layer.screen {
                lastPointerScreen = layer.screen
                AppLog.write("光标进入屏幕 \(AppLog.box(layer.screen.frame)) key=\(layer.window.isKeyWindow)")
            }
            if !layer.window.isKeyWindow {
                layer.window.makeKey()
                layer.window.makeFirstResponder(layer.canvas)
            }
        }
        if phase == .selecting, dragStart == nil, replay == nil { updateHover(at: cocoa) }
        if phase == .annotating, regionDrag == nil { updateRegionCursor(at: cocoa) }
        if previousHover != hoverRect || previousHoverLabel != hoverLabel {
            redraw()
        } else {
            if hadMagnifier { invalidateMagnifier(at: previousMouse) }
            if shouldShowMagnifier { invalidateMagnifier(at: mouse) }
        }
    }

    func mouseDown(_ cocoa: CGPoint, flags: NSEvent.ModifierFlags, clicks: Int) {
        if let sizeBox { sizeBox.focus(); return }
        if toolbar.isShowingOptions { toolbar.closeOptions(); return }
        textInserter.commit()
        mouse = cocoa
        if hitSizeBadge(cocoa) {
            promptSize()
            return
        }
        if replay != nil { replay = nil }
        if phase == .annotating {
            if clicks == 2, let pixel = pixel(from: cocoa, clamp: false),
               let markup = annotator?.textMarkup(at: pixel, viewScale: 1 / (activeLayer?.scaleX ?? 1)) {
                editText(markup)
                return
            }
            if clicks == 2, annotator?.tool != .text {
                AppLog.write("双击复制 选区 \(selection.map(AppLog.box) ?? "无")")
                finish(.copy)
                return
            }
            if let kind = regionGesture(at: cocoa) {
                beginRegionDrag(kind, at: cocoa)
                return
            }
            guard let pixel = pixel(from: cocoa, clamp: false) else { return }
            let viewScale = 1 / (activeLayer?.scaleX ?? 1)
            if annotator?.textMarkup(at: pixel, viewScale: viewScale) != nil {
                _ = annotator?.mouseDown(at: pixel, flags: flags, viewScale: viewScale)
                return
            }
            if let point = annotator?.mouseDown(at: pixel, flags: flags, viewScale: viewScale) {
                showText(at: point)
            }
            return
        }
        updateHover(at: cocoa)
        if clicks == 2, selection != nil {
            finish(.copy)
            return
        }
        dragStart = cocoa
        dragScreen = screen(containing: cocoa)
        selection = CGRect(origin: cocoa, size: .zero)
        redraw()
    }

    func mouseDragged(_ cocoa: CGPoint, flags: NSEvent.ModifierFlags) {
        let previousMouse = mouse
        mouse = cocoa
        if let regionDrag {
            updateRegionDrag(regionDrag, to: cocoa)
            return
        }
        if phase == .annotating {
            if let pixel = pixel(from: cocoa, clamp: true) { annotator?.mouseDragged(to: pixel) }
            if shouldShowMagnifier {
                invalidateMagnifier(at: previousMouse)
                invalidateMagnifier(at: mouse)
            }
            return
        }
        guard let start = dragStart else { return }
        var end = cocoa
        if flags.contains(.shift) {
            let dx = end.x - start.x
            let dy = end.y - start.y
            let side = max(abs(dx), abs(dy))
            end.x = start.x + (dx < 0 ? -side : side)
            end.y = start.y + (dy < 0 ? -side : side)
        }
        var rect = normalized(start, end)
        if let dragScreen { rect = rect.intersection(dragScreen.frame) }
        selection = rect
        redraw()
    }

    func mouseUp(_ cocoa: CGPoint, flags: NSEvent.ModifierFlags) {
        if regionDrag != nil {
            regionDrag = nil
            positionToolbar()
            updateRegionCursor(at: cocoa)
            redraw()
            return
        }
        if phase == .annotating {
            if let pixel = pixel(from: cocoa, clamp: true) { annotator?.mouseUp(at: pixel) }
            refreshToolbar()
            return
        }
        guard let start = dragStart else { return }
        dragStart = nil
        let rect = (selection ?? normalized(start, cocoa)).intersection(dragScreen?.frame ?? .infinite)
        if rect.width < 4 || rect.height < 4 {
            if let hoverRect, hoverRect.width > 8, hoverRect.height > 8 {
                selection = dragScreen.map { hoverRect.intersection($0.frame) } ?? hoverRect
                enterAnnotate()
            } else {
                selection = nil
            }
        } else {
            selection = rect
            enterAnnotate()
        }
        redraw()
    }

    func rightClick() {
        if toolbar.isShowingOptions { toolbar.closeOptions(); return }
        if inlineTranslation.isRunning { inlineTranslation.cancel(); return }
        if phase == .annotating {
            if annotator?.draft != nil {
                annotator?.cancelDraft()
                return
            }
            textInserter.cancel()
            annotator = nil
            phase = .selecting
            toolbar.removeFromSuperview()
            redraw()
            return
        }
        cancel()
    }

    func scroll(_ delta: CGFloat, flags: NSEvent.ModifierFlags) {
        if phase == .annotating {
            if flags.contains(.option) { annotator?.adjustAlpha(by: delta * 0.003); refreshToolbar(); return }
            if regionGesture(at: mouse, allowInteriorMove: false) != nil {
                scaleSelection(by: delta)
                return
            }
            if annotator?.scaleSelectedText(by: delta) != true { annotator?.adjustWidth(by: delta * 0.04) }
            refreshToolbar()
            return
        }
        guard dragStart == nil else { return }
        guard Permissions.accessibilityTrusted(prompt: true) else {
            flash("滚轮选择父级、子级元素需要辅助功能权限")
            return
        }
        stopElementHover()
        snapMode = .element
        if currentElement == nil,
           let window = windows.first(where: { $0.frame.contains(mouse) }),
           let found = WindowProbe.element(at: mouse, in: window, primaryHeight: primaryHeight) {
            currentElement = found.element
            hoverRect = found.frame
            hoverLabel = found.label
        }
        if let currentElement {
            if delta > 0, let parent = WindowProbe.parent(of: currentElement, primaryHeight: primaryHeight) {
                self.currentElement = parent.0
                hoverRect = parent.1
                hoverLabel = parent.2
            } else if delta < 0, let child = WindowProbe.child(of: currentElement, containing: mouse, primaryHeight: primaryHeight) {
                self.currentElement = child.0
                hoverRect = child.1
                hoverLabel = child.2
            }
        }
        if let hoverRect {
            selection = hoverRect
            dragScreen = screen(containing: CGPoint(x: hoverRect.midX, y: hoverRect.midY))
        }
        redraw()
    }

    func flagsChanged(_ flags: NSEvent.ModifierFlags) {
        optionDown = flags.contains(.option)
        redraw()
    }

    func keyDown(_ event: NSEvent) {
        if let sizeBox {
            if event.keyCode == 53 { sizeBox.dismiss() }
            return
        }
        if event.keyCode == 53, toolbar.isShowingOptions { toolbar.closeOptions(); return }
        if event.window?.firstResponder is NSTextView { return }
        let flags = event.modifierFlags
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags.contains(.command) {
            switch chars {
            case "a":
                if let screen = screen(containing: mouse) {
                    selection = screen.frame
                    dragScreen = screen
                    enterAnnotate()
                }
            case "z" where flags.contains(.shift): annotator?.clearAnnotations()
            case "z": annotator?.undo()
            case "y": annotator?.redo()
            case "c" where flags.contains(.shift): annotator?.copyShape()
            case "v" where flags.contains(.shift): annotator?.pasteShape()
            case "c": finish(.copy)
            case "s" where flags.contains(.shift): finish(.quickSave)
            case "s": finish(.save)
            case "t": finish(.pin)
            default: break
            }
            refreshToolbar()
            return
        }
        switch event.keyCode {
        case 53:
            if inlineTranslation.isRunning { inlineTranslation.cancel() } else { cancel() }
        case 36, 76: finish(.copy)
        case 49:
            if flags.contains(.shift) {
                toolbarMoveToOppositeEdge()
            } else {
                toolbarHidden.toggle()
                toolbar.isHidden = toolbarHidden
            }
        case 48: toggleSnap()
        case 51: annotator?.deleteSelected()
        case 123, 124, 125, 126: nudgeSelection(event.keyCode, flags: flags)
        default:
            switch chars {
            case "w": nudgeCursor(0, 1)
            case "s": nudgeCursor(0, -1)
            case "a": nudgeCursor(-1, 0)
            case "d": nudgeCursor(1, 0)
            case "c": copyColor()
            case "r": repeatLast()
            case "i": promptSize()
            case "t" where phase == .annotating: toolbarPick(tool: annotator?.tool == .text ? nil : .text)
            case ",": replayStep(-1)
            case ".": replayStep(1)
            case "1":
                toolbarAdjustSize(by: -1, text: annotator?.displayedFontSize != nil)
            case "2":
                toolbarAdjustSize(by: 1, text: annotator?.displayedFontSize != nil)
            case "\t": toggleLineArrow()
            default: break
            }
        }
    }

    func toolbarPick(tool: AnnotTool?) {
        textInserter.commit()
        annotator?.setTool(tool)
        refreshToolbar()
        if tool == .text { flash("点击选区内的位置输入文字") }
    }
    func toolbarAdjustSize(by step: CGFloat, text: Bool) {
        if text {
            if !textInserter.adjustFontSize(by: step * 2) { annotator?.adjustFontSize(by: step * 2) }
        } else {
            annotator?.adjustWidth(by: step)
        }
        refreshToolbar()
    }
    func toolbarPick(color: AnnotColor) {
        annotator?.setColor(color)
        textInserter.updateColor(color.ns)
        refreshToolbar()
    }
    func toolbarToggleDash() { annotator?.dashed.toggle(); refreshToolbar() }
    func toolbarToggleTextBackground() {
        guard let annotator else { return }
        annotator.toggleTextBackground()
        textInserter.updateBackground(annotator.displayedTextBackground)
        refreshToolbar()
    }
    func toolbarUndo() { textInserter.commit(); annotator?.undo(); refreshToolbar() }
    func toolbarRedo() { textInserter.commit(); annotator?.redo(); refreshToolbar() }
    func toolbarCopy() { finish(.copy) }
    func toolbarMoveToOppositeEdge() {
        guard toolbar.canMoveToOppositeEdge else { return }
        toolbarAtTop.toggle()
        positionToolbar()
    }
    func toolbarScrollCapture(mode: ScrollCaptureMode) {
        guard let frame = selection else { return }
        commitTextEdits()
        let annotations = annotator?.annotations ?? []
        AppController.shared.remember(frame)
        end()
        AppController.shared.snipLong(frame: frame, annotations: annotations, mode: mode)
    }
    func toolbarSave() { finish(.save) }
    func toolbarPin() { finish(.pin) }
    func toolbarRecording() { commitTextEdits(); end(); RecordingPanel.shared.show() }
    func toolbarOCR() {
        guard !inlineTranslation.isRunning else { return }
        commitTextEdits()
        guard let image = annotator?.flattened() ?? cropCurrent() else { return }
        end()
        TextWorkflow.extract(image: image)
    }

    func toolbarTranslate() {
        if inlineTranslation.isRunning { inlineTranslation.cancel(); return }
        commitTextEdits()
        guard let annotator else { return }
        inlineTranslation.start(image: annotator.image, onChange: { [weak self] in self?.redraw() }) { [weak self] image, message, _ in
            guard let self else { return }
            if let image { self.annotator?.replaceImage(image) }
            self.flash(message, seconds: image == nil ? 4 : 2)
        }
    }
    func toolbarQR() { readCode() }
    func toolbarClose() { cancel() }

    private func enterAnnotate() {
        if let selection { self.selection = pixelAlignedSelection(selection) }
        guard let image = cropCurrent() else { return }
        capturedCrop = image
        let annotator = Annotator(image: image)
        annotator.onChange = { [weak self] in
            self?.inlineTranslation.cancel()
            self?.redraw()
        }
        annotator.onInteractiveChange = { [weak self] rect in self?.invalidateAnnotation(in: rect) }
        self.annotator = annotator
        phase = .annotating
        guard let layer = activeLayer else { return }
        toolbar.removeFromSuperview()
        layer.canvas.addSubview(toolbar)
        toolbar.isHidden = toolbarHidden
        positionToolbar()
        refreshToolbar()
        layer.window.makeFirstResponder(layer.canvas)
    }

    private func cropCurrent() -> CGImage? {
        guard let selection, let layer = activeLayer, let image = layer.fullImage else { return nil }
        return ScreenGrabber.crop(ScreenShot(screen: layer.screen, image: image), selection: selection)
    }

    private var activeLayer: Layer? {
        guard let selection else { return layers.first { $0.screen.frame.contains(mouse) } ?? layers.first }
        let center = CGPoint(x: selection.midX, y: selection.midY)
        return layers.first { $0.screen.frame.contains(center) } ?? layers.first
    }

    private func pixelAlignedSelection(_ rect: CGRect) -> CGRect {
        guard let layer = activeLayer, let image = layer.fullImage else { return rect }
        return ScreenMath.pixelAlignedSelection(rect, screen: layer.screen.frame, pixelWidth: image.width, pixelHeight: image.height) ?? rect
    }

    private func updateHover(at point: CGPoint) {
        let window = windows.first { $0.frame.contains(point) }
        if snapMode == .window || hoverWindow != window || hoverRect?.contains(point) != true {
            currentElement = nil
            hoverRect = window?.frame
            hoverLabel = window?.label
        }
        hoverWindow = window
        guard snapMode == .element, window != nil, hoverTask == nil else { return }
        hoverTask = Task { @MainActor [weak self, primaryHeight] in
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled, let point = self?.mouse, let window = self?.hoverWindow else {
                if !Task.isCancelled { self?.hoverTask = nil }
                return
            }
            let hit = await Task.detached(priority: .userInitiated) {
                WindowProbe.element(at: point, in: window, primaryHeight: primaryHeight)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.hoverTask = nil
            guard self.phase == .selecting, self.dragStart == nil, self.replay == nil else { return }
            if self.hoverWindow == window, let hit, hit.frame.contains(self.mouse) {
                self.currentElement = hit.element
                self.hoverRect = hit.frame
                self.hoverLabel = hit.label
                self.redraw()
            }
            if self.mouse != point { self.updateHover(at: self.mouse) }
        }
    }

    private func stopElementHover() {
        hoverTask?.cancel()
        hoverTask = nil
    }

    private func toggleSnap() {
        stopElementHover()
        if snapMode == .window {
            guard Permissions.accessibilityTrusted(prompt: true) else {
                flash("要识别界面元素，请允许「最丝滑的开源截屏软件」使用辅助功能")
                return
            }
            snapMode = .element
            flash("界面元素：滚轮切换父级和子级")
        } else {
            snapMode = .window
            currentElement = nil
            flash("窗口")
        }
        updateHover(at: mouse)
        redraw()
    }

    private func finish(_ action: FinishAction) {
        guard !inlineTranslation.isRunning else { return }
        commitTextEdits()
        let output: CGImage?
        if let replay, phase == .selecting {
            output = replay
        } else if let flat = annotator?.flattened() {
            output = flat
        } else {
            output = cropCurrent()
        }
        guard let output else { return }
        if let selection { AppController.shared.remember(selection) }
        HistoryStore.shared.add(output)
        let frame = selection
        switch action {
        case .copy:
            ImageFiles.copy(output)
            end()
        case .pin:
            let editable = annotator.map { PinAnnotationContent(image: $0.image, annotations: $0.annotations) }
            end()
            PinBoard.shared.pin(output, at: frame, editable: editable)
        case .quickSave:
            end()
            ImageFiles.save(output)
        case .save:
            hide()
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = ImageFiles.timestampName()
            if panel.runModal() == .OK, let url = panel.url {
                end()
                ImageFiles.save(output, to: url)
            } else {
                show()
            }
        }
    }

    private func readCode() {
        commitTextEdits()
        guard let image = annotator?.flattened() ?? cropCurrent() else { return }
        end()
        let box = ImageBox(image)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "二维码"
        let label = NSTextField(labelWithString: "正在识别…")
        label.frame = NSRect(x: 20, y: 44, width: 320, height: 28)
        label.alignment = .center
        panel.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 120))
        panel.contentView?.addSubview(label)
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        Task { @MainActor in
            let codes = await Task.detached(priority: .userInitiated) {
                (try? BarcodeService.read(box.image)) ?? []
            }.value
            panel.close()
            ResultPanel.show(title: "二维码", text: codes.isEmpty ? "没有识别到二维码或条形码" : codes.joined(separator: "\n"))
        }
    }

    private func cancel() {
        end()
    }

    private func end() {
        dismissSizeBox()
        inlineTranslation.cancel()
        stopElementHover()
        pointerTimer?.invalidate()
        pointerTimer = nil
        textInserter.cancel()
        toolbar.removeFromSuperview()
        for layer in layers {
            layer.window.orderOut(nil)
        }
        layers.removeAll()
        lastDrawnCanvases.removeAll()
        onFinished()
    }

    private func hide() {
        dismissSizeBox()
        layers.forEach { $0.window.orderOut(nil) }
    }
    private func show() { layers.forEach { $0.window.orderFrontRegardless() } }

    private func repeatLast() {
        guard let rect = AppController.shared.storedSelection else {
            flash("还没有上一次的选区")
            return
        }
        guard let screen = layers.map(\.screen).first(where: { $0.frame.intersects(rect) }) else { return }
        selection = rect.intersection(screen.frame)
        dragScreen = screen
        enterAnnotate()
        redraw()
    }

    private func replayStep(_ delta: Int) {
        guard phase == .selecting else { return }
        guard let image = HistoryStore.shared.step(delta) else {
            flash("还没有截图记录")
            return
        }
        replay = image
        redraw()
    }

    private func copyColor() {
        guard let sample = samplePixel(at: mouse, length: 1) else { return }
        let hex = String(format: "#%02X%02X%02X", sample.red, sample.green, sample.blue)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(hex, forType: .string)
        flash("已复制 \(hex)")
    }

    private func promptSize() {
        if let sizeBox { sizeBox.focus(); return }
        guard let rect = selection, let layer = activeLayer else { return }
        let scaleX = layer.scaleX
        let scaleY = layer.scaleY
        let box = SizeBox(width: Int((rect.width * scaleX).rounded()), height: Int((rect.height * scaleY).rounded()))
        sizeBox = box
        box.onClose = { [weak self, weak box] in
            guard let self, let box, self.sizeBox === box else { return }
            self.sizeBox = nil
            guard let layer = self.activeLayer else { return }
            layer.window.makeKey()
            layer.window.makeFirstResponder(layer.canvas)
        }
        box.onSubmit = { [weak self] width, height in
            guard let self, width > 1, height > 1, var next = self.selection, let layer = self.activeLayer else { return }
            next.size.width = CGFloat(width) / layer.scaleX
            next.size.height = CGFloat(height) / layer.scaleY
            next = self.clampSelection(next, to: layer.screen.frame)
            if self.phase == .annotating {
                self.applySelection(next, recordUndo: true)
            } else {
                self.selection = next
                self.redraw()
            }
        }
        box.show(at: CGPoint(x: rect.minX, y: rect.maxY), attachedTo: layer.window)
    }

    private func dismissSizeBox() {
        let box = sizeBox
        sizeBox = nil
        box?.dismiss()
    }

    private struct Edges: OptionSet {
        let rawValue: Int
        static let minX = Edges(rawValue: 1)
        static let maxX = Edges(rawValue: 2)
        static let minY = Edges(rawValue: 4)
        static let maxY = Edges(rawValue: 8)
    }

    private enum RegionKind {
        case move
        case resize(Edges)
    }

    private struct RegionDrag {
        var edges: Edges?
        var anchor: CGPoint
        var startRect: CGRect
        var baseAnnotations: [Markup]
        var recorded = false
    }

    private func hitSizeBadge(_ cocoa: CGPoint) -> Bool {
        guard annotator?.tool == nil, let sizeBadge, let window = sizeBadge.canvas.window else { return false }
        let windowPoint = window.convertFromScreen(NSRect(origin: cocoa, size: .zero)).origin
        let local = sizeBadge.canvas.convert(windowPoint, from: nil)
        return sizeBadge.rect.insetBy(dx: -6, dy: -6).contains(local)
    }

    private func regionGesture(at point: CGPoint, allowInteriorMove: Bool = true) -> RegionKind? {
        guard phase == .annotating, let rect = selection, let annotator, annotator.tool == nil else { return nil }
        let slop: CGFloat = 10
        let left = abs(point.x - rect.minX) <= slop
        let right = abs(point.x - rect.maxX) <= slop
        let bottom = abs(point.y - rect.minY) <= slop
        let top = abs(point.y - rect.maxY) <= slop
        let inVertical = point.y >= rect.minY - slop && point.y <= rect.maxY + slop
        let inHorizontal = point.x >= rect.minX - slop && point.x <= rect.maxX + slop
        var edges = Edges()
        if left, inVertical { edges.insert(.minX) }
        if right, inVertical { edges.insert(.maxX) }
        if bottom, inHorizontal { edges.insert(.minY) }
        if top, inHorizontal { edges.insert(.maxY) }
        if left, right {
            if abs(point.x - rect.minX) <= abs(point.x - rect.maxX) { edges.remove(.maxX) } else { edges.remove(.minX) }
        }
        if bottom, top {
            if abs(point.y - rect.minY) <= abs(point.y - rect.maxY) { edges.remove(.maxY) } else { edges.remove(.minY) }
        }
        if !edges.isEmpty { return .resize(edges) }
        if allowInteriorMove, rect.contains(point) {
            if let pixel = pixel(from: point, clamp: false),
               annotator.selectedTextScaleHandle(at: pixel, viewScale: 1 / (activeLayer?.scaleX ?? 1)) != nil {
                return nil
            }
            return .move
        }
        return nil
    }

    private func beginRegionDrag(_ kind: RegionKind, at point: CGPoint) {
        guard let rect = selection, let annotator else { return }
        textInserter.cancel()
        let edges: Edges?
        switch kind {
        case .move: edges = nil
        case .resize(let value): edges = value
        }
        regionDrag = RegionDrag(edges: edges, anchor: point, startRect: rect, baseAnnotations: annotator.annotations)
        dragScreen = activeLayer?.screen
        NSCursor.closedHand.set()
    }

    private func updateRegionDrag(_ drag: RegionDrag, to cocoa: CGPoint) {
        guard let screen = dragScreen?.frame ?? activeLayer?.screen.frame else { return }
        var rect = drag.startRect
        let dx = cocoa.x - drag.anchor.x
        let dy = cocoa.y - drag.anchor.y
        if let edges = drag.edges {
            if edges.contains(.minX) { rect.origin.x += dx; rect.size.width -= dx }
            if edges.contains(.maxX) { rect.size.width += dx }
            if edges.contains(.minY) { rect.origin.y += dy; rect.size.height -= dy }
            if edges.contains(.maxY) { rect.size.height += dy }
        } else {
            rect.origin.x += dx
            rect.origin.y += dy
        }
        if rect.width < 0 {
            rect.origin.x += rect.width
            rect.size.width = -rect.width
        }
        if rect.height < 0 {
            rect.origin.y += rect.height
            rect.size.height = -rect.height
        }
        let previous = selection
        applySelection(clampSelection(rect, to: screen), recordUndo: !drag.recorded, base: drag.baseAnnotations, from: drag.startRect)
        if previous != selection { regionDrag?.recorded = true }
    }

    private func scaleSelection(by delta: CGFloat) {
        guard var rect = selection, let screen = activeLayer?.screen.frame else { return }
        let factor = 1 + min(0.18, max(-0.18, delta * 0.0035))
        let center = CGPoint(x: rect.midX, y: rect.midY)
        rect.size.width *= factor
        rect.size.height *= factor
        rect.origin.x = center.x - rect.width / 2
        rect.origin.y = center.y - rect.height / 2
        let record = Date().timeIntervalSince(lastSelectionScale) > 0.45
        lastSelectionScale = Date()
        applySelection(clampSelection(rect, to: screen), recordUndo: record)
    }

    private func applySelection(_ rect: CGRect, recordUndo: Bool, base: [Markup]? = nil, from oldRect: CGRect? = nil) {
        let rect = pixelAlignedSelection(rect)
        guard rect != selection else { return }
        guard let annotator else {
            selection = rect
            redraw()
            return
        }
        let old = oldRect ?? selection ?? rect
        let source = base ?? annotator.annotations
        if recordUndo { annotator.beginHistory() }
        selection = rect
        guard let image = cropCurrent() else { redraw(); return }
        guard let layer = activeLayer else { return }
        let scaleX = layer.scaleX
        let scaleY = layer.scaleY
        let shift = CGPoint(x: (rect.minX - old.minX) * scaleX, y: (rect.maxY - old.maxY) * scaleY)
        let moved = source.map { item -> Markup in
            var copy = item
            copy.points = item.points.map { CGPoint(x: $0.x - shift.x, y: $0.y - shift.y) }
            return copy
        }
        capturedCrop = image
        annotator.installCrop(image, annotations: moved)
        positionToolbar()
    }

    private func clampSelection(_ rect: CGRect, to screen: CGRect) -> CGRect {
        var rect = rect
        rect.size.width = min(max(8, rect.size.width), screen.width)
        rect.size.height = min(max(8, rect.size.height), screen.height)
        rect.origin.x = min(max(screen.minX, rect.origin.x), screen.maxX - rect.size.width)
        rect.origin.y = min(max(screen.minY, rect.origin.y), screen.maxY - rect.size.height)
        return rect
    }

    private func updateRegionCursor(at point: CGPoint) {
        if hitSizeBadge(point) {
            NSCursor.pointingHand.set()
            return
        }
        switch regionGesture(at: point) {
        case .move:
            NSCursor.openHand.set()
        case .resize(let edges):
            let horizontal = edges.contains(.minX) || edges.contains(.maxX)
            let vertical = edges.contains(.minY) || edges.contains(.maxY)
            if horizontal, vertical { NSCursor.crosshair.set() }
            else if horizontal { NSCursor.resizeLeftRight.set() }
            else { NSCursor.resizeUpDown.set() }
        case nil:
            NSCursor.crosshair.set()
        }
    }

    private func drawHandles(around rect: CGRect) {
        let points = [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.midX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.midY), CGPoint(x: rect.maxX, y: rect.midY),
            CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.midX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY),
        ]
        for point in points {
            let handle = CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)
            NSColor.white.setFill()
            NSBezierPath(rect: handle).fill()
            NSColor.black.withAlphaComponent(0.75).setStroke()
            let border = NSBezierPath(rect: handle)
            border.lineWidth = 1
            border.stroke()
        }
    }

    private func nudgeCursor(_ dx: CGFloat, _ dy: CGFloat) {
        guard phase == .selecting else { return }
        var point = NSEvent.mouseLocation
        point.x += dx
        point.y += dy
        CGWarpMouseCursorPosition(ScreenMath.flipY(point, primaryHeight: primaryHeight))
        mouse = point
        updateHover(at: point)
        redraw()
    }

    private func nudgeSelection(_ keyCode: UInt16, flags: NSEvent.ModifierFlags) {
        guard phase == .selecting, var rect = selection else { return }
        let expand = flags.contains(.command)
        let shrink = flags.contains(.shift)
        let step: CGFloat = 1
        switch keyCode {
        case 126:
            if expand { rect.size.height += step }
            else if shrink { rect.size.height = max(1, rect.size.height - step) }
            else { rect.origin.y += step }
        case 125:
            if expand { rect.origin.y -= step; rect.size.height += step }
            else if shrink, rect.size.height > 1 { rect.origin.y += step; rect.size.height -= step }
            else { rect.origin.y -= step }
        case 123:
            if expand { rect.origin.x -= step; rect.size.width += step }
            else if shrink, rect.size.width > 1 { rect.origin.x += step; rect.size.width -= step }
            else { rect.origin.x -= step }
        case 124:
            if expand { rect.size.width += step }
            else if shrink { rect.size.width = max(1, rect.size.width - step) }
            else { rect.origin.x += step }
        default: break
        }
        selection = rect
        redraw()
    }

    private func toggleLineArrow() {
        guard let annotator else { return }
        if annotator.tool == .line { annotator.setTool(.arrow) }
        else if annotator.tool == .arrow { annotator.setTool(.line) }
        refreshToolbar()
    }

    private func showText(at pixel: CGPoint) {
        guard let layer = activeLayer, let local = viewRect(selection ?? .zero, in: layer), let annotator else { return }
        let layout = ImageLayout(viewRect: local, pixelSize: CGSize(width: annotator.image.width, height: annotator.image.height))
        textInserter.show(
            in: layer.canvas,
            viewPoint: layout.viewPoint(pixel),
            pixel: pixel,
            color: annotator.color.ns,
            fontSize: annotator.textFontSize * layout.scale,
            background: annotator.textBackground,
            scale: layout.scale,
            bounds: local
        )
    }

    private func commitTextEdits() {
        textInserter.commit()
    }

    private func editText(_ markup: Markup) {
        guard let layer = activeLayer, let selection, let local = viewRect(selection, in: layer),
              let annotator, let original = annotator.beginTextEditing(id: markup.id), let pixel = original.points.first else { return }
        let layout = ImageLayout(viewRect: local, pixelSize: CGSize(width: annotator.image.width, height: annotator.image.height))
        textInserter.show(in: layer.canvas, viewPoint: layout.viewPoint(pixel), pixel: pixel,
                          color: original.color.ns, fontSize: max(12, original.fontSize) * layout.scale,
                          background: original.textBackground, scale: layout.scale, bounds: local, editing: original)
        refreshToolbar()
    }

    private func pixel(from cocoa: CGPoint, clamp: Bool) -> CGPoint? {
        guard let selection, let annotator, let layer = activeLayer else { return nil }
        let scaleX = CGFloat(annotator.image.width) / max(selection.width, 1)
        let scaleY = CGFloat(annotator.image.height) / max(selection.height, 1)
        var point = CGPoint(x: (cocoa.x - selection.minX) * scaleX, y: (selection.maxY - cocoa.y) * scaleY)
        let bounds = CGRect(x: 0, y: 0, width: annotator.image.width, height: annotator.image.height)
        if !bounds.insetBy(dx: -12, dy: -12).contains(point), !clamp { return nil }
        point.x = min(max(0, point.x), bounds.width - 1)
        point.y = min(max(0, point.y), bounds.height - 1)
        _ = layer
        return point
    }

    private func positionToolbar() {
        guard let layer = activeLayer else { return }
        let bounds = layer.canvas.bounds
        let local = selection.flatMap { viewRect($0, in: layer) } ?? bounds
        let frame = ToolbarPlacement.frame(selection: local, screen: bounds, preferred: toolbar.preferredSize,
                                           preferTopWhenOverlapping: toolbarAtTop)
        toolbar.canMoveToOppositeEdge = frame.intersects(local)
        if toolbar.frame != frame { toolbar.frame = frame }
    }

    private func refreshToolbar() {
        guard let annotator else { return }
        toolbar.refresh(tool: annotator.tool, color: annotator.displayedColor, dashed: annotator.dashed,
                        textBackground: annotator.displayedTextBackground, lineWidth: annotator.lineWidth,
                        fontSize: textInserter.fontSize ?? annotator.displayedFontSize)
        redraw()
    }

    private func redraw() {
        let hole = phase == .selecting ? (selection ?? hoverRect) : selection
        let canvases = layers.compactMap { layer -> SnipCanvasView? in
            let visibleHole = hole.flatMap { viewRect($0, in: layer) }
            layer.backdrop.setSelection(visibleHole)
            if replay != nil || toast != nil || visibleHole != nil || layer.screen.frame.contains(mouse) {
                return layer.canvas
            }
            return nil
        }
        // AppKit coalesces invalidations. Include the old screen to clear its
        // magnifier or hover border when the pointer crosses a display edge.
        for canvas in Set(canvases + lastDrawnCanvases) { canvas.needsDisplay = true }
        lastDrawnCanvases = canvases
    }

    private func invalidateAnnotation(in pixels: CGRect) {
        guard let layer = activeLayer, let annotator, let selection,
              let rect = viewRect(selection, in: layer) else { return }
        let layout = ImageLayout(viewRect: rect, pixelSize: CGSize(width: annotator.image.width, height: annotator.image.height))
        let dirty = layout.viewBounds(for: pixels).insetBy(dx: -9, dy: -9).intersection(rect)
        if !dirty.isEmpty { layer.canvas.setNeedsDisplay(dirty) }
    }

    private func flash(_ text: String, seconds: Double = 1.6) {
        toast = text
        toastToken += 1
        let token = toastToken
        redraw()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            if self.toastToken == token {
                self.toast = nil
                self.redraw()
            }
        }
    }

    private var shouldShowMagnifier: Bool {
        phase == .selecting || optionDown
    }

    private func invalidateMagnifier(at point: CGPoint) {
        guard let layer = layers.first(where: { $0.screen.frame.contains(point) }),
              let local = viewPoint(point, in: layer) else { return }
        let frame = magnifierFrame(near: local, in: layer.canvas.bounds)
        layer.canvas.setNeedsDisplay(frame.insetBy(dx: -1, dy: -1))
    }

    private func magnifierImage() -> (CGImage, String)? {
        guard let sample = samplePixel(at: mouse, length: 15), let image = sample.image else { return nil }
        let label = String(format: "#%02X%02X%02X", sample.red, sample.green, sample.blue)
        return (image, label)
    }

    private func samplePixel(at cocoa: CGPoint, length: Int) -> (image: CGImage?, red: UInt8, green: UInt8, blue: UInt8)? {
        guard let layer = layers.first(where: { $0.screen.frame.contains(cocoa) }) ?? activeLayer else { return nil }
        let image: CGImage
        let pixel: CGPoint
        if phase == .annotating, let annotator, let selection, selection.insetBy(dx: -1, dy: -1).contains(cocoa) {
            image = annotator.image
            let scaleX = CGFloat(image.width) / max(selection.width, 1)
            let scaleY = CGFloat(image.height) / max(selection.height, 1)
            pixel = CGPoint(x: (cocoa.x - selection.minX) * scaleX, y: (selection.maxY - cocoa.y) * scaleY)
        } else if let full = layer.fullImage {
            image = full
            pixel = CGPoint(
                x: (cocoa.x - layer.screen.frame.minX) * layer.scaleX,
                y: (layer.screen.frame.maxY - cocoa.y) * layer.scaleY
            )
        } else {
            return nil
        }
        let half = length / 2
        var rect = CGRect(x: pixel.x - CGFloat(half), y: pixel.y - CGFloat(half), width: CGFloat(length), height: CGFloat(length))
        rect = rect.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)).integral
        guard rect.width >= 1, rect.height >= 1, let crop = image.cropping(to: rect) else { return nil }
        var bytes = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &bytes,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let center = image.cropping(to: CGRect(x: min(max(0, pixel.x), CGFloat(image.width - 1)), y: min(max(0, pixel.y), CGFloat(image.height - 1)), width: 1, height: 1))
        if let center { context.draw(center, in: CGRect(x: 0, y: 0, width: 1, height: 1)) }
        return (crop, bytes[0], bytes[1], bytes[2])
    }

    private func sizeLabel(for rect: CGRect, on layer: Layer) -> String? {
        "\(Int((rect.width * layer.scaleX).rounded())) × \(Int((rect.height * layer.scaleY).rounded()))"
    }

    private func viewRect(_ cocoa: CGRect, in layer: Layer) -> CGRect? {
        let local = layer.window.convertFromScreen(cocoa)
        let visible = local.intersection(layer.canvas.bounds)
        guard !visible.isNull, visible.width > 0, visible.height > 0 else { return nil }
        return visible
    }

    private func viewPoint(_ cocoa: CGPoint, in layer: Layer) -> CGPoint? {
        layer.window.convertFromScreen(NSRect(origin: cocoa, size: .zero)).origin
    }

    private func screen(containing point: CGPoint) -> NSScreen? {
        layers.map(\.screen).first { $0.frame.contains(point) }
    }

    private func normalized(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    @discardableResult
    private func drawBadge(_ text: String, at point: NSPoint, in bounds: NSRect) -> CGRect {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let size = (text as NSString).size(withAttributes: attributes)
        var rect = NSRect(x: point.x, y: point.y, width: size.width + 16, height: size.height + 8)
        if rect.maxX > bounds.maxX - 8 { rect.origin.x = bounds.maxX - rect.width - 8 }
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
        (text as NSString).draw(at: NSPoint(x: rect.minX + 8, y: rect.minY + 4), withAttributes: attributes)
        return rect
    }

    private func magnifierFrame(near point: CGPoint, in bounds: NSRect) -> CGRect {
        var frame = NSRect(x: point.x + 18, y: point.y - 168, width: 148, height: 176)
        if frame.maxX > bounds.maxX - 8 { frame.origin.x = point.x - frame.width - 18 }
        if frame.minY < 8 { frame.origin.y = point.y + 18 }
        return frame
    }

    private func drawMagnifier(_ item: (CGImage, String), in frame: CGRect) {
        NSColor.black.withAlphaComponent(0.88).setFill()
        NSBezierPath(roundedRect: frame, xRadius: 8, yRadius: 8).fill()
        let imageRect = NSRect(x: frame.minX + 8, y: frame.minY + 32, width: 132, height: 132)
        NSImage(cgImage: item.0, size: imageRect.size).draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1)
        NSColor.white.withAlphaComponent(0.35).setStroke()
        let grid = NSBezierPath()
        for step in 1..<15 {
            let x = imageRect.minX + imageRect.width * CGFloat(step) / 15
            let y = imageRect.minY + imageRect.height * CGFloat(step) / 15
            grid.move(to: NSPoint(x: x, y: imageRect.minY))
            grid.line(to: NSPoint(x: x, y: imageRect.maxY))
            grid.move(to: NSPoint(x: imageRect.minX, y: y))
            grid.line(to: NSPoint(x: imageRect.maxX, y: y))
        }
        grid.lineWidth = 0.5
        grid.stroke()
        NSColor.systemRed.setStroke()
        let cross = NSBezierPath()
        cross.move(to: NSPoint(x: imageRect.midX - 8, y: imageRect.midY))
        cross.line(to: NSPoint(x: imageRect.midX + 8, y: imageRect.midY))
        cross.move(to: NSPoint(x: imageRect.midX, y: imageRect.midY - 8))
        cross.line(to: NSPoint(x: imageRect.midX, y: imageRect.midY + 8))
        cross.lineWidth = 1
        cross.stroke()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        (item.1 as NSString).draw(at: NSPoint(x: frame.minX + 10, y: frame.minY + 8), withAttributes: attributes)
    }

    private enum FinishAction { case copy, pin, save, quickSave }
}
