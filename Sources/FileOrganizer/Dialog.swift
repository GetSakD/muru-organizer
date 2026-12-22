import Foundation

/// The conversation: takes what the person said, does it, and gives back what to say.
/// Everything that moves files is decided here from the person's own words. The AI only helps to understand longer sentences
/// and to answer questions, so it can never apply or undo anything by itself.
@MainActor
final class Dialog {
    struct Line: Identifiable {
        let id = UUID()
        let mine: Bool          // the person said it
        let text: String
    }

    struct Answer { var say: String; var over = false }

    /// What a plain "yes" would answer.
    private enum Question { case none, apply, undo(String), place(String), start(Request), rule(String, then: Request?), show(Lookup.Hit) }

    private(set) var lines: [Line] = []
    private var question = Question.none
    private var lastPlace: URL?
    private let org: Organizer
    private let findSpace: (URL) async -> String
    private let tell: (String) async -> Void

    var waitsForYes: Bool {
        switch question {
        case .none, .place: return false
        case .apply, .undo, .start, .rule, .show: return true
        }
    }

    /// `findSpace` looks for duplicates and big files and says what it found. `tell` says something while the work goes on.
    init(org: Organizer, findSpace: @escaping (URL) async -> String, tell: @escaping (String) async -> Void) {
        self.org = org
        self.findSpace = findSpace
        self.tell = tell
    }

    static let goAhead = "Should I go ahead?"

    func greeting() -> String {
        if case .review = org.phase { return note(ask("There's a plan with \(files(org.plan.filter(\.include).count)) on the screen.")) }
        return note(lines.isEmpty ? "Hi! What should I organize?" : "I'm listening.")
    }

    func answer(_ words: String) async -> Answer {
        await org.stopPreparing()
        let said = waitsForYes && Self.soundsLikeNo(words) ? "No" : Self.tidy(words)
        lines.append(Line(mine: true, text: said))
        var a = await reply(said)
        a.say = note(a.say)
        return a
    }

    private func note(_ s: String) -> String { lines.append(Line(mine: false, text: s)); return s }

    private func ask(_ s: String) -> String { question = .apply; return s + " " + Self.goAhead }

    // MARK: understanding

    /// What was heard without the "um", and without the full stops that a pause to think leaves in the middle of a sentence.
    static func tidy(_ s: String) -> String {
        let t = Rx.replace("(?i)(?:^|(?<=\\s))(?:u+m+|u+h+|er+m*|hm+)\\b[,.…]*\\s*", in: s, with: "")
        return Rx.replace("(?i)[.…]+(?=\\s+(?:in|on|from|into|to|with|except|that|which|of|for)\\b)", in: t, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A short "no" is easily heard as one of these. After a yes or no question it counts as a no, which is the safe way to be wrong.
    static func soundsLikeNo(_ s: String) -> Bool { Rx.has("(?i)^\\W*(?:now|não|nao|know|knows|nor|non|noh|nã|nu)\\W*$", s) }

    /// How long someone has to be quiet before they're done: less after a plain yes or no, more in the middle of a sentence.
    static func patience(_ said: String, pause: Double) -> Double {
        let t = tidy(said)
        if isYes(t) || isNo(t) || isBye(t) || soundsLikeNo(t) { return min(1.3, pause) }
        let open = "and|or|but|the|a|an|my|to|in|into|on|from|for|of|with|called|named|like|because|so|then|except|put|move|organi[sz]e|sort|please|which|also|is|are|only|just|about|um+|uh+"
        return Rx.has("(?i)\\b(?:\(open))[ ,.…]*$|[,…]$", said) ? pause + 2 : pause
    }

    /// "Um, okay, could you please…" -> the part that matters
    static func plain(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: " .,!?\n"))
        return Rx.replace("(?i)^(?:(?:um+|uh+|hey|hi|hello|so|well|and|then|also|actually|now|please|can you|could you|would you|will you|i want you to|i'd like you to|i need you to)\\b[ ,]*)+(?=\\S)", in: t, with: "")
    }

    private static func onlyWords(_ s: String, from list: String) -> Bool {
        let allowed = Set(list.split(separator: " ").map(String.init))
        let w = Rx.all("[\\p{L}']+", in: s.lowercased().replacingOccurrences(of: "’", with: "'"))
        return !w.isEmpty && w.allSatisfy(allowed.contains)
    }

