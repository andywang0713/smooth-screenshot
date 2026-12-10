import CoreGraphics

public struct StitchResult: @unchecked Sendable {
    public let image: CGImage
    public let addedRows: Int
    public init(image: CGImage, addedRows: Int) { self.image = image; self.addedRows = addedRows }
}

/// Rows/columns that stay at the same screen position between two viewports:
/// a fixed header, a floating footer, a sidebar. They must not take part in
/// scroll registration, otherwise a wrong shift can still score well.
public struct StaticBands: Sendable, Equatable {
    /// Number of unchanged rows at the top of the viewport.
    public var top: Int
    /// Number of unchanged rows at the bottom of the viewport.
    public var bottom: Int
    /// Moving content starts at this column; columns to the left are static.
    public var left: Int
    /// Moving content ends at this column; columns to the right are static.
    public var right: Int

    public init(top: Int = 0, bottom: Int = 0, left: Int = 0, right: Int = 0) {
        self.top = top
        self.bottom = bottom
        self.left = left
        self.right = right
    }

    public static let none = StaticBands()
}

public enum NoMatchReason: String, Sendable, Equatable {
    case sizeMismatch
    case conversionFailed
    case blank
    /// Content moved backwards (or was already visible); nothing new to append.
    case notForward
    /// The frames are too repetitive/featureless to register unambiguously.
    case ambiguous
    /// In controlled-scroll mode the jump was larger than the viewport overlap.
    case tooFast
    case viewportTooSmall
}

public struct StitchStep: Sendable, Equatable {
    public let shift: Int
    public let seam: Int
    public let confidence: Double
    public let bands: StaticBands

    public init(shift: Int, seam: Int, confidence: Double, bands: StaticBands) {
        self.shift = shift
        self.seam = seam
        self.confidence = confidence
        self.bands = bands
    }
}

public enum StitchOutcome: Sendable, Equatable {
    case appended(StitchStep)
    case unchanged
    case noMatch(NoMatchReason)
}

public enum ImageStitcher {
    private struct SearchResult {
        let bestShift: Int
        let bestScore: Double
        let candidates: [(shift: Int, error: Double)]
    }

    /// Register two consecutive viewports. `expectedShift` is the scroll amount
    /// the driver asked for; when present the search starts in a narrow window
    /// around it and only falls back to the full range when that fails.
    public static func match(
        previous: CGImage,
        next: CGImage,
        expectedShift: Int? = nil,
        bands: StaticBands = .none
    ) -> StitchOutcome {
        guard previous.width == next.width, previous.height == next.height else {
            return .noMatch(.sizeMismatch)
        }
        guard let old = RGBAImage.from(previous), let new = RGBAImage.from(next) else {
            return .noMatch(.conversionFailed)
        }
        return match(old: old, new: new, expectedShift: expectedShift, bands: bands)
    }

