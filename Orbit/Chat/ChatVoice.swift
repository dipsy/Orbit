import AVFoundation
import Foundation
import Observation
import Speech

/// Only the transcript enters the composer. A separate user action sends it.
@MainActor @Observable
final class ChatVoice {
    private(set) var starting = false
    private(set) var recording = false
    private(set) var finishing = false
    private(set) var seconds = 0
    var error: String?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var recognition: SFSpeechRecognitionTask?
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var token = UUID()
    @ObservationIgnored private var activeAudio = false
    @ObservationIgnored private var installedTap = false
    @ObservationIgnored private var recognizer: SFSpeechRecognizer?

    func start(draft: String, write: @escaping (String) -> Void) async {
        guard !recording, !starting, !finishing else { return }
        let attempt = UUID()
        token = attempt
        error = nil
        let keyboard = "Для диктовки используйте микрофон на клавиатуре."
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ru-RU")),
              recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            error = "Локальное распознавание русской речи недоступно. " + keyboard
            return
        }
        starting = true
        let authorization = await withCheckedContinuation { next in
            SFSpeechRecognizer.requestAuthorization { next.resume(returning: $0) }
        }
        guard token == attempt else { return }
        guard authorization == .authorized, await AVAudioApplication.requestRecordPermission() else {
            if token == attempt { stop(); error = "Нет доступа к диктовке. " + keyboard }
            return
        }
        guard token == attempt else { return }
        guard !Task.isCancelled else { stop(); return }
        let audio = AVAudioSession.sharedInstance()
        let engine = AVAudioEngine()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation
        self.engine = engine
        self.request = request
        self.recognizer = recognizer
        do {
            try audio.setCategory(.record, mode: .measurement)
            try audio.setActive(true)
            activeAudio = true
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0, audio.isInputAvailable else {
                throw WorkspaceError.unavailable
            }
            Self.capture(input, format: format, into: request)
            installedTap = true
            engine.prepare()
            try engine.start()
        } catch {
            stop()
            self.error = "Не удалось включить микрофон. " + keyboard
            return
        }
        starting = false
        recording = true
        seconds = 0
        let prefix = draft.isEmpty || draft.last?.isWhitespace == true ? draft : draft + " "
        recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal == true
            let failed = error != nil
            Task { @MainActor in
                guard let self, self.token == attempt else { return }
                if let text, !text.isEmpty { write(prefix + text) }
                if final || failed {
                    self.stop()
                    if failed { self.error = "Диктовка остановлена. " + keyboard }
                }
            }
        }
        clock = Task { [weak self] in
            for tick in 1...55 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard self?.token == attempt else { return }
                self?.seconds = tick
            }
            self?.finish()
        }
    }

    nonisolated private static func capture(_ input: AVAudioInputNode, format: AVAudioFormat,
                                            into request: SFSpeechAudioBufferRecognitionRequest) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
    }

    func finish() {
        guard recording else { return }
        let attempt = token
        finishing = true
        releaseMicrophone()
        recognition?.finish()
        clock = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            if self?.token == attempt { self?.stop() }
        }
    }

    private func releaseMicrophone() {
        clock?.cancel()
        clock = nil
        engine?.stop()
        if installedTap { engine?.inputNode.removeTap(onBus: 0) }
        installedTap = false
        request?.endAudio()
        engine = nil
        request = nil
        recording = false
        if activeAudio { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        activeAudio = false
    }

    func stop() {
        token = UUID()
        releaseMicrophone()
        recognition?.cancel()
        recognition = nil
        recognizer = nil
        starting = false
        finishing = false
    }
}
