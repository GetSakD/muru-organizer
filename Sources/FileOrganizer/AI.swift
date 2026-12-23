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

/// The Qwen that does the work: the normal one, or one that was trained on this Mac.
struct QwenChoice {
    let id: String
    let label: String
    let gigabytes: Double
    /// What it learned from sorting files: only the trained part (`adapter_config.json` and `adapters.safetensors`), or a whole trained model.
    var lessons: URL? = nil

    static let normal = QwenChoice(id: "mlx-community/Qwen3.5-4B-MLX-4bit", label: "Qwen 3.5 4B", gigabytes: 3.0)

    /// A trained one is only a choice on a Mac that has it.
    static var options: [QwenChoice] {
        let folder = Memory.url.deletingLastPathComponent().appendingPathComponent("Trained", isDirectory: true)
        return [normal] + (FileManager.default.fileExists(atPath: folder.path) ? [trained(in: folder)] : [])
    }

    static func trained(in folder: URL) -> QwenChoice {
        QwenChoice(id: "trained", label: "Qwen 3.5 4B, trained to sort files (trial)", gigabytes: 3.0, lessons: folder)
    }

    static func saved() -> QwenChoice {
        let id = UserDefaults.standard.string(forKey: "model") ?? ""
        return options.first { $0.id == id } ?? options.last ?? normal          // the trained one, until they pick the other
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
    private var helping: Task<ModelContainer?, Never>?      // the normal Qwen next to a trained one
    private var helperSeen = Qwen.Seen()
    private var loading = false

    var isReady: Bool { kind != .none }

    /// Set by the command line tool to use Ollama instead of the built-in model.
    var ollamaOnly: String?

    /// The command line tool uses this one, whatever is chosen in Settings.
    func use(trained folder: URL) { choice = .trained(in: folder) }

    /// Loads Qwen (downloading it the first time). Safe to call many times.
    func prepare() async {
        if let ollamaOnly { ollamaModel = ollamaOnly; kind = .ollama; status = "Using Ollama"; return }
        if container != nil { kind = .qwen; return }
        if loading { return }
        loading = true
        defer { loading = false }
        status = "Loading \(choice.label)…"
        MLX.Memory.cacheLimit = 1 << 30         // used memory is kept for the next question, by default without a real limit
        do {
            let (c, problem) = try await load(choice)
            container = c
            downloadProgress = nil
            kind = .qwen
            status = "\(choice.label) is running on this Mac. Private and free; nothing leaves your computer.\(problem)"
        } catch {
            downloadProgress = nil
            await fallback(reason: "Qwen couldn't load (\(error.localizedDescription)).")
        }
    }

    private func load(_ choice: QwenChoice) async throws -> (ModelContainer, String) {
        let part = choice.lessons.flatMap { FileManager.default.fileExists(atPath: $0.appendingPathComponent("adapter_config.json").path) ? $0 : nil }
        let whole = part == nil ? choice.lessons : nil
        let model = choice.lessons == nil ? choice.id : QwenChoice.normal.id
        let c = try await VLMModelFactory.shared.loadContainer(
            from: #hubDownloader(),
            using: #huggingFaceTokenizerLoader(),
            configuration: whole.map { ModelConfiguration(directory: $0, extraEOSTokens: ["<|im_end|>"]) } ?? ModelConfiguration(id: model, extraEOSTokens: ["<|im_end|>"]),
            progressHandler: { p in
                let f = p.fractionCompleted
                Task { @MainActor in
                    self.downloadProgress = f < 1 ? f : nil
                    if f < 1 {
                        self.status = String(format: "Downloading %@ (one time, about %.0f GB)… %.0f%%", choice.label, choice.gigabytes, f * 100)
                    }
                }
            }
        )
        guard let part else { return (c, "") }
        do { try await Qwen.learn(from: part, container: c); return (c, "") } catch {
            let problem = "The trained part couldn't load (\(error.localizedDescription)), so this is the normal Qwen 3.5 4B."
            print(problem)
            return (c, " " + problem)
        }
    }

    /// The model for this question. The trained one is better at names, but not at pictures, rules and picking files, so the
    /// normal one does those. It loads the first time it's needed.
    private func model(sorting: Bool) async -> (ModelContainer, Qwen.Seen)? {
        guard let container else { return nil }
        guard choice.lessons != nil, !sorting else { return (container, seen) }
        if helping == nil { helping = Task { try? await load(.normal).0 } }
        guard let normal = await helping?.value else { helping = nil; return (container, seen) }
        return (normal, helperSeen)
    }

    /// Waits until a model that is still loading or downloading can answer. Cancel stops the wait.
    func ready() async {
        await prepare()
        while loading && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
    }

    func switchModel(_ c: QwenChoice) async {
        UserDefaults.standard.set(c.id, forKey: "model")
        choice = c
        container = nil
        seen = Qwen.Seen()
        helping = nil
        helperSeen = Qwen.Seen()
        kind = .none
        await prepare()
    }

    /// Ask the AI. Pictures go to Qwen directly; other engines only get the text. `sorting` is for naming and sorting files by
    /// their words, which is what a trained Qwen has learned.
    func ask(_ prompt: String, images: [CGImage], instructions: String = Prompt.instructions, maxTokens: Int? = nil, sorting: Bool = false) async throws -> String {
        lastSpeed = ""
        switch kind {
        case .qwen:
            guard let (container, seen) = await model(sorting: sorting && images.isEmpty) else { throw err("Model not loaded") }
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

    /// Adds what was learned in training to the model in memory. The downloaded model itself stays as it is.
    static func learn(from folder: URL, container: ModelContainer) async throws {
        let adapter = try LoRAContainer.from(directory: folder)
        // "-1", every layer in the training tools, would crash here
        guard adapter.configuration.numLayers > 0 else {
            throw NSError(domain: "AI", code: 2, userInfo: [NSLocalizedDescriptionKey: "num_layers has to be a number above 0"])
        }
        try await container.perform { context in
            try adapter.load(into: context.model)       // fails when a name in it doesn't belong to this model
            eval(context.model.parameters())
        }
    }

    static func answer(_ prompt: String, instructions: String, images: [CGImage], container: ModelContainer, seen: Seen, maxTokens: Int) async throws -> (String, String) {
        let pictures = images.map { UserInput.Image.ciImage(CIImage(cgImage: $0)) }
        return try await container.perform { context in
            func prepared(_ text: String, _ pictures: [UserInput.Image]) async throws -> LMInput {
                try await context.processor.prepare(input: UserInput(
                    chat: (instructions.isEmpty ? [] : [.system(instructions)]) + [.user(text, images: pictures)],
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

    /// The answers by 0-based item. Reads lines like `1 | title | branch | 9` and JSON: `[{"item": 1, ...}, ...]` or `[[1, "title", "branch", 0.9]]`.
    /// The AI sometimes splits its lists, forgets a number or stops halfway, so everything that can be read counts.
    static func parseBatch(_ text: String, count: Int) -> [Int: AIAnswer] {
        var got: [(item: Int?, answer: AIAnswer)] = []
        func add(_ a: AIAnswer, _ item: Int?) { got.append((item.map { $0 - 1 }, a)) }
        /// An answer must never land on the file next to it. Without a number of its own it only counts if there is one for every item,
        /// so they can be counted off. Anything else is left out, and that item is asked again.
        func byItem() -> [Int: AIAnswer] {
            let times = Dictionary(grouping: got.compactMap(\.item), by: { $0 }).mapValues(\.count)
            let clear = got.allSatisfy { $0.item.map { times[$0] == 1 && (0..<count).contains($0) } ?? false }
            if !clear && got.count == count { return Dictionary(uniqueKeysWithValues: got.enumerated().map { ($0.offset, $0.element.answer) }) }
            return Dictionary(uniqueKeysWithValues: got.compactMap { g in g.item.flatMap { times[$0] == 1 && (0..<count).contains($0) ? ($0, g.answer) : nil } })
        }
        func sure(_ x: Any?) -> Double {
            guard let v = (x as? NSNumber)?.doubleValue ?? (x as? String).flatMap({ Double($0.trimmingCharacters(in: .whitespaces)) }) else { return 0.5 }
            return v <= 1 ? max(v, 0) : v <= 10 ? min(v / 9, 1) : min(v / 100, 1)
        }
        for piece in jsonPieces(text) {
            guard let j = try? JSONSerialization.jsonObject(with: Data(Rx.replace(",\\s*(?=[\\]}]$)", in: piece, with: "").utf8)) else { continue }
            if let o = j as? [String: Any] {
                guard o["title"] != nil || o["branch"] != nil || o["leave_alone"] != nil else { continue }
                var a = AIAnswer(title: (o["title"] as? String) ?? "", branch: (o["branch"] as? String) ?? "", folder: (o["folder"] as? String) ?? "")
                a.leaveAlone = (o["leave_alone"] as? Bool) ?? false
                a.confidence = sure(o["confidence"])
                add(a, (o["item"] as? NSNumber)?.intValue ?? (o["item"] as? String).flatMap { Int($0) })
            } else if var l = (j as? [Any])?[...] {
                while l.count >= 2 {
                    let item = (l.first as? NSNumber)?.intValue
                    if item != nil { l.removeFirst() }
                    guard let title = l.popFirst() as? String, let branch = l.popFirst() as? String else { break }
                    var a = AIAnswer(title: title, branch: branch, confidence: 0.5)
                    if let c = l.first as? NSNumber, c.doubleValue <= 1 { a.confidence = sure(c); l.removeFirst() }
                    add(a, item)
                }
            }
        }
        guard got.isEmpty else { return byItem() }
        for line in text.split(whereSeparator: \.isNewline) {
            var p = line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t*`\"")) }
            while p.first == "" { p.removeFirst() }          // "| 1 | title | branch | 9 |"
            while p.last == "" { p.removeLast() }
            guard p.count >= 3, let start = Rx.groups("^\\D{0,6}(\\d+)\\W*(.*)$", in: p[0]), let item = Int(start[1]) else { continue }
            p[0] = start[2]                                  // "1. title | branch | 9"
            var a = AIAnswer(confidence: 0.5)
            if let last = p.last, let g = Rx.groups("^(\\d+(?:\\.\\d+)?)\\D*$", in: last), let v = Double(g[1]) {
                a.confidence = last.contains(".") ? sure(v) : v <= 9 ? v / 9 : min(v / 100, 1)
                p.removeLast()
            }
            a.branch = p.removeLast()
            a.title = p.filter { !$0.isEmpty }.joined(separator: " ")          // a title can have a | of its own
            if !a.title.isEmpty { add(a, item) }
        }
        return byItem()
    }

    /// The innermost [lists] and {objects} in a text.
    private static func jsonPieces(_ text: String) -> [String] {
        var out: [String] = [], start: String.Index?, quoted = false, escaped = false
        for i in text.indices {
            let c = text[i]
            if quoted {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { quoted = false }
                continue
            }
            switch c {
            case "\"" where start != nil: quoted = true
            case "[", "{": start = i
            case "]", "}": if let s = start { out.append(String(text[s...i])); start = nil }
            default: break
            }
        }
        return out
    }
}
