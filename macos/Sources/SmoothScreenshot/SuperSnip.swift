import AppKit
import SmoothScreenshotKit

@MainActor
final class SuperSnip {
    static let shared = SuperSnip()
    private var monitors: [Any] = []
    private var start: CGPoint?
    private var current: CGPoint?
    private var armed = false
    private var windows: [NSWindow] = []
    private var monitorsInstalled = false
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?

    func install() {
        if tap == nil { installTap() }
        if tap == nil, !monitorsInstalled { installMonitors() }
    }

    func uninstall() {
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tapSource = nil
        tap = nil
        removeMonitors()
        clear()
    }

    /// The opt-in gesture reserves the Command mouse sequence until mouse-up.
    private func installTap() {
        guard tap == nil else { return }
        let mask = CGEventMask(1) << CGEventMask(CGEventType.leftMouseDown.rawValue)
            | CGEventMask(1) << CGEventMask(CGEventType.leftMouseDragged.rawValue)
            | CGEventMask(1) << CGEventMask(CGEventType.leftMouseUp.rawValue)
        guard let created = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, _ in
                guard Thread.isMainThread else { return Unmanaged.passUnretained(event) }
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    MainActor.assumeIsolated { SuperSnip.shared.reenableTap() }
                    return Unmanaged.passUnretained(event)
                }
                let command = event.flags.contains(.maskCommand)
                let quartz = event.location
                let swallow = MainActor.assumeIsolated { SuperSnip.shared.consume(type, command: command, quartz: quartz) }
                return swallow ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: nil
        ) else {
            AppLog.write("超级截屏事件拦截没装上，请在辅助功能里允许最丝滑的开源截屏软件")
            return
        }
        tap = created
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0)
        tapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: created, enable: true)
        removeMonitors()
        AppLog.write("超级截屏改为按住 Command 拖拽")
    }

    private func reenableTap() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: true)
        AppLog.write("超级截屏事件拦截被系统暂停，已重新打开")
    }

    private func installMonitors() {
        monitorsInstalled = true
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp], handler: { [weak self] event in
            _ = MainActor.assumeIsolated { self?.consume(Self.cgType(event.type), command: event.modifierFlags.contains(.command), cocoa: NSEvent.mouseLocation) }
        }) {
            monitors.append(monitor)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp], handler: { [weak self] event in
            let handled = MainActor.assumeIsolated { self?.consume(Self.cgType(event.type), command: event.modifierFlags.contains(.command), cocoa: NSEvent.mouseLocation) ?? false }
            return handled ? nil : event
        }) {
            monitors.append(monitor)
        }
    }

    private func removeMonitors() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        monitorsInstalled = false
    }

    private static func cgType(_ type: NSEvent.EventType) -> CGEventType {
        switch type {
        case .leftMouseDown: .leftMouseDown
        case .leftMouseDragged: .leftMouseDragged
        case .leftMouseUp: .leftMouseUp
        default: .null
        }
    }

    @discardableResult
    private func consume(_ type: CGEventType, command: Bool, quartz: CGPoint) -> Bool {
        consume(type, command: command, cocoa: Self.cocoa(from: quartz))
    }

    @discardableResult
    private func consume(_ type: CGEventType, command: Bool, cocoa: CGPoint) -> Bool {
        let tracking = start != nil
        guard !AppController.shared.isCapturing else {
            if type == .leftMouseUp { clear() }
            return false
        }
        guard command || tracking else { return false }
        switch type {
        case .leftMouseDown:
            guard command else { return false }
            start = cocoa
            current = cocoa
            armed = false
            return true
        case .leftMouseDragged:
            guard let start else { return false }
            current = cocoa
            if hypot(cocoa.x - start.x, cocoa.y - start.y) > 6 {
                armed = true
                show(from: start, to: cocoa)
            }
            return true
        case .leftMouseUp:
            guard let start else { return false }
            let rect = CGRect(
                x: min(start.x, cocoa.x),
                y: min(start.y, cocoa.y),
                width: abs(cocoa.x - start.x),
                height: abs(cocoa.y - start.y)
            )
            let snip = armed && rect.width > 8 && rect.height > 8
            clear()
            guard snip else { return true }
            AppLog.write("超级截屏 \(AppLog.box(rect))")
            AppController.shared.snip(rect: rect)
            return true
        default:
            return false
        }
    }

    private static func cocoa(from quartz: CGPoint) -> CGPoint {
        let height = (NSScreen.screens.first { $0.frame.origin == .zero } ?? NSScreen.screens.first)?.frame.height ?? 0
        return ScreenMath.flipY(quartz, primaryHeight: height)
    }

    private func show(from start: CGPoint, to end: CGPoint) {
        if windows.isEmpty {
            for screen in NSScreen.screens {
                let window = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
                window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                window.isOpaque = false
                window.backgroundColor = .clear
                window.ignoresMouseEvents = true
                window.hasShadow = false
                window.setFrame(screen.frame, display: true)
                let view = SuperSnipView(frame: NSRect(origin: .zero, size: screen.frame.size))
                view.owner = self
                window.contentView = view
                window.orderFrontRegardless()
                windows.append(window)
            }
        }
        current = end
        self.start = start
        windows.forEach { $0.contentView?.needsDisplay = true }
    }

    fileprivate func selection(in window: NSWindow) -> CGRect? {
        guard let start, let current else { return nil }
        let rect = CGRect(
            x: min(start.x, current.x),
            y: min(start.y, current.y),
            width: abs(current.x - start.x),
            height: abs(current.y - start.y)
        )
        return window.convertFromScreen(rect)
    }

    private func clear() {
        start = nil
        current = nil
        armed = false
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
    }
}

private final class SuperSnipView: NSView {
    weak var owner: SuperSnip?
    override func draw(_ dirtyRect: NSRect) {
        guard let window, let rect = MainActor.assumeIsolated({ owner?.selection(in: window) }), rect.width > 1 else { return }
        NSColor.black.withAlphaComponent(0.25).setFill()
        bounds.fill()
        NSColor.clear.setFill()
        rect.fill(using: .copy)
        NSColor.white.setStroke()
        NSBezierPath(rect: rect).stroke()
    }
}
