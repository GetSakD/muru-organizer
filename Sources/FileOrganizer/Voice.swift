import AVFoundation

/// The microphone. It records until the person is done, and gives back what they said.
@MainActor
final class Voice: ObservableObject {
    @Published private(set) var listening = false
    @Published private(set) var heard = ""              // so far
    @Published private(set) var problem = ""

    private var engine: AVAudioEngine?
    private var changed: NSObjectProtocol?
    private var job: Task<Void, Never>?
    private var finishNow = false

    /// `pause` is how long someone has to be quiet to be done, and `wait` how long it waits for them to start.
    /// `done` gets the words, or nil if there were none; `problem` then says why.
    func start(_ speech: Speech, pause: Double, wait: Double, done: @escaping (String?) -> Void) {
        guard !listening else { return }
        listening = true
        finishNow = false
        heard = ""; problem = ""
        job = Task {
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                return end("File Organizer needs your permission to listen. Turn it on in System Settings > Privacy & Security > Microphone.", nil, done)
            }
            guard !Task.isCancelled else { return }
            let rec = Recording()
            do {
                try record(into: rec)
                let dead = Task { try? await Task.sleep(for: .seconds(4)); if !Task.isCancelled, rec.count == 0 { self.finishNow = true } }
                defer { dead.cancel() }
                let words = try await speech.listen(to: rec, pause: pause, wait: wait, finishNow: { [weak self] in self?.finishNow ?? true },
                                                    live: { [weak self] in self?.heard = $0 })
                guard !Task.isCancelled else { return }
                end(words != nil ? "" : rec.count == 0 ? "The microphone isn't sending any sound. Check it in System Settings > Sound > Input." :
                        "I didn't hear anything, so I stopped listening. Press the microphone to go on.", words, done)
            } catch {
                if !Task.isCancelled { end("The microphone couldn't start: \(error.localizedDescription)", nil, done) }
            }
        }
    }

    /// The person says they're done, so it doesn't wait for a pause.
    func finish() { finishNow = true }

    func cancel() {
        job?.cancel()
        stop()
    }

    private func end(_ why: String, _ words: String?, _ done: (String?) -> Void) {
        guard !Task.isCancelled else { return }
        stop()
        problem = why
        done(words)
    }

    private func stop() {
        if let changed { NotificationCenter.default.removeObserver(changed) }
        changed = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        listening = false
    }

    private struct NoMicrophone: LocalizedError { var errorDescription: String? { "I can't find a microphone on this Mac." } }

    private func record(into rec: Recording) throws {
        let e = AVAudioEngine(), format = e.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw NoMicrophone() }
        Self.tap(e.inputNode, into: rec)
        e.prepare()
        try e.start()
        engine = e
        // headphones were plugged in or taken off: go on with the new microphone, and keep what was said
        changed = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: e, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.listening, self.engine === e else { return }
                if let changed = self.changed { NotificationCenter.default.removeObserver(changed) }
                e.inputNode.removeTap(onBus: 0)
                e.stop()
                do { try self.record(into: rec) } catch { self.finishNow = true }
            }
        }
    }

    // the sound arrives on an audio thread, so this is made outside the main actor
    nonisolated private static func tap(_ input: AVAudioInputNode, into rec: Recording) {
        input.installTap(onBus: 0, bufferSize: 2048, format: nil) { buffer, _ in rec.add(buffer) }
    }
}
