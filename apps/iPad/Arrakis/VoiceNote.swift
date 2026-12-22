import AVFoundation
import Observation
import Speech
import SwiftUI

/// Push-to-talk voice note, transcribed on device (F11). Microphone runs only while the button is held.
@MainActor @Observable
final class VoiceRecorder {
    enum Status: Equatable { case idle, starting, recording, finishing, unavailable(String) }

    private(set) var status: Status = .idle
    private(set) var partial = ""
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var onFinal: ((String) -> Void)?
    /// Set when the button is released while permissions/engine are still starting.
    private var released = false

    var isBusy: Bool { [.starting, .recording, .finishing].contains(status) }

    func start(onFinal: @escaping (String) -> Void) async {
        guard !isBusy else { return }
        status = .starting
        released = false
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
            status = .unavailable("Speech recognition isn't available for this language.")
            return
        }
        guard recognizer.supportsOnDeviceRecognition else {
            status = .unavailable("On-device transcription isn't available; type the note instead.")
            return
        }
        let speechOK = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
        let micOK = await AVAudioApplication.requestRecordPermission()
        guard speechOK, micOK else {
            status = .unavailable("Allow Microphone and Speech Recognition for Arrakis in Settings to use voice notes.")
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let req = SFSpeechAudioBufferRecognitionRequest()
            req.requiresOnDeviceRecognition = true
            req.shouldReportPartialResults = true
            request = req
            self.onFinal = onFinal
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in req.append(buffer) }
            engine.prepare()
            try engine.start()
            partial = ""
            status = .recording
            if released { stop() } // finger already lifted during startup
            task = recognizer.recognitionTask(with: req) { [weak self] result, error in
                let text = result?.bestTranscription.formattedString
                let isFinal = result?.isFinal ?? false
                Task { @MainActor in
                    guard let self else { return }
                    if let text { self.partial = text }
                    if isFinal || error != nil { self.finish() }
                }
            }
        } catch {
            teardown()
            status = .unavailable("Could not start recording: \(error.localizedDescription)")
        }
    }

    /// Stops listening; the final transcript arrives through `onFinal`.
    func stop() {
        switch status {
        case .starting:
            released = true
        case .recording:
            status = .finishing
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            request?.endAudio()
        default:
            break
        }
    }

    /// Stops and waits (up to 3 s) for the final transcript to be delivered.
    func stopAndWait() async {
        stop()
        for _ in 0..<60 where isBusy {
            try? await Task.sleep(for: .milliseconds(50))
            if status == .recording { stop() } // startup finished while we waited
        }
        if isBusy { finish() }
    }

    /// Stops without delivering a transcript (sheet dismissed).
    func cancel() {
        released = true
        onFinal = nil
        if status == .recording || status == .finishing { teardown(); status = .idle }
    }

    private func finish() {
        guard status == .recording || status == .finishing || status == .starting else { return }
        let text = partial
        teardown()
        status = .idle
        onFinal?(text)
        onFinal = nil
    }

    private func teardown() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        task?.cancel()
        task = nil
        request = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

struct VoiceNoteRow: View {
    let recorder: VoiceRecorder
    @Binding var transcript: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(recorder.status == .recording ? "Listening… release to stop" : "Hold to talk",
                      systemImage: recorder.status == .recording ? "waveform" : "mic")
                    .padding(.vertical, 10).padding(.horizontal, 14)
                    .background(Capsule().fill(recorder.status == .recording ? Color.red.opacity(0.2) : Color.secondary.opacity(0.12)))
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            if !recorder.isBusy {
                                Task { await recorder.start { text in
                                    transcript = [transcript, text].filter { !$0.isEmpty }.joined(separator: " ")
                                } }
                            }
                        }
                        .onEnded { _ in recorder.stop() })
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("Hold to record a voice note")
                if recorder.status == .recording, !recorder.partial.isEmpty {
                    Text(recorder.partial).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            if case .unavailable(let why) = recorder.status { Text(why).font(.caption).foregroundStyle(.orange) }
            TextField("Transcript (editable)", text: $transcript, axis: .vertical).lineLimit(1...5)
        }
    }
}
