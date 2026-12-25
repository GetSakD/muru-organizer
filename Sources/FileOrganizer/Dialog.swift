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
    private enum Question { case none, apply, undo(String), place(String), start([Request]), rule(String, then: Request?), show(Lookup.Hit), trash }

    private(set) var lines: [Line] = []
    private var question = Question.none
    private var lastPlace: URL?
    /// What the plan was made for, so "also the STL files" adds to it.
    private var steps: [Request] = []
    private var asked: Request? { steps.count == 1 ? steps[0] : nil }
    /// The next plan is this one with a change, and `back` is what they want in it now even if they took it out before.
    private var changing = false
    private var back = ""
    /// Typing goes straight to the plan. Someone who talks hears first what it understood, because words are easily misheard.
    var typing = false
    private let org: Organizer
    /// What a look for duplicates and huge files came to. `ticked` files go to the Trash after a yes.
    struct Found { var say: String; var ticked = 0 }
    typealias FindSpace = (_ folder: URL, _ asked: Request) async -> Found
    private let findSpace: FindSpace
    private let trash: () async -> String
    private let tell: (String) async -> Void

    var waitsForYes: Bool {
        switch question {
        case .none, .place: return false
        case .apply, .undo, .start, .rule, .show, .trash: return true
        }
    }

    /// `findSpace` looks for duplicates and big files, and `trash` moves the ticked ones to the Trash. `tell` says something while the work goes on.
    init(org: Organizer, findSpace: @escaping FindSpace, trash: @escaping () async -> String, tell: @escaping (String) async -> Void) {
        self.org = org
        self.findSpace = findSpace
        self.trash = trash
        self.tell = tell
    }

    static let goAhead = "Should I go ahead?"

    static let help = "Tell me which files, and where they should go, in your own words. I show you a plan, and you can write what should be different. I can also find a file, find duplicates and move the copies to the Trash, and undo a cleanup."
    static let safe = "I never delete files, and nothing leaves your Mac. Files go to the Trash only if you ask for it and say yes. You see a plan first, nothing moves before you say yes, and undo puts everything back."

    /// A plan on the screen has its own buttons for yes and no.
    var asksToApply: Bool { if case .apply = question { return true } else { return false } }

    /// Something that happened without the conversation, like a press on Apply.
    func tell(_ s: String) { question = .none; lines.append(Line(mine: false, text: s)) }

    /// A request that is already read, from a button.
    func propose(_ r: Request, words: String) async -> Answer {
        await org.stopPreparing()
        lines.append(Line(mine: true, text: words))
        var a = await start(r)
        a.say = note(a.say)
        return a
    }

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
        case .start(let all):
            let r = all[0]
            if Self.isYes(t) { return all.count > 1 ? await organize(all) : r.action == .storage ? Answer(say: await space(r)) : await organize(all) }
            if Self.isNo(t) { return Answer(say: "Okay, I won't. What should I do instead?") }
            let agrees = Rx.has("(?i)^\\W*(?:yes|yeah|yep|yup|sure|ok|okay|right|correct|exactly|that(?:'s| is) (?:right|correct))\\b", said)
            if all.count > 1 {
                if agrees, Request(Rx.replace("(?i)^\\W*(?:(?:yes|yeah|yep|yup|sure|ok|okay|right|correct|exactly|that(?:'s| is) (?:right|correct))\\b\\W*)+", in: said, with: "")).isEmpty { return await organize(all) }
                var a = await other(said, t, reviewing: reviewing, waiting: all)
                if case .none = question, !a.over { question = .start(all); a.say += " And should I still do all of what you said before?" }
                return a
            }
            if r.action == .storage, let better = Self.changedSpace(r, by: said) { return await start(better, .storage) }
            if r.action == .storage, agrees { return Answer(say: await space(r)) }
            if let rule = CustomRules.fromWords(t) { return askRule(rule, then: r) }
            if r.action != .storage, Rx.has("(?i)^(?:how many|which|what(?:'s| is| are)?)\\b(?: (?:ones?|files?|will|would|are|is|do|does|you|it|they|that|those|these|happens?|going|gonna|to|be|move|moved|organi[sz]e|sort|in|there|exactly))*$", t) {
                return await describe(r)
            }
            if Self.isAside(t) || Self.corrected(r, by: t).map({ !Self.isClear($0) || t.split(separator: " ").count > 6 }) ?? true, org.ai.isReady || Self.isAside(t) {
                // an answer to something else, and then back to what was open
                var a = await other(said, t, reviewing: reviewing, about: r)
                if case .none = question, !a.over { question = .start([r]); a.say += " And should I still do this: \(Self.short(r))?" }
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
        case .trash:
            if Self.isYes(t) { return Answer(say: await trash()) }
            if Self.isNo(t) { return Answer(say: "Okay, nothing went to the Trash. The list stays on the Storage page.") }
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
    private func other(_ said: String, _ t: String, reviewing: Bool, about open: Request? = nil, waiting: [Request]? = nil) async -> Answer {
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
        if Self.isNo(t) { return Answer(say: typing ? "Okay. Nothing was moved." : "Okay, bye!", over: true) }
        if Self.isYes(t) { return Answer(say: reviewing ? ask("The plan is still open.") : "Okay. What should I do next?") }

        if Rx.has("(?i)^(?:undo|put (?:it|them|everything|all of it|that) back)\\b", t) { return Answer(say: askUndo()) }
        if typing, Rx.has("(?i)^(?:help|what (?:else )?can (?:you|i|this|it)(?: \\w+)? (?:do|say|write|ask)|what do you do|how (?:does|do) (?:it|this|you|i)\\b(?: \\w+){0,3}? (?:work|use (?:it|this|you)|start)|what is this)\\b", t) { return Answer(say: Self.help) }
        if typing, Rx.has("(?i)\\b(?:is (?:it|this|that) safe|(?:will|do|can|could|would) (?:you|it|this) (?:ever )?(?:delete|remove|lose|break|upload|send))\\b", t) { return Answer(say: Self.safe) }
        if Rx.has("(?i)^what (?:did|have) you (?:just )?(?:do|done|move|moved|change|changed|organi[sz]ed?)\\b", t) { return Answer(say: lastCleanup()) }
        if let rule = CustomRules.fromWords(t) { return askRule(rule) }
        if let a = await spare(said, t, reviewing: reviewing, waiting: waiting) { return a }
        let several = reviewing ? steps : waiting ?? []
        if let a = await renameFolder(t, in: several, reviewing: reviewing) { return a }
        if reviewing, let s = await change(t) { return Answer(say: s) }

        let r = org.understood(t)
        if r.action == .find { return Answer(say: reviewing ? "Let's finish this plan first. Say yes to apply it, or cancel to drop it." : await look(for: r)) }
        let isQuestion = Rx.has("(?i)^(?:what|why|how|when|which|who|where|did|is|are|was|were|does|do you)\\b", t)
        // "do the same for Downloads", after something with several parts
        if steps.count > 1, let place = Request.same(t).flatMap({ Request($0).place }) { return await start(steps.map { var r = $0; r.place = place; return r }) }
        if !isQuestion, let more = await added(said, r, to: several) { (changing, back) = (reviewing, "\u{1}"); return await start(more) }
        // a message with several parts, or with words that aren't clear, is read as a whole by the AI
        let unsure = r.next != nil || r.cant != nil && (!r.isEmpty || t.split(separator: " ").count > 5) || !Self.isClear(r) || !Steps.covers(said, split(r))
        if !isQuestion, several.count > 1 || open == nil && unsure && !(reviewing && r.next == nil) {
            if typing, !org.ai.isReady, org.ai.downloadProgress == nil { await org.ai.ready() }
            if org.ai.isReady, let a = await read(said, r, reviewing: reviewing, now: several.isEmpty ? nil : several) { return a }
        }
        if !isQuestion, several.count > 1, !r.isEmpty, r.action == .organize { return await start(split(r)) }
        if r.next != nil, !isQuestion { return await start(split(r)) }
        if r.action == .storage && !isQuestion || Rx.has("(?i)^(?:what|which|do i have|are there|is there).*\\b(?:duplicates?|taking up|(?:largest|biggest) files?)\\b", t) {
            return await start(r, .storage)
        }
        // what every word of is understood needs no AI
        let now = open ?? (reviewing ? asked : nil)
        // "also the resume"
        let more = "(?!(?:\(Request.verbs)|call|name|make|keep|by)\\b)((?:\\S+\\s*){1,6}"
        if reviewing, let now, !isQuestion, let g = Rx.groups("(?i)^(?:(?:and|also|add|include|plus|with)\\s+)+\(more))$", in: said) ?? Rx.groups("(?i)^(?:(?:and|oh)\\s+)*(?!.*\\b(?:in|into|to|goes?|belongs?|should|is|are)\\b)\(more)?),?\\s+(?:too|as well)[\\s.!]*$", in: said),
           let better = Self.corrected(now, by: "also " + g[1]), better.kinds != now.kinds || better.about != now.about {
            (changing, back) = (true, g[1])
            return await start(better)
        }
        if reviewing, let now, !isQuestion, t.split(separator: " ").count <= 6, let better = Self.corrected(now, by: t), Self.isClear(better) { changing = true; return await start(better) }
        // "move those", and nothing was said before
        if typing, !reviewing, r.isEverything, r.place == nil, Rx.has("(?i)\\b(?:those|these|them)\\b", t), !Rx.has("(?i)\\b(?:all|everything)\\b", t) { return Answer(say: "Which files do you mean, and where should they go?") }
        if !isQuestion, Self.isClear(r), typing || Rx.has("(?i)\\b(?:\(Request.verbs))\\b", r.text) { return await start(r) }
        if typing, !org.ai.isReady, org.ai.downloadProgress == nil { await org.ai.ready() }
        if org.ai.isReady, let a = await think(said, about: now?.action == .organize ? now : nil, reviewing: reviewing) { return a }
        if !isQuestion, Rx.has("(?i)\\b(?:\(Request.verbs))\\b", r.text) || r.to != nil || r.newName != nil || !r.notTypes.isEmpty || !r.notAbout.isEmpty { return await start(r) }
        return Answer(say: org.ai.isReady ? "Sorry, I didn't get that. Tell me which files, and where they should go."
            : "My AI is still getting ready, so I only understand simple requests. Try: organize the PDFs in Downloads.")
    }

    /// "No, don't delete anything": that's done at once, and never asked about.
    private func spare(_ said: String, _ t: String, reviewing: Bool, waiting: [Request]?) async -> Answer? {
        let no = "(?i)(?:^|[\\s,;.])(?:(?:no|but|and|please|actually|wait|oh)\\b[ ,]*)*\\b(?:don'?t|do not|never|not|without|stop|no)\\s+(?:\\w+\\s+){0,2}?(?:delet\\w*|trash\\w*|remov\\w*|toss\\w*|throw\\w*(?: away| out)?|bin|eras\\w*|get(?:ting)? rid of)\\b\\s*([^,;.]*?)(?=$|[,;.]|\\s+(?:and|but|then)\\b)"
        let copies = "(?i)\\b(?:keep|leave)\\s+(?:all\\s+|both\\s+)?(?:of\\s+)?(?:the\\s+|my\\s+)?(?:extra\\s+)?(?:cop(?:y|ies)|\(Request.doubles))\\b()"
        let ns = said.replacingOccurrences(of: "’", with: "'") as NSString
        guard reviewing && !org.trash.isEmpty || waiting?.contains(where: { $0.action == .storage }) == true,
              let m = [no, copies].lazy.compactMap({ Rx.re($0).firstMatch(in: ns as String, range: NSRange(location: 0, length: ns.length)) }).first else { return nil }
        let what = ns.substring(with: m.range(at: 1)), rest = Self.plain(ns.replacingCharacters(in: m.range, with: " "))
        // "don't delete the beach one" is about that one. Anything it can't place means all of them
        let words = Rx.all("[\\p{L}\\p{N}]{3,}", in: what.lowercased()).filter { !["the", "any", "anything", "them", "those", "these", "that", "this", "all", "copies", "copy", "duplicates", "files", "file", "stuff", "things", "one", "ones", "yet", "please", "everything"].contains($0) && !Rx.fullMatch("(?i)(?:\(Request.doubles))", $0) }
        let some = words.isEmpty ? [] : org.trash.all.filter { f in org.trashTicked.contains(f.id) && words.contains { f.url.lastPathComponent.lowercased().contains($0) } }
        var say = ""
        if reviewing, !some.isEmpty {
            org.trashTicked.subtract(some.map(\.id))
            say = "Okay, \(Self.list(some.map(\.url.lastPathComponent))) \(some.count == 1 ? "stays" : "stay")."
        } else {
            say = "Okay, nothing goes to the Trash."
        }
        let left = (waiting ?? steps).filter { $0.action != .storage }
        if some.isEmpty {
            guard !left.isEmpty else { org.reset(); return Answer(say: say + (waiting == nil ? " So there's nothing left to do." : " What should I do instead?")) }
            // the copies can go where the others go now, so the plan is made again
            (changing, back) = (reviewing, "\u{1}")
            await tell(say)
            let a = await start(left)
            guard case .review = org.phase, rest.split(separator: " ").count > 1 else { return a }
        }
        // "no, don't delete anything, and leave the essay"
        if rest.split(separator: " ").count > 1 {
            let a = await other(rest, rest, reviewing: true)
            return some.isEmpty ? a : Answer(say: say + " " + a.say, over: a.over)
        }
        if org.plan.contains(where: \.include) || !org.trashTicked.isEmpty { return Answer(say: ask(say + " " + summary())) }
        org.reset()
        return Answer(say: say + " So there's nothing left to do.")
    }

    /// "Call the album folder Pictures 2026", when that folder is in the plan.
    private func renameFolder(_ t: String, in all: [Request], reviewing: Bool) async -> Answer? {
        for (i, r) in all.enumerated() {
            guard let into = r.into else { continue }
            let old = "(?:the |my |that )?(?:folder )?[\"“']?" + NSRegularExpression.escapedPattern(for: into) + "[\"”']?(?: folder| one)?"
            guard let g = Rx.groups("(?i)^(?:(?:no|wait|oh|actually|and|but|please|can you)\\b[ ,]*)*(?:(?:call|name|rename|make|change)\\s+\(old)\\s+(?:(?:in)?to |as )?|\(old)\\s+(?:should|must|has to) be (?:called |named )?)[\"“']?([^,;\"”]+?)[\"”']?(?: instead)?$", in: t) else { continue }
            let name = Rules.cleanName(g[1], maxLength: 60)
            guard !name.isEmpty, !Rx.has("(?i)^(?:in|on|by|with|and)\\b", name) else { continue }
            var new = all
            for j in new.indices where new[j].into.map(Planner.normalize) == Planner.normalize(into) { new[j].send(to: name) }
            new[i].send(to: name)
            (changing, back) = (reviewing, "\u{1}")
            return await start(new)
        }
        return nil
    }

    /// "Also the songs in Music Box" is one more step of the plan, and nothing in it changes. nil if it isn't that.
    private func added(_ said: String, _ r: Request, to all: [Request]) async -> [Request]? {
        guard !all.isEmpty, !Rx.has("(?i)^\\W*(?:no|nope|not|instead|actually|wait)\\b|\\binstead\\b", said) else { return nil }
        let also = Rx.has("(?i)^\\W*(?:(?:oh|ok|okay)\\b[ ,]*)*(?:and|also|plus|then|add|oh)\\b", said)
        func whole(_ s: Request) -> Bool { s.into != nil || s.to != nil || s.naming != nil || s.byDate != nil || s.action == .storage }
        var new = split(r)
        if !new.allSatisfy({ whole($0) && Self.isClear($0) && $0.cant == nil }) || !Steps.covers(said, new) {
            guard new.allSatisfy(whole) || also && Rx.has("(?i)\\b(?:in|into|to|goes?|called|named|by)\\b", said), org.ai.isReady, let s = await steps(from: said, now: nil), s.missed.isEmpty, !s.all.isEmpty, s.all.allSatisfy(whole) else { return nil }
            new = s.all
        }
        // the same files again, to another place, is a change and not one more
        let again = new.contains { n in all.contains { o in
            n.action != .storage && o.action != .storage && n.naming == nil && !o.rest && !n.rest
                && (n.isEverything || o.isEverything || !n.types.isDisjoint(with: o.types) || !n.exts.isDisjoint(with: o.exts) || !Set(n.about.components(separatedBy: " or ")).subtracting([""]).isDisjoint(with: o.about.components(separatedBy: " or ")))
        } }
        if again || !also && new.contains(where: { n in all.contains { $0.into != nil && $0.into.map(Planner.normalize) == n.into.map(Planner.normalize) } }) { return nil }
        // it looks where the others look
        if let p = all[0].place { for i in new.indices where new[i].place == nil { new[i].place = p } }
        var s = Steps(all)
        s.add(new)
        return s.all
    }

    /// The parts of a message, found without the AI.
    private func split(_ r: Request) -> [Request] {
        var all = [r]
        while let next = all.last?.next, all.count < 12 {
            all[all.count - 1].next = nil
            var q = org.understood(next)
            if q.place == nil { q.place = all[0].place }
            all.append(q)
        }
        all[all.count - 1].next = nil
        return all
    }

    /// Every word was understood without the AI: kinds of files, folders and dates.
    static func isClear(_ r: Request) -> Bool {
        if r.action == .storage { return r.unread.isEmpty }
        return r.cant != nil || !r.fileNames.isEmpty || r.whole != nil || (r.about.isEmpty || r.category != nil && (r.into != nil || r.to != nil)) && r.notAbout.isEmpty && !r.saysNothing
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
        question = .start([r])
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

    /// Undo is about files that moved. The Trash has its own way back.
    static func undoHint(_ done: String) -> String { done.contains("to the Trash") ? " Say undo to put the moved files back. What's in the Trash can be put back from there." : " Say undo if you want it all back." }

    private func apply() async -> String {
        let n = org.plan.filter(\.include).count + org.trashTicked.count
        guard n > 0 else { return "Everything in the plan is unticked, so there is nothing to move." }
        await org.apply()
        if case .done(let msg) = org.phase { return msg + (org.lastRun != nil ? Self.undoHint(msg) : "") }
        return "Done."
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

    private func spaceFolder(_ r: Request) -> Place { r.place != nil ? r.folder(current: org.place.url).map { Place($0) } ?? org.place : typing ? org.place : Place.everything }

    private func space(_ r: Request) async -> String {
        var r = r
        if r.clutter.isEmpty { r.clutter = Request.allClutter }
        if let p = r.place, r.folder(current: org.place.url) == nil { return "I couldn't find a folder called \(p), so I didn't look anywhere. Which folder do you mean?" }
        let folder = spaceFolder(r)
        org.section = .storage
        if typing { org.visit(folder.url) }
        let looking = "Looking for \(Self.inside(r.clutterText(in: folder.url == Place.everything.url ? "your home folder" : folder.name))). This can take a minute." + (r.cant.map { " " + $0 } ?? "")
        await tell(typing ? note(looking) : looking)
        if Task.isCancelled { return "Okay, I stopped." }
        let found = await findSpace(folder.url, r)
        if r.toTrash, found.ticked > 0 { question = .trash; return found.say }
        return found.say
    }

    /// "Everything in Downloads" in the middle of a sentence.
    private static func inside(_ s: String) -> String { s.hasPrefix("Everything") ? "e" + s.dropFirst() : s }

    /// "only the duplicates", "not the installers", "in my downloads", "and delete them". nil if it changes nothing.
    private static func changedSpace(_ r: Request, by said: String) -> Request? {
        let new = Request(said)
        var all = r
        if Rx.has("(?i)\\b(?:not|no|without|except|skip|forget)\\b", said) {
            if Rx.has("(?i)\\b(?:huge|large|big)\\b", said) { all.clutter.remove(.large) }
            if Rx.has("(?i)\\binstallers?\\b", said) { all.clutter.remove(.installers) }
        } else if new.action == .storage, new.clutter != Request.allClutter { (all.clutter, all.count, all.bySize) = (new.clutter, new.count, new.bySize); all.take(new) }
        if new.toTrash || Rx.has("(?i)\\b(?:delete|remove|trash|get rid of|throw)\\b.*\\b(?:them|it|those|copies|rest|others?)\\b", said) && !Rx.has("(?i)\\b(?:don't|dont|do not|never)\\b", said) { all.toTrash = true }
        if let p = new.place { all.place = p }
        return all.clutter == r.clutter && all.toTrash == r.toTrash && all.place == r.place || all.clutter.isEmpty ? nil : all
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
        let named = r.into != nil && r.into == r.groupName         // the name was made up from the kind of files
        if new.kinds != nil || !new.about.isEmpty {
            let more = Rx.has("(?i)^(?:and|also|plus|add|include)\\b|\\b(?:too|also|as well)\\b", said)
            all.types = more ? r.types.union(new.types) : new.types
            all.exts = more ? r.exts.union(new.exts) : new.exts
            all.apps = more ? r.apps.union(new.apps) : new.apps
            if more, r.isEverything { return nil }
            // "the PDFs" and "also the tax stuff" are two groups
            all.about = !more ? new.about : [r.about, new.about].filter { !$0.isEmpty }.joined(separator: " or ")
            all.either = more ? all.kinds != nil && !all.about.isEmpty : new.either
            if named { all.into = new.into ?? all.groupName }
        }
        all.take(new)
        all.text = "organize " + (all.place.map { all.summary(in: $0) } ?? Rx.replace(" in $", in: all.summary(in: ""), with: ""))
        return all
    }

    /// Asks where to look if that isn't clear, then says back what it understood. Nothing starts before a clear yes.
    private func start(_ r: Request, _ action: Request.Action = .organize) async -> Answer {
        var r = r
        r.action = action
        if r.cant != nil && r.isEmpty && action != .storage { return await organize([r]) }          // it can't do that, and says so
        if typing, action == .organize {
            if case .done = org.phase { org.reset() }
            return await organize([r])
        }
        if action == .organize, r.place == nil, lastPlace == nil {
            question = .place(r.text)
            return Answer(say: "Which folder should I look in? Desktop, Downloads, or another one?")
        }
        if typing, action == .storage { return Answer(say: await space(r)) }        // looking changes nothing, so there is nothing to ask first
        question = .start([r])
        if action == .storage {
            if r.clutter.isEmpty { r.clutter = Request.allClutter }
            question = .start([r])
            let then = !r.toTrash || r.clutter == [.large] ? "" : r.clutter == [.duplicates] ? " and move the extra copies to the Trash, so one of each stays" : r.clutter == [.asked] ? " and move them to the Trash" : " and move what you don't need to the Trash"
            return Answer(say: "You want me to look for \(Self.inside(r.clutterText(in: spaceFolder(r).name == "Everything" ? "your whole home folder" : spaceFolder(r).name)))\(then).\(r.cant.map { " " + $0 } ?? "") Is that right?")
        }
        let what = r.summary(in: r.place ?? lastPlace.map { Place($0).name } ?? org.place.name)
        let sorted = r.cant != nil ? " " + r.cant! : r.into == nil && r.to == nil && !r.byTopic && !r.stay && r.byDate == nil && r.kinds != nil ? " They'd be sorted by topic, unless you say together." : ""
        return Answer(say: "You want me to organize \(what.hasPrefix("Everything") ? "e" + what.dropFirst() : "the " + what).\(sorted) Is that right?")
    }

    /// Several steps make one plan.
    private func start(_ all: [Request]) async -> Answer {
        guard all.count != 1 else { return await start(all[0], all[0].action) }
        if typing {
            if case .done = org.phase { org.reset() }
            return await organize(all)
        }
        if all.contains(where: { $0.place == nil }), lastPlace == nil {
            question = .place(all[0].text)
            return Answer(say: "Which folder should I look in? Desktop, Downloads, or another one?")
        }
        question = .start(all)
        return Answer(say: "You want me to do \(all.count) things. \(listed(all)) Is that right?")
    }

    /// "1. … 2. …", so a part that is missing or wrong is easy to see
    private func listed(_ all: [Request]) -> String {
        let here = lastPlace.map { Place($0).name } ?? org.place.name
        // what it can't do is said with the plan
        return all.filter { $0.cant == nil || !$0.isEmpty || $0.action == .storage }.enumerated().map { "\($0 + 1). \($1.line(in: typing ? org.place.name : here))." }.joined(separator: typing ? "\n" : " ")
    }

    private func organize(_ all: [Request]) async -> Answer {
        let r = all[0]
        let left = Set(changing ? org.plan.filter { !$0.include && !$0.unsure }.map(\.source.path) : []), again = back
        (changing, back) = (false, "")
        org.section = .cleanUp
        if all.contains(where: { $0.place == nil }), let lastPlace, !typing { org.place = Place(lastPlace) }
        if all.count > 1 {
            await tell(typing ? note("This is what I understood:\n\(listed(all))\nI'm making one plan for all of it, and nothing moves yet.") : "Okay, I'm looking. Nothing moves yet.")
        } else if r.cant == nil || !r.isEmpty {
            if typing {
                let what = r.summary(in: r.place ?? org.place.name)
                await tell(note("\(what). \(r.cant.map { $0 + " " } ?? "")I'm looking for them now, and nothing moves yet."))
            } else { await tell("Okay, I'm looking. Nothing moves yet.") }
        }
        if Task.isCancelled { return Answer(say: "Okay, I stopped.") }       // End was pressed while it was talking
        steps = all
        org.ask(all)
        await org.scanDone()
        // what they took out of the plan stays out when they add something to it
        for i in org.plan.indices where left.contains(org.plan[i].source.path) { org.plan[i].include = false }
        for i in again.isEmpty ? [] : match(again) { org.plan[i].include = true }
        if !org.askProblem.isEmpty {
            if org.askProblem.hasPrefix("I couldn't find a folder") {
                question = .place(Rx.replace("(?i)\\s+(?:in|on|from|inside) (?:my |the )?\(NSRegularExpression.escapedPattern(for: r.place ?? ""))(?: folder)?", in: r.text, with: ""))
                return Answer(say: "I couldn't find a folder called \(r.place ?? "that"). Which folder is it in?")
            }
            return Answer(say: org.askProblem)
        }
        if steps.count == 1 || lastPlace == nil { lastPlace = typing ? org.place.url : org.root }
        switch org.phase {
        case .review: return Answer(say: ask(summary()))
        case .done(let msg):
            // nothing to do is an answer, not a page
            if typing, !org.didMove { org.reset() }
            return Answer(say: msg.replacingOccurrences(of: "\n", with: " "))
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
        let groups = Dictionary(grouping: moving) { steps.count > 1 ? $0.destDir.lastPathComponent : oneType ? target($0) : $0.type }.map { ($0.key, $0.value.count) }.sorted { ($0.1, $1.0) > ($1.1, $0.0) }
        var s = ""
        if !groups.isEmpty {
            var parts = groups.prefix(4).enumerated().map { i, g in i == 0 ? "\(files(g.1)) \(g.1 == 1 ? "goes" : "go") to \(g.0)" : "\(g.1) to \(g.0)" }
            if groups.count > 4 { parts.append("\(groups.dropFirst(4).reduce(0) { $0 + $1.1 }) to other folders") }
            s = Self.list(parts) + "."
        }
        if staying > 0 { s += (s.isEmpty ? "" : " ") + "\(moving.isEmpty ? files(staying) : "\(staying)") only \(staying == 1 ? "gets" : "get") a clearer name." }
        // a name they described is shown, so a wrong one is noticed before a yes
        if staying > 0 || asked?.naming != nil, let p = on.first(where: { $0.newName != $0.source.lastPathComponent }) { s += " \(on.count == 1 ? "" : "For example, ")\(p.source.lastPathComponent) becomes \(p.newName)." }
        let unsure = on.filter(\.unsure).count
        if unsure > 0 { s += " I wasn't sure about \(unsure == 1 ? "one of them" : "\(unsure) of them")." }
        let gone = org.trash.all.filter { org.trashTicked.contains($0.id) }
        if !gone.isEmpty {
            s += (s.isEmpty ? "" : " ") + "\(files(gone.count)) \(gone.count == 1 ? "goes" : "go") to the Trash\(gone.count > 3 ? "" : ": " + Self.list(gone.map(\.url.lastPathComponent)))."
            if !org.trash.duplicates.isEmpty { s += " One of each stays." }
        }
        if !org.problems.isEmpty { s += (s.isEmpty ? "" : " ") + org.problems.joined(separator: " ") }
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
        if let g = Rx.groups("(?i)^(?:skip|leave out|leave|ignore|take out|take(?=\\s.+\\sout$)|remove|drop|forget(?: about)?|(?:don't|do not) (?:move|touch|include|change|do|organi[sz]e)|untick|exclude|not|except(?: for)?|without)\\s+(.+?)(?:\\s+(?:alone|out|there|where (?:it is|they are)|as (?:it is|they are)))?$", in: t) {
            return skip(await find(g[1]), g[1])
        }
        if let g = Rx.groups("(?i)^why\\b(?:'s| is| are| did you put| does| do| did)?\\s*(.+)$", in: t) {
            let what = Rx.replace("(?i)\\s*\\b(?:in|into|under|(?:going|goes|go|went) (?:in|to|into))\\s+(?:the |my )?\(place).*$|\\s+(?:in )?there$", in: g[1], with: "")
            guard let i = match(what).first else { return nil }
            let p = org.plan[i]
            if asked?.into != nil, p.why.isEmpty || !p.canChoose { return "\(name(p)) looks like one of the files you asked for. Tell me to skip it if it isn't." }
            return "\(name(p)) goes to \(target(p)) because \(p.why.isEmpty ? "of the kind of file it is" : p.why)."
        }
        if let g = Rx.groups("(?i)^(?:what|which|how many)\\b.*\\b\(place)\\b", in: t), let b = places.first(where: { $0.lowercased() == g[1].lowercased() }) {
            let names = org.plan.filter { $0.include && $0.branch == b }.map(name)
            return names.isEmpty ? "Nothing goes to \(b)." : "\(files(names.count)) \(names.count == 1 ? "goes" : "go") to \(b)\(names.count > 3 ? ", for example" : ":") \(Self.list(Array(names.prefix(3))))."
        }
        if Rx.has("(?i)^(?:what|which)(?: files?| ones?)?\\b.*\\b(?:move|moving|happens?|in (?:it|the plan)|list|files)\\b", t) {
            let names = org.plan.filter(\.include).map(name)
            return ask(summary() + (names.isEmpty ? "" : " \(names.count > 5 ? "Some of them" : names.count == 1 ? "It's" : "They are")\(names.count > 5 ? ":" : "") \(Self.list(Array(names.prefix(5))))."))
        }
        if Rx.has("(?i)^(?:what|which|how many|read|tell me|show me|say)\\b.*\\b(?:plan|list|changes?|moving|move|going|again|happens?)\\b", t) { return ask(summary()) }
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
        if left == 0, org.trashTicked.isEmpty { return "Okay, then nothing is left to move. Tell me what you'd like instead, or say cancel." }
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
            return r.kinds == nil || r.isKind(p.unit)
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

    /// What the AI makes of a whole message. If it left something out, it's asked for that part.
    private func steps(from said: String, now: [Request]?) async -> Steps? {
        let here = org.place
        let folders = ((try? FileManager.default.contentsOfDirectory(at: here.url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .filter { Inventory.isDir($0) && !Inventory.isBundle($0) }.map(\.lastPathComponent).sorted()
        let before = lines.dropLast(), earlier = before.filter(\.mine).suffix(6).map(\.text).joined(separator: " ")
        let talk = before.suffix(6).map { ($0.mine ? "They: " : "You: ") + String($0.text.prefix(300)).replacingOccurrences(of: "\n", with: " ") }.joined(separator: " / ")
        func ask(have: String = "", missed: [String] = []) async -> Steps? {
            let prompt = Steps.prompt(said, folder: here.name, folders: Array(folders.prefix(25)), talk: talk, now: now.map(Steps.state), have: have, missed: missed)
            guard let out = try? await org.ai.ask(prompt, images: [], instructions: Steps.instructions, maxTokens: 500) else { return nil }
            ScanLog.raw("read: " + out)
            return Steps(out, said: said, earlier: earlier, folder: here.name, folders: folders)
        }
        guard var s = await ask() else { return nil }
        if !s.missed.isEmpty, let more = await ask(have: Steps.state(s.all), missed: s.missed) {
            s.add(more.all)
            s.missed = Steps.missed(said, in: Steps.state(s.all), s.all)
        }
        return s
    }

    /// The AI reads the whole message and says all of its steps. nil if it can't be asked, or if the words themselves say it better.
    private func read(_ said: String, _ rules: Request, reviewing: Bool, now: [Request]?) async -> Answer? {
        let best = await steps(from: said, now: now)
        let clear = split(rules)
        guard let best else { return nil }
        // the words say everything, and the AI left something out
        let nothing = best.all.isEmpty && !best.undo && best.skip.isEmpty
        if now == nil, nothing || !best.missed.isEmpty, clear.allSatisfy({ Self.isClear($0) && (nothing || $0.cant == nil) }), !rules.isEmpty || rules.cant != nil || rules.action == .storage { return await start(clear) }
        if best.undo, best.all.isEmpty { return Answer(say: askUndo()) }
        if !best.skip.isEmpty, best.all.isEmpty { let what = best.skip.joined(separator: " and "); return Answer(say: skip(await find(what), what)) }
        guard !best.all.isEmpty else {
            if reviewing { question = .apply }
            if best.say.isEmpty { return nil }
            // it asks something, or it isn't about files: anything else it says isn't its job
            return Answer(say: best.say.contains("?") && !Rx.has("(?i)only organi[sz]e", best.say) || best.say.hasPrefix("I haven't") ? best.say : Understood.onlyFiles)
        }
        (changing, back) = (reviewing && now != nil, "\u{1}")
        var all = now.map { Steps.kept($0, best.all, said) } ?? best.all
        if !best.missed.isEmpty {
            var no = Request("")
            no.cant = "I didn't get this part: \(Self.list(best.missed.map { "“\($0)”" }))."
            if all.count == 1 { all[0].cant = no.cant } else { all.append(no) }
        }
        return await start(all)
    }

    /// The AI answers a question, or changes a plan with one step. nil if it can't be asked.
    private func think(_ words: String, about request: Request?, reviewing: Bool) async -> Answer? {
        // of several requests in one message it reads the first, and the rest comes after that
        let whole = org.understood(words), said = request == nil ? whole.part ?? words : words
        var facts = "The folder on the screen: \(org.place.name). Files are sorted into folders by type (\(Taxonomy.types.map(\.name).joined(separator: ", "))) with categories inside them (\(Taxonomy.branches.map(\.name).joined(separator: ", "))), or all together in one folder.\n"
        facts += "The app can also find a file, find duplicates and huge files, undo a cleanup, and follow rules such as \"always put receipts in Money\". It shows a plan first, and nothing moves before they say yes. Everything stays on this Mac. It can move duplicates, old installers and files they describe exactly to the Trash, after a yes.\n"
        facts += "Last cleanup: \(lastCleanup())\n"
        if reviewing {
            let near = org.plan.filter { p in Rx.all("\\p{L}{4,}", in: said.lowercased()).contains { p.newName.lowercased().contains($0) } }
            facts += "A plan is on the screen and waits for a yes. \(summary())\nSome files in it:\n"
            facts += (near + org.plan).prefix(15).map { "- \($0.newStem), goes to \($0.type) \($0.branch)\($0.include ? "" : ", unticked")" }.joined(separator: "\n") + "\n"
        }
        let before = lines.dropLast()
        let talk = before.suffix(8).map { ($0.mine ? "Person: " : "You: ") + $0.text }.joined(separator: "\n")
        let prompt = Understood.prompt(said, facts: facts, request: request, reviewing: reviewing, talk: talk)
        guard let out = try? await org.ai.ask(prompt, images: [], instructions: Understood.instructions, maxTokens: 260) else { return nil }
        ScanLog.raw("read: " + out)
        guard let u = Understood(out) else { return nil }
        let what = u.files.joined(separator: " and ")
        switch u.kind {
        case .organize:
            changing = reviewing && request != nil
            var r = u.request(said, changing: request, earlier: before.filter(\.mine).suffix(6).map(\.text).joined(separator: " "))
            if request == nil { (r.next, r.place) = (whole.next, r.place ?? whole.place) }
            return r.isEmpty && !Rx.has("(?i)\\b(?:\(Request.verbs)|everything|all|mess)\\b", said) ? Answer(say: u.say.isEmpty ? "Which files do you mean, and where should they go?" : u.say) : await start(r)
        case .skip where reviewing && !what.isEmpty: return Answer(say: skip(await find(what), what))
        case .only where reviewing && !what.isEmpty: return Answer(say: keep(only: await find(what), what))
        case .move where reviewing && !what.isEmpty:
            let to = Planner.branchName(u.folder, courses: org.courses, rules: []), hits = await find(what).filter { org.plan[$0].canChoose }
            if !to.isEmpty { return Answer(say: hits.isEmpty ? lost(what) : move(hits, to: to)) }
        case .other:
            if reviewing { question = .apply }
            return Answer(say: Understood.onlyFiles)
        default: break
        }
        return Answer(say: u.say.isEmpty ? "Sorry, I didn't get that. Tell me which files, and where they should go." : u.say)
    }
}