    /// Same as `match(previous:next:)` but reuses pixels the caller already has.
    static func match(
        old: RGBAImage,
        new: RGBAImage,
        expectedShift: Int? = nil,
        bands: StaticBands = .none
    ) -> StitchOutcome {
        guard old.width == new.width, old.height == new.height else { return .noMatch(.sizeMismatch) }
        guard old.width > 0, old.height > 0 else { return .noMatch(.viewportTooSmall) }
        guard old.pixels != new.pixels else { return .unchanged }

        let sampled = sampleColumns(width: old.width)
        let changing = sampled.filter { columnChanges(old, new, x: $0) }
        let columns = changing.count >= 3 ? changing : sampled
        let oldTexture = informativeRows(old, columns: columns)
        let newTexture = informativeRows(new, columns: columns)
        let margin = min(40, old.height / 10)
        let detected = detectStaticBands(old, new, columns: columns)
        let scoring = scoringBands(expectedShift: expectedShift, supplied: bands, detected: detected, height: old.height)
        let directError = { (oldY: Int, newY: Int) in
            rowError(old, new, oldY: oldY, newY: newY, columns: columns)
        }
        let baseline = score(height: old.height, shift: 0, oldTexture: oldTexture,
                             newTexture: newTexture, margin: margin, bands: scoring, rowError: directError)
        guard baseline >= 0.6 else { return .unchanged }
        guard baseline.isFinite else { return .noMatch(.blank) }

        let minimumOverlap = max(12, min(96, old.height / 4))
        let limit = old.height - minimumOverlap - margin * 2
        guard limit > 0 else { return .noMatch(.viewportTooSmall) }
        let prior = expectedShift.flatMap { $0 > 0 ? $0 : nil }

        if let prior {
            let window = max(4, prior / 10)
            let lower = max(-limit, prior - window)
            let upper = min(limit, prior + window)
            if lower <= upper {
                let narrow = search(height: old.height, range: lower...upper,
                                    oldTexture: oldTexture, newTexture: newTexture,
                                    margin: margin, baseline: baseline, bands: scoring, rowError: directError)
                if acceptable(narrow, baseline: baseline),
                   let step = makeStep(narrow, old: old, new: new, columns: columns,
                                       reportBands: detected, scoringBands: scoring) {
                    return .appended(step)
                }
            }
        }

        let oldRows = SampledRows(old, columns: columns)
        let newRows = SampledRows(new, columns: columns)
        let full = search(height: old.height, range: -limit...limit,
                          oldTexture: oldTexture, newTexture: newTexture,
                          margin: margin, baseline: baseline, bands: scoring) { oldY, newY in
            oldRows.error(against: newRows, y: oldY, otherY: newY)
        }
        if acceptable(full, baseline: baseline),
           let step = makeStep(full, old: old, new: new, columns: columns,
                               reportBands: detected, scoringBands: scoring) {
            return .appended(step)
        }
        return classification(full, baseline: baseline, limit: limit, prior: prior != nil)
    }

    /// Compatibility path used by the current automatic sampler and editor.
    /// It keeps the historical full-image composition so existing callers and
    /// regression tests see the same bytes as before the refactor.
    public static func append(
        _ base: CGImage,
        _ next: CGImage,
        previousViewport: CGImage? = nil
    ) -> StitchResult? {
        guard base.width == next.width else { return nil }
        let previous = previousViewport ?? base.cropping(to: CGRect(
            x: 0,
            y: max(0, base.height - next.height),
            width: base.width,
            height: min(base.height, next.height)
        ))
        guard let previous, previous.width == next.width, previous.height == next.height else { return nil }

        let outcome = match(previous: previous, next: next)
        switch outcome {
        case .unchanged:
            return StitchResult(image: base, addedRows: 0)
        case .noMatch(.sizeMismatch), .noMatch(.conversionFailed):
            return nil
        case .noMatch:
            return StitchResult(image: base, addedRows: 0)
        case .appended(let step):
            guard let baseRGBA = RGBAImage.from(base),
                  let old = RGBAImage.from(previous),
                  let new = RGBAImage.from(next),
                  let composed = composeLegacy(base: baseRGBA, old: old, new: new, step: step),
                  let image = composed.cgImage() else { return nil }
            return StitchResult(image: image, addedRows: step.shift)
        }
    }

    // MARK: - Registration

    /// Pack the sampled RGB bytes once so every candidate shift can compare
    /// contiguous rows without walking the original Retina image again.
    private struct SampledRows {
        private let rowBytes: Int
        private let bytes: [UInt8]

        init(_ image: RGBAImage, columns: [Int]) {
            let height = image.height
            rowBytes = columns.count * 3
            var packed = [UInt8](repeating: 0, count: height * rowBytes)
            var output = 0
            for y in 0..<height {
                let start = y * image.width * 4
                for x in columns {
                    let offset = start + x * 4
                    packed[output] = image.pixels[offset]
                    packed[output + 1] = image.pixels[offset + 1]
                    packed[output + 2] = image.pixels[offset + 2]
                    output += 3
                }
            }
            bytes = packed
        }

        func error(against other: SampledRows, y: Int, otherY: Int) -> Double {
            let error = bytes.withUnsafeBufferPointer { lhs in
                other.bytes.withUnsafeBufferPointer { rhs in
                    let a = lhs.baseAddress!.advanced(by: y * rowBytes)
                    let b = rhs.baseAddress!.advanced(by: otherY * rowBytes)
                    var sum = 0
                    for index in 0..<rowBytes {
                        sum += abs(Int(a[index]) - Int(b[index]))
                    }
                    return sum
                }
            }
            return Double(error) / Double(rowBytes)
        }
    }

