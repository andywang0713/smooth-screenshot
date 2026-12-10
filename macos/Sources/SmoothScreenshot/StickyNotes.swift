import AppKit
import Combine
import SwiftUI

struct StickyNote: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var text = ""
    var frame: CGRect
    var createdAt = Date()
    var updatedAt = Date()
    var visible = true
    var textStyle: StickyTextStyle?
    var title: String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        return line.isEmpty ? "未命名贴纸" : String(line.prefix(40))
    }
}

struct StickyLibrary: Sendable {
    let file: URL
    init(file: URL? = nil) {
        self.file = file ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("最丝滑的开源截屏软件/sticky-notes/notes.json")
    }
    func load() throws -> [StickyNote] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([StickyNote].self, from: Data(contentsOf: file))
    }
    func save(_ notes: [StickyNote]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(notes).write(to: file, options: .atomic)
    }
}

@MainActor
final class StickyStore: ObservableObject {
    static let shared = StickyStore()
    let library: StickyLibrary
    @Published private(set) var notes: [StickyNote] = []
    @Published private(set) var isSaving = false
    @Published private(set) var saveError: String?
    private var saveTask: Task<Void, Never>?
    private let writer = DispatchQueue(label: "org.smooth-screenshot.macos.sticky-save", qos: .utility)
    private var revision = 0
    private var canSave = true

    init(library: StickyLibrary = StickyLibrary()) {
        self.library = library
        do { notes = try library.load() }
        catch { saveError = "贴纸读取失败：\(error.localizedDescription)"; canSave = false }
    }

    @discardableResult
    func create(frame: CGRect) -> StickyNote {
        let note = StickyNote(frame: frame)
        notes.insert(note, at: 0)
        scheduleSave(immediately: true)
        return note
    }

    func update(_ id: UUID, text: String? = nil, frame: CGRect? = nil, visible: Bool? = nil, textStyle: StickyTextStyle? = nil) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        let original = notes[i]
        var updated = original
        if let text { updated.text = text }
        if let frame { updated.frame = frame }
        if let visible { updated.visible = visible }
        if let textStyle { updated.textStyle = textStyle }
        guard updated != original else { return }
        if updated.text != original.text || updated.textStyle != original.textStyle { updated.updatedAt = Date() }
        notes[i] = updated
        scheduleSave()
    }

    func scheduleSave(immediately: Bool = false) {
        guard canSave else { return }
        revision += 1
        if !isSaving { isSaving = true }
        saveTask?.cancel()
        if immediately {
            saveTask = nil
            queueSnapshot()
            return
        }
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            self?.queueSnapshot()
        }
    }

    private func queueSnapshot() {
        saveTask = nil
        let snapshot = notes
        let version = revision
        writer.async { [weak self, library] in
            let error = Self.write(snapshot, to: library)
            Task { @MainActor [weak self] in self?.saveDidFinish(version: version, error: error) }
        }
    }

    func flush() {
        saveTask?.cancel()
        saveTask = nil
        guard canSave, isSaving || saveError != nil else { return }
        revision += 1
        let snapshot = notes
        let error = writer.sync { Self.write(snapshot, to: library) }
        saveDidFinish(version: revision, error: error)
    }

    private func saveDidFinish(version: Int, error: String?) {
        guard revision == version else { return }
        if saveError != error { saveError = error }
        if isSaving { isSaving = false }
    }

    private nonisolated static func write(_ notes: [StickyNote], to library: StickyLibrary) -> String? {
        do { try library.save(notes); return nil }
        catch { return "贴纸保存失败：\(error.localizedDescription)" }
    }
}

@MainActor
final class StickyCoordinator {
    static let shared = StickyCoordinator(store: .shared)
    private let store: StickyStore
    private var windows: [UUID: StickyWindowController] = [:]
    private var libraryWindow: NSWindow?

    init(store: StickyStore) { self.store = store }

    func create() {
        let pointer = NSEvent.mouseLocation
        let screens = NSScreen.screens
        guard let i = PinGeometry.screenIndex(for: nil, pointer: pointer, screens: screens.map(\.frame)) else { return }
        let size = StickyWindowController.defaultSize
        let proposed = CGRect(x: pointer.x - 36, y: pointer.y - size.height + 36, width: size.width, height: size.height)
        let frame = PinGeometry.positioned(proposed, in: screens[i].visibleFrame.insetBy(dx: 10, dy: 10), fullyVisible: true)
        open(store.create(frame: frame).id)
    }