    /// Only a clear yes and nothing else. "Yes, but not the resumes" is not a yes.
    static func isYes(_ s: String) -> Bool {
        onlyWords(s, from: "yes yeah yep yup sure ok okay alright right please do it that go ahead and apply move them the files all of now just sounds looks good great perfect that's correct absolutely definitely changes for me thanks thank you i'm fine with cool nice awesome exactly you got start begin did what i said want")
            && Rx.has("(?i)\\b(yes|yeah|yep|yup|sure|ok|okay|alright|go ahead|do (?:it|that)|apply|move (?:them|it|the|all)|(?:sounds|looks|that's) (?:good|great|right|fine|perfect|correct)|perfect|absolutely|definitely|correct|exactly|start|you got it)\\b|^right\\b", s)
    }

    /// Says to do it, even if nothing was asked.
    static func isApply(_ s: String) -> Bool { isYes(s) && Rx.has("(?i)\\b(apply|move|go ahead|do it)\\b", s) }

    static func isNo(_ s: String) -> Bool {
        onlyWords(s, from: "no nope nah not now yet don't do it that wait hold on please thanks thank you i you never mind nevermind cancel forget drop leave them the it's plan list whole thing everything")
            && Rx.has("(?i)\\b(no|nope|nah|not|don't|wait|never ?mind|cancel|forget|drop)\\b", s)
    }

    static func isBye(_ s: String) -> Bool {
        onlyWords(s, from: "stop listening talking that's all it for now i'm i am we're done good bye goodbye thanks thank you no nope okay ok great perfect that will be be quiet")
            && Rx.has("(?i)\\b(stop|that's (?:all|it)|(?:i'm|i am|we're) (?:done|good)|bye|goodbye|thanks|thank you|that will be all|be quiet)\\b", s)
    }

    private func reply(_ said: String) async -> Answer {
        let t = Self.plain(said), asked = question
        question = .none
        if t.isEmpty { return Answer(say: "What should I do?") }
        switch org.phase {
        case .scanning, .applying: return Answer(say: "I'm still working on that. Press Cancel to stop it.")
        default: break
        }
        var reviewing = false
        if case .review = org.phase { reviewing = true }

        switch asked {
        case .apply where reviewing && Self.isYes(t): return Answer(say: await apply())
        case .undo(let file) where Self.isYes(t):
            guard let run = org.record(file), !run.undone else { return Answer(say: "That's already back where it was.") }
            let r = org.undo(run)
            org.phase = .done(r)
            return Answer(say: r)
        case .undo where Self.isNo(t): return Answer(say: "Okay, I left everything where it is.")
        case .place(let what):
            if Self.isNo(t) { return Answer(say: "Okay. What else can I do?") }
            if !Self.isAside(t), let r = Self.request(what, in: t) { return await start(r) }
        case .start(let r):
            if Self.isYes(t) { return r.action == .storage ? Answer(say: await space(r)) : await organize(r) }
            if Self.isNo(t) { return Answer(say: "Okay, I won't. What should I do instead?") }
            if let rule = CustomRules.fromWords(t) { return askRule(rule, then: r) }
            if r.action != .storage, Rx.has("(?i)^(?:how many|which|what(?:'s| is| are)?)\\b(?: (?:ones?|files?|will|would|are|is|do|does|you|it|they|that|those|these|happens?|going|gonna|to|be|move|moved|organi[sz]e|sort|in|there|exactly))*$", t) {
                return await describe(r)
            }
            if Self.isAside(t) {
                // an answer to something else, and then back to what was open
                var a = await other(said, t, reviewing: reviewing)
                if case .none = question, !a.over { question = .start(r); a.say += " And should I still do this: \(Self.short(r))?" }
                return a
            }
            if let better = Self.corrected(r, by: t) { return await start(better) }
        case .rule(let rule, let then):
            if Self.isYes(t) || Self.isNo(t) {
                if Self.isYes(t) { org.addRule(rule) }
                let done = Self.isYes(t) ? "Okay, that's a rule from now on. You can remove it in Settings." : "Okay, I didn't add that rule."
                guard let then else { return Answer(say: done) }
                let next = await start(then, then.action)
                return Answer(say: done + " " + next.say)
            }
        case .show(let hit):
            if Self.isYes(t) || Rx.has("(?i)^(?:open|show)\\b(?:\\s+(?:me|it|that|the|file|first|one|please))*$", t) {
                org.reveal(hit.url)
                return Answer(say: "Okay, here it is.")
            }
            if Self.isNo(t) { return Answer(say: "Okay. All of them are on the screen. Or tell me more about it.") }
        default: break
        }

        return await other(said, t, reviewing: reviewing)
    }

    private func askRule(_ rule: String, then: Request? = nil) -> Answer {
        question = .rule(rule, then: then)
        return Answer(say: "You want this as a rule from now on: \(rule). Is that right?")
    }

