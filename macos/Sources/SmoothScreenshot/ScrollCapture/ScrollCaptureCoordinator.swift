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

    static func run(frame: CGRect, mode requested: ScrollCaptureMode) async -> ScrollCaptureResult? {
        guard let screen = screen(containing: frame) else { return nil }
        let primaryHeight = primaryHeight()
        let target = window(under: frame, primaryHeight: primaryHeight)
        var mode = requested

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

        let hud = ScrollCaptureHUD()
        defer {
            hud.onFinish = {}
            hud.onCancel = {}
            hud.close()
        }

        let sampler = ViewportSampler(screen: screen, frame: frame)
        var lastStatus = ""
        func report(_ text: String) {
            lastStatus = text
            hud.update(text)
        }

        func makeSession(_ mode: ScrollCaptureMode) -> ScrollCaptureSession {
            let driver: ScrollDriver? = mode == .automatic ? EventScrollDriver() : nil
            let onPreview: ((CGImage) -> Void)?
            if mode == .manual {
                onPreview = { image in hud.updatePreview(image) }
            } else {
                onPreview = nil
            }
            let session = ScrollCaptureSession(
                source: sampler, targetFrame: frame, driver: driver,
                status: report, onPreview: onPreview
            )
            hud.onFinish = { session.requestFinish() }
            hud.onCancel = { [weak hud] in
                session.requestCancel()
                hud?.close()
            }
            return session
        }

        let session = makeSession(mode)
        hud.show(on: screen, selection: frame, mode: mode)
        do {
            try await sampler.prepare()
        } catch {
            if !session.isCancelled {
                AppLog.write("长图采集源创建失败 \(error.localizedDescription)")
                hud.close()
                presentFailure(error.localizedDescription)
            }
            return nil
        }
        guard !session.isCancelled else { return nil }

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
        let result = await session.run()

        if result == nil, mode == .automatic, !session.isCancelled {
            AppLog.write("自动滚动失败，切换手动滚动：\(lastStatus)")
            let manual = makeSession(.manual)
            hud.showManual(on: screen, selection: frame)
            hud.makeKey()
            let manualResult = await manual.run()
            if manualResult == nil, !manual.isCancelled {
                hud.close()
                presentFailure(lastStatus)
            }
            return manualResult
        }

        if result == nil, !session.isCancelled {
            hud.close()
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
        alert.addButton(withTitle: "手动长图")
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
            ? "请重试，或选择「手动长图」。"
            : message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}
