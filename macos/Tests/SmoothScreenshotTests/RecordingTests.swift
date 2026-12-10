import AVFoundation
import XCTest
@testable import SmoothScreenshot

final class RecordingTests: XCTestCase {
    func testProjectsAndTranscriptsSurviveReloadWithMultilineText() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = RecordingLibrary(root: root)
        var first = RecordingProject(title: "英语课程\n会议记录")
        var take = RecordingTake()
        take.duration = 72.5; take.completed = true; take.transcript = "Hello world\nsecond line"
        take.translation = "你好 世界\n第二行"; take.transcriptParts = ["Hello world", "second line"]
        first.takes = [take]
        let second = RecordingProject(title: "新的项目")
        try library.save(first); try library.save(second)
        let reloaded = try library.load()
        XCTAssertEqual(Set(reloaded.map(\.id)), Set([first.id, second.id]))
        XCTAssertEqual(reloaded.first { $0.id == first.id }, first)
        XCTAssertEqual(library.audioURL(project: first.id, take: take.id).deletingLastPathComponent(), library.audioDirectory(first.id))
    }

    func testAudioIsDecodedIntoIndependentMinuteWavFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("input.m4a")
        do {
            let file = try AVAudioFile(forWriting: input, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000])
            let frames: AVAudioFrameCount = 44_100 * 65
            let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
            pcm.frameLength = frames
            let samples = try XCTUnwrap(pcm.floatChannelData?[0])
            for i in 0..<Int(frames) { samples[i] = Float(sin(Double(i) * .pi * 2 * 220 / 44_100)) * 0.1 }
            try file.write(from: pcm)
        }
        let chunks = try await RecordingAudioChunks(url: input)
        var durations: [Double] = []
        while let wav = try await chunks.next() {
            XCTAssertEqual(String(data: wav.prefix(4), encoding: .ascii), "RIFF")
            XCTAssertEqual(String(data: wav[8..<12], encoding: .ascii), "WAVE")
            let player = try AVAudioPlayer(data: wav)
            durations.append(player.duration)
            XCTAssertLessThanOrEqual(wav.count, 16_000 * 2 * 60 + 44)
        }
        XCTAssertEqual(durations.count, 2)
        XCTAssertEqual(durations[0], 60, accuracy: 0.01)
        XCTAssertEqual(durations.reduce(0, +), 65, accuracy: 0.1)
    }

    @MainActor
    func testFreshLibraryPreparesStorageWithoutAProjectSelection() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = RecordingModel(library: RecordingLibrary(root: root))
        let destination = try model.recordingDestination()
        XCTAssertEqual(try model.recordingDestination(), destination)
        XCTAssertEqual(model.projects.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: model.library.audioDirectory(destination).path))
        XCTAssertNil(model.activeTake)
        XCTAssertFalse(model.isStarting)
        XCTAssertEqual(RecordingPanelView.duration(3661), "01:01:01")
        let restarted = RecordingModel(library: RecordingLibrary(root: root))
        XCTAssertEqual(try restarted.recordingDestination(), destination)
        XCTAssertNil(restarted.activeTake)
    }

    @MainActor
    func testFlatListIncludesAllLegacyRecordingsAndUpdatesTheCorrectFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = RecordingLibrary(root: root)
        var first = RecordingProject(title: "之前的会议")
        var older = RecordingTake()
        older.createdAt = Date(timeIntervalSince1970: 1000); older.completed = true
        older.transcript = "之前的内容"; older.translation = "Previous content"
        first.takes = [older]
        var second = RecordingProject(title: "另一组会议")
        var newer = RecordingTake()
        newer.createdAt = Date(timeIntervalSince1970: 2000); newer.completed = true; newer.transcript = "Hello"
        second.takes = [newer]
        let empty = RecordingProject(title: "旧的空项目")
        try library.save(first); try library.save(second); try library.save(empty)
        let originalAudio = library.audioURL(project: first.id, take: older.id)
        let originalBytes = Data("existing-audio-file".utf8)
        try originalBytes.write(to: originalAudio)
        let model = RecordingModel(library: library)
        XCTAssertEqual(model.recordings.map(\.id), [newer.id, older.id])
        XCTAssertEqual(model.take?.id, newer.id)
        model.selectRecording(older.id)
        XCTAssertEqual(model.selectedProject, first.id)
        XCTAssertEqual(model.take?.transcript, "之前的内容")
        model.languages(target: "en")
        let reloaded = try library.load()
        XCTAssertEqual(reloaded.first { $0.id == first.id }?.takes.first?.targetLanguage, "en")
        XCTAssertEqual(reloaded.first { $0.id == first.id }?.takes.first?.translation, "")
        XCTAssertEqual(reloaded.first { $0.id == second.id }?.takes.first, newer)
        XCTAssertEqual(try Data(contentsOf: originalAudio), originalBytes)
    }

    func testOneHourAudioProducesSixtyIndependentlyDecodableUploadChunks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("one-hour.wav")
        let byteCount = 16_000 * 2 * 3600
        var header = RecordingAudioChunks.wav(Data())
        var riffSize = UInt32(byteCount + 36).littleEndian
        var pcmSize = UInt32(byteCount).littleEndian
        withUnsafeBytes(of: &riffSize) { header.replaceSubrange(4..<8, with: $0) }
        withUnsafeBytes(of: &pcmSize) { header.replaceSubrange(40..<44, with: $0) }
        try header.write(to: input)
        let file = try FileHandle(forWritingTo: input)
        try file.seekToEnd()
        let second = Data(repeating: 0, count: 32_000)
        for _ in 0..<3600 { try file.write(contentsOf: second) }
        try file.close()
        let chunks = try await RecordingAudioChunks(url: input)
        var count = 0
        var totalDuration: TimeInterval = 0
        while let wav = try await chunks.next() {
            count += 1
            XCTAssertEqual(wav.count, 1_920_044)
            XCTAssertLessThan(wav.count, 3 * 1024 * 1024)
            let player = try AVAudioPlayer(data: wav)
            XCTAssertEqual(player.duration, 60, accuracy: 0.01)
            totalDuration += player.duration
        }
        XCTAssertEqual(count, 60)
        XCTAssertEqual(totalDuration, 3600, accuracy: 0.1)
    }
}
