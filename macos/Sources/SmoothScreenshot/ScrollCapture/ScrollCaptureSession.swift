import CoreGraphics
import Foundation
import SmoothScreenshotKit

struct ScrollGap: Sendable, Equatable {
    var screen: Int
    var reason: String
}

enum ScrollCaptureOutcome: String, Sendable {
    case reachedBottom
    case maxHeight
    case maxDuration
    case userFinished
    case driverFailed
}

struct ScrollCaptureResult {
    let image: CGImage
    let screens: Int
    let targetFrame: CGRect
    let gaps: [ScrollGap]
    let outcome: ScrollCaptureOutcome
}

enum ScrollCaptureError: LocalizedError {
    case syntheticScrollIgnored
    case noFrames
    case targetNotScrollable

    var errorDescription: String? {
        switch self {
        case .syntheticScrollIgnored:
            "这个窗口没有响应自动滚动。请改用「手动长图」，或先给最丝滑的开源截屏软件打开辅助功能权限。"
        case .noFrames:
            "没有采集到画面。请检查屏幕录制权限后重试。"
        case .targetNotScrollable:
            "选中的区域似乎不是可滚动内容。请重新框选滚动区域。"
        }
    }
}

struct ScrollCalibration {
    let direction: Int
    let pixelsPerUnit: Double
}

struct ScrollCaptureConfiguration {
    var stepRatio: Double = 0.6
    var probeUnits: Int = 120
    var settleQuietFrames = 2
    var settleIntervalMs = 60
    var settleTimeoutMs = 900
    var maxScreens = 40
    var maxPixels = 32_000
    var maxDuration: TimeInterval = 90
    var manualPollMs = 200
    /// Test hook; 0 means unlimited.
    var maxFrames = 0
    var recoveryAttempts = 2

    static let standard = ScrollCaptureConfiguration()
}

@MainActor
protocol ScrollCaptureSource {
    func capture() async throws -> CGImage
    func signature(_ image: CGImage) -> UInt64
}

@MainActor
protocol ScrollDriver: AnyObject {
    /// Post a signed wheel delta. Positive/negative is resolved by calibration.
    func scroll(units: Int) async
}

/// Testable scroll-capture loop. UI, permissions and window activation live in
/// `ScrollCaptureCoordinator`; this type only knows how to capture, scroll,
/// settle and append.
@MainActor
final class ScrollCaptureSession {
    private let source: ScrollCaptureSource
    private let driver: ScrollDriver?
    private let config: ScrollCaptureConfiguration
    private let targetFrame: CGRect
    private let status: (String) -> Void
    private let onPreview: ((CGImage) -> Void)?

    private var finishRequested = false
    private var cancelRequested = false
    private var frames = 0
    private var screens = 1
    private var height = 0

    init(
        source: ScrollCaptureSource,
        targetFrame: CGRect,
        driver: ScrollDriver?,
        config: ScrollCaptureConfiguration = .standard,
        status: @escaping (String) -> Void = { _ in },
        onPreview: ((CGImage) -> Void)? = nil
    ) {
        self.source = source
        self.targetFrame = targetFrame
        self.driver = driver
        self.config = config
        self.status = status
        self.onPreview = onPreview
    }

    func requestFinish() { finishRequested = true }
    func requestCancel() { cancelRequested = true }
    var isCancelled: Bool { cancelRequested }

    func run() async -> ScrollCaptureResult? {
        guard !cancelRequested else { return nil }
        do {
            let first = try await settledCapture()
            guard !cancelRequested, let composer = LongImageComposer(first: first) else { return nil }
            let box = ComposerBox(composer)
            screens = 1
            height = first.height

            let result: (ScrollCaptureOutcome, [ScrollGap])
            if let driver {
                result = try await runAutomatic(composer: box, driver: driver, first: first)
            } else {
                result = await runManual(composer: box, first: first)
            }
            guard !cancelRequested, let image = await finalImage(box) else { return nil }
            return ScrollCaptureResult(
                image: image,
                screens: screens,
                targetFrame: targetFrame,
                gaps: result.1,
                outcome: result.0
            )
        } catch {
            status(error.localizedDescription)
            return nil
        }
    }

    // MARK: - Automatic

