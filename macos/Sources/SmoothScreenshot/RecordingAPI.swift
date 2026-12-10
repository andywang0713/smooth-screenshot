import AVFoundation
import Foundation
import Security

enum RecordingError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let message) = self { return message }; return nil }
}

enum RecordingCredential {
    static let service = "org.smooth-screenshot.macos.recordings"
    static func load(allowInteraction: Bool = true) -> String {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: "worker-token", kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        if !allowInteraction { query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail }
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
    static func save(_ token: String) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: "worker-token"]
        let data = Data(token.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw RecordingError.message("接口凭据无法保存到钥匙串（\(status)）") }
    }
}

struct RecordingAPI: Sendable {
    var endpoint: URL
    var token: String
    var session: URLSession = .shared

    struct Transcript: Decodable { let text: String; let language: String; let temporaryAudioDeleted: Bool }
    private struct Translation: Decodable { let translatedText: String }
    private struct SectionTranslation: Decodable { let translations: [TranslationSection.Result] }

    func transcribe(_ wav: Data, language: String) async throws -> Transcript {
        var request = try request("v1/transcribe")
        request.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        request.setValue(language, forHTTPHeaderField: "X-Audio-Language")
        request.httpBody = wav
        let result: Transcript = try await send(request)
        guard result.temporaryAudioDeleted else { throw RecordingError.message("云端尚未确认清理临时音频，请重试") }
        return result
    }

    func translate(_ text: String, source: String, target: String, timeout: TimeInterval = 180) async throws -> String {
        var request = try request("v1/translate")
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["text": text, "sourceLanguage": source, "targetLanguage": target])
        let result: Translation = try await send(request)
        return target == "zh" ? (result.translatedText.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? result.translatedText) : result.translatedText
    }

    func translateSection(_ section: TranslationSection) async throws -> [TranslationSection.Result] {
        var request = try request("v1/translate-section")
        request.timeoutInterval = 27
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(section)
        let result: SectionTranslation = try await send(request)
        return result.translations
    }

    private func request(_ path: String) throws -> URLRequest {
        guard endpoint.scheme == "https", !token.isEmpty else { throw RecordingError.message("录音接口尚未配置，请打开接口设置") }
        var request = URLRequest(url: endpoint.appendingPathComponent(path), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 180)
        request.httpMethod = "POST"
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        request.setValue("SmoothScreenshot/\(version) (macOS; recording)", forHTTPHeaderField: "User-Agent")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func send<T: Decodable>(_ request: URLRequest) async throws -> T {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw RecordingError.message("录音接口没有返回有效响应") }
        guard (200..<300).contains(http.statusCode) else {
            let message = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
            throw RecordingError.message(message ?? "接口请求失败（HTTP \(http.statusCode)）")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

/// Decode compressed audio first; every request contains an independently valid
/// 60-second WAV rather than arbitrary byte slices of an M4A container.
actor RecordingAudioChunks {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private var pending = Data()
    private let maximumPCM = 16_000 * 2 * 60

    init(url: URL) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw RecordingError.message("录音文件中没有音轨") }
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw RecordingError.message("无法解码这段录音") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? RecordingError.message("录音读取失败") }
    }

    func next() throws -> Data? {
        try Task.checkCancellation()
        while pending.count < maximumPCM, let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var bytes = Data(count: length)
            let status = bytes.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
            guard status == kCMBlockBufferNoErr else { throw RecordingError.message("录音解码失败") }
            pending.append(bytes)
        }
        if reader.status == .failed { throw reader.error ?? RecordingError.message("录音读取失败") }
        guard !pending.isEmpty else { return nil }
        let count = min(maximumPCM, pending.count)
        let pcm = pending.prefix(count)
        let wav = Self.wav(Data(pcm))
        pending.removeFirst(count)
        return wav
    }

    static func wav(_ pcm: Data) -> Data {
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        append(UInt32(36 + pcm.count)); data.append(Data("WAVEfmt ".utf8))
        append(UInt32(16)); append(UInt16(1)); append(UInt16(1)); append(UInt32(16_000))
        append(UInt32(32_000)); append(UInt16(2)); append(UInt16(16)); data.append(Data("data".utf8))
        append(UInt32(pcm.count)); data.append(pcm)
        return data
    }

}
