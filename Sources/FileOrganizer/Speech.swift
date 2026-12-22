import AVFoundation
import FluidAudio

/// The models for hearing and talking. They run on this Mac, and are downloaded once, the first time someone uses the microphone.
@MainActor
final class Speech: ObservableObject {
    enum State: Equatable { case none, loading(Double), ready, failed(String) }

    @Published private(set) var state = State.none

    private var ears: AsrManager?
    private var pauses: VadManager?
    private var mouth: KokoroAneManager?

    var message: String {
        switch state {
        case .none, .ready: return ""
        case .loading(let f):
            if UserDefaults.standard.bool(forKey: "speechReady") { return "Getting ready to talk…" }
            return f < 1 ? "Downloading its ears and voice (one time, about 600 MB)… \(Int(f * 100))%" : "Setting them up for this Mac. The first time takes a minute…"
        case .failed(let why): return "I couldn't get ready to talk: \(why) Check the internet connection and press the microphone again."
        }
    }

    /// True once it can listen. Safe to call many times.
    func prepare() async -> Bool {
        while case .loading = state { try? await Task.sleep(for: .milliseconds(200)) }
        if state == .ready { return true }
        state = .loading(0)
        do {
            let models = try await AsrModels.downloadAndLoad(version: .ultra, progressHandler: { p in
                let f = p.fractionCompleted
                Task { @MainActor in if case .loading(let old) = self.state, f > old { self.state = .loading(f) } }
            })
            ears = AsrManager(config: .default, models: models)
            pauses = try await VadManager()
            state = .loading(1)
            // without the natural voice it still works, with the voice macOS has
            do { mouth = try await Self.loadVoice() } catch { ScanLog.raw("voice: \(error)") }
            state = .ready
            UserDefaults.standard.set(true, forKey: "speechReady")
            return true
        } catch {
            state = .failed(error.localizedDescription)
            return false
        }
    }

    private static func loadVoice() async throws -> KokoroAneManager {
        let m: KokoroAneManager
        // no GPU: that one is busy with Qwen
        if #available(macOS 15.0, *) {
            m = KokoroAneManager(computeUnits: .aneTailCpu, version: .v3, foldedGenerator: false)
        } else {
            m = KokoroAneManager(computeUnits: .aneTailCpu)
        }
        try await m.initialize()
        return m
    }

    // MARK: hearing

    /// `names` are words it should expect, like class names.
    func expect(_ names: [String]) async { await ears?.setCustomVocabulary(names.map { CustomVocabularyTerm(text: $0) }) }

    private func words(in samples: [Float]) async throws -> String {
        guard let ears, samples.count >= Recording.rate / 2 else { return "" }
        var state = TdtDecoderState.make(decoderLayers: await ears.decoderLayerCount)
        return try await ears.transcribe(samples, decoderState: &state, language: .english).text
    }

    /// Follows a recording until the person is really done, then returns everything they said. nil if they said nothing for `wait` seconds.
    /// It listens to the voice itself, so a short pause to think doesn't end it. `pause` is how long they have to be quiet.
    func listen(to rec: Recording, pause: Double, wait: Double, finishNow: @escaping () -> Bool, live: @escaping (String) -> Void) async throws -> String? {
        guard let pauses else { return nil }
        let second = Recording.rate, chunk = VadManager.chunkSize
        var vad = VadStreamState.initial()
        var checked = 0, start = 0, first = -1, last = -1, read = 0, text = ""
        var size = 0, grew = Date()
        while !Task.isCancelled {
            while rec.count - checked >= chunk {
                let r = try await pauses.processStreamingChunk(rec.part(checked, checked + chunk), state: vad)
                vad = r.state
                checked += chunk
                if r.probability > 0.5 {
                    if first < 0 { first = checked - chunk }
                    last = checked
                }
            }
            if rec.count > size { size = rec.count; grew = Date() }
            // done, or far too long, or the microphone went away
            let stop = finishNow() || Date().timeIntervalSince(grew) > 5 || rec.count > 180 * second
            if first < 0 {
                if stop || checked - start > Int(wait * Double(second)) { return nil }
            } else {
                let from = max(start, first - second / 2)        // the start of a word is quiet
                let quiet = Double(checked - last) / Double(second)
                if stop || quiet >= Dialog.patience(text, pause: pause) {
                    text = try await words(in: rec.part(from, stop ? rec.count : last + second * 6 / 10))
                    if !text.isEmpty || stop { return text.isEmpty ? nil : text }
                    start = checked; first = -1; last = -1       // a noise, not words
                } else if last > read, rec.count - read > second / 2 {
                    read = rec.count
                    text = try await words(in: rec.part(from, read))
                    live(text)
                }
            }
            try? await Task.sleep(for: .milliseconds(80))
        }
        return nil
    }

    // MARK: talking

    /// A recording of the sentence, or nil if only the Mac's own voice is there.
    func say(_ text: String, voice: String) async -> Data? {
        do { return try await mouth?.synthesize(text: text, voice: voice) } catch { ScanLog.raw("voice: \(error)"); return nil }
    }

    // MARK: checking it

    /// Lets it listen to its own voice, with pauses in the middle, and prints what it heard. For `--voice-check`.
    func check() async {
        var t = Date()
        guard await prepare() else { print(message); return }
        print(String(format: "ready after %.1f s, natural voice: %@", Date().timeIntervalSince(t), mouth == nil ? "NO" : "yes"))
        func recorded(_ s: String, _ voice: String) async throws -> [Float] {
            guard let mouth else { return [] }
            return try await AudioConverter().resample(mouth.synthesizeDetailed(text: Talk.spoken(s), voice: voice).samples, from: 24000)
        }
        let quiet = { (seconds: Double) in [Float](repeating: 0, count: Int(seconds * Double(Recording.rate))) }
        do {
            for parts in [["Organize the PDFs in my downloads."], ["Yes, go ahead."], ["No."], ["Skip the resumes."],
                          ["I want you to organize the", "screenshots on my desktop", "from last week."],
                          ["Put the lab reports in school.", "And leave the bank statements alone."]] {
                for voice in ["af_heart", "am_michael"] {
                    var audio = quiet(0.6)
                    for p in parts { audio += try await recorded(p, voice) + quiet(1.6) }
                    // the way a microphone gives it: 48,000 numbers a second on two channels
                    let all = try AudioConverter(sampleRate: 48000).resample(audio + quiet(8), from: Double(Recording.rate)), rec = Recording()
                    let feed = Task.detached {              // four times as fast as someone talking
                        for i in stride(from: 0, to: all.count - 4800, by: 4800) {
                            let b = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!, frameCapacity: 4800)!
                            b.frameLength = 4800
                            for c in 0..<2 { for k in 0..<4800 { b.floatChannelData![c][k] = all[i + k] } }
                            rec.add(b)
                            try? await Task.sleep(for: .milliseconds(25))
                        }
                    }
                    let heard = try await listen(to: rec, pause: 2.5, wait: 20, finishNow: { false }, live: { _ in })
                    let waited = Double(rec.count - audio.count) / Double(Recording.rate) + 1.6
                    feed.cancel()
                    print("said: \(parts.joined(separator: " | "))\nheard (\(voice)): \(heard ?? "nothing")   [\(String(format: "%.1f", waited)) s after the last word]")
                }
            }
            let speaker = Speaker()
            speaker.volume = 0
            t = Date()
            let played = await speaker.speak("This is played without any sound.", voice: "af_heart", with: self)
            print(String(format: "playing it took %.1f s, speakers: %@", Date().timeIntervalSince(t), played ? "work" : "don't answer"))
            // every kind of sentence it says, twice, to find ones the voice can't do
            for s in ["Hi! What should I organize?", "You want me to organize the PDFs in Downloads. Is that right?", "Okay. Looking at the PDFs in Downloads.",
                      "52 files go to School, 17 to Personal and 5 to Work. I wasn't sure about 3 of them. Should I go ahead?",
                      "Which folder should I look in? Desktop, Downloads, or another one?", "Okay, bye!", "I found 3 duplicates, 12.4 GB in all.",
                      "Organized 74 items. Say undo if you want it all back.", "Yes.", "PHYS 141 Lab Report 7 stays where it is. That leaves 41. Should I go ahead?"] {
                for v in ["af_heart", "am_michael"] {
                    t = Date()
                    let a = try await recorded(s, v), took = Date().timeIntervalSince(t)
                    print("say: \(s)\n  sounds like: \(try await words(in: quiet(0.5) + a + quiet(0.5)))   [\(String(format: "%.2f s to make %.1f s", took, Double(a.count) / Double(Recording.rate)))]")
                }
            }
        } catch { print("FAILED: \(error)") }
    }
}