    private func runAutomatic(
        composer: ComposerBox,
        driver: ScrollDriver,
        first: CGImage
    ) async throws -> (ScrollCaptureOutcome, [ScrollGap]) {
        let calibration = try await calibrate(composer: composer, driver: driver)
        let viewportHeight = max(1, first.height)
        let desiredStep = max(120, min(
            Int((Double(viewportHeight) * config.stepRatio).rounded()),
            max(120, viewportHeight - 120)
        ))
        var targetStep = desiredStep
        var ratio = max(0.01, calibration.pixelsPerUnit)
        var units = unitsFor(targetStep, ratio: ratio)
        var gaps: [ScrollGap] = []
        var noProgress = 0
        var recoveries = 0
        var pendingGap = false
        let started = Date()
        var outcome: ScrollCaptureOutcome = .userFinished

        loop: while !finishRequested, !cancelRequested {
            if screens >= config.maxScreens || height >= config.maxPixels {
                outcome = .maxHeight
                break
            }
            if Date().timeIntervalSince(started) > config.maxDuration {
                outcome = .maxDuration
                break
            }
            if config.maxFrames > 0, frames >= config.maxFrames { break }
            frames += 1

            await driver.scroll(units: calibration.direction * units)
            guard !finishRequested, !cancelRequested else { break }
            guard let next = try? await settledCapture() else {
                outcome = .driverFailed
                break
            }

            switch await append(next, expectedShift: targetStep, composer: composer) {
            case .appended(let step):
                note(step)
                noProgress = 0
                recoveries = 0
                if pendingGap {
                    gaps.removeLast()
                    pendingGap = false
                }
                let denominator = Double(max(1, abs(units)))
                ratio = max(0.01, ratio * 0.6 + (Double(step.shift) / denominator) * 0.4)
                units = unitsFor(targetStep, ratio: ratio)
                status("自动滚动 · \(screens) 屏 · \(height) px")

            case .unchanged:
                noProgress += 1
                if noProgress >= 2 {
                    outcome = .reachedBottom
                    break loop
                }
                status("正在确认页面底部…")

            case .noMatch(.tooFast):
                if !pendingGap {
                    gaps.append(ScrollGap(screen: screens + 1, reason: "滚动过快，可能缺失一段"))
                    pendingGap = true
                }
                AppLog.write("自动长图 配准失败 tooFast 屏=\(screens + 1) 高度=\(height) 步长=\(targetStep) units=\(units)")
                guard recoveries < config.recoveryAttempts else {
                    outcome = .driverFailed
                    status("已拼 \(screens) 屏 · 无法继续配准，保留已拼内容")
                    break loop
                }
                recoveries += 1
                status("已拼 \(screens) 屏 · 第 \(screens + 1) 屏回退重试（\(recoveries)/\(config.recoveryAttempts)）…")
                await driver.scroll(units: -calibration.direction * units)
                _ = try? await settledCapture()
                targetStep = max(80, targetStep * 3 / 4)
                units = unitsFor(targetStep, ratio: ratio)

            case .noMatch(let reason):
                AppLog.write("自动长图 配准失败 \(reason.rawValue) 屏=\(screens + 1) 高度=\(height) 步长=\(targetStep)")
                if reason != .notForward {
                    gaps.append(ScrollGap(screen: screens + 1, reason: "画面无法配准（\(reason.rawValue)）"))
                }
                outcome = .driverFailed
                status("已拼 \(screens) 屏 · 这一屏无法配准，保留已拼内容")
                break loop
            }
        }
        return (outcome, gaps)
    }

    private func calibrate(composer: ComposerBox, driver: ScrollDriver) async throws -> ScrollCalibration {
        let probe = max(20, config.probeUnits)

        // Probe in the natural direction first.
        await driver.scroll(units: probe)
        guard let forwardFrame = try? await settledCapture() else {
            throw ScrollCaptureError.noFrames
        }
        switch await append(forwardFrame, expectedShift: nil, composer: composer) {
        case .appended(let step):
            note(step)
            return ScrollCalibration(
                direction: 1,
                pixelsPerUnit: max(0.01, Double(step.shift) / Double(probe))
            )
        case .noMatch(.notForward):
            // The probe scrolled the content down. Undo it, then try the other sign.
            await driver.scroll(units: -probe)
            _ = try? await settledCapture()
        case .noMatch(.tooFast), .noMatch(.ambiguous), .noMatch(.blank):
            await driver.scroll(units: -probe)
            _ = try? await settledCapture()
        case .unchanged:
            break
        case .noMatch:
            break
        }

        await driver.scroll(units: -probe)
        guard let backwardFrame = try? await settledCapture() else {
            throw ScrollCaptureError.noFrames
        }
        switch await append(backwardFrame, expectedShift: nil, composer: composer) {
        case .appended(let step):
            note(step)
            return ScrollCalibration(
                direction: -1,
                pixelsPerUnit: max(0.01, Double(step.shift) / Double(probe))
            )
        default:
            throw ScrollCaptureError.syntheticScrollIgnored
        }
    }

