import AVFoundation
import Observation
import Speech

/// Turns speech into text on the iPhone. Audio is never sent anywhere.
@MainActor @Observable
final class Dictation {
    private(set) var isListening = false
    private(set) var error: String?
    @ObservationIgnored private let audio = AVAudioEngine()
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?

    func toggle(onText: @escaping @MainActor (String) -> Void) async {
        if isListening { stop(); return }
        error = nil
        guard await Self.askForSpeech(), await AVAudioApplication.requestRecordPermission() else {
            error = "Allow the microphone and speech in iPhone Settings, or type instead."
            return
        }
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            error = "Voice isn’t available on this iPhone. Please type instead."
            return
        }
        do { try listen(with: recognizer, onText: onText) } catch {
            stop()
            self.error = "The microphone didn’t start. Please type instead."
        }
    }

    func stop() {
        guard isListening || request != nil else { return }
        audio.stop()
        audio.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.finish()
        request = nil
        task = nil
        isListening = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func listen(with recognizer: SFSpeechRecognizer, onText: @escaping @MainActor (String) -> Void) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try session.setActive(true, options: .notifyOthersOnDeactivation)

        let format = audio.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CocoaError(.featureUnsupported) }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        self.request = request
        Self.tap(audio.inputNode, format: format, into: request)
        audio.prepare()
        try audio.start()
        isListening = true

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let ended = error != nil || (result?.isFinal ?? false)
            Task { @MainActor in
                guard let self, self.request === request else { return }
                if let text { onText(text) }
                if ended { self.stop() }
            }
        }
    }

    // Outside the main actor: the audio system calls this block on its own thread.
    private nonisolated static func tap(_ node: AVAudioInputNode, format: AVAudioFormat, into request: SFSpeechAudioBufferRecognitionRequest) {
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
    }

    private nonisolated static func askForSpeech() async -> Bool {
        await withCheckedContinuation { done in
            SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0 == .authorized) }
        }
    }
}
