import CoreGraphics
import Foundation

/// 只在内存里留最近几张，方便截图时翻看。不写硬盘。
@MainActor
final class HistoryStore {
    static let shared = HistoryStore()
    private var images: [CGImage] = []
    private var cursor: Int?
    private let limit = 5

    private init() {
        ImageFiles.removeSupportDirectory("history")
        ImageFiles.removeSupportDirectory("clipboard")
    }

    func resetCursor() { cursor = nil }

    func add(_ image: CGImage) {
        images.append(image)
        if images.count > limit {
            images.removeFirst(images.count - limit)
        }
        cursor = nil
    }

    func step(_ delta: Int) -> CGImage? {
        guard !images.isEmpty else { return nil }
        if let cursor {
            self.cursor = (cursor + delta + images.count) % images.count
        } else {
            cursor = images.count - 1
        }
        guard let cursor else { return nil }
        return images[cursor]
    }
}
