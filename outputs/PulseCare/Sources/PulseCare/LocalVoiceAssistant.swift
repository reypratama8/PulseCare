import AVFoundation
import Combine
import PulseCore
import Speech

@MainActor final class LocalVoiceAssistant: ObservableObject {
    @Published private(set) var transcript = ""
    @Published private(set) var status = "Voice search is off."
    @Published private(set) var isRecording = false
    @Published private(set) var isStarting = false

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var stopTimer: Task<Void, Never>?
    private var tapInstalled = false
    private var generation = UUID()

    func start() {
        guard !isRecording, !isStarting else { return }
        let token = UUID(); generation = token; isStarting = true
        Task { await begin(generation: token) }
    }

    func stop(cancel: Bool = false) {
        generation = UUID()
        stopTimer?.cancel(); stopTimer = nil
        guard isRecording || request != nil else { status = "Voice search stopped."; return }
        if engine.isRunning { engine.stop() }
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        request?.endAudio()
        isRecording = false
        if cancel {
            recognition?.cancel(); recognition = nil; request = nil
            status = "Voice search stopped."
        } else {
            status = transcript.isEmpty ? "Finishing local transcription…" : "Searching PulseCare locally…"
        }
    }

    private func begin(generation token: UUID) async {
        defer { isStarting = false }
        transcript = ""
        status = "Waiting for speech permission…"
        guard await authorizeSpeech() else { status = "Speech recognition permission was not granted."; return }
        guard generation == token else { return }
        guard await authorizeMicrophone() else { status = "Microphone permission was not granted."; return }
        guard generation == token else { return }
        guard let recognizer = SFSpeechRecognizer(locale: .current), recognizer.isAvailable else {
            status = "On-device speech recognition is unavailable for the current language."
            return
        }
        guard recognizer.supportsOnDeviceRecognition else {
            status = "This language does not support offline speech recognition on this Mac. No audio was sent."
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .search
        request.contextualStrings = FeatureCatalog.all.map(\.title)
        self.request = request

        recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                if let result {
                    self.transcript = result.bestTranscription.formattedString
                    if result.isFinal {
                        self.stop()
                        self.status = self.transcript.isEmpty ? "No words were recognized." : "Voice query ready for local search."
                        self.request = nil; self.recognition = nil
                    }
                }
                if let error {
                    self.stop(cancel: true)
                    self.status = "Local speech recognition stopped: \(error.localizedDescription)"
                    self.request = nil; self.recognition = nil
                }
            }
        }

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak request] buffer, _ in
            request?.append(buffer)
        }
        tapInstalled = true
        engine.prepare()
        do {
            try engine.start()
            isRecording = true
            status = "Listening on this Mac. Press Stop within 30 seconds."
            stopTimer = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard !Task.isCancelled else { return }
                self?.stop()
            }
        } catch {
            stop(cancel: true)
            status = "Could not start microphone capture: \(error.localizedDescription)"
        }
    }

    private func authorizeSpeech() async -> Bool {
        if SFSpeechRecognizer.authorizationStatus() == .authorized { return true }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in continuation.resume(returning: status == .authorized) }
        }
    }

    private func authorizeMicrophone() async -> Bool {
        if #available(macOS 14.0, *) { return await AVAudioApplication.requestRecordPermission() }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized { return true }
        return await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: .audio) { continuation.resume(returning: $0) }
        }
    }
}
