import Foundation
import CoreImage
import MLX
import MLXVLM
import MLXLMCommon
import MLXHuggingFace
import HuggingFace
import Tokenizers
#if canImport(FoundationModels)
import FoundationModels
#endif

enum EngineKind: String {
    case qwen = "Qwen 3.5 (built in)"
    case apple = "Apple Intelligence"
    case ollama = "Ollama"
    case none = "No AI"
}

/// Which Qwen fits this Mac. Picked automatically from the Mac's memory.
struct QwenChoice {
    let id: String
    let label: String
    let gigabytes: Double

    static let options = [
        QwenChoice(id: "mlx-community/Qwen3.5-9B-MLX-4bit", label: "Qwen 3.5 9B (best)", gigabytes: 6.0),
        QwenChoice(id: "mlx-community/Qwen3.5-4B-MLX-4bit", label: "Qwen 3.5 4B (faster)", gigabytes: 3.0),
    ]

    static var memoryGB: Double { Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 }

    static var automatic: QwenChoice { memoryGB >= 15 ? options[0] : options[1] }

    static func saved() -> QwenChoice {
        let id = UserDefaults.standard.string(forKey: "qwenModel") ?? ""
        return options.first { $0.id == id } ?? automatic
    }
}

/// The AI inside the app. Qwen 3.5 runs on this Mac's GPU through Apple's MLX.
/// Apple Intelligence / Ollama are only used while Qwen is still downloading or if it fails to load.
@MainActor
final class AIEngine: ObservableObject {
    @Published private(set) var kind: EngineKind = .none
    @Published private(set) var status = "Getting the AI ready…"
    @Published private(set) var downloadProgress: Double?     // 0…1 while the model downloads
    @Published var choice = QwenChoice.saved()

    private(set) var lastSpeed = ""         // how long the last answer took, for the scan log
    private var container: ModelContainer?
    private var seen = Qwen.Seen()
    private var loading = false

    var isReady: Bool { kind != .none }

    /// Set by the command line tool to use Ollama instead of the built-in model.
    var ollamaOnly: String?

    /// Loads Qwen (downloading it the first time). Safe to call many times.
    func prepare() async {
        if let ollamaOnly { ollamaModel = ollamaOnly; kind = .ollama; status = "Using Ollama"; return }
        if container != nil { kind = .qwen; return }
        if loading { return }
        loading = true
        defer { loading = false }
        status = "Loading \(choice.label)…"
        do {
            let c = try await VLMModelFactory.shared.loadContainer(
                from: #hubDownloader(),
                using: #huggingFaceTokenizerLoader(),
                configuration: ModelConfiguration(id: choice.id, extraEOSTokens: ["<|im_end|>"]),
                progressHandler: { p in
                    let f = p.fractionCompleted
                    Task { @MainActor in
                        self.downloadProgress = f < 1 ? f : nil
                        if f < 1 {
                            self.status = String(format: "Downloading %@ (one time, about %.0f GB)… %.0f%%",
                                                 self.choice.label, self.choice.gigabytes, f * 100)
                        }
                    }
                }
            )
            container = c
            downloadProgress = nil
            kind = .qwen
            status = "\(choice.label) is running on this Mac. Private and free; nothing leaves your computer."
        } catch {
            downloadProgress = nil
            await fallback(reason: "Qwen couldn't load (\(error.localizedDescription)).")
        }
    }

    /// Waits until a model that is still loading or downloading can answer. Cancel stops the wait.
    func ready() async {
        await prepare()
        while loading && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
    }

    func switchModel(_ c: QwenChoice) async {
        UserDefaults.standard.set(c.id, forKey: "qwenModel")
        choice = c
        container = nil
        seen = Qwen.Seen()
        kind = .none
        await prepare()
    }

