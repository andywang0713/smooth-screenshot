import AppKit
import SwiftUI

@main
struct SmoothScreenshotApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuBody()
        } label: {
            RecordingMenuLabel()
        }
        .menuBarExtraStyle(.menu)
    }
}

private struct RecordingMenuLabel: View {
    @ObservedObject private var model = RecordingModel.shared
    var body: some View {
        Image(systemName: model.activeTake == nil ? "crop" : "record.circle")
            .foregroundStyle(model.activeTake == nil ? Color.primary : Color.red)
            .accessibilityLabel(model.activeTake == nil ? "最丝滑的开源截屏软件" : "最丝滑的开源截屏软件正在录音")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        StickyCoordinator.shared.prepareForTermination()
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        RecordingModel.shared.stop()
        RecordingModel.shared.cancelProcessing()
        StickyStore.shared.flush()
        ImageFiles.finishClipboardCopy()
        ImageFiles.finishPendingExports()
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        ImageFiles.removeSupportDirectory("history")
        ImageFiles.removeSupportDirectory("clipboard")
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版"
        AppLog.write("启动 v\(version)")
        HotkeyCenter.shared.register { id in
            switch id {
            case 1, 5: AppController.shared.snip()
            case 2, 6: AppController.shared.paste()
            case 3: AppController.shared.togglePins()
            case 4: AppController.shared.toggleClickThrough()
            case 7, 8: StickyCoordinator.shared.create()
            default: break
            }
        }
        if AppController.shared.superSnipEnabled { SuperSnip.shared.install() }
        StickyCoordinator.shared.restoreVisible()
        Task.detached(priority: .utility) {
            let ready = !RecordingCredential.load(allowInteraction: false).isEmpty
            await MainActor.run { AppLog.write("录音接口凭据=\(ready ? "就绪" : "待配置")") }
        }
    }
}

struct MenuBody: View {
    var body: some View {
        Button("截图  F1") { AppController.shared.snip() }
        Menu("截长图") {
            Button("自动滚动") { AppController.shared.snipLong() }
            Button("手动滚动") { AppController.shared.snipLong(mode: .manual) }
        }
        Menu("更多截图方式") {
            Button("截取活动窗口") { AppController.shared.snipFrontWindow() }
            Button("指定尺寸后截图…") { AppController.shared.snipFixedSize() }
            Button("重复上次选区") { AppController.shared.snipLast() }
            Button("3 秒后截图") { AppController.shared.snipLater() }
            Divider()
            Toggle("按住 ⌘ 拖拽截图", isOn: Binding(
                get: { AppController.shared.superSnipEnabled },
                set: { AppController.shared.setSuperSnipEnabled($0) }
            ))
        }
        Divider()
        Button("贴图  F3") { AppController.shared.paste() }
        Button("新建贴纸  F2") { StickyCoordinator.shared.create() }
        Menu("贴图管理") {
            Button("隐藏或显示全部贴图  ⇧F3") { AppController.shared.togglePins() }
            Button("恢复所有贴图的鼠标操作") { PinBoard.shared.restoreMouseInteraction() }
        }
        Menu("工具") {
            Button("打开图片并标注…") { AppController.shared.openFile() }
            Button("录音工作台…") { RecordingPanel.shared.show() }
            Button("查看全部贴纸…") { StickyCoordinator.shared.showLibrary() }
        }
        Divider()
        Menu("设置与诊断") {
            Toggle("截图时包含鼠标", isOn: Binding(
                get: { AppController.shared.includeCursor },
                set: { AppController.shared.includeCursor = $0 }
            ))
            Divider()
            Button("屏幕录制设置…") { Permissions.openScreenCapture() }
            Button("辅助功能设置…") { Permissions.openAccessibility() }
            Button("打开诊断日志") { AppLog.reveal() }
            Text("最丝滑的开源截屏软件 \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版")")
        }
        Button("退出") { NSApp.terminate(nil) }
    }
}

@MainActor
final class AppController {
    static let shared = AppController()
    private var session: SnipSession?
    private var editors: [EditorController] = []
    private var busy = false
    private var fixedSizeBox: SizeBox?

    var isCapturing: Bool { session != nil || busy }

    func snip(rect: CGRect) {
        Task { await capture(preset: rect, immediate: true) }
    }

    var superSnipEnabled: Bool { UserDefaults.standard.bool(forKey: "superSnipEnabled") }

