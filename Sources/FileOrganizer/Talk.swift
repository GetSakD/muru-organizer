import SwiftUI
import AVFoundation

/// Says things out loud with the voices that are on this Mac.
@MainActor
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var waiting: (id: ObjectIdentifier, done: CheckedContinuation<Void, Never>)?

    override init() {
        super.init()
        synth.delegate = self
    }

    /// Voices in the person's language, the most natural ones first.
    static func voices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { a, b in
                if a.quality != b.quality { return a.quality.rawValue > b.quality.rawValue }
                let here = AVSpeechSynthesisVoice.currentLanguageCode()
                if (a.language == here) != (b.language == here) { return a.language == here }
                return a.name < b.name
            }
    }

    /// The picked voice, else the best downloaded one, else the one macOS uses.
    static func voice(_ id: String) -> AVSpeechSynthesisVoice? {
        AVSpeechSynthesisVoice(identifier: id) ?? voices().first { $0.quality != .default }
            ?? AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode().hasPrefix("en") ? nil : "en-US")
    }

    /// Returns when it's done talking, or when `stop` is called.
    func speak(_ text: String, voice id: String) async {
        stop()
        guard !text.isEmpty else { return }
        let u = AVSpeechUtterance(string: text.replacingOccurrences(of: "“", with: "").replacingOccurrences(of: "”", with: ""))
        u.voice = Self.voice(id)
        let me = ObjectIdentifier(u)
        // a voice that never reports back can't block the conversation
        let limit = Task {
            try? await Task.sleep(for: .seconds(10 + Double(text.count) / 6))
            if !Task.isCancelled { stop() }
        }
        await withCheckedContinuation { c in
            waiting = (me, c)
            synth.speak(u)
        }
        limit.cancel()
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
        finished(waiting?.id)
    }

    private func finished(_ id: ObjectIdentifier?) {
        guard let w = waiting, w.id == id else { return }
        waiting = nil
        w.done.resume()
    }

    nonisolated private func report(_ u: AVSpeechUtterance) {
        let id = ObjectIdentifier(u)
        DispatchQueue.main.async { MainActor.assumeIsolated { self.finished(id) } }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { report(u) }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { report(u) }
}

/// A spoken conversation: it listens, answers out loud, and listens again until the person says stop.
/// The microphone is off while it talks or works, so it never hears itself.
@MainActor
final class Talk: ObservableObject {
    enum State { case off, listening, thinking, speaking, paused }

    @Published private(set) var state = State.off
    @Published private(set) var lines: [Dialog.Line] = []
    @Published var aloud = UserDefaults.standard.object(forKey: "talkAloud") as? Bool ?? true {
        didSet { UserDefaults.standard.set(aloud, forKey: "talkAloud"); if !aloud { speaker.stop() } }
    }
    @Published var voiceID = UserDefaults.standard.string(forKey: "talkVoice") ?? "" {
        didSet { UserDefaults.standard.set(voiceID, forKey: "talkVoice") }
    }

    let voice = Voice()
    private let speaker = Speaker()
    private var dialog: Dialog?
    private var hints: [String] = []
    private var job: Task<Void, Never>?

    /// The microphone button: starts the conversation, interrupts it, or says "I'm done talking".
    func press(_ org: Organizer, _ storage: StorageCleaner) {
        hints = ["PDFs", "Screenshots", "Downloads", "Desktop", "undo", "go ahead"] + Taxonomy.branches.map(\.name) + org.courses
        switch state {
        case .off:
            let d = dialog ?? Dialog(org: org, findSpace: { await storage.report(for: $0) }, tell: { [weak self] s in await self?.say(s, then: .thinking) })
            dialog = d
            run { Dialog.Answer(say: d.greeting()) }
        case .paused: listen()
        case .listening: voice.finish()
        case .speaking: speaker.stop()          // then it listens
        case .thinking: break
        }
    }

    func end() {
        job?.cancel()
        state = .off
        voice.cancel()
        speaker.stop()
    }

    func sample() { Task { await speaker.speak("Hi! This is how I sound.", voice: voiceID) } }

    /// For pictures of the window.
    func demo(_ s: State, _ said: [String]) {
        lines = said.enumerated().map { Dialog.Line(mine: $0.offset % 2 == 1, text: $0.element) }
        state = s
    }

