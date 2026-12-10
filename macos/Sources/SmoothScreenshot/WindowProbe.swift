import AppKit
import ApplicationServices
import CoreGraphics
import SmoothScreenshotKit

struct ListedWindow: Equatable, Sendable {
    var pid: pid_t
    var frame: CGRect
    var label: String
}

struct ProbedElement: @unchecked Sendable {
    // AXUIElement is a reference to a remote element. Hover resolves it on a
    // worker before handing the handle to the main thread for parent/child navigation.
    let element: AXUIElement
    let frame: CGRect
    let label: String
}

enum WindowProbe {
    static func windows(primaryHeight: CGFloat) -> [ListedWindow] {
        let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let blocked = Set(["Dock", "Window Server", "Control Center", "Notification Center", "SystemUIServer", "Spotlight"])
        var listed: [ListedWindow] = []
        for info in raw {
            let pid = pid_t(info[kCGWindowOwnerPID as String] as? Int32 ?? Int32(info[kCGWindowOwnerPID as String] as? Int ?? -1))
            if pid == getpid() || pid <= 0 { continue }
            let owner = info[kCGWindowOwnerName as String] as? String ?? ""
            if blocked.contains(owner) || owner.isEmpty { continue }
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            if layer != 0 { continue }
            guard let frame = cocoaFrame(info[kCGWindowBounds as String], primaryHeight: primaryHeight) else { continue }
            if frame.width < 48 || frame.height < 48 { continue }
            let title = info[kCGWindowName as String] as? String ?? ""
            let label = title.isEmpty ? owner : "\(owner)  \(title)"
            listed.append(ListedWindow(pid: pid, frame: frame, label: label))
        }
        return listed
    }

    static func frontmostFrame(primaryHeight: CGFloat) -> CGRect? {
        windows(primaryHeight: primaryHeight).first?.frame
    }

    /// Raise the exact window a long capture is targeting. Activating the app
    /// alone can put a different window of the same app in front.
    static func raise(_ window: ListedWindow, primaryHeight: CGFloat) {
        let app = AXUIElementCreateApplication(window.pid)
        guard let raw = attribute(app, kAXWindowsAttribute as String),
              let windows = raw as? [AXUIElement] else { return }
        for item in windows {
            guard let frame = cocoaFrame(item, primaryHeight: primaryHeight) else { continue }
            guard abs(frame.minX - window.frame.minX) < 4,
                  abs(frame.minY - window.frame.minY) < 4,
                  abs(frame.width - window.frame.width) < 4,
                  abs(frame.height - window.frame.height) < 4 else { continue }
            AXUIElementPerformAction(item, kAXRaiseAction as CFString)
            return
        }
    }

    static func element(at point: CGPoint, in window: ListedWindow, primaryHeight: CGFloat) -> ProbedElement? {
        let app = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        let location = ScreenMath.flipY(point, primaryHeight: primaryHeight)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(location.x), Float(location.y), &hit) == .success,
              let hit else { return nil }
        AXUIElementSetMessagingTimeout(hit, 0.2)
        guard let frame = cocoaFrame(hit, primaryHeight: primaryHeight),
              frame.width > 2, frame.height > 2, frame.contains(point) else { return nil }
        return ProbedElement(element: hit, frame: frame, label: describe(hit))
    }

    static func parent(of element: AXUIElement, primaryHeight: CGFloat) -> (AXUIElement, CGRect, String)? {
        guard let raw = attribute(element, kAXParentAttribute as String), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let parent = unsafeDowncast(raw, to: AXUIElement.self)
        guard let frame = cocoaFrame(parent, primaryHeight: primaryHeight), frame.width > 4, frame.height > 4 else { return nil }
        return (parent, frame, describe(parent))
    }

    static func child(of element: AXUIElement, containing point: CGPoint, primaryHeight: CGFloat) -> (AXUIElement, CGRect, String)? {
        guard let current = cocoaFrame(element, primaryHeight: primaryHeight) else { return nil }
        let currentArea = current.width * current.height
        let matches = children(element).compactMap { child -> (AXUIElement, CGRect, CGFloat)? in
            guard let frame = cocoaFrame(child, primaryHeight: primaryHeight), frame.contains(point) else { return nil }
            let area = frame.width * frame.height
            guard area + 1 < currentArea else { return nil }
            return (child, frame, area)
        }
        guard let chosen = matches.max(by: { $0.2 < $1.2 }) else { return nil }
        return (chosen.0, chosen.1, describe(chosen.0))
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        guard let raw = attribute(element, kAXChildrenAttribute as String) else { return [] }
        return raw as? [AXUIElement] ?? []
    }

    private static func describe(_ element: AXUIElement) -> String {
        let role = (attribute(element, kAXRoleAttribute as String) as? String ?? "元素").replacingOccurrences(of: "AX", with: "")
        let title = attribute(element, kAXTitleAttribute as String) as? String ?? ""
        return title.isEmpty ? role : "\(role)  \(title)"
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func cocoaFrame(_ element: AXUIElement, primaryHeight: CGFloat) -> CGRect? {
        guard let raw = attribute(element, "AXFrame"), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(unsafeDowncast(raw, to: AXValue.self), .cgRect, &rect) else { return nil }
        return ScreenMath.flipY(rect, primaryHeight: primaryHeight)
    }

    private static func cocoaFrame(_ any: Any?, primaryHeight: CGFloat) -> CGRect? {
        guard let dict = any as? [String: Any] else { return nil }
        func number(_ key: String) -> CGFloat? {
            if let value = dict[key] as? NSNumber { return CGFloat(truncating: value) }
            if let value = dict[key] as? CGFloat { return value }
            return nil
        }
        guard let x = number("X"), let y = number("Y"), let width = number("Width"), let height = number("Height") else { return nil }
        return ScreenMath.flipY(CGRect(x: x, y: y, width: width, height: height), primaryHeight: primaryHeight)
    }
}
