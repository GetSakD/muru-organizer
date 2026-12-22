import SwiftUI
import AVFoundation

/// Says things out loud: with the natural voice, or with the one macOS has if that one isn't there.
@MainActor
final class Speaker: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    var volume: Float = 1
    private let synth = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    private var waiting: CheckedContinuation<Void, Never>?
    private var turn = 0

    override init() {
        super.init()
        synth.delegate = self
    }

    static let voices = [("af_heart", "Heart"), ("af_bella", "Bella"), ("af_sarah", "Sarah"), ("am_michael", "Michael"), ("am_fenrir", "Fenrir"),
                         ("am_puck", "Puck"), ("bf_emma", "Emma (British)"), ("bm_george", "George (British)")]

    /// Starting the speakers can hang for many seconds when macOS has trouble with them, so it never happens on the window's thread.
    private let sound = DispatchQueue(label: "speakers")
    private var started = false

    /// Returns when it's done talking, or when `stop` is called. False if the speakers don't answer.
    func speak(_ text: String, voice: String, with speech: Speech) async -> Bool {
        stop()
        stoppedByPerson = false
        guard !text.isEmpty else { return true }
        let mine = turn, words = Talk.spoken(text)
        let recording = await speech.say(words, voice: voice)
        guard mine == turn, !Task.isCancelled else { return true }
        started = false
        let p = recording.flatMap { try? AVAudioPlayer(data: $0) }
        player = p
        p?.volume = volume
        p?.delegate = self
        let length = (p?.duration ?? 5 + Double(words.count) / 6) + 3
        // speakers that never start, or a sound that never ends, can't block the conversation
        let limit = Task {
            if p != nil { try? await Task.sleep(for: .seconds(4)) }
            if !Task.isCancelled, p == nil || started { try? await Task.sleep(for: .seconds(length)) }
            if !Task.isCancelled { stop() }
        }
        await withCheckedContinuation { c in
            waiting = c
            guard let p else { started = true; synth.speak(AVSpeechUtterance(string: words)); return }
            sound.async {
                let ok = p.play()
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    guard mine == self.turn else { return }
                    self.started = ok
                    if !ok { self.finished() }
                } }
            }
        }
        limit.cancel()
        return started || stoppedByPerson
    }

    /// The person stopped it.
    func hush() {
        stoppedByPerson = true
        stop()
    }
    private var stoppedByPerson = false

    private func stop() {
        turn += 1
        if let player { sound.async { player.stop() } }
        synth.stopSpeaking(at: .immediate)
        finished()
    }

    private func finished() {
        player = nil
        waiting?.resume()
        waiting = nil
    }

    nonisolated private func report(_ it: AnyObject) {
        let id = ObjectIdentifier(it)
        // late news about something it was stopped from saying doesn't count
        DispatchQueue.main.async { MainActor.assumeIsolated { if self.player.map({ ObjectIdentifier($0) == id }) ?? true { self.finished() } } }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { report(u) }
    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully ok: Bool) { report(p) }
    nonisolated func audioPlayerDecodeErrorDidOccur(_ p: AVAudioPlayer, error: Error?) { report(p) }
}

/// A spoken conversation: it listens until the person is done, answers out loud, and listens again until they say stop.
/// The microphone is off while it talks or works, so it never hears itself.
@MainActor
final class Talk: ObservableObject {
    enum State { case off, preparing, listening, thinking, speaking, paused }

    @Published private(set) var state = State.off
    @Published private(set) var lines: [Dialog.Line] = []
    @Published private(set) var silent = false                  // the Mac's speakers didn't answer, so it writes instead
    @Published private(set) var asking = false                  // it waits for a yes or no
    @Published var aloud = UserDefaults.standard.object(forKey: "talkAloud") as? Bool ?? true {
        didSet { UserDefaults.standard.set(aloud, forKey: "talkAloud"); if !aloud { speaker.hush() } }
    }
    @Published var voiceID = UserDefaults.standard.string(forKey: "spokenVoice") ?? Speaker.voices[0].0 {
        didSet { UserDefaults.standard.set(voiceID, forKey: "spokenVoice") }
    }
    /// How long someone has to be quiet before it answers.
    @Published var pause = UserDefaults.standard.object(forKey: "talkPause") as? Double ?? 2.5 {
        didSet { UserDefaults.standard.set(pause, forKey: "talkPause") }
    }

    let voice = Voice()
    let speech = Speech()
    private let speaker = Speaker()
    private var dialog: Dialog?
    private var job: Task<Void, Never>?