    /// Something said that isn't an answer to the open question.
    private func other(_ said: String, _ t: String, reviewing: Bool) async -> Answer {
        if reviewing {
            if Self.isApply(t) { return Answer(say: await apply()) }
            if Rx.has("(?i)\\b(cancel|never ?mind|forget it|drop (?:it|that|the plan))\\b", t), Self.isNo(t) {
                org.reset()
                return Answer(say: "Okay, I dropped the plan. Nothing was moved.")
            }
            if Self.isNo(t) { return Answer(say: "Okay, nothing was moved. Tell me what to change, or say cancel to drop the plan.") }
        }
        if Self.isBye(t) {
            return Answer(say: reviewing ? "Okay. The plan stays on the screen, and nothing was moved." : "Okay, bye!", over: true)
        }
        if Self.isNo(t) { return Answer(say: "Okay, bye!", over: true) }
        if Self.isYes(t) { return Answer(say: reviewing ? ask("The plan is still open.") : "Okay. What should I do next?") }

        if Rx.has("(?i)^(?:undo|put (?:it|them|everything|all of it|that) back)\\b", t) { return Answer(say: askUndo()) }
        if Rx.has("(?i)^what (?:did|have) you (?:just )?(?:do|done|move|moved|change|changed|organi[sz]ed?)\\b", t) { return Answer(say: lastCleanup()) }
        if let rule = CustomRules.fromWords(t) { return askRule(rule) }
        if reviewing, let s = await change(t) { return Answer(say: s) }

        let r = org.understood(t)
        if r.action == .find { return Answer(say: reviewing ? "Let's finish this plan first. Say yes to apply it, or cancel to drop it." : await look(for: r)) }
        let isQuestion = Rx.has("(?i)^(?:what|why|how|when|which|who|where|did|is|are|was|were|does|do you)\\b", t)
        if r.action == .storage && !isQuestion || Rx.has("(?i)^(?:what|which|do i have|are there|is there).*\\b(?:duplicates?|taking up|(?:largest|biggest) files?)\\b", t) {
            return await start(r, .storage)
        }
        if !isQuestion, Rx.has("(?i)\\b(?:\(Request.verbs))\\b", r.text) || r.to != nil || r.newName != nil || !r.notTypes.isEmpty || !r.notAbout.isEmpty { return await start(r) }
        return await think(said)
    }

    /// Small talk, a question or another command, so not the name of a folder or a change to a request.
    static func isAside(_ t: String) -> Bool {
        Rx.has("(?i)^(?:undo|put (?:it|them|everything|all of it|that) back|open|show|what|why|how|when|who|whose|where|did|is|are|was|were|does|do you|can you|tell me|thanks|thank you|nice|cool)\\b", t)
            || onlyWords(t, from: "hi hello hey the a all of them it that this these those one ones first second third fourth fifth last next two three four five both")
    }

    /// "organize the PDFs in Downloads", to come back to it later in the conversation.
    private static func short(_ r: Request) -> String { r.text.split(separator: " ").count <= 14 ? r.text : r.text.split(separator: " ").prefix(12).joined(separator: " ") + " and so on" }