    /// Ask the AI. Pictures go to Qwen directly; other engines only get the text.
    func ask(_ prompt: String, images: [CGImage], instructions: String = Prompt.instructions, maxTokens: Int? = nil) async throws -> String {
        lastSpeed = ""
        switch kind {
        case .qwen:
            guard let container else { throw err("Model not loaded") }
            let (out, speed) = try await Qwen.answer(prompt, instructions: instructions, images: images, container: container, seen: seen,
                                                     maxTokens: maxTokens ?? 60 + 70 * max(1, Prompt.lastBatchSize))
            lastSpeed = speed
            return Self.stripThinking(out)
        case .apple:
            #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                let s = LanguageModelSession(instructions: instructions)
                return try await s.respond(to: prompt).content
            }
            #endif
            throw err("Apple Intelligence unavailable")
        case .ollama:
            return try await ollama(instructions + "\n\n" + prompt)
        case .none:
            throw err("No AI")
        }
    }

    static func stripThinking(_ s: String) -> String {
        if let r = s.range(of: "</think>") { return String(s[r.upperBound...]) }
        return s
    }

    // MARK: fallbacks

    private func fallback(reason: String) async {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), case .available = SystemLanguageModel.default.availability {
            kind = .apple
            status = "\(reason) Using Apple Intelligence for now."
            return
        }
        #endif
        if await ollamaReachable() {
            kind = .ollama
            status = "\(reason) Using Ollama for now."
            return
        }
        kind = .none
        status = "\(reason) No AI available."
    }

    private var ollamaModel = "gemma3:4b"

    private func ollamaReachable() async -> Bool {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/tags")!)
        req.timeoutInterval = 2
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["models"] as? [[String: Any]] else { return false }
        let names = models.compactMap { $0["name"] as? String }
        if let first = names.first, !names.contains(where: { $0.hasPrefix(ollamaModel) }) { ollamaModel = first }
        return !names.isEmpty
    }

    private func ollama(_ prompt: String) async throws -> String {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/generate")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 600
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": ollamaModel, "prompt": prompt, "stream": false, "think": false,
            "options": ["temperature": 0.1, "num_ctx": 8192]])
        let (data, _) = try await URLSession.shared.data(for: req)
        return ((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["response"] as? String) ?? ""
    }

    private func err(_ s: String) -> NSError { NSError(domain: "AI", code: 1, userInfo: [NSLocalizedDescriptionKey: s]) }
}

// MARK: - Asking Qwen

/// Every question starts with the same instructions: the categories, the rules and how to answer. Qwen reads them once
/// and goes on from there each time, so only the files themselves take reading time.
enum Qwen {
    /// What Qwen has already read. Only touched while the model is held, so one question at a time.
    final class Seen: @unchecked Sendable {
        struct Start { let key: String, tokens: [Int], cache: [KVCache], state: LMOutput.State }
        var starts: [Start] = []
    }

    static func answer(_ prompt: String, instructions: String, images: [CGImage], container: ModelContainer, seen: Seen, maxTokens: Int) async throws -> (String, String) {
        let pictures = images.map { UserInput.Image.ciImage(CIImage(cgImage: $0)) }
        return try await container.perform { context in
            func prepared(_ text: String, _ pictures: [UserInput.Image]) async throws -> LMInput {
                try await context.processor.prepare(input: UserInput(
                    chat: [.system(instructions), .user(text, images: pictures)],
                    processing: .init(resize: CGSize(width: 448, height: 448)),
                    additionalContext: ["enable_thinking": false]))
            }
            let parameters = GenerateParameters(maxTokens: maxTokens, temperature: 0.1)
            let input = try await prepared(prompt, pictures)
            let all = input.text.tokens.asArray(Int.self)

            var start = seen.starts.first { $0.key == instructions && all.starts(with: $0.tokens) }
            if start == nil, let other = try? await prepared("-", []) {
                let same = Array(zip(all, other.text.tokens.asArray(Int.self)).prefix { $0 == $1 }.map(\.0))
                if same.count >= 100, same.count < all.count {
                    let cache = try context.model.newCache(parameters: parameters)
                    let reading = try TokenIterator(input: LMInput(tokens: MLXArray(same.map(Int32.init)).expandedDimensions(axis: 0)),
                                                    model: context.model, cache: cache, parameters: parameters)
                    if let state = reading.state {
                        let new = Seen.Start(key: instructions, tokens: same, cache: cache.map { $0.copy() }, state: state)
                        seen.starts = Array(([new] + seen.starts.filter { $0.key != instructions }).prefix(3))
                        start = new
                    }
                }
            }

            let rest: LMInput
            if let start {
                let left = MLXArray(all[start.tokens.count...].map(Int32.init)).expandedDimensions(axis: 0)
                rest = LMInput(text: .init(tokens: left), image: input.image)
            } else { rest = input }
            let began = Date()
            let iterator = try TokenIterator(input: rest, model: context.model, cache: start?.cache.map { $0.copy() }, state: start?.state, parameters: parameters)
            let count = rest.text.tokens.size
            let (stream, task) = generateTask(promptTokenCount: count, modelConfiguration: context.configuration, tokenizer: context.tokenizer, iterator: iterator)
            var out = "", speed = ""
            for await g in stream {
                if let s = g.chunk { out += s }
                if let i = g.info {
                    speed = String(format: "read %d tokens (%d known) in %.1fs, wrote %d in %.1fs", count, all.count - count,
                                   max(0, Date().timeIntervalSince(began) - i.generateTime), i.generationTokenCount, i.generateTime)
                }
            }
            task.cancel()
            await task.value          // the next question must not start while this one still uses the model
            return (out, speed)
        }
    }
}

// MARK: - What we ask the AI

struct AIAnswer: Codable {
    var title = ""
    var branch = ""             // School, Money… or one of the classes
    var folder = ""             // only when one of the person's own rules names a folder
    var leaveAlone = false      // only when one of the person's own rules says so
    var confidence = 0.0
    var typed: String? = nil    // the name the person typed for it, which beats the title
    var chosen: String? = nil   // the category the person chose for it, which beats the branch ("" for none)
    var why: String? = nil      // the reason for its category, shown in the review
}

