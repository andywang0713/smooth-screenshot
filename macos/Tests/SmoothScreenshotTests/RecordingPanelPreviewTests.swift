import AppKit
import SwiftUI
import XCTest
@testable import SmoothScreenshot

final class RecordingPanelPreviewTests: XCTestCase {
    @MainActor
    func testRenderRecordingPanelWithSavedTranscript() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = RecordingLibrary(root: root)
        var project = RecordingProject(title: "英语学习与会议记录")
        var take = RecordingTake()
        take.completed = true; take.duration = 126
        take.transcript = "Let's review the project plan.\nWe will save the recording locally and prepare for tomorrow's meeting."
        take.translation = "我们来回顾一下项目计划。\n录音会保存在本地，并为明天的会议做好准备。"
        project.takes = [take]
        try library.save(project)
        let model = RecordingModel(library: library)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1120, height: 720), styleMask: .borderless, backing: .buffered, defer: false)
        window.alphaValue = 0; window.ignoresMouseEvents = true
        let host = NSHostingView(rootView: RecordingPanelView(model: model))
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 20_000)
    }
}