    /// "Which ones?" before anything was looked at.
    private func describe(_ r: Request) async -> Answer {
        question = .start(r)
        let folder = r.folder(current: lastPlace ?? org.place.url) ?? lastPlace ?? org.place.url
        let (found, why) = await Organizer.fitting(r, in: folder, openFolders: org.openFolders)
        guard !found.isEmpty else { return Answer(say: (why ?? "I can't find any files like that in \(Place(folder).name).") + " What should I look for instead?") }
        let names = Self.list(found.prefix(3).map { Rules.withoutExt($0.lastPathComponent) })
        return Answer(say: "\(files(found.count)) in \(Place(folder).name)\(found.count > 3 ? ", for example" : ":") \(names). \(r.needsPick ? "I'll pick the ones you mean. " : "")I'll show you a plan first, and nothing moves before you say yes. Should I look?")
    }

    // MARK: doing it

    private func look(for r: Request) async -> String {
        org.section = .cleanUp
        org.find(r)
        await org.lookupDone()
        guard let l = org.lookup else { return "Okay, I stopped." }
        let what = r.about.isEmpty ? r.summary(in: r.place ?? "your folders") : r.about
        let counting = Rx.has("(?i)^\\W*(?:\\w+ )?how many\\b", r.text)
        if counting && l.hits.isEmpty { return "You have no \(r.about.isEmpty ? r.kinds ?? "files" : "files about " + r.about) in \(r.place ?? "your folders"), as far as I can see." }
        guard let first = l.hits.first else { return "I couldn't find \(what). Try other words, or something that's written in it." }
        if counting { return "I found \(files(l.total))\(r.about.isEmpty ? "" : " that could be about \(r.about)") in \(r.place ?? "your folders"). They're on the screen." }
        question = .show(first)
        let at = first.url.deletingLastPathComponent().path.replacingOccurrences(of: Rules.home.path + "/", with: "").split(separator: "/").suffix(3)
        let one = "\(first.name), in \(at.joined(separator: ", "))"
        if l.total == 1 { return "I found \(one). Should I show it to you?" }
        return l.isSure || r.about.isEmpty ? "I found \(l.total). The best one is \(one). Should I show it to you?"
            : "I'm not sure, but it could be \(one). \(l.hits.count - 1 == 1 ? "One more is" : "\(l.hits.count - 1) more are") on the screen. Should I show it to you?"
    }

    private func apply() async -> String {
        let n = org.plan.filter(\.include).count
        guard n > 0 else { return "Everything in the plan is unticked, so there is nothing to move." }
        await org.apply()
        if case .done(let msg) = org.phase { return org.nextAsk != nil ? await andNext(msg) : msg + (org.lastRun != nil ? " Say undo if you want it all back." : "") }
        return "Done."
    }

    /// Goes on with the second half of what they asked for.
    private func andNext(_ msg: String) async -> String {
        guard let next = org.nextAsk else { return msg }
        org.nextAsk = nil
        return msg + " Now the next part. " + (await start(org.understood(next))).say
    }

    private func askUndo() -> String {
        guard let last = org.history.first(where: { !$0.undone }) else { return "There is nothing to undo." }
        question = .undo(last.file)
        let n = last.moves.filter { !last.isRestored($0) }.count
        return "The last cleanup moved \(files(n)) in \((last.folder as NSString).lastPathComponent). Should I put \(n == 1 ? "it" : "them") back?"
    }

    private func lastCleanup() -> String {
        guard let last = org.history.first(where: { !$0.undone }) else { return "I haven't moved anything." }
        let to = last.byFolder.sorted { $0.moves.count > $1.moves.count }.prefix(3).map { "\($0.moves.count) to \(($0.folder as NSString).lastPathComponent)" }
        return "I moved \(files(last.moves.count)) in \((last.folder as NSString).lastPathComponent): \(Self.list(to))\(last.byFolder.count > 3 ? ", and some to other folders" : ""). It's all in History."
    }

    private func spaceFolder(_ r: Request) -> Place { r.place.flatMap { p in Place.standard.first { $0.name == p } } ?? Place.everything }

    private func space(_ r: Request) async -> String {
        org.section = .storage
        await tell("Okay, looking for duplicates, huge files and old installers. This can take a minute.")
        return Task.isCancelled ? "Okay, I stopped." : await findSpace(spaceFolder(r).url)
    }

    /// "organize the photos" + "the one on my desktop" -> one request
    private static func request(_ what: String, in place: String) -> Request? {
        if Request(place).place != nil, !Rx.has("(?i)\\b(?:\(Request.verbs))\\b", place) { return Request(what + " " + (Rx.has("(?i)^(?:in|on|from|inside)\\b", place) ? place : "in my " + Rx.replace("(?i)^(?:my|the) ", in: place, with: ""))) }
        let name = Rx.replace("(?i)^(?:it's |they're )?(?:(?:in|on|from|inside|the|my|one|called|named|folder)\\s+)*|\\s+folder$", in: place, with: "")
        guard !name.isEmpty, name.split(separator: " ").count <= 4, !Rx.has("(?i)\\b(?:\(Request.verbs))\\b", place) else { return nil }
        return Request(what + " in my \(name) folder")
    }

    /// "no, the photos" or "on my desktop" -> the request it asked about, with that changed. nil if it's about something else.
    static func corrected(_ r: Request, by said: String) -> Request? {
        let t = Rx.replace("(?i)^(?:(?:no|nope|nah|not that|yes|yeah|wait|sorry|actually|but|i (?:said|meant|want)|it's|make it|just|only)\\b[ ,.]*)+", in: said, with: "")
        if Rx.has("(?i)\\b(?:\(Request.verbs))\\b", t) { return Request(t) }
        let new = Request(t)
        guard new.action == r.action, !new.isEmpty, t.split(separator: " ").count <= 12 else { return nil }
        var all = r
        (all.cant, all.next) = (new.cant, new.next)
        if new.place != nil { all.place = new.place }
        if new.to != nil { all.to = new.to; all.loose = nil }
        if new.dates != nil { all.dates = new.dates; all.datesText = new.datesText }
        if new.notDates != nil { all.notDates = new.notDates; all.notDatesText = new.notDatesText }
        if !new.notAbout.isEmpty { all.notAbout = new.notAbout }
        if new.bigger != nil || new.smaller != nil { all.bigger = new.bigger; all.smaller = new.smaller }
        if new.count != nil { all.count = new.count; all.oldest = new.oldest }
        // "not the PDFs either"
        all.notTypes = r.notTypes.union(new.notTypes).subtracting(new.types)
        all.notExts = r.notExts.union(new.notExts).subtracting(new.exts)
        if new.into != nil { all.into = new.into }
        if new.keepNames { all.keepNames = true }
        if !new.types.isEmpty || !new.exts.isEmpty || !new.about.isEmpty {
            let more = Rx.has("(?i)^(?:and|also|plus)\\b|\\b(?:too|also|as well)\\W*$", said)
            all.types = more ? r.types.union(new.types) : new.types
            all.exts = more ? r.exts.union(new.exts) : new.exts
            all.about = new.about.isEmpty && more ? r.about : new.about
            if r.into == r.groupName { all.into = new.into ?? all.groupName }        // the name was made up from the kind of files
        }
        if new.byDate != nil { all.byDate = new.byDate; all.into = nil } else if new.byTopic { all.into = nil; all.byDate = nil } else if new.together { all.into = new.kinds == nil && new.about.isEmpty && new.into == "All Files" ? all.groupName ?? new.into : new.into }
        if new.stay { all.stay = true; all.into = nil }
        if all.into != nil { all.byDate = nil }
        all.text = "organize " + (all.place.map { all.summary(in: $0) } ?? Rx.replace(" in $", in: all.summary(in: ""), with: ""))
        return all
    }

    /// Asks where to look if that isn't clear, then says back what it understood. Nothing starts before a clear yes.
    private func start(_ r: Request, _ action: Request.Action = .organize) async -> Answer {
        var r = r
        r.action = action
        if r.cant != nil && r.isEmpty { return await organize(r) }          // it can't do that, and says so
        if action == .organize, r.place == nil, lastPlace == nil {
            question = .place(r.text)
            return Answer(say: "Which folder should I look in? Desktop, Downloads, or another one?")
        }
        question = .start(r)
        if action == .storage { return Answer(say: "You want me to look for duplicates and huge files in \(spaceFolder(r).name == "Everything" ? "your whole home folder" : spaceFolder(r).name). Is that right?") }
        let what = r.summary(in: r.place ?? lastPlace.map { Place($0).name } ?? org.place.name)
        let sorted = r.cant != nil ? " " + r.cant! : r.into == nil && r.to == nil && !r.byTopic && !r.stay && r.byDate == nil && r.kinds != nil ? " They'd be sorted by topic, unless you say together." : ""
        let then = r.next.map { " After that comes: \($0)." } ?? ""
        return Answer(say: "You want me to organize \(what.hasPrefix("Everything") ? "e" + what.dropFirst() : "the " + what).\(sorted)\(then) Is that right?")
    }

    private func organize(_ r: Request) async -> Answer {
        org.section = .cleanUp
        if r.place == nil, let lastPlace { org.place = Place(lastPlace) }
        if r.cant == nil || !r.isEmpty {
            await tell("Okay, I'm looking. Nothing moves yet.")
        }
        if Task.isCancelled { return Answer(say: "Okay, I stopped.") }       // End was pressed while it was talking
        org.ask(r)
        await org.scanDone()
        if !org.askProblem.isEmpty {
            if org.askProblem.hasPrefix("I couldn't find a folder") {
                question = .place(Rx.replace("(?i)\\s+(?:in|on|from|inside) (?:my |the )?\(NSRegularExpression.escapedPattern(for: r.place ?? ""))(?: folder)?", in: r.text, with: ""))
                return Answer(say: "I couldn't find a folder called \(r.place ?? "that"). Which folder is it in?")
            }
            return Answer(say: org.askProblem)
        }
        lastPlace = org.root
        switch org.phase {
        case .review: return Answer(say: ask(summary()))
        case .done(let msg): return Answer(say: await andNext(msg))
        default: return Answer(say: "Okay, I stopped. Nothing was moved.")
        }
    }

    // MARK: talking about the plan

    private func files(_ n: Int) -> String { "\(n) file\(n == 1 ? "" : "s")" }

    nonisolated static func list(_ s: [String]) -> String {
        s.count < 2 ? s.first ?? "" : s.dropLast().joined(separator: ", ") + " and " + s.last!
    }

    /// A file's new name without the date, which sounds odd out loud.
    private func name(_ p: PlanItem) -> String { Rx.replace("\\s*\\b20\\d{2}-\\d{2}-\\d{2}\\b", in: p.newStem, with: "") }

    private func target(_ p: PlanItem) -> String { p.branch.isEmpty ? p.type : p.branch }

    /// "57 go to School, 9 to Personal and 7 to Work. 11 only get a clearer name."
    private func summary() -> String {
        let on = org.plan.filter(\.include)
        let staying = on.filter { $0.source.deletingLastPathComponent().path == $0.destDir.path }.count
        let moving = on.filter { $0.source.deletingLastPathComponent().path != $0.destDir.path }
        let oneType = Set(moving.map(\.type)).count == 1
        let groups = Dictionary(grouping: moving) { oneType ? target($0) : $0.type }.map { ($0.key, $0.value.count) }.sorted { ($0.1, $1.0) > ($1.1, $0.0) }
        var s = ""
        if !groups.isEmpty {
            var parts = groups.prefix(4).enumerated().map { i, g in i == 0 ? "\(files(g.1)) \(g.1 == 1 ? "goes" : "go") to \(g.0)" : "\(g.1) to \(g.0)" }
            if groups.count > 4 { parts.append("\(groups.dropFirst(4).reduce(0) { $0 + $1.1 }) to other folders") }
            s = Self.list(parts) + "."
        }
        if staying > 0 { s += (s.isEmpty ? "" : " ") + "\(moving.isEmpty ? files(staying) : "\(staying)") only \(staying == 1 ? "gets" : "get") a clearer name." }
        let unsure = on.filter(\.unsure).count
        if unsure > 0 { s += " I wasn't sure about \(unsure == 1 ? "one of them" : "\(unsure) of them")." }
        return s.isEmpty ? "Everything in the plan is unticked." : s
    }

    /// Changes and questions about the plan that need no AI. nil if this isn't one.
    private func change(_ t: String) async -> String? {
        let places = Taxonomy.branches.map(\.name) + org.courses.map { Rules.cleanName($0, maxLength: 60) }
        let place = "(" + places.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|") + "|no category)"
        let t = Rx.replace("(?i)^(?:(?:yes|yeah|yep|sure|okay|ok|no|but|looks good|go ahead|everything|all of them)\\b[ ,]*(?:but\\b)?[ ,]*)+(?=\\S+ \\S)", in: t, with: "")

        if let g = Rx.groups("(?i)^(?:put|move|sort|change|send)\\s+(.+?)\\s+(?:in|into|to|under|as)\\s+(?:the |my )?\(place)(?: folder| category| instead)*$", in: t) {
            let hits = await find(g[1]).filter { org.plan[$0].canChoose }
            guard !hits.isEmpty else { return lost(g[1]) }
            return move(hits, to: g[2].lowercased() == "no category" ? "" : places.first { $0.lowercased() == g[2].lowercased() } ?? g[2])
        }
        if let g = Rx.groups("(?i)^(?:rename|call|name)\\s+(.+?)\\s+(?:to|as)\\s+(.+)$", in: t) {
            let hits = await find(g[1])
            guard hits.count == 1 else { return hits.isEmpty ? lost(g[1]) : ask("\(hits.count) files fit that, so I didn't rename any. Say more of the name.") }
            let p = org.plan[hits[0]], ext = p.unit.isFolder ? "" : Rules.fullExt(p.source), name = Rules.titleCase(Rules.cleanName(g[2]))
            org.plan[hits[0]].newName = ext.isEmpty ? name : "\(name).\(ext)"
            return ask("Okay, it will be called \(name).")
        }
        if let g = Rx.groups("(?i)^(?:only|just)\\s+(?:move |do |take |organi[sz]e )?(.+)$", in: t) { return keep(only: await find(g[1]), g[1]) }
        if let g = Rx.groups("(?i)^(?:skip|leave out|leave|ignore|(?:don't|do not) (?:move|touch|include|change|do|organi[sz]e)|untick|exclude|not|except(?: for)?|without)\\s+(.+?)(?:\\s+(?:alone|out|there|where (?:it is|they are)|as (?:it is|they are)))?$", in: t) {
            return skip(await find(g[1]), g[1])
        }
        if let g = Rx.groups("(?i)^why\\b(?:'s| is| are| did you put| does| do| did)?\\s*(.+)$", in: t) {
            let what = Rx.replace("(?i)\\s*\\b(?:in|into|under|(?:going|goes|go|went) (?:in|to|into))\\s+(?:the |my )?\(place).*$|\\s+(?:in )?there$", in: g[1], with: "")
            guard let i = match(what).first else { return nil }
            let p = org.plan[i]
            return "\(name(p)) goes to \(target(p)) because \(p.why.isEmpty ? "of the kind of file it is" : p.why)."
        }
        if let g = Rx.groups("(?i)^(?:what|which|how many)\\b.*\\b\(place)\\b", in: t), let b = places.first(where: { $0.lowercased() == g[1].lowercased() }) {
            let names = org.plan.filter { $0.include && $0.branch == b }.map(name)
            return names.isEmpty ? "Nothing goes to \(b)." : "\(files(names.count)) \(names.count == 1 ? "goes" : "go") to \(b)\(names.count > 3 ? ", for example" : ":") \(Self.list(Array(names.prefix(3))))."
        }
        if Rx.has("(?i)^(?:what|which|how many|read|tell me|show me|say)\\b.*\\b(?:plan|list|changes?|moving|move|going|again)\\b", t) { return ask(summary()) }
        return nil
    }