    func restoreVisible() {
        for note in store.notes where note.visible { open(note.id, focus: false) }
    }

    func open(_ id: UUID, focus: Bool = true) {
        if let existing = windows[id] { existing.show(focus: focus); return }
        guard let note = store.notes.first(where: { $0.id == id }) else { return }
        let controller = StickyWindowController(note: note, store: store)
        windows[id] = controller
        controller.show(focus: focus)
    }

    func prepareForTermination() {
        windows.values.forEach { $0.keepVisibilityOnClose = true }
    }

    func showLibrary() {
        if let libraryWindow { libraryWindow.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 560),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "贴纸项目"
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 520, height: 400)
        window.contentView = NSHostingView(rootView: StickyLibraryView(store: store))
        let screens = NSScreen.screens
        if let i = PinGeometry.screenIndex(for: nil, pointer: NSEvent.mouseLocation, screens: screens.map(\.frame)) {
            let bounds = screens[i].visibleFrame
            window.setFrameOrigin(CGPoint(x: bounds.midX - window.frame.width / 2, y: bounds.midY - window.frame.height / 2))
        }
        libraryWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@MainActor
final class StickyWindowController: NSObject, NSWindowDelegate, NSTextViewDelegate {
    static let defaultSize = CGSize(width: 360, height: 330)
    private static let minimumSize = CGSize(width: 230, height: 190)
    let window: NSPanel
    let textView: NSTextView
    private let id: UUID
    private let store: StickyStore
    private var textStyle: StickyTextStyle
    private var presenting = false
    var keepVisibilityOnClose = false

    init(note: StickyNote, store: StickyStore) {
        id = note.id
        self.store = store
        var initialStyle = note.textStyle ?? StickyTextStyle()
        initialStyle.size = min(StickyTextStyle.sizeRange.upperBound, max(StickyTextStyle.sizeRange.lowerBound, initialStyle.size))
        textStyle = initialStyle
        let screens = NSScreen.screens
        var saved = note.frame
        if saved.width < Self.minimumSize.width { saved.size.width = Self.defaultSize.width }
        if saved.height < Self.minimumSize.height { saved.size.height = Self.defaultSize.height }
        let index = PinGeometry.screenIndex(for: saved, pointer: NSEvent.mouseLocation, screens: screens.map(\.frame))
        let frame = index.map { PinGeometry.positioned(saved, in: screens[$0].visibleFrame, fullyVisible: true) } ?? saved
        window = NSPanel(contentRect: CGRect(origin: .zero, size: frame.size),
                         styleMask: [.titled, .closable, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        let content = NSView(frame: CGRect(origin: .zero, size: frame.size))
        let toolbarHeight: CGFloat = 36
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 28, width: content.bounds.width,
                                               height: max(0, content.bounds.height - 28 - toolbarHeight)))
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(containerSize: CGSize(width: scroll.contentSize.width, height: .greatestFiniteMagnitude))
        storage.addLayoutManager(layout); layout.addTextContainer(container)
        container.widthTracksTextView = true
        textView = NSTextView(frame: CGRect(origin: .zero, size: scroll.contentSize), textContainer: container)
        super.init()
        window.title = note.title + " · 贴纸"
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.backgroundColor = NSColor(srgbRed: 1, green: 0.965, blue: 0.73, alpha: 1)
        window.titlebarAppearsTransparent = true
        window.minSize = Self.minimumSize
        window.delegate = self
        textView.delegate = self
        textView.isRichText = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.allowsUndo = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = CGSize(width: 0, height: scroll.contentSize.height)
        textView.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = CGSize(width: 16, height: 14)
        textView.drawsBackground = false
        textView.font = initialStyle.face.font(size: CGFloat(initialStyle.size))
        textView.textColor = initialStyle.ink.color
        textView.insertionPointColor = initialStyle.ink.color
        textView.string = note.text
        scroll.documentView = textView
        content.addSubview(scroll)
        let footer = NSHostingView(rootView: StickySaveStatus(store: store))
        footer.frame = CGRect(x: 0, y: 0, width: content.bounds.width, height: 28)
        footer.autoresizingMask = [.width, .maxYMargin]
        content.addSubview(footer)
        let toolbar = StickyTextToolbar(style: initialStyle)
        toolbar.frame = CGRect(x: 0, y: content.bounds.height - toolbarHeight, width: content.bounds.width, height: toolbarHeight)
        toolbar.autoresizingMask = [.width, .minYMargin]
        toolbar.onChange = { [weak self] in self?.applyTextStyle($0) }
        toolbar.onConfirmSize = { [weak self] in
            guard let self else { return }
            self.window.makeFirstResponder(self.textView)
        }
        content.addSubview(toolbar)
        window.contentView = content
        window.setFrame(frame, display: false)
    }

