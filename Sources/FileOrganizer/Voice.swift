import AVFoundation
import Speech

/// Turns speech into text on this Mac. It stops by itself when the person stops talking.
@MainActor
final class Voice: ObservableObject {
    @Published private(set) var listening = false
    @Published private(set) var heard = ""
    @Published private(set) var problem = ""

    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var quiet: Task<Void, Never>?
    private var done: ((String?) -> Void)?
    private var earlier = ""            // what was said before a pause that made the recognizer start over
    private var round = 0               // so late results from an older recording are ignored

    /// `hints` are names it should recognize, like class names. `wait` is how long it stays quiet before it gives up.
    /// `done` gets the words, or nil if there were none; `problem` then says why.
    func start(hints: [String], wait: Double, done: @escaping (String?) -> Void) {
        guard !listening else { return }
        round += 1
        listening = true
        heard = ""; earlier = ""; problem = ""
        self.done = done
        let mine = round
        Task {
            let speech = await Self.allowSpeech(), microphone = await AVCaptureDevice.requestAccess(for: .audio)
            guard listening, mine == round else { return }
            guard speech, microphone else {
                stop("File Organizer needs your permission to listen. Turn on Microphone and Speech Recognition for it in System Settings > Privacy & Security.")
                return
            }
            record(hints: hints, wait: wait)
        }
    }

    /// Stops now and uses what it heard.
    func finish() {
        guard listening else { return }
        let words = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        stop(words.isEmpty ? "I didn't hear anything, so I stopped listening. Press the microphone to go on. If this keeps happening, check the microphone in System Settings > Sound." : "", words: words.isEmpty ? nil : words)
    }

    func cancel() { done = nil; if listening { stop("") } }

    private func stop(_ why: String, words: String? = nil) {
        let done = done
        quiet?.cancel()
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        engine = nil; request = nil; task = nil; self.done = nil
        listening = false
        problem = why
        done?(words)
    }

    private func record(hints: [String], wait: Double) {
        let recognizers = [SFSpeechRecognizer(), SFSpeechRecognizer(locale: Locale(identifier: "en-US"))].compactMap { $0 }
        // only on this Mac: without this, macOS would send the recording to Apple
        guard let recognizer = recognizers.first(where: { $0.supportsOnDeviceRecognition }) else { stop(Self.needsDictation); return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.contextualStrings = hints
        let engine = AVAudioEngine()
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { stop("I can't find a microphone on this Mac."); return }
        self.engine = engine
        self.request = request
        Self.tap(engine.inputNode, into: request)
        engine.prepare()
        do { try engine.start() } catch { stop("The microphone couldn't start: \(error.localizedDescription)"); return }
        let mine = round
        task = Self.recognize(recognizer, request) { text, last, failure in
            DispatchQueue.main.async { MainActor.assumeIsolated { self.got(text, last: last, failure: failure, round: mine) } }
        }
        stopAfter(wait)
    }

    private func got(_ text: String?, last: Bool, failure: Int?, round mine: Int) {
        guard listening, mine == round else { return }
        if let text, !text.isEmpty {
            let current = String(heard.dropFirst(earlier.count))
            if text.count < current.count / 2, text.prefix(4) != current.trimmingCharacters(in: .whitespaces).prefix(4) { earlier = heard + " " }
            heard = earlier + text
            stopAfter(1.8)
        }
        if let failure, heard.isEmpty { stop(failure == 201 ? Self.needsDictation : "I couldn't understand that. Please try again.") } else if last || failure != nil { finish() }
    }

    private func stopAfter(_ seconds: Double) {
        quiet?.cancel()
        quiet = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { finish() }
        }
    }

    private static let needsDictation = "Turn on Dictation in System Settings > Keyboard, wait for it to download, then try again. It lets this Mac understand speech without sending it anywhere."

    // These callbacks arrive on audio and speech threads, so they are made outside the main actor.

    nonisolated private static func allowSpeech() async -> Bool {
        await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) } }
    }

    nonisolated private static func tap(_ input: AVAudioInputNode, into request: SFSpeechAudioBufferRecognitionRequest) {
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in request.append(buffer) }
    }

    nonisolated private static func recognize(_ r: SFSpeechRecognizer, _ request: SFSpeechAudioBufferRecognitionRequest,
                                              _ update: @escaping @Sendable (String?, Bool, Int?) -> Void) -> SFSpeechRecognitionTask {
        r.recognitionTask(with: request) { result, error in
            update(result?.bestTranscription.formattedString, result?.isFinal ?? false, error.map { ($0 as NSError).code })
        }
    }
}