    private static func search(
        height: Int,
        range: ClosedRange<Int>,
        oldTexture: [Bool],
        newTexture: [Bool],
        margin: Int,
        baseline: Double,
        bands: StaticBands,
        rowError: (Int, Int) -> Double
    ) -> SearchResult {
        var bestScore = baseline
        var bestShift = 0
        var candidates: [(shift: Int, error: Double)] = []
        for shift in range where shift != 0 {
            let error = score(height: height, shift: shift, oldTexture: oldTexture,
                              newTexture: newTexture, margin: margin, bands: bands, rowError: rowError)
            candidates.append((shift, error))
            if error < bestScore { bestScore = error; bestShift = shift }
        }
        return SearchResult(bestShift: bestShift, bestScore: bestScore, candidates: candidates)
    }

    private static func acceptable(_ result: SearchResult, baseline: Double) -> Bool {
        guard result.bestShift > 0 else { return false }
        guard result.bestScore.isFinite else { return false }
        // Revisited content and ambiguous frames must not grow the image.
        guard result.bestScore <= 10, result.bestScore < baseline * 0.65 else { return false }
        guard result.bestScore < runnerUp(result) * 0.85 else { return false }
        return true
    }

    private static func runnerUp(_ result: SearchResult) -> Double {
        result.candidates
            .filter { abs($0.shift - result.bestShift) > 3 }
            .map(\.error)
            .min() ?? .infinity
    }

    private static func makeStep(
        _ result: SearchResult,
        old: RGBAImage,
        new: RGBAImage,
        columns: [Int],
        reportBands: StaticBands,
        scoringBands: StaticBands
    ) -> StitchStep? {
        let shift = result.bestShift
        guard shift > 0, result.bestScore <= 10 else { return nil }
        guard validate(old, new, shift: shift, columns: columns, fallbackScore: result.bestScore),
              let seam = cleanSeam(old, new, shift: shift, columns: columns, topBand: scoringBands.top) else {
            return nil
        }
        // Check every column before classifying side lanes. Sparse registration
        // samples can miss a one-pixel card border or punctuation at the right edge.
        var left = 0
        var right = old.width
        let moving = (0..<old.width).filter { columnChanges(old, new, x: $0) }
        if moving.count >= 3, let minX = moving.min(), let maxX = moving.max() {
            let padding = max(8, old.width / 40)
            left = max(0, minX - padding)
            right = min(old.width, maxX + padding + 1)
        }
        let confidence = max(0, min(1, 1 - result.bestScore / 10))
        return StitchStep(
            shift: shift,
            seam: seam,
            confidence: confidence,
            bands: StaticBands(
                top: max(reportBands.top, scoringBands.top),
                bottom: max(reportBands.bottom, scoringBands.bottom),
                left: left,
                right: right
            )
        )
    }

    private static func classification(
        _ result: SearchResult,
        baseline: Double,
        limit: Int,
        prior: Bool
    ) -> StitchOutcome {
        if result.bestScore.isInfinite { return .noMatch(.blank) }
        if prior {
            // Only call it "too fast" when the best forward candidate sits at
            // the edge of the search range, i.e. the frames likely have no
            // overlap. Otherwise the content itself is ambiguous (a fixed
            // overlay changed, a video frame, a blank band) and scrolling back
            // would just start an endless retry loop.
            if result.bestShift > 0, result.bestShift >= limit - 2 {
                return .noMatch(.tooFast)
            }
            return .noMatch(.ambiguous)
        }
        // Without a prior, a clearly backwards match means the user scrolled
        // up or content was already visible; that is not a lost overlap.
        if result.bestShift < -3 { return .noMatch(.notForward) }
        if result.bestShift <= 0 { return .noMatch(.notForward) }
        return .noMatch(.ambiguous)
    }

    private static func scoringBands(
        expectedShift: Int?,
        supplied: StaticBands,
        detected: StaticBands,
        height: Int
    ) -> StaticBands {
        // Bands are only trusted in controlled-scroll mode. In the legacy path
        // (`expectedShift == nil`) the score must stay byte-for-byte compatible.
        guard let expectedShift, expectedShift > 0 else { return StaticBands() }
        guard detected.top + detected.bottom <= height / 2,
              height - detected.top - detected.bottom >= 24 else { return StaticBands() }
        return StaticBands(
            top: max(detected.top, supplied.top),
            bottom: max(detected.bottom, supplied.bottom)
        )
    }