    func show(focus: Bool = true) {
        presenting = true
        window.orderFrontRegardless()
        if focus { window.makeKey(); window.makeFirstResponder(textView) }
        store.update(id, frame: saveableFrame, visible: true)
        presenting = false
    }
    func textDidChange(_ notification: Notification) {
        store.update(id, text: textView.string)
        window.title = (store.notes.first { $0.id == id }?.title ?? "贴纸") + " · 贴纸"
    }

    private func applyTextStyle(_ style: StickyTextStyle) {
        guard style != textStyle else { return }
        let selected = textView.selectedRanges
        if style.face != textStyle.face || style.size != textStyle.size {
            textView.font = style.face.font(size: CGFloat(style.size))
        }
        if style.ink != textStyle.ink {
            textView.textColor = style.ink.color
            textView.insertionPointColor = style.ink.color
        }
        if textView.selectedRanges != selected { textView.selectedRanges = selected }
        textStyle = style
        store.update(id, textStyle: style)
    }
    private var saveableFrame: CGRect? {
        let frame = window.frame
        guard frame.width >= Self.minimumSize.width, frame.height >= Self.minimumSize.height else { return nil }
        return frame
    }

    func windowDidMove(_ notification: Notification) { if !presenting { store.update(id, frame: saveableFrame) } }
    func windowDidResize(_ notification: Notification) { if !presenting { store.update(id, frame: saveableFrame) } }
    func windowWillClose(_ notification: Notification) {
        store.update(id, text: textView.string, frame: saveableFrame, visible: keepVisibilityOnClose ? nil : false)
        store.flush()
    }
}

private struct StickySaveStatus: View {
    let store: StickyStore
    @State private var isSaving = false
    @State private var saveError: String?

    var body: some View {
        HStack {
            Image(systemName: saveError == nil ? (isSaving ? "clock" : "checkmark.circle") : "exclamationmark.triangle")
            Text(saveError ?? (isSaving ? "正在保存…" : "已自动保存"))
            Spacer()
        }.font(.system(size: 11)).foregroundStyle(saveError == nil ? Color.black.opacity(0.5) : .red)
            .padding(.horizontal, 16)
            .onReceive(store.$isSaving.removeDuplicates()) { isSaving = $0 }
            .onReceive(store.$saveError.removeDuplicates()) { saveError = $0 }
    }
}

private struct StickyLibraryView: View {
    @ObservedObject var store: StickyStore
    @State private var search = ""
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("我的贴纸").font(.title2.bold())
                    Text("\(store.notes.count) 张贴纸 · 自动保存在本机").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { StickyCoordinator.shared.create() } label: { Label("新建贴纸  F2", systemImage: "plus") }.buttonStyle(.borderedProminent)
            }.padding(22)
            TextField("搜索贴纸内容", text: $search).textFieldStyle(.roundedBorder).padding(.horizontal, 22).padding(.bottom, 14)
            Divider()
            if store.notes.isEmpty {
                ContentUnavailableView("随手记下想法", systemImage: "note.text", description: Text("按 F2 在当前屏幕创建贴纸，支持回车、空格与多行输入。"))
            } else {
                List(store.notes.filter { search.isEmpty || $0.text.localizedCaseInsensitiveContains(search) }
                    .sorted { $0.updatedAt > $1.updatedAt }) { note in
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: "note.text").font(.title2).foregroundStyle(.orange).padding(.top, 4)
                        VStack(alignment: .leading, spacing: 7) {
                            Text(note.title).font(.headline).lineLimit(1)
                            Text(note.text.isEmpty ? "空白贴纸" : note.text).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                            Text(note.updatedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.tertiary)
                        }
                        Spacer()
                        Button("打开") { StickyCoordinator.shared.open(note.id) }
                    }.padding(.vertical, 10)
                }
            }
            if let error = store.saveError { Text(error).foregroundStyle(.red).font(.caption).padding(12) }
        }
    }
}