    /// Once someone has used the microphone, it's ready right away the next time.
    func warmUp() async { if UserDefaults.standard.bool(forKey: "speechReady") { _ = await speech.prepare() } }

    /// The microphone button: starts the conversation, interrupts it, or says "I'm done talking".
    func press(_ org: Organizer, _ storage: StorageCleaner) {
        switch state {
        case .off:
            let d = dialog ?? Dialog(org: org, findSpace: { await storage.report(for: $0) }, tell: { [weak self] s in await self?.say(s) })
            dialog = d
            state = .preparing
            silent = false
            job = Task {
                guard await speech.prepare() else { if !Task.isCancelled { state = .paused }; return }
                await speech.expect(["PDFs", "Screenshots", "Downloads", "Desktop"] + org.courses)
                if !Task.isCancelled { run { Dialog.Answer(say: d.greeting()) } }
            }
        case .paused:
            if speech.state == .ready { listen() } else { state = .off; press(org, storage) }
        case .listening: voice.finish()
        case .speaking: speaker.hush()          // then it listens
        case .thinking, .preparing: break
        }
    }

    /// A button instead of a spoken answer.
    func reply(_ words: String) {
        guard state != .off, state != .thinking else { return }
        job?.cancel()
        voice.cancel()
        speaker.hush()
        answer(words)
    }

    func end() {
        job?.cancel()
        state = .off
        asking = false
        voice.cancel()
        speaker.hush()
    }

    func sample() {
        Task { if await speech.prepare() { _ = await speaker.speak("Hi! This is how I sound. Should I organize your downloads?", voice: voiceID, with: speech) } }
    }

    /// The same sentence, written so it is read out right.
    static func spoken(_ s: String) -> String {
        var t = Rx.replace("[“”\"]", in: s, with: "")
        // a class like PHYS 141 is "one forty-one", and CHEM 101 is "one oh one"
        t = Rx.replace("\\b([A-Z]{2,5}) (\\d)([1-9]\\d)\\b", in: t, with: "$1 $2 $3")
        t = Rx.replace("\\b([A-Z]{2,5}) (\\d)0([1-9])\\b", in: t, with: "$1 $2 oh $3")
        return Rx.replace("\\b(\\d+(?:\\.\\d+)?) GB\\b", in: Rx.replace("\\b(\\d+(?:\\.\\d+)?) MB\\b", in: t, with: "$1 megabytes"), with: "$1 gigabytes")
    }

    /// For pictures of the window.
    func demo(_ s: State, _ said: [String]) {
        lines = said.enumerated().map { Dialog.Line(mine: $0.offset % 2 == 1, text: $0.element) }
        asking = said.last?.hasSuffix("ahead?") ?? false
        state = s
    }

    /// Gets something to say, says it, and listens again.
    private func run(_ next: @escaping () async -> Dialog.Answer) {
        state = .thinking
        asking = false
        job = Task {
            let a = await next()
            guard !Task.isCancelled else { return }
            asking = dialog?.waitsForYes ?? false
            await say(a.say)
            guard !Task.isCancelled else { return }
            if a.over { state = .off; return }
            try? await Task.sleep(for: .milliseconds(120))      // the end of its own voice
            if !Task.isCancelled { listen() }
        }
    }

    private func say(_ text: String) async {
        guard state != .off, !Task.isCancelled else { return }
        lines = dialog?.lines ?? []
        if lines.last?.text != text { lines.append(Dialog.Line(mine: false, text: text)) }
        guard aloud, !silent else { return }
        state = .speaking
        let worked = await speaker.speak(text, voice: voiceID, with: speech)
        guard state != .off, !Task.isCancelled else { return }
        silent = !worked
        state = .thinking
    }

    private func listen() {
        state = .listening
        voice.start(speech, pause: pause, wait: 30) { [weak self] words in
            guard let self, self.state == .listening else { return }
            if let words { self.answer(words) } else { self.state = .paused }
        }
    }

    private func answer(_ words: String) {
        guard let dialog else { return }
        lines = dialog.lines + [Dialog.Line(mine: true, text: words)]
        run { await dialog.answer(words) }
    }
}

/// The conversation at the bottom of the window.
struct TalkBar: View {
    @EnvironmentObject var org: Organizer
    @EnvironmentObject var talk: Talk
    @ObservedObject var voice: Voice
    @ObservedObject var speech: Speech

