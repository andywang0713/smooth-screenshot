import AppKit
import SwiftUI

@MainActor
final class RecordingPanel: NSObject, NSWindowDelegate {
    static let shared = RecordingPanel()
    private var window: NSWindow?

    func show() {
        if let window { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main!
        let visible = screen.visibleFrame
        let size = CGSize(width: min(1120, visible.width - 40), height: min(760, visible.height - 40))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "最丝滑的开源截屏软件录音"
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.minSize = CGSize(width: 900, height: 600)
        window.delegate = self
        window.contentView = NSHostingView(rootView: RecordingPanelView(model: .shared))
        window.setFrameOrigin(CGPoint(x: visible.midX - window.frame.width / 2, y: visible.midY - window.frame.height / 2))
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) { RecordingModel.shared.stopPlayback() }
}

struct RecordingPanelView: View {
    @ObservedObject var model: RecordingModel
    @State private var settings = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "waveform.circle.fill").font(.system(size: 30)).foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text("录音工作台").font(.title2.bold())
                    Text("本地录音 · 语音转文字 · 中英翻译").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { model.reveal() } label: { Label("本地文件", systemImage: "folder") }
                Button { settings = true } label: { Label("接口设置", systemImage: "slider.horizontal.3") }
                Button { model.start() } label: { Label(model.isStarting ? "正在准备…" : "录制", systemImage: "record.circle") }
                    .buttonStyle(.borderedProminent).tint(.red).disabled(model.activeTake != nil || model.isStarting)
            }.padding(20)
            Divider()
            HSplitView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("全部录音").font(.caption.bold())
                        Spacer()
                        Text("\(model.recordings.count)").font(.caption).monospacedDigit()
                    }.foregroundStyle(.secondary).padding(16)
                    List(selection: Binding(get: { model.selectedTake }, set: { model.selectRecording($0) })) {
                        ForEach(model.recordings) { entry in
                            VStack(alignment: .leading, spacing: 6) {
                                Label(entry.take.createdAt.formatted(date: .omitted, time: .shortened),
                                      systemImage: entry.id == model.activeTake ? "record.circle.fill" : "waveform")
                                    .font(.headline).foregroundStyle(entry.id == model.activeTake ? .red : .primary)
                                Text(entry.take.createdAt.formatted(date: .abbreviated, time: .omitted))
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(Self.duration(entry.id == model.activeTake ? model.elapsed : entry.take.duration))
                                    .font(.caption).monospacedDigit()
                            }.padding(.vertical, 6).tag(entry.id)
                        }
                    }.listStyle(.inset)
                }.frame(minWidth: 210, idealWidth: 240, maxWidth: 300)
                if let take = model.take {
                    takeDetail(take).frame(minWidth: 530)
                } else {
                    ContentUnavailableView {
                        Label(model.recordings.isEmpty ? "从一段录音开始" : "选择一段录音", systemImage: "mic")
                    } description: {
                        Text("点击右上角「录制」即可开始，工作台会保持显示，停止后自动保存到本地。")
                    } actions: {
                        if model.recordings.isEmpty {
                            Button("开始录音") { model.start() }.buttonStyle(.borderedProminent)
                                .disabled(model.activeTake != nil || model.isStarting)
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            if model.activeTake != nil { Divider(); recordingControls }
            if let error = model.error {
                Divider()
                HStack(alignment: .top) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).textSelection(.enabled).font(.callout)
                    Spacer()
                    Button { model.error = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                }.padding(14).background(.orange.opacity(0.08))
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $settings) { RecordingSettingsView(model: model) }
    }

    private func takeDetail(_ take: RecordingTake) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    Image(systemName: "waveform").font(.system(size: 30)).foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(take.createdAt.formatted(date: .abbreviated, time: .shortened)).font(.headline)
                        Text("\(Self.duration(take.id == model.activeTake ? model.elapsed : take.duration)) · 本地 M4A 文件").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { model.play(take) } label: { Image(systemName: model.playingTake == take.id ? "stop.fill" : "play.fill") }
                        .help("播放或停止").disabled(!take.completed)
                    Menu {
                        Button("在访达中显示") { model.reveal(take) }
                        Button("导出录音…") { model.export(take) }
                    } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).fixedSize().disabled(!take.completed)
                }
                VStack(alignment: .leading, spacing: 12) {
                    Picker("录音语言", selection: Binding(get: { take.sourceLanguage }, set: { model.languages(source: $0) })) {
                        Text("自动识别（中 / 英）").tag("auto"); Text("中文").tag("zh"); Text("英文").tag("en")
                    }
                    Picker("翻译为", selection: Binding(get: { take.targetLanguage }, set: { model.languages(target: $0) })) {
                        Text("简体中文").tag("zh"); Text("英文").tag("en")
                    }
                    HStack {
                        Button { model.process(translate: false) } label: { Label("转文字", systemImage: "text.alignleft") }
                        Button { model.process(translate: true) } label: { Label("翻译", systemImage: "character.bubble") }.buttonStyle(.borderedProminent)
                        Spacer()
                    }.disabled(model.processingTake != nil || !take.completed)
                }.disabled(model.processingTake == take.id).padding(16).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
                if model.processingTake == take.id {
                    HStack { ProgressView().controlSize(.small); Text(model.progress).font(.caption); Spacer(); Button("取消") { model.cancelProcessing() } }
                }
                textResult("原文", text: take.transcript.isEmpty ? take.transcriptParts.joined(separator: "\n") : take.transcript,
                           placeholder: "点击「转文字」，或直接点击「翻译」自动完成转写。")
                textResult("译文", text: take.translation, placeholder: "翻译完成后，译文会随这段录音保存在本地。")
                Text("音频只在点击处理时上传。云端临时音频处理后清理，录音与文字结果保留在本地。")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(22)
        }
    }

    private func textResult(_ title: String, text: String, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text(title).font(.headline); Spacer(); if !text.isEmpty {
                Button("复制") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }.buttonStyle(.borderless)
            } }
            Text(text.isEmpty ? placeholder : text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(text.isEmpty ? .secondary : .primary).lineSpacing(5)
        }
    }

    private var recordingControls: some View {
        HStack(spacing: 16) {
            Circle().fill(model.paused ? .gray : .red).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.paused ? "已暂停" : "正在录音").font(.headline)
                Text("工作台保持显示，停止后自动保存").font(.caption).foregroundStyle(.secondary)
            }
            Text(Self.duration(model.elapsed)).font(.system(size: 24, weight: .medium, design: .monospaced))
            ProgressView(value: Double(model.level)).frame(width: 90).tint(.red)
            Spacer()
            Button(model.paused ? "继续" : "暂停") { model.togglePause() }
            Button { model.stop() } label: { Label("停止并保存", systemImage: "stop.fill") }.buttonStyle(.borderedProminent).tint(.red)
        }.padding(18).background(.red.opacity(0.04))
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let value = max(0, Int(seconds))
        return String(format: "%02d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
    }
}

private struct RecordingSettingsView: View {
    @ObservedObject var model: RecordingModel
    @Environment(\.dismiss) private var dismiss
    @State private var endpoint = ""
    @State private var token = ""
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("录音接口").font(.title2.bold())
            Text("语音转写与中英翻译接口").font(.caption).foregroundStyle(.secondary)
            TextField("HTTPS 接口地址", text: $endpoint).textFieldStyle(.roundedBorder)
            SecureField("新访问凭据（留空保留现有凭据）", text: $token).textFieldStyle(.roundedBorder)
            Text("访问凭据保存在这台 Mac 的钥匙串中。录音无需联网即可创建、保存和回放。")
                .font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack { Spacer(); Button("取消") { dismiss() }; Button("保存") {
                do { try model.saveSettings(endpoint: endpoint, token: token); dismiss() }
                catch { self.error = error.localizedDescription }
            }.buttonStyle(.borderedProminent) }
        }.padding(26).frame(width: 480).onAppear { endpoint = model.endpoint }
    }
}