    private func move(_ hits: [Int], to branch: String) -> String {
        let ids = hits.map { org.plan[$0].id }
        for id in ids { org.choose(branch, for: id) }
        let one = org.plan.first { $0.id == ids[0] }
        return ask("Okay, \(ids.count == 1 ? one.map(name) ?? "that file" : files(ids.count)) \(ids.count == 1 ? "goes" : "go") to \(branch.isEmpty ? one?.type ?? "the main folder" : branch), and I'll remember that.")
    }

    private func skip(_ hits: [Int], _ what: String) -> String {
        let on = hits.filter { org.plan[$0].include }
        guard !hits.isEmpty else { return lost(what) }
        for i in on { org.plan[i].include = false }
        let left = org.plan.filter(\.include).count
        if left == 0 { return "Okay, then nothing is left to move. Tell me what you'd like instead, or say cancel." }
        return ask("Okay, \(on.count == 1 ? name(org.plan[on[0]]) + " stays where it is" : files(on.count) + " stay where they are"). That leaves \(left).")
    }

    private func keep(only hits: [Int], _ what: String) -> String {
        guard !hits.isEmpty else { return lost(what) }
        // what they skipped before stays skipped, unless that is all they mean now
        let on = hits.filter { org.plan[$0].include }, keep = Set(on.isEmpty ? hits : on)
        for i in org.plan.indices { org.plan[i].include = keep.contains(i) }
        return ask("Okay, only \(keep.count == 1 ? name(org.plan[keep.first!]) : "those \(keep.count) files").")
    }

