import AVFoundation

/// The microphone. It records until the person is done, and gives back what they said.
@MainActor
final class Voice: ObservableObject {
    @Published private(set) var listening = false
    @Published private(set) var isOpen = false         // the microphone is really on
    @Published private(set) var heard = ""              // so far
    @Published private(set) var problem = ""

    private var mic: Microphone?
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
                try await open(rec)
                guard !Task.isCancelled else { return }
                let words = try await speech.listen(to: rec, pause: pause, wait: wait, finishNow: { [weak self] in self?.finishNow ?? true },
                                                    live: { [weak self] in self?.heard = $0 })
                guard !Task.isCancelled else { return }
                end(words != nil ? "" : rec.count == 0 ? "The microphone isn't sending any sound. Check it in System Settings > Sound > Input." :
                        "I didn't hear anything, so I stopped listening. Press the microphone to go on.", words, done)
            } catch {
                end("The microphone couldn't start: \(error.localizedDescription)", nil, done)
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
        mic?.close()
        mic = nil
        listening = false
        isOpen = false
    }

    private func open(_ rec: Recording) async throws {
        let m = try await Microphone.open(rec)
        guard !Task.isCancelled else { m.close(); return }
        use(m, rec)
        isOpen = true
    }

    private func use(_ m: Microphone, _ rec: Recording) {
        mic = m
        // headphones were plugged in or taken off: go on with the new microphone, and keep what was said
        changed = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: m.engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.mic === m else { return }
                if let changed = self.changed { NotificationCenter.default.removeObserver(changed) }
                self.changed = nil
                self.mic = nil
                m.close()
                let job = self.job
                Task {
                    let next = try? await Microphone.open(rec)
                    guard self.listening, self.mic == nil, self.job == job, job?.isCancelled == false else { next?.close(); return }
                    if let next { self.use(next, rec) } else { self.finishNow = true }
                }
            }
        }
    }
}

/// The microphone while it's on. Turning it on can hang for many seconds when macOS has trouble with sound, so that never happens
/// on the window's thread.
private final class Microphone: @unchecked Sendable {
    struct Problem: LocalizedError { let errorDescription: String? }

    let engine = AVAudioEngine()
    private static let queue = DispatchQueue(label: "microphone", attributes: .concurrent)

    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var c: CheckedContinuation<Microphone, Error>?
        init(_ c: CheckedContinuation<Microphone, Error>) { self.c = c }
        /// False if there already was an answer.
        @discardableResult func give(_ r: Result<Microphone, Error>) -> Bool {
            let c = lock.withLock { let c = self.c; self.c = nil; return c }
            c?.resume(with: r)
            return c != nil
        }
    }

    static func open(_ rec: Recording) async throws -> Microphone {
        try await withCheckedThrowingContinuation { c in
            let answer = Answer(c)
            queue.async {
                let m = Microphone()
                if !answer.give(Result { try m.start(rec); return m }) { m.close() }
            }
            queue.asyncAfter(deadline: .now() + 6) {
                answer.give(.failure(Problem(errorDescription: "it isn't answering. Check that the lid is open and the right one is picked in System Settings > Sound.")))
            }
        }
    }

    private func start(_ rec: Recording) throws {
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Problem(errorDescription: "I can't find one on this Mac.") }
        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: nil) { buffer, _ in rec.add(buffer) }
        engine.prepare()
        try engine.start()
    }

    func close() {
        Self.queue.async {
            self.engine.inputNode.removeTap(onBus: 0)
            self.engine.stop()
        }
    }
}
