import AppKit
import AVFoundation
import Combine

@MainActor
final class RecordingModel: NSObject, ObservableObject, AVAudioRecorderDelegate, AVAudioPlayerDelegate {
    static let shared = RecordingModel()
    let library: RecordingLibrary
    @Published var projects: [RecordingProject] = []
    @Published var selectedProject: UUID?
    @Published var selectedTake: UUID?
    @Published var error: String?
    @Published var isStarting = false
    @Published private(set) var activeProject: UUID?
    @Published private(set) var activeTake: UUID?
    @Published private(set) var paused = false
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var level: Float = 0
    @Published private(set) var playingTake: UUID?
    @Published private(set) var processingTake: UUID?
    @Published private(set) var progress = ""
    @Published var endpoint: String
    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var clock: Task<Void, Never>?
    private var processing: Task<Void, Never>?

    init(library: RecordingLibrary = RecordingLibrary()) {
        self.library = library
        endpoint = UserDefaults.standard.string(forKey: "recordingEndpoint") ??
            (Bundle.main.object(forInfoDictionaryKey: "SmoothScreenshotRecordingEndpoint") as? String ?? "")
        super.init()
        do {
            projects = try library.load()
            // A recording interrupted by quitting/crashing remains visible and playable.
            for p in projects.indices {
                for t in projects[p].takes.indices where !projects[p].takes[t].completed {
                    projects[p].takes[t].completed = true
                    let url = library.audioURL(project: projects[p].id, take: projects[p].takes[t].id)
                    if let audio = try? AVAudioPlayer(contentsOf: url) { projects[p].takes[t].duration = audio.duration }
                }
                try library.save(projects[p])
            }
            selectRecording(recordings.first?.id)
        } catch { self.error = "无法读取本地录音：\(error.localizedDescription)" }
    }

    var project: RecordingProject? { projects.first { $0.id == selectedProject } }
    var take: RecordingTake? { project?.takes.first { $0.id == selectedTake } }
    var recordings: [RecordingEntry] {
        projects.flatMap { project in project.takes.map { RecordingEntry(projectID: project.id, take: $0) } }
            .sorted { $0.take.createdAt > $1.take.createdAt }
    }

    func selectRecording(_ id: UUID?) {
        selectedTake = id
        selectedProject = projects.first { project in project.takes.contains { $0.id == id } }?.id
    }

    func recordingDestination() throws -> UUID {
        if let existing = projects.first { return existing.id }
        let destination = RecordingProject(title: "录音")
        try library.save(destination)
        projects.append(destination)
        return destination.id
    }