    func setSuperSnipEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: "superSnipEnabled")
        if enabled {
            _ = Permissions.accessibilityTrusted(prompt: true)
            SuperSnip.shared.install()
        } else {
            SuperSnip.shared.uninstall()
        }
    }

    func snipFixedSize() {
        if let fixedSizeBox { fixedSizeBox.focus(); return }
        let box = SizeBox(width: 800, height: 600, minimum: 5)
        fixedSizeBox = box
        box.onClose = { [weak self, weak box] in
            guard let self, let box, self.fixedSizeBox === box else { return }
            self.fixedSizeBox = nil
        }
        box.onSubmit = { [weak self] width, height in
            guard let self, width > 4, height > 4 else { return }
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
            let scale = screen?.backingScaleFactor ?? 2
            var rect = CGRect(
                x: mouse.x - CGFloat(width) / scale / 2,
                y: mouse.y - CGFloat(height) / scale / 2,
                width: CGFloat(width) / scale,
                height: CGFloat(height) / scale
            )
            if let visible = screen?.visibleFrame {
                rect.origin.x = min(max(rect.origin.x, visible.minX), visible.maxX - rect.width)
                rect.origin.y = min(max(rect.origin.y, visible.minY), visible.maxY - rect.height)
            }
            self.snip(rect: rect)
        }
        box.show(at: NSEvent.mouseLocation)
    }

    var includeCursor: Bool {
        get { UserDefaults.standard.bool(forKey: "includeCursor") }
        set { UserDefaults.standard.set(newValue, forKey: "includeCursor") }
    }

    var storedSelection: CGRect? {
        guard let values = UserDefaults.standard.array(forKey: "lastSelection") as? [Double], values.count == 4 else { return nil }
        return CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
    }

    func remember(_ rect: CGRect) {
        UserDefaults.standard.set([rect.origin.x, rect.origin.y, rect.width, rect.height], forKey: "lastSelection")
    }

    func snip() { Task { await capture(preset: nil, immediate: false) } }
    func snipLast() { Task { await capture(preset: storedSelection, immediate: storedSelection != nil) } }

    func snipLater() {
        Task {
            let hud = HUD()
            for second in [3, 2, 1] {
                hud.show("\(second) 秒后截图")
                try? await Task.sleep(for: .seconds(1))
            }
            hud.hide()
            try? await Task.sleep(for: .milliseconds(180))
            await capture(preset: nil, immediate: false)
        }
    }

    func snipFrontWindow() {
        let height = (NSScreen.screens.first { $0.frame.origin == .zero } ?? NSScreen.screens[0]).frame.height
        let frame = WindowProbe.frontmostFrame(primaryHeight: height)
        Task { await capture(preset: frame, immediate: frame != nil) }
    }

    func snipLong(frame: CGRect? = nil, annotations: [Markup] = [], mode: ScrollCaptureMode? = nil) {
        guard session == nil, !busy else { return }
        fixedSizeBox?.dismiss()
        busy = true
        Task {
            defer { busy = false }
            let hidden = PinBoard.shared.hideForCapture()
            defer { PinBoard.shared.restoreAfterCapture(hidden) }
            AppLog.write("屏幕录制预检=\(Permissions.screenCapturePreflight())，继续尝试截长图 mode=\(String(describing: mode))")
            await LongSnip.run(frame: frame, annotations: annotations, mode: mode)
        }
    }

    func paste() { PinBoard.shared.paste() }
    func togglePins() { PinBoard.shared.toggleHidden() }
    func toggleClickThrough() { PinBoard.shared.toggleClickThrough() }

    func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let image = ImageFiles.read(url) else { return }
        EditorController.open(image: image)
    }

    func hold(_ editor: EditorController) { editors.append(editor) }
    func release(_ editor: EditorController) { editors.removeAll { $0 === editor } }

    private func capture(preset: CGRect?, immediate: Bool) async {
        guard session == nil, !busy else { return }
        fixedSizeBox?.dismiss()
        AppLog.write("屏幕录制预检=\(Permissions.screenCapturePreflight())，继续尝试截图")
        busy = true
        defer { busy = false }
        do {
            let hidden = PinBoard.shared.hideForCapture()
            defer { PinBoard.shared.restoreAfterCapture(hidden) }
            let shots = try await ScreenGrabber.grab(includeCursor: includeCursor)
            let session = SnipSession(shots: shots)
            session.onFinished = { [weak self] in self?.session = nil }
            self.session = session
            session.begin(preset: preset, immediate: immediate)
        } catch {
            AppLog.write("截图失败 \(error.localizedDescription)")
            alert(
                "还是没有截到屏幕",
                "\(error.localizedDescription)\n\n系统设置里「最丝滑的开源截屏软件」如果已经打开，请把这个开关先关掉，再打开，然后回到最丝滑的开源截屏软件再截一次。只退出程序不够，系统认的是当前这份程序。",
                settings: Permissions.openScreenCapture
            )
        }
    }

    private func alert(_ title: String, _ message: String, settings: (() -> Void)?) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        if settings != nil { alert.addButton(withTitle: "打开系统设置") }
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertSecondButtonReturn { settings?() }
    }
}

@MainActor
final class HUD {
    private var panel: NSPanel?
    private let label = NSTextField(labelWithString: "")

    func show(_ text: String) {
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 64), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = NSColor.black.withAlphaComponent(0.82)
            panel.level = .statusBar
            panel.sharingType = .none
            panel.hasShadow = true
            label.frame = NSRect(x: 16, y: 18, width: 248, height: 28)
            label.alignment = .center
            label.textColor = .white
            label.font = .systemFont(ofSize: 15, weight: .medium)
            panel.contentView?.addSubview(label)
            self.panel = panel
        }
        label.stringValue = text
        panel?.center()
        panel?.orderFrontRegardless()
    }

    func hide() { panel?.orderOut(nil) }
}