    private func lost(_ what: String) -> String { "I couldn't find \(what) in the plan. Try saying part of the file's name." }

    /// Which files in the plan are meant: by type, category and words first, then the AI.
    private func find(_ what: String) async -> [Int] {
        let exact = match(what)
        if !exact.isEmpty { return exact }
        let r = Request(what)
        guard !r.about.isEmpty else { return [] }
        // the plan can change on the screen while the AI thinks
        let ids = org.plan.map(\.id), picked = await org.pickFromPlan(r)
        return picked.compactMap { i in org.plan.firstIndex { $0.id == ids[i] } }
    }

    private func match(_ what: String) -> [Int] {
        if Rx.fullMatch("(?i)(?:them|these|those|it|all|everything|all of (?:them|it|these))(?: all)?", what) { return Array(org.plan.indices) }
        let r = Request(Rx.replace("(?i)\\b(?:ones?|stuff|things?)\\b", in: what, with: ""))
        if r.kinds == nil && r.about.isEmpty { return [] }
        let inType = org.plan.indices.filter { i in
            let p = org.plan[i]
            return r.kinds == nil || r.types.contains(Taxonomy.typeName(for: p.unit)) || !p.unit.isFolder && r.exts.contains(p.source.pathExtension.lowercased())
        }
        if r.about.isEmpty { return inType }
        func words(_ s: String) -> [String] { Rx.all("[\\p{L}\\p{N}]+", in: s.lowercased()) }
        let wanted = words(r.about).filter { $0 != "the" && $0 != "and" }.map { $0.count > 3 && $0.hasSuffix("s") ? String($0.dropLast()) : $0 }
        let category = inType.filter { words(org.plan[$0].branch) == words(r.about) }
        if !category.isEmpty { return category }
        guard !wanted.isEmpty else { return [] }
        return inType.filter { i in
            let have = words(org.plan[i].newName + " " + org.plan[i].source.lastPathComponent)
            return wanted.allSatisfy { w in have.contains { w.count < 4 ? $0 == w : $0.hasPrefix(w) } }
        }
    }