/// What the microphone heard, as the models want it: one channel, 16,000 numbers a second. The microphone adds to it from its own thread.
final class Recording: @unchecked Sendable {
    static let rate = 16000
    private static let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1)!

    private let lock = NSLock()
    private var samples: [Float] = []
    private var converter: AVAudioConverter?

    var count: Int { lock.withLock { samples.count } }
    func part(_ from: Int, _ to: Int) -> [Float] { lock.withLock { from < min(to, samples.count) ? Array(samples[max(0, from)..<min(to, samples.count)]) : [] } }
    func add(_ s: [Float]) { lock.withLock { samples += s } }

    private final class Once: @unchecked Sendable { var buffer: AVAudioPCMBuffer?; init(_ b: AVAudioPCMBuffer) { buffer = b } }

    func add(_ b: AVAudioPCMBuffer) {
        let n = Int(b.frameLength), channels = Int(b.format.channelCount), step = b.stride
        guard n > 0, let from = b.floatChannelData, let one = AVAudioFormat(standardFormatWithSampleRate: b.format.sampleRate, channels: 1),
              let mono = AVAudioPCMBuffer(pcmFormat: one, frameCapacity: b.frameLength), let to = mono.floatChannelData?[0] else { return }
        mono.frameLength = b.frameLength
        for i in 0..<n {
            var sum: Float = 0
            for c in 0..<channels { sum += from[c][i * step] }
            to[i] = sum / Float(channels)
        }
        if converter?.inputFormat != one { converter = AVAudioConverter(from: one, to: Self.format) }
        let room = AVAudioFrameCount(Double(n) * Self.format.sampleRate / one.sampleRate) + 512
        guard let converter, let out = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: room) else { return }
        let next = Once(mono)
        converter.convert(to: out, error: nil) { _, status in
            defer { next.buffer = nil }
            status.pointee = next.buffer == nil ? .noDataNow : .haveData
            return next.buffer
        }
        guard out.frameLength > 0, let p = out.floatChannelData?[0] else { return }
        add(Array(UnsafeBufferPointer(start: p, count: Int(out.frameLength))))
    }
}
