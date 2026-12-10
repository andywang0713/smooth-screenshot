import AppKit
import CoreGraphics
import SmoothScreenshotKit

/// Owns the user-facing flow around `ScrollCaptureSession`: permissions,
/// target window activation, cursor placement, HUD, failure fallback.
@MainActor
enum ScrollCaptureCoordinator {
    private enum PermissionChoice {
        case openSettings
        case manual
        case cancel
    }

    static func run(frame: CGRect, mode requested: ScrollCaptureMode? = nil) async -> ScrollCaptureResult? {
        guard let screen = screen(containing: frame) else { return nil }
        let primaryHeight = primaryHeight()
        let target = window(under: frame, primaryHeight: primaryHeight)
        var mode = requested ?? .automatic

        if mode == .automatic, !Permissions.accessibilityTrusted(prompt: false) {
            switch permissionChoice() {
            case .openSettings:
                AppLog.write("长图需要辅助功能权限，已打开系统设置")
                return nil
            case .manual:
                mode = .manual
            case .cancel:
                return nil
            }
        }

        let hud = ScrollCaptureHUD(mode: mode)
        hud.show(on: screen)
        defer { hud.close() }

        let sampler = ViewportSampler(screen: screen, frame: frame)
        do {
            try await sampler.prepare()
        } catch {
            AppLog.write("长图采集源创建失败 \(error.localizedDescription)")
            presentFailure(error.localizedDescription)
            return nil
        }

        let savedCursor = NSEvent.mouseLocation
        moveCursor(to: frame, primaryHeight: primaryHeight)
        defer { restoreCursor(savedCursor, primaryHeight: primaryHeight) }

        if let target, let app = NSRunningApplication(processIdentifier: target.pid) {
            WindowProbe.raise(target, primaryHeight: primaryHeight)
            app.activate()
            // Let the window become active and finish any focus animation before
            // the first frame is captured.
            try? await Task.sleep(for: .milliseconds(180))
        }
        hud.makeKey()

        var lastStatus = ""
        func report(_ text: String) {
            lastStatus = text
            hud.update(text)
        }

        var session: ScrollCaptureSession?
        hud.onFinish = { session?.requestFinish() }
        hud.onCancel = { session?.requestCancel() }
        let driver: ScrollDriver? = mode == .automatic ? EventScrollDriver() : nil
        session = ScrollCaptureSession(source: sampler, targetFrame: frame, driver: driver, status: report)
        report(mode == .automatic
            ? "自动滚动准备中…"
            : "在选区内向下滚动，App 会自动拼接。完成后点「完成」。")

        let result = await session?.run()

        if result == nil, mode == .automatic, session?.isCancelled == false {
            AppLog.write("自动滚动失败，切换手动滚动：\(lastStatus)")
            report("自动滚动不可用，已切换手动滚动。请在选区内向下滚动。")
            let manual = ScrollCaptureSession(source: sampler, targetFrame: frame, driver: nil, status: report)
            hud.onFinish = { manual.requestFinish() }
            hud.onCancel = { manual.requestCancel() }
            let manualResult = await manual.run()
            if manualResult == nil, !manual.isCancelled {
                presentFailure(lastStatus)
            }
            return manualResult
        }

        if result == nil, session?.isCancelled == false {
            presentFailure(lastStatus)
        }
        return result
    }

    // MARK: - Target / cursor

    private static func primaryHeight() -> CGFloat {
        (NSScreen.screens.first { $0.frame.origin == .zero } ?? NSScreen.screens[0]).frame.height
    }

    private static func screen(containing frame: CGRect) -> NSScreen? {
        NSScreen.screens.max { lhs, rhs in
            overlap(lhs.frame, frame) < overlap(rhs.frame, frame)
        }
    }

    private static func overlap(_ screen: CGRect, _ rect: CGRect) -> CGFloat {
        let hit = screen.intersection(rect)
        return hit.isNull ? 0 : hit.width * hit.height
    }

    private static func window(under frame: CGRect, primaryHeight: CGFloat) -> ListedWindow? {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return WindowProbe.windows(primaryHeight: primaryHeight).first { $0.frame.contains(center) }
    }

    private static func moveCursor(to frame: CGRect, primaryHeight: CGFloat) {
        let point = ScreenMath.flipY(CGPoint(x: frame.midX, y: frame.midY), primaryHeight: primaryHeight)
        CGWarpMouseCursorPosition(point)
    }

    private static func restoreCursor(_ point: CGPoint, primaryHeight: CGFloat) {
        CGWarpMouseCursorPosition(ScreenMath.flipY(point, primaryHeight: primaryHeight))
    }

    // MARK: - Alerts

    private static func permissionChoice() -> PermissionChoice {
        let alert = NSAlert()
        alert.messageText = "滚动截图需要辅助功能权限"
        alert.informativeText = "最丝滑的开源截屏软件要替你滚动页面，需要「辅助功能」权限。也可以在不开权限的情况下自己滚动页面。"
        alert.addButton(withTitle: "去授权")
        alert.addButton(withTitle: "手动滚动")
        alert.addButton(withTitle: "取消")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            Permissions.openAccessibility()
            return .openSettings
        case .alertSecondButtonReturn:
            return .manual
        default:
            return .cancel
        }
    }

    private static func presentFailure(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "滚动截图没有完成"
        alert.informativeText = message.isEmpty
            ? "请重试，或在菜单中选择「手动滚动」模式。"
            : message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}