enum Prompt {
    static let instructions = """
    You organize a person's files so anything can be found in seconds. \
    For each item you get, decide two things: a clear title and the one branch it belongs to. \
    Titles are 2 to 7 words, topic first, like "CSS 142 Midterm 2 Study Guide" or "Chase Bank Statement". \
    If the current name already has real words or numbers (a person's name, a project, a number like -3), keep them all in the title. \
    Never invent facts. If you truly can't tell what something is, use a low confidence. \
    Answer with JSON only, no other text.
    """

    nonisolated(unsafe) static var lastBatchSize = 1

    /// The categories and what goes in each. `lessons` are categories the person corrected: "Rent Receipt May goes in Personal".
    static func categories(courses: [String], lessons: [String]) -> String {
        var p = "Branches (name: what goes there):\n" + Taxonomy.branches.map { "- \($0.name): \($0.hint)" }.joined(separator: "\n")
        if !courses.isEmpty {
            p += "\n" + courses.map { "- \($0): only things from this exact class. Work from any other class goes in School" }.joined(separator: "\n")
        }
        p += "\nPick the branch by what the item is for, not by one word in it. A receipt for a passport application is Personal, and a book or article read for a class is School."
        if !lessons.isEmpty {
            p += "\n\nThe person corrected these before, so sort similar items the same way:\n" + lessons.map { "- \($0)" }.joined(separator: "\n")
        }
        return p
    }

    /// What stays the same for every request of a clean-up. Qwen reads this only once.
    static func fixed(courses: [String], rules: [String], lessons: [String] = []) -> String {
        var p = instructions + "\n\n" + categories(courses: courses, lessons: lessons)
        if !rules.isEmpty {
            p += "\n\nThe person's own rules. They win over everything above, but only for items they are about:\n"
            p += rules.map { "- \($0)" }.joined(separator: "\n")
        }
        // every word the AI writes takes time, so the names of the fields are only spelled out when there are rules
        if rules.isEmpty {
            return p + """


            Reply with ONLY a JSON array, one short list per item, in order: number, clear title (2 to 7 words, no date, no extension), one branch from the list, confidence from 0 to 1:
            [[1, "clear title", "branch", 0.9]]
            """
        }
        return p + """


        Reply with ONLY a JSON array, one object per item, in order:
        [{"item": 1, "title": "clear title, 2 to 7 words, no date, no extension", "branch": "one branch from the list", "folder": "folder name if one of the person's own rules asks for one for this item, else empty", "leave_alone": false, "confidence": 0.9}]
        Set leave_alone to true only if one of the person's own rules says not to touch that item.
        """
    }

    static func batch(_ items: [String]) -> String {
        lastBatchSize = items.count
        return "Items to organize:\n\n" + items.joined(separator: "\n\n") + "\n\nReply with ONLY the JSON array for \(items.count == 1 ? "this item" : "these \(items.count) items")."
    }

    /// Parses `[[1, "title", "branch", 0.9], ...]`, `[{"item": 1, ...}, ...]` or a single object into answers keyed by 0-based item index.
    static func parseBatch(_ text: String) -> [Int: AIAnswer] {
        var objs: [[String: Any]] = []
        if let s = text.firstIndex(of: "["), let e = text.lastIndex(of: "]"), s < e,
           let arr = try? JSONSerialization.jsonObject(with: Data(text[s...e].utf8)) as? [Any] {
            let lists = arr.first is [Any] ? arr : arr.first is [String: Any] ? [] : [arr]          // one item may come without the outer brackets
            objs = arr.compactMap { $0 as? [String: Any] } + lists.compactMap { $0 as? [Any] }.filter { $0.count >= 3 }.map { l in
                ["item": l[0], "title": l[1], "branch": l[2], "confidence": l.count > 3 ? l[3] : 0.5]
            }
        } else if let s = text.firstIndex(of: "{"), let e = text.lastIndex(of: "}"), s < e,
                  let o = try? JSONSerialization.jsonObject(with: Data(text[s...e].utf8)) as? [String: Any] {
            objs = [o]
        }
        var res: [Int: AIAnswer] = [:]
        for (i, o) in objs.enumerated() {
            var a = AIAnswer()
            a.title = (o["title"] as? String) ?? ""
            a.branch = (o["branch"] as? String) ?? ""
            a.folder = (o["folder"] as? String) ?? ""
            a.leaveAlone = (o["leave_alone"] as? Bool) ?? false
            a.confidence = (o["confidence"] as? NSNumber)?.doubleValue ?? Double((o["confidence"] as? String) ?? "") ?? 0.5
            let n = ((o["item"] as? NSNumber)?.intValue ?? Int((o["item"] as? String) ?? "") ?? (i + 1)) - 1
            res[n] = a
        }
        return res
    }
}
