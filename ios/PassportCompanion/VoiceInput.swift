@preconcurrency import AVFoundation
@preconcurrency import Speech
import SwiftUI

@MainActor
final class VoiceInput: ObservableObject {
    enum State { case idle, authorizing, recording, finishing }

    @Published var draft = ""
    @Published private(set) var state: State = .idle
    @Published private(set) var message: String?

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var timer: Task<Void, Never>?
    private var session: UUID?
    private var tapped = false
    private var audioActive = false

    func start() async {
        guard state == .idle else { return }
        let id = UUID()
        self.session = id
        state = .authorizing
        message = nil
        guard let recognizer, recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            message = "这台 iPhone 暂时无法使用本机普通话识别。你仍可输入文字。"
            cancel()
            return
        }
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
        guard session == id else { return }
        guard speech else {
            message = "请在 iPhone 设置里允许语音识别，或直接输入文字。"
            cancel()
            return
        }
        let microphone = await AVAudioApplication.requestRecordPermission()
        guard session == id else { return }
        guard microphone else {
            message = "请在 iPhone 设置里允许使用麦克风，或直接输入文字。"
            cancel()
            return
        }

        let audio = AVAudioSession.sharedInstance()
        do {
            try audio.setCategory(.record, mode: .measurement)
            try audio.setActive(true)
            audioActive = true
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw PassportError("麦克风暂时不可用。")
            }

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            request.taskHint = .dictation
            self.request = request
            let prefix = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
                let spoken = result?.bestTranscription.formattedString
                let final = result?.isFinal == true
                let failed = error != nil
                Task { @MainActor [weak self] in
                    guard let self, self.session == id else { return }
                    if let spoken, !spoken.isEmpty {
                        self.draft = prefix.isEmpty ? spoken : prefix + " " + spoken
                    }
                    if final || failed {
                        if failed && self.draft == prefix { self.message = "没听清，请再说一次，或输入文字。" }
                        self.cancel()
                    }
                }
            }
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
            }
            tapped = true
            engine.prepare()
            try engine.start()
            state = .recording
            timer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(45)) } catch { return }
                self?.stop()
            }
        } catch {
            message = "无法开始录音。\(error.localizedDescription)"
            cancel()
        }
    }

    func stop() {
        guard state == .recording else { return }
        state = .finishing
        stopCapture()
        request?.endAudio()
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.cancel()
        }
    }

    func cancel() {
        session = nil
        timer?.cancel()
        timer = nil
        stopCapture()
        request?.endAudio()
        recognition?.cancel()
        request = nil
        recognition = nil
        if audioActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            audioActive = false
        }
        state = .idle
    }

    private func stopCapture() {
        if engine.isRunning { engine.stop() }
        if tapped {
            engine.inputNode.removeTap(onBus: 0)
            tapped = false
        }
    }
}

@MainActor
struct VoiceInputView: View {
    @ObservedObject var voice: VoiceInput
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $voice.draft)
                        .frame(minHeight: 120)
                        .accessibilityLabel("转写文字")
                        .disabled(voice.state != .idle)
                    Button {
                        if voice.state == .recording {
                            voice.stop()
                        } else {
                            Task { await voice.start() }
                        }
                    } label: {
                        Label(recordTitle, systemImage: voice.state == .recording ? "stop.circle" : "mic")
                    }
                    .disabled(voice.state == .authorizing || voice.state == .finishing)
                    if let notice = voice.message { Text(notice).font(.footnote) }
                }
            }
            .navigationTitle("语音输入")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { voice.cancel() }
            }
            .task { await voice.start() }
            .onDisappear { voice.cancel() }
        }
    }

    private var recordTitle: String {
        switch voice.state {
        case .idle: return "开始说话"
        case .authorizing: return "正在请求权限"
        case .recording: return "结束录音"
        case .finishing: return "正在完成转写"
        }
    }
}
