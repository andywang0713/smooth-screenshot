import Foundation

struct RecordingTake: Codable, Identifiable, Equatable {
    var id = UUID()
    var createdAt = Date()
    var duration: TimeInterval = 0
    var completed = false
    var transcriptParts: [String] = []
    var transcript = ""
    var translation = ""
    var sourceLanguage = "auto"
    var targetLanguage = "zh"
    var detectedLanguage = "auto"
}

struct RecordingProject: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var createdAt = Date()
    var takes: [RecordingTake] = []
}

/// Older recordings retain their existing file locations while the workbench
/// presents one chronological list without a project step.
struct RecordingEntry: Identifiable {
    let projectID: UUID
    let take: RecordingTake
    var id: UUID { take.id }
}

struct RecordingLibrary {
    let root: URL

    init(root: URL? = nil) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("最丝滑的开源截屏软件/recordings", isDirectory: true)
    }

    func load() throws -> [RecordingProject] {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .map { try JSONDecoder().decode(RecordingProject.self, from: Data(contentsOf: $0)) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    func save(_ project: RecordingProject) throws {
        try FileManager.default.createDirectory(at: audioDirectory(project.id), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(project).write(to: root.appendingPathComponent(project.id.uuidString + ".json"), options: .atomic)
    }

    func audioDirectory(_ project: UUID) -> URL { root.appendingPathComponent(project.uuidString, isDirectory: true) }
    func audioURL(project: UUID, take: UUID) -> URL { audioDirectory(project).appendingPathComponent(take.uuidString + ".m4a") }
}