    private func unitsFor(_ pixels: Int, ratio: Double) -> Int {
        let raw = Int((Double(pixels) / max(0.01, ratio)).rounded())
        return min(20_000, max(1, raw))
    }

    // MARK: - Manual

    private func runManual(
        composer: ComposerBox,
        first: CGImage
    ) async -> (ScrollCaptureOutcome, [ScrollGap]) {
        var gaps: [ScrollGap] = []
        var lastSignature = source.signature(first)
        await publishPreview(composer)
        status("在选区内向下滚动，截够后点「完成」。")
        let started = Date()
        var outcome: ScrollCaptureOutcome = .userFinished

        while !finishRequested, !cancelRequested {
            if screens >= config.maxScreens || height >= config.maxPixels {
                outcome = .maxHeight
                break
            }
            if Date().timeIntervalSince(started) > config.maxDuration {
                outcome = .maxDuration
                break
            }
            if config.maxFrames > 0, frames >= config.maxFrames { break }
            frames += 1

            if config.manualPollMs > 0 {
                try? await Task.sleep(for: .milliseconds(config.manualPollMs))
            } else {
                await Task.yield()
            }
            guard !finishRequested, !cancelRequested else { break }
            guard let next = try? await source.capture() else { continue }
            let signature = source.signature(next)
            guard signature != lastSignature else { continue }
            lastSignature = signature

            switch await append(next, expectedShift: nil, composer: composer) {
            case .appended(let step):
                if gaps.last?.screen == screens + 1 { gaps.removeLast() }
                note(step)
                await publishPreview(composer)
                status("已拼 \(screens) 段 · \(height) px")
            case .noMatch(.ambiguous), .noMatch(.tooFast):
                if gaps.last?.screen != screens + 1 {
                    gaps.append(ScrollGap(screen: screens + 1, reason: "滚动过快，可能缺失一段"))
                }
                status("请往回滚一点，让画面重新接上")
            case .unchanged, .noMatch:
                break
            }
        }
        return (outcome, gaps)
    }

    // MARK: - Composer / settle

    private func note(_ step: StitchStep) {
        screens += 1
        height += step.shift
    }

    private func append(_ next: CGImage, expectedShift: Int?, composer: ComposerBox) async -> StitchOutcome {
        let image = ImageBox(next)
        return await Task.detached(priority: .userInitiated) {
            composer.composer.append(image.image, expectedShift: expectedShift)
        }.value
    }

    private func finalImage(_ composer: ComposerBox) async -> CGImage? {
        let boxed = await Task.detached(priority: .userInitiated) {
            composer.composer.makeImage().map(ImageBox.init)
        }.value
        return boxed?.image
    }

    private func publishPreview(_ composer: ComposerBox) async {
        guard let onPreview, !cancelRequested else { return }
        let boxed = await Task.detached(priority: .userInitiated) {
            composer.composer.makePreview(maxWidth: 460, maxHeight: 660).map(ImageBox.init)
        }.value
        if let boxed, !cancelRequested { onPreview(boxed.image) }
    }

    private func settledCapture() async throws -> CGImage {
        var last = try await source.capture()
        guard config.settleQuietFrames > 0, config.settleTimeoutMs > 0 else { return last }
        var signature = source.signature(last)
        var quiet = 0
        let deadline = Date().addingTimeInterval(Double(config.settleTimeoutMs) / 1000)
        while Date() < deadline, !finishRequested, !cancelRequested {
            if config.settleIntervalMs > 0 {
                try await Task.sleep(for: .milliseconds(config.settleIntervalMs))
            } else {
                await Task.yield()
            }
            let next = try await source.capture()
            let nextSignature = source.signature(next)
            if nextSignature == signature {
                quiet += 1
            } else {
                quiet = 0
            }
            last = next
            signature = nextSignature
            if quiet >= config.settleQuietFrames { break }
        }
        return last
    }
}

/// The composer is non-Sendable and owns mutable pixel storage. The session
/// awaits every operation, so exactly one detached task touches it at a time.
private final class ComposerBox: @unchecked Sendable {
    let composer: LongImageComposer
    init(_ composer: LongImageComposer) { self.composer = composer }
}