    private var status: String {
        switch talk.state {
        case .preparing: return speech.message
        case .listening where !voice.isOpen: return "One moment…"
        case .listening where voice.heard.isEmpty && talk.silent: return "Listening. Your Mac's speakers aren't answering, so I'm writing instead. Check that the lid is open and the right speakers are picked in System Settings > Sound."
        case .listening: return voice.heard.isEmpty ? "Listening. Take your time." : "Listening. I answer when you've been quiet for a moment, or press the microphone."
        case .thinking: return org.phase == .scanning ? "Working on it…" : "Thinking…"
        case .speaking: return "Talking. Press the microphone to interrupt."
        case .paused: return !speech.message.isEmpty ? speech.message : voice.problem.isEmpty ? "Press the microphone to go on." : voice.problem
        case .off: return ""
        }
    }

    private func bubble(_ text: String, mine: Bool) -> some View {
        Text(text).textSelection(.enabled)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(mine ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
            .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
            .padding(mine ? .leading : .trailing, 60)
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            if !talk.lines.isEmpty {
                // It scrolls inside a fixed height. Text that sizes itself here made the window's content taller than the screen, which looked blank.
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(talk.lines) { bubble($0.text, mine: $0.mine) }
                            if talk.state == .listening, !voice.heard.isEmpty { bubble(voice.heard, mine: true).opacity(0.7) }
                            Color.clear.frame(height: 1).id("end")
                        }
                        .padding(.horizontal, 14).padding(.top, 10)
                    }
                    .frame(height: talk.lines.count == 1 && talk.lines[0].text.count < 80 ? 54 : 160)
                    .onAppear { reader.scrollTo("end", anchor: .bottom) }
                    .onChange(of: talk.lines.count) { _, _ in reader.scrollTo("end", anchor: .bottom) }
                    .onChange(of: voice.heard) { _, _ in reader.scrollTo("end", anchor: .bottom) }
                }
            }
            HStack(spacing: 10) {
                TalkButton(size: 34)
                if case .loading(let f) = speech.state, talk.state == .preparing, f < 1 { ProgressView(value: f).frame(width: 90) }
                Text(status).foregroundStyle(talk.state == .listening ? .primary : .secondary).lineLimit(2)
                Spacer(minLength: 0)
                if talk.asking, talk.state != .thinking {
                    Button("No") { talk.reply("No") }
                    Button("Yes") { talk.reply("Yes") }.buttonStyle(.borderedProminent)
                }
                Button { talk.aloud.toggle() } label: { Image(systemName: talk.aloud ? "speaker.wave.2.fill" : "speaker.slash.fill") }
                    .buttonStyle(.borderless).help(talk.aloud ? "Answer in text only" : "Answer out loud")
                    .accessibilityLabel(talk.aloud ? "Answer in text only" : "Answer out loud")
                Button("End") { talk.end() }.help("Or say stop")
            }
            .frame(height: 38).padding(.horizontal, 14).padding(.vertical, 10)
        }
        .background(.bar)
    }
}

struct TalkButton: View {
    @EnvironmentObject var org: Organizer
    @EnvironmentObject var storage: StorageCleaner
    @EnvironmentObject var talk: Talk
    let size: CGFloat

    var body: some View {
        let listening = talk.state == .listening
        Button { talk.press(org, storage) } label: {
            Image(systemName: listening ? "waveform.circle.fill" : "mic.circle.fill").font(.system(size: size))
                .foregroundStyle(listening ? Color.red : Color.accentColor)
                .symbolEffect(.pulse, isActive: listening)
        }
        .buttonStyle(.plain).keyboardShortcut("l", modifiers: .command).disabled(talk.state == .thinking || talk.state == .preparing)
        .help(listening ? "I'm done talking (⌘L)" : "Talk with File Organizer (⌘L)")
        .accessibilityLabel(listening ? "I'm done talking" : "Talk with File Organizer")
    }
}

/// How it sounds and how long it waits, in Settings.
struct TalkSettings: View {
    @EnvironmentObject var talk: Talk

    var body: some View {
        Section("Talking") {
            Toggle("Answer out loud", isOn: $talk.aloud)
            HStack {
                Picker("Voice", selection: $talk.voiceID) { ForEach(Speaker.voices, id: \.0) { Text($0.1).tag($0.0) } }
                Button("Listen") { talk.sample() }.disabled(talk.state != .off)
            }
            Picker("Wait after I stop talking", selection: $talk.pause) {
                Text("1.5 seconds").tag(1.5)
                Text("2.5 seconds").tag(2.5)
                Text("4 seconds").tag(4.0)
            }
            Text("Its hearing and its voice run on this Mac. They are downloaded the first time you use the microphone (about 600 MB).")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