    private static func detectStaticBands(_ old: RGBAImage, _ new: RGBAImage, columns: [Int]) -> StaticBands {
        let height = old.height
        let maxBand = height / 3
        guard maxBand >= 6 else { return .none }
        let minimumRun = max(6, min(24, height / 20))
        func same(_ y: Int) -> Bool {
            rowError(old, new, oldY: y, newY: y, columns: columns) <= 1
        }
        var top = 0
        while top < maxBand, same(top) { top += 1 }
        var bottom = 0
        while bottom < maxBand, same(height - 1 - bottom) { bottom += 1 }
        if top < minimumRun { top = 0 }
        if bottom < minimumRun { bottom = 0 }
        guard top + bottom <= height / 2, height - top - bottom >= 24 else { return .none }
        return StaticBands(top: top, bottom: bottom)
    }

    private static func sampleColumns(width: Int) -> [Int] {
        if width <= 64 { return Array(0..<width) }
        return (0..<64).map { width / 40 + (width * 38 / 40 - 1) * $0 / 63 }
    }

    private static func columnChanges(_ old: RGBAImage, _ new: RGBAImage, x: Int) -> Bool {
        var count = 0
        for y in stride(from: 1, to: old.height - 1, by: max(1, old.height / 160)) {
            let i = (y * old.width + x) * 4
            if (0..<3).contains(where: { abs(Int(old.pixels[i + $0]) - Int(new.pixels[i + $0])) > 3 }) { count += 1 }
            if count >= 3 { return true }
        }
        return false
    }

    private static func gray(_ image: RGBAImage, _ x: Int, _ y: Int) -> Int {
        let i = (y * image.width + x) * 4
        return (Int(image.pixels[i]) * 77 + Int(image.pixels[i + 1]) * 150 + Int(image.pixels[i + 2]) * 29) >> 8
    }

    private static func validate(
        _ old: RGBAImage,
        _ new: RGBAImage,
        shift: Int,
        columns: [Int],
        fallbackScore: Double
    ) -> Bool {
        var tested = 0, matched = 0
        let start = max(3, old.height / 10), end = old.height - shift - max(3, old.height / 10)
        guard end > start else { return false }
        for y in stride(from: start, to: end, by: max(1, (end - start) / 64)) {
            for x in columns where x >= 2 && x + 2 < old.width {
                let a = gray(old, x, y + shift), b = gray(new, x, y)
                let edge = max(abs(a - gray(old, x + 1, y + shift)), abs(a - gray(old, x, y + shift - 1)),
                               abs(b - gray(new, x + 1, y)), abs(b - gray(new, x, y - 1)))
                guard edge > 12 else { continue }
                tested += 1
                var error = 0
                for dy in -1...1 { for dx in -1...1 {
                    error += abs(gray(old, x + dx, y + shift + dy) - gray(new, x + dx, y + dy))
                } }
                if error <= 9 * 18 { matched += 1 }
            }
        }
        return tested < 8 ? fallbackScore < 0.5 : matched * 100 >= tested * 65
    }

    private static func cleanSeam(
        _ old: RGBAImage,
        _ new: RGBAImage,
        shift: Int,
        columns: [Int],
        topBand: Int = 0
    ) -> Int? {
        let start = max(shift + max(2, old.height / 10), old.height / 3, topBand + 2)
        let end = min(old.height - 2, old.height * 3 / 4)
        guard start <= end else { return nil }
        let preferred = old.height * 11 / 20
        var best = start, bestCost = Double.infinity
        for y in start...end {
            var ink = 0.0
            for dy in -1...1 {
                ink += rowError(old, old, oldY: y + dy, newY: y + dy - 1, columns: columns)
                ink += rowError(new, new, oldY: y - shift + dy, newY: y - shift + dy - 1, columns: columns)
            }
            let cost = rowError(old, new, oldY: y, newY: y - shift, columns: columns) * 4 + ink + Double(abs(y - preferred)) * 0.005
            if cost < bestCost { bestCost = cost; best = y }
        }
        return best
    }

