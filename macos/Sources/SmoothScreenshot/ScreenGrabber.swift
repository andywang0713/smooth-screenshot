import AppKit
import CoreGraphics
import Foundation
import SmoothScreenshotKit
import ScreenCaptureKit

struct ScreenShot {
    var screen: NSScreen
    var image: CGImage
}

enum GrabError: LocalizedError {
    case empty
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .empty:
            "没有截到画面。如果系统刚刚弹出权限请求，请勾选「最丝滑的开源截屏软件」后重新截一次。"
        case .failed(let message):
            message
        }
    }
}

@MainActor
enum ScreenGrabber {
    @MainActor
    private final class CaptureBatch {
        let screens: [NSScreen]
        let displays: [SCDisplay]
        let primaryHeight: CGFloat
        let includeCursor: Bool

        init(screens: [NSScreen], displays: [SCDisplay], primaryHeight: CGFloat, includeCursor: Bool) {
            self.screens = screens
            self.displays = displays
            self.primaryHeight = primaryHeight
            self.includeCursor = includeCursor
        }

        func capture(at index: Int) async throws -> CGImage {
            try await ScreenGrabber.capture(screens[index], displays: displays, primaryHeight: primaryHeight, includeCursor: includeCursor)
        }
    }

    static func grab(includeCursor: Bool) async throws -> [ScreenShot] {
        let screens = NSScreen.screens
        guard let primary = screens.first(where: { $0.frame.origin == .zero }) ?? screens.first else { throw GrabError.empty }
        let primaryHeight = primary.frame.height
        let displays: [SCDisplay]
        var firstError: String?
        do {
            displays = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true).displays
        } catch {
            displays = []
            firstError = error.localizedDescription
            AppLog.write("读取显示器列表失败 \(error.localizedDescription)")
        }
        AppLog.write("开始截屏 displays=\(displays.count) primaryH=\(primaryHeight)")
        let batch = CaptureBatch(screens: screens, displays: displays, primaryHeight: primaryHeight, includeCursor: includeCursor)
        let shots = await withTaskGroup(of: (Int, Result<CGImage, GrabError>).self) { group in
            for index in screens.indices {
                group.addTask {
                    do {
                        let image = try await batch.capture(at: index)
                        return (index, .success(image))
                    } catch {
                        return (index, .failure(.failed(error.localizedDescription)))
                    }
                }
            }
            var ordered = [ScreenShot?](repeating: nil, count: screens.count)
            for await (index, result) in group {
                let screen = screens[index]
                switch result {
                case .success(let image):
                    ordered[index] = ScreenShot(screen: screen, image: image)
                    AppLog.write("截到 \(AppLog.box(screen.frame)) 图像 \(image.width)x\(image.height)")
                case .failure(let error):
                    if firstError == nil { firstError = error.localizedDescription }
                    AppLog.write("这块屏幕没截到 \(AppLog.box(screen.frame)) \(error.localizedDescription)")
                }
            }
            return ordered.compactMap { $0 }
        }
        AppLog.write("截屏结束 成功 \(shots.count)/\(screens.count)")
        guard !shots.isEmpty else {
            throw GrabError.failed(firstError ?? "没有截到画面。")
        }
        return shots
    }

    static func crop(_ shot: ScreenShot, selection: CGRect) -> CGImage? {
        guard let pixels = ScreenMath.cropPixels(
            selection: selection,
            screen: shot.screen.frame,
            pixelWidth: shot.image.width,
            pixelHeight: shot.image.height
        ) else { return nil }
        return shot.image.cropping(to: pixels)
    }

    static func grab(screen: NSScreen, includeCursor: Bool) async throws -> CGImage {
        let displays = (try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false))?.displays ?? []
        let primary = NSScreen.screens.first { $0.frame.origin == .zero } ?? NSScreen.screens[0]
        return try await capture(screen, displays: displays, primaryHeight: primary.frame.height, includeCursor: includeCursor)
    }

    /// Reuse the filter during automatic sampling and keep all SmoothScreenshot controls out
    /// of the captured pixels without hiding and showing the progress panel.
    static func scrollingSource(screen: NSScreen) async throws -> @MainActor () async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let primary = NSScreen.screens.first { $0.frame.origin == .zero } ?? NSScreen.screens[0]
        guard let display = match(screen, displays: content.displays, primaryHeight: primary.frame.height) else { throw GrabError.empty }
        let ownApps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        guard !ownApps.isEmpty else { throw GrabError.failed("正在准备自动拼接画面") }
        let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
        let config = configuration(includeCursor: false, screen: screen)
        return { try await screenshot(filter: filter, config: config) }
    }

    /// 叠在屏幕上的预览用 1x 点阵，避免两块视网膜屏的原图像一直占着显存。
    static func preview(_ image: CGImage, pointSize: CGSize) -> NSImage {
        let width = max(1, Int(pointSize.width.rounded()))
        let height = max(1, Int(pointSize.height.rounded()))
        let scaled = downscale(image, width: width, height: height)
        return NSImage(cgImage: scaled, size: pointSize)
    }

    private static func capture(
        _ screen: NSScreen,
        displays: [SCDisplay],
        primaryHeight: CGFloat,
        includeCursor: Bool
    ) async throws -> CGImage {
        if let display = match(screen, displays: displays, primaryHeight: primaryHeight) {
            AppLog.write("已匹配显示器")
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = configuration(includeCursor: includeCursor, screen: screen)
            if let image = try? await screenshot(filter: filter, config: config) {
                if looksLike(image, screen: screen) { return image }
                AppLog.write("显示器截图尺寸不符 \(image.width)x\(image.height)，改用区域截图")
            } else {
                AppLog.write("按显示器截图失败，改用区域截图")
            }
        } else {
            AppLog.write("没有匹配到 SCDisplay，屏幕 \(AppLog.box(screen.frame)) 改用区域截图")
        }
        let cocoa = screen.frame
        let flipped = ScreenMath.flipY(cocoa, primaryHeight: primaryHeight)
        var fallback: CGImage?
        for rect in cocoa.equalTo(flipped) ? [cocoa] : [flipped, cocoa] {
            let config = configuration(includeCursor: includeCursor, screen: screen)
            if let image = try? await screenshot(rect: rect, config: config) {
                let matched = looksLike(image, screen: screen)
                AppLog.write("区域截图 \(AppLog.box(rect)) -> \(image.width)x\(image.height) 尺寸\(matched ? "符合" : "不符")")
                if matched { return image }
                fallback = fallback ?? image
            } else {
                AppLog.write("区域截图失败 \(AppLog.box(rect))")
            }
        }
        if let fallback { return fallback }
        throw GrabError.empty
    }

    private static func match(_ screen: NSScreen, displays: [SCDisplay], primaryHeight: CGFloat) -> SCDisplay? {
        if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            let id = CGDirectDisplayID(number.uint32Value)
            if let display = displays.first(where: { $0.displayID == id }) {
                return display
            }
        }
        let flipped = ScreenMath.flipY(screen.frame, primaryHeight: primaryHeight)
        return displays.first { same($0.frame, screen.frame) || same($0.frame, flipped) }
    }

    private static func same(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) < 4
            && abs(lhs.minY - rhs.minY) < 4
            && abs(lhs.width - rhs.width) < 4
            && abs(lhs.height - rhs.height) < 4
    }

    private static func looksLike(_ image: CGImage, screen: NSScreen) -> Bool {
        let expectedW = screen.frame.width * screen.backingScaleFactor
        let expectedH = screen.frame.height * screen.backingScaleFactor
        guard expectedW > 1, expectedH > 1 else { return false }
        let dw = abs(CGFloat(image.width) - expectedW) / expectedW
        let dh = abs(CGFloat(image.height) - expectedH) / expectedH
        return dw < 0.2 && dh < 0.2
    }

    private static func configuration(includeCursor: Bool, screen: NSScreen) -> SCScreenshotConfiguration {
        let config = SCScreenshotConfiguration()
        config.width = max(1, Int((screen.frame.width * screen.backingScaleFactor).rounded()))
        config.height = max(1, Int((screen.frame.height * screen.backingScaleFactor).rounded()))
        config.showsCursor = includeCursor
        config.dynamicRange = .sdr
        return config
    }

    private static func screenshot(filter: SCContentFilter, config: SCScreenshotConfiguration) async throws -> CGImage {
        let output = try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: config)
        guard let image = output.sdrImage ?? output.hdrImage else { throw GrabError.empty }
        return image
    }

    private static func screenshot(rect: CGRect, config: SCScreenshotConfiguration) async throws -> CGImage {
        let output = try await SCScreenshotManager.captureScreenshot(rect: rect, configuration: config)
        guard let image = output.sdrImage ?? output.hdrImage else { throw GrabError.empty }
        return image
    }

    private static func downscale(_ image: CGImage, width: Int, height: Int) -> CGImage {
        if image.width <= width && image.height <= height { return image }
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }
}
