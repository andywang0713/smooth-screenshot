import AppKit
import ApplicationServices
import CoreGraphics

enum Permissions {
    /// 系统设置里开关已经打开时，这个预检仍可能返回 false。不能用它决定能不能截图。
    static func screenCapturePreflight() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    static func accessibilityTrusted(prompt: Bool) -> Bool {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static func openScreenCapture() {
        open([
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
        ])
    }

    static func openAccessibility() {
        open([
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
        ])
    }

    private static func open(_ urls: [String]) {
        for item in urls {
            if let url = URL(string: item), NSWorkspace.shared.open(url) { return }
        }
    }
}