    // MARK: the AI, for everything else

    static let instructions = """
    You are the friendly voice of File Organizer, a Mac app that sorts messy folders. You talk with the person out loud, so answer in one or two short, \
    natural sentences without lists or symbols. Use only the facts you are given. If you don't know something, say so. You can't move, delete or undo anything \
    yourself: the app does that after the person says yes, so never claim that you did it. Answer with JSON only.
    """

    private func think(_ said: String) async -> Answer {
        guard org.ai.isReady else { return Answer(say: "My AI is still getting ready, so I only understand simple requests. Try: organize the PDFs in Downloads.") }
        var facts = "Folders by file type: \(Taxonomy.types.map(\.name).joined(separator: ", ")). Categories inside them: \(Taxonomy.branches.map(\.name).joined(separator: ", ")).\n"
        facts += "The app can sort files in a folder, find a file, find duplicates and huge files, undo a cleanup, and follow rules such as \"always put receipts in Money\".\n"
        facts += "It remembers \(org.remembered) files it has read. Last cleanup: \(lastCleanup())\n"
        var reviewing = false
        if case .review = org.phase {
            reviewing = true
            let near = org.plan.filter { p in Rx.all("\\p{L}{4,}", in: said.lowercased()).contains { p.newName.lowercased().contains($0) } }
            facts += "A plan is on the screen and waits for a yes. \(summary())\nSome files in it:\n"
            facts += (near + org.plan).prefix(15).map { "- \($0.newStem), goes to \($0.type) \($0.branch)\($0.include ? "" : ", unticked")" }.joined(separator: "\n") + "\n"
        } else { facts += "No plan is open.\n" }
        let talk = lines.suffix(9).dropLast().map { ($0.mine ? "Person: " : "You: ") + $0.text }.joined(separator: "\n")
        let prompt = """
        Facts:
        \(facts)
        The conversation so far:
        \(talk.isEmpty ? "(it just started)" : talk)

        The person just said: "\(said)"

        Reply with ONLY one JSON object: {"say": "what you answer out loud", "do": "talk", "what": "", "to": ""}
        "do" is one of:
        - "talk": only answer, or ask a short question if it isn't clear what they want
        - "organize": they want files sorted. "what" is the full request with the folder if they named one, like "organize the photos in Downloads"
        \(reviewing ? """
        - "skip": some files in the plan should stay where they are. "what" says which, like "resumes"
        - "only": only some files in the plan should move. "what" says which
        - "move": some files in the plan belong in another category. "what" says which, "to" is the category
        """ : "")
        """
        guard let out = try? await org.ai.ask(prompt, images: [], instructions: Self.instructions, maxTokens: 220) else {
            return Answer(say: "Sorry, I couldn't think of an answer. Can you say it another way?")
        }
        ScanLog.raw("talk: " + out)
        let a = Self.parse(out)
        switch a.do {
        case "organize" where !a.what.isEmpty: return await start(Request(a.what))
        case "skip" where reviewing && !a.what.isEmpty: return Answer(say: skip(await find(a.what), a.what))
        case "only" where reviewing && !a.what.isEmpty: return Answer(say: keep(only: await find(a.what), a.what))
        case "move" where reviewing && !a.what.isEmpty:
            let to = Planner.branchName(a.to, courses: org.courses, rules: []), hits = await find(a.what).filter { org.plan[$0].canChoose }
            if !to.isEmpty { return Answer(say: hits.isEmpty ? lost(a.what) : move(hits, to: to)) }
        default: break
        }
        return Answer(say: a.say.isEmpty ? "Sorry, I didn't get that. You can say something like: organize the PDFs in Downloads." : a.say)
    }

    /// Reads the AI's answer. If it says it did something, that is replaced, because it can't.
    static func parse(_ s: String) -> (say: String, do: String, what: String, to: String) {
        var o: [String: Any] = [:]
        if let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}"), a < b {
            o = (try? JSONSerialization.jsonObject(with: Data(s[a...b].utf8)) as? [String: Any]) ?? [:]
        }
        func text(_ k: String) -> String { ((o[k] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        var say = text("say")
        if o.isEmpty && !s.contains("{") { say = s.trimmingCharacters(in: .whitespacesAndNewlines) }
        say = Rx.replace("[*_#`]", in: String(say.prefix(400)), with: "")
        if Rx.has("(?i)\\bI(?:'ve|’ve| have)?(?: just| already)? (?:moved|deleted|organi[sz]ed|sorted|renamed|removed|cleaned|put)\\b", say) { say = "I haven't changed anything. Tell me which files and which folder, and I'll make a plan first." }
        return (say, text("do").lowercased(), text("what"), text("to"))
    }
}