    /// Gets something to say, says it, and listens again.
    private func run(_ next: @escaping () async -> Dialog.Answer) {
        state = .thinking
        job = Task {
            let a = await next()
            guard !Task.isCancelled else { return }
            await say(a.say, then: .thinking)
            guard !Task.isCancelled else { return }
            if a.over { state = .off; return }
            try? await Task.sleep(for: .milliseconds(250))      // the end of its own voice
            if !Task.isCancelled { listen() }
        }
    }

    private func say(_ text: String, then next: State) async {
        guard state != .off else { return }
        lines = dialog?.lines ?? []
        if lines.last?.text != text { lines.append(Dialog.Line(mine: false, text: text)) }
        if aloud {
            state = .speaking
            await speaker.speak(text, voice: voiceID)
        }
        if state != .off { state = next }
    }

    private func listen() {
        guard let dialog else { return }
        state = .listening
        voice.start(hints: hints, wait: 20) { [weak self] words in
            guard let self, self.state == .listening else { return }
            guard let words else { self.state = .paused; return }
            self.lines = dialog.lines + [Dialog.Line(mine: true, text: words)]
            self.run { await dialog.answer(words) }
        }
    }
}

/// The conversation at the bottom of the window.
struct TalkBar: View {
    @EnvironmentObject var org: Organizer
    @EnvironmentObject var storage: StorageCleaner
    @EnvironmentObject var talk: Talk
    @ObservedObject var voice: Voice

    private var status: String {
        switch talk.state {
        case .listening: return voice.heard.isEmpty ? "Listening…" : voice.heard
        case .thinking: return org.phase == .scanning ? "Working on it…" : "Thinking…"
        case .speaking: return "Talking. Press the microphone to interrupt."
        case .paused: return voice.problem.isEmpty ? "Press the microphone to go on." : voice.problem
        case .off: return ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(talk.lines.suffix(3)) { line in
                HStack(alignment: .top) {
                    if line.mine { Spacer(minLength: 80) }
                    Text(line.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(line.mine ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                    if !line.mine { Spacer(minLength: 80) }
                }
            }
            HStack(spacing: 10) {
                TalkButton(size: 34)
                Text(status).foregroundStyle(talk.state == .listening ? .primary : .secondary).lineLimit(2)
                Spacer()
                Button { talk.aloud.toggle() } label: { Image(systemName: talk.aloud ? "speaker.wave.2.fill" : "speaker.slash.fill") }
                    .buttonStyle(.borderless).help(talk.aloud ? "Answer in text only" : "Answer out loud")
                    .accessibilityLabel(talk.aloud ? "Answer in text only" : "Answer out loud")
                Button("End") { talk.end() }.help("Or say stop")
            }
        }
        .padding(14).background(.bar)
        .overlay(alignment: .top) { Divider() }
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
        .buttonStyle(.plain).keyboardShortcut("l", modifiers: .command).disabled(talk.state == .thinking)
        .help(listening ? "I'm done talking (⌘L)" : "Talk with File Organizer (⌘L)")
        .accessibilityLabel(listening ? "I'm done talking" : "Talk with File Organizer")
    }
}

/// How it sounds, in Settings.
struct TalkSettings: View {
    @EnvironmentObject var talk: Talk
    @State private var voices: [AVSpeechSynthesisVoice] = []

    private func name(_ v: AVSpeechSynthesisVoice) -> String {
        let kind = v.quality == .premium ? "premium" : v.quality == .enhanced ? "enhanced" : "basic"
        return "\(v.name) (\(v.language), \(kind))"
    }

    var body: some View {
        Section("Talking") {
            Toggle("Answer out loud", isOn: $talk.aloud)
            HStack {
                Picker("Voice", selection: $talk.voiceID) {
                    Text("Best one on this Mac").tag("")
                    ForEach(voices, id: \.identifier) { Text(name($0)).tag($0.identifier) }
                }
                Button("Listen") { talk.sample() }.disabled(talk.state != .off)
            }
            HStack {
                Text("Basic voices sound like a robot. macOS has free enhanced and premium ones to download in its Accessibility settings, in the list of system voices.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Open Settings") {
                    if let u = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension") { NSWorkspace.shared.open(u) }
                }
            }
        }
        .onAppear { voices = Speaker.voices() }
    }
}