    private static func informativeRows(_ image: RGBAImage, columns: [Int]) -> [Bool] {
        (0..<image.height).map { y in
            let neighbor = y == 0 ? min(1, image.height - 1) : y - 1
            return columns.contains { x in
                let a = (y * image.width + x) * 4
                let b = (neighbor * image.width + x) * 4
                return image.pixels[a] != image.pixels[b] || image.pixels[a + 1] != image.pixels[b + 1] || image.pixels[a + 2] != image.pixels[b + 2]
            }
        }
    }

    private static func score(
        height: Int,
        shift: Int,
        oldTexture: [Bool],
        newTexture: [Bool],
        margin: Int,
        bands: StaticBands,
        rowError: (Int, Int) -> Double
    ) -> Double {
        let start = max(margin, margin - shift, bands.top)
        let end = min(height - margin, height - margin - shift, height - bands.bottom)
        guard end - start >= 8 else { return .infinity }
        let count = min(32, end - start)
        var errors: [Double] = []
        for index in 0..<count {
            let y = start + (end - start - 1) * index / max(1, count - 1)
            if oldTexture[y + shift] || newTexture[y] {
                errors.append(rowError(y + shift, y))
            }
        }
        guard errors.count >= min(4, count) else { return .infinity }
        errors.sort()
        let retained = max(1, errors.count * 4 / 5)
        return errors.prefix(retained).reduce(0, +) / Double(retained)
    }

    private static func rowError(_ old: RGBAImage, _ new: RGBAImage, oldY: Int, newY: Int, columns: [Int]) -> Double {
        var error = 0
        for x in columns {
            let a = (oldY * old.width + x) * 4
            let b = (newY * new.width + x) * 4
            for c in 0..<3 { error += abs(Int(old.pixels[a + c]) - Int(new.pixels[b + c])) }
        }
        return Double(error) / Double(max(1, columns.count * 3))
    }

    // MARK: - Composition (legacy full-image path)

    private static func composeLegacy(
        base: RGBAImage,
        old: RGBAImage,
        new: RGBAImage,
        step: StitchStep
    ) -> RGBAImage? {
        let retained = base.height - old.height + step.seam
        let nextStart = step.seam - step.shift
        let outHeight = base.height + step.shift
        guard retained >= 0, retained <= base.height,
              nextStart >= 0, nextStart <= new.height,
              outHeight >= retained else { return nil }
        var pixels = [UInt8](repeating: 0, count: base.width * outHeight * 4)
        copyRows(base, start: 0, count: retained, into: &pixels, destY: 0)
        copyRows(new, start: nextStart, count: new.height - nextStart, into: &pixels, destY: retained)
        preserveSidebars(base, firstHeight: old.height, from: retained, outputHeight: outHeight,
                         left: step.bands.left, right: step.bands.right, into: &pixels)
        return RGBAImage(width: base.width, height: outHeight, pixels: pixels)
    }

    private static func preserveSidebars(
        _ base: RGBAImage,
        firstHeight: Int,
        from start: Int,
        outputHeight: Int,
        left: Int,
        right: Int,
        into output: inout [UInt8]
    ) {
        guard left > 0 || right < base.width else { return }
        for x in 0..<base.width where x < left || x >= right {
            var bins: [Int: (count: Int, offset: Int)] = [:]
            for y in stride(from: 0, to: firstHeight, by: max(1, firstHeight / 128)) {
                let i = (y * base.width + x) * 4
                let key = (Int(base.pixels[i]) / 8 << 10) | (Int(base.pixels[i + 1]) / 8 << 5) | (Int(base.pixels[i + 2]) / 8)
                bins[key] = ((bins[key]?.count ?? 0) + 1, i)
            }
            let background = bins.values.max { $0.count < $1.count }?.offset ?? x * 4
            for y in start..<outputHeight {
                let src = y < firstHeight ? (y * base.width + x) * 4 : background
                let dst = (y * base.width + x) * 4
                for channel in 0..<4 { output[dst + channel] = base.pixels[src + channel] }
            }
        }
    }

    private static func copyRows(_ image: RGBAImage, start: Int, count: Int, into output: inout [UInt8], destY: Int) {
        guard count > 0 else { return }
        let bytes = image.width * 4
        let source = start * bytes..<(start + count) * bytes
        output.replaceSubrange(destY * bytes..<(destY + count) * bytes, with: image.pixels[source])
    }
}