    func start() {
        guard !isStarting, activeTake == nil else { return }
        isStarting = true
        error = nil
        Task {
            defer { isStarting = false }
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            guard allowed else { error = "麦克风权限未开启，请前往系统设置 → 隐私与安全性 → 麦克风，允许「最丝滑的开源截屏软件」。"; return }
            do {
                let projectID = try recordingDestination()
                stopPlayback()
                let take = RecordingTake()
                let url = library.audioURL(project: projectID, take: take.id)
                let recorder = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000,
                    AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue])
                recorder.delegate = self
                recorder.isMeteringEnabled = true
                guard recorder.prepareToRecord() else { throw RecordingError.message("无法准备麦克风录音") }
                guard let index = projects.firstIndex(where: { $0.id == projectID }) else { return }
                projects[index].takes.append(take)
                try library.save(projects[index])
                guard recorder.record() else {
                    projects[index].takes.removeAll { $0.id == take.id }
                    try library.save(projects[index])
                    throw RecordingError.message("麦克风启动失败，请检查输入设备")
                }
                self.recorder = recorder
                activeProject = projectID; activeTake = take.id; selectedProject = projectID; selectedTake = take.id
                paused = false; elapsed = 0
                startClock()
            } catch { self.error = "录音启动失败：\(error.localizedDescription)" }
        }
    }

    private func startClock() {
        clock?.cancel()
        clock = Task { [weak self] in
            var samples = 0
            while !Task.isCancelled {
                guard let self, let recorder = self.recorder else { return }
                elapsed = recorder.currentTime
                recorder.updateMeters()
                level = paused ? 0 : pow(10, recorder.averagePower(forChannel: 0) / 20)
                samples += 1
                if samples % 25 == 0 { checkpoint(completed: false) }
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            }
        }
    }

    func togglePause() {
        guard let recorder else { return }
        if paused {
            guard recorder.record() else { error = "无法继续录音，请停止后重试"; return }
        } else { recorder.pause() }
        paused.toggle()
    }

    func stop() {
        guard let recorder else { return }
        elapsed = max(elapsed, recorder.currentTime)
        recorder.delegate = nil
        recorder.stop()
        checkpoint(completed: true)
        self.recorder = nil; clock?.cancel(); clock = nil
        activeTake = nil; activeProject = nil; paused = false; level = 0
    }

    private func checkpoint(completed: Bool) {
        guard let p = activeProject, let t = activeTake else { return }
        update(project: p, take: t) { $0.duration = self.elapsed; $0.completed = completed }
    }

    func play(_ take: RecordingTake) {
        if playingTake == take.id { stopPlayback(); return }
        guard let project = selectedProject, activeTake != take.id else { return }
        do {
            stopPlayback()
            let player = try AVAudioPlayer(contentsOf: library.audioURL(project: project, take: take.id))
            player.delegate = self
            guard player.play() else { throw RecordingError.message("录音播放失败") }
            self.player = player; playingTake = take.id
        } catch { self.error = error.localizedDescription }
    }

    func stopPlayback() { player?.stop(); player = nil; playingTake = nil }

    func languages(source: String? = nil, target: String? = nil) {
        guard let p = selectedProject, let t = selectedTake, processingTake != t else { return }
        update(project: p, take: t) {
            if let source, source != $0.sourceLanguage {
                $0.sourceLanguage = source; $0.transcriptParts = []; $0.transcript = ""; $0.translation = ""
            }
            if let target, target != $0.targetLanguage { $0.targetLanguage = target; $0.translation = "" }
        }
    }

    func process(translate: Bool) {
        guard processingTake == nil, let p = selectedProject, let take, take.completed, activeTake != take.id else { return }
        guard let url = URL(string: endpoint), url.scheme == "https" else { error = "录音接口尚未配置，请打开接口设置"; return }
        processingTake = take.id; progress = "准备音频…"; error = nil
        processing = Task {
            defer { processingTake = nil; progress = ""; processing = nil }
            do {
                let token = await Task.detached(priority: .userInitiated) { RecordingCredential.load() }.value
                try Task.checkCancellation()
                guard !token.isEmpty else { throw RecordingError.message("录音接口凭据缺失，请打开接口设置") }
                let api = RecordingAPI(endpoint: url, token: token)
                var parts = take.transcriptParts
                var detected = take.detectedLanguage
                if take.transcript.isEmpty {
                    let chunks = try await RecordingAudioChunks(url: library.audioURL(project: p, take: take.id))
                    var index = 0
                    while let wav = try await chunks.next() {
                        try Task.checkCancellation()
                        if index >= parts.count {
                            progress = "转写第 \(index + 1) 段（每段最多 60 秒）…"
                            let result = try await api.transcribe(wav, language: take.sourceLanguage)
                            parts.append(result.text)
                            if !result.text.isEmpty { detected = result.language }
                            update(project: p, take: take.id) { $0.transcriptParts = parts; $0.detectedLanguage = detected }
                        }
                        index += 1
                    }
                    let text = parts.filter { !$0.isEmpty }.joined(separator: "\n")
                    guard !text.isEmpty else { throw RecordingError.message("没有识别到语音，请检查录音是否包含清晰的人声") }
                    update(project: p, take: take.id) { $0.transcript = text }
                }
                if translate {
                    let text = projects.first { $0.id == p }?.takes.first { $0.id == take.id }?.transcript ?? ""
                    var translated: [String] = []
                    let slices = Self.textChunks(text)
                    for (index, slice) in slices.enumerated() {
                        try Task.checkCancellation()
                        progress = "翻译第 \(index + 1)/\(slices.count) 段…"
                        translated.append(try await api.translate(slice, source: take.sourceLanguage == "auto" ? detected : take.sourceLanguage, target: take.targetLanguage))
                    }
                    update(project: p, take: take.id) { $0.translation = translated.joined(separator: "\n\n") }
                }
            } catch is CancellationError { /* Local audio and completed transcript chunks remain available. */ }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    static func textChunks(_ text: String) -> [String] {
        let points = Array(text)
        return stride(from: 0, to: points.count, by: 2000).map { String(points[$0..<min($0 + 2000, points.count)]) }
    }

    func cancelProcessing() { processing?.cancel() }

    func saveSettings(endpoint: String, token: String) throws {
        guard let url = URL(string: endpoint), url.scheme == "https", url.host != nil else { throw RecordingError.message("请输入有效的 HTTPS 接口地址") }
        if !token.isEmpty { try RecordingCredential.save(token.trimmingCharacters(in: .whitespacesAndNewlines)) }
        self.endpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(self.endpoint, forKey: "recordingEndpoint")
    }

    func reveal(_ take: RecordingTake? = nil) {
        if let take, let project = selectedProject {
            NSWorkspace.shared.activateFileViewerSelecting([library.audioURL(project: project, take: take.id)])
        } else { NSWorkspace.shared.open(library.root) }
    }

    func export(_ take: RecordingTake) {
        guard let project = selectedProject else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Audio]
        panel.nameFieldStringValue = "录音-\(take.createdAt.formatted(.iso8601).replacingOccurrences(of: ":", with: "-" )).m4a"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            let source = library.audioURL(project: project, take: take.id)
            guard source.standardizedFileURL != destination.standardizedFileURL else { return }
            try Data(contentsOf: source).write(to: destination, options: .atomic)
        } catch { self.error = error.localizedDescription }
    }

    private func update(project: UUID, take: UUID, _ change: (inout RecordingTake) -> Void) {
        guard let p = projects.firstIndex(where: { $0.id == project }), let t = projects[p].takes.firstIndex(where: { $0.id == take }) else { return }
        change(&projects[p].takes[t])
        do { try library.save(projects[p]) } catch { self.error = "本地保存失败：\(error.localizedDescription)" }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        let message = error?.localizedDescription ?? "音频设备发生错误"
        Task { @MainActor in self.error = message; self.stop() }
    }
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in if !flag { self.error = "录音意外停止，已保留本地文件" }; self.stop() }
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.playingTake = nil; self.player = nil }
    }
}
