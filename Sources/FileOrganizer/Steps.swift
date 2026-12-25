import Foundation

/// A whole message as a list of steps. The AI reads all of it first and says what the steps are. Every step is then checked against
/// the person's own words here, and a part of the message that no step is about is noticed instead of dropped.
struct Steps {
    var all: [Request] = []
    var say = ""
    var skip: [String] = []             // files in the plan on the screen that should stay
    var undo = false
    var missed: [String] = []           // parts of the message in their words

    init(_ all: [Request] = []) { self.all = all }

    static let instructions = """
    You are the part of File Organizer, a Mac app, that reads what people write. Organizing files is the only thing the app does. \
    Read the WHOLE message first, work out everything they want, then write the steps in the order they should happen. \
    You never touch files yourself. Answer with JSON only.
    """

    /// `now` is a plan they may change, `have` the steps from a first reading that left out `missed`.
    static func prompt(_ said: String, folder: String, folders: [String], talk: String, now: String?, have: String = "", missed: [String] = []) -> String {
        """
        They are looking at the folder: \(folder)
        Folders inside it: \(folders.isEmpty ? "none" : folders.joined(separator: ", "))
        Conversation so far: \(talk.isEmpty ? "(it just started)" : talk)\(now.map { "\nThe plan on the screen now, which they may change: " + $0 } ?? "")
        The person just said: "\(said)"

        Reply with ONLY {"steps": [...], "say": ""}. Each step is one of:
        {"do":"move","files":[groups of files in short words],"except":[],"in":"folder they are in now, or empty","folder":"folder they go to"}
        {"do":"rename","files":[],"except":[],"in":"","name":"how they should be named, in their words"}
        {"do":"duplicates","in":"","trash":true or false,"keep":"which copy stays, if they say it"}
        {"do":"trash","files":[],"except":[],"in":""}
        {"do":"sort","files":[],"except":[],"in":"","by":"topic, month or year"}
        {"do":"undo"}\(now == nil ? "" : "\n{\"do\":\"skip\",\"files\":[]} for files in the plan that should stay where they are")
        Rules: files that go to different folders are different steps. Files that go to the same folder are one step. "files" is ["everything"] for all files, \
        ["everything else"] for what earlier steps leave over. Use "in" only when they name a folder the files are in, and then always: "the songs from Old" are the songs "in" Old. A folder that files go to is always "folder", never "in". \
        "biggest", "older than", numbers and dates stay in the words of "files". Name every group of files they mention, never leave one out. The name of a folder is not a group of files: "a folder Trips for my tickets and maps" is the files "tickets" and "maps" in the folder "Trips". What stays goes in "except", never in "files". \
        If it isn't about files, steps is [] and "say" is "I only organize files." \
        Files are in the folder they are looking at unless they name another, so never ask where the files are. They see the plan and say yes before anything happens, \
        so never ask for a confirmation or a detail you can leave empty. Only when no files and no folder are named at all is steps [] and "say" one short question.\(now == nil ? "" : " If they change the plan or add to it, write all its steps again with the change.")

        Examples (other folders, only to show the form):
        "receipts go in Money, my drawings from Old Mac in Art, leave the rest" -> {"steps":[{"do":"move","files":["receipts"],"folder":"Money"},{"do":"move","files":["drawings"],"in":"Old Mac","folder":"Art"}],"say":""}
        "call everything in Holiday Day 1, Day 2 and so on" -> {"steps":[{"do":"rename","files":["everything"],"in":"Holiday","name":"Day 1, Day 2 and so on"}],"say":""}
        "toss the extra copies in Downloads, keep the newest, then my recipes and the shopping lists together in Kitchen but not the cake one" -> \
        {"steps":[{"do":"duplicates","in":"Downloads","trash":true,"keep":"the newest"},{"do":"move","files":["recipes","shopping lists"],"except":["cake recipe"],"folder":"Kitchen"}],"say":""}
        "the 3 oldest songs to Old Music, that thing for grandma goes in Family, and name the zips by date" -> \
        {"steps":[{"do":"move","files":["3 oldest songs"],"folder":"Old Music"},{"do":"move","files":["thing for grandma"],"folder":"Family"},{"do":"rename","files":["zips"],"name":"by date"}],"say":""}
        "put those away" -> {"steps":[],"say":"Which files do you mean?"}\(missed.isEmpty ? "" : "\n\nYou read this message before and wrote \(have). This part isn't in it: \"\(missed.joined(separator: "\", \""))\". Now write ONLY the steps for that part, or no steps if it's in there after all.")
        """
    }

    /// nil if it can't be read. `folders` are the ones that are there, and `earlier` is what the person said before this.
    init?(_ s: String, said: String, earlier: String = "", folder current: String = "", folders: [String] = []) {
        guard let a = s.firstIndex(of: "{"), let o = Self.object(String(s[a...])), let list = o["steps"] as? [[String: Any]] else { return nil }
        say = Understood.honest((o["say"] as? String) ?? "")
        let words = said + " " + earlier, known = Planner.normalize(words), whole = Request(said)
        func says(_ name: String) -> Bool { !Planner.normalize(name).isEmpty && known.contains(Planner.normalize(name)) }
        func there(_ name: String) -> Bool { (folders + Place.standard.map(\.name)).contains { Planner.normalize($0) == Planner.normalize(name) } }
        let deletes = Rx.has("(?i)\\b(?:\(Request.gone)|can go(?!\\s+(?:in|into|to|on|under|with|inside)\\b)|(?:don'?t|do not|no longer|not) need(?:ed)?|useless|junk|toss|dump|bin|trash|only keep|keep (?:only )?(?:one|1|the))\\b", words)

        var kept: [[String: Any]] = []      // the steps that were understood
        for step in list.prefix(12) {
            func text(_ k: String) -> String { ((step[k] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            func texts(_ k: String) -> [String] {
                (step[k] as? [Any] ?? (text(k).isEmpty ? [] : [text(k)])).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && !Rx.fullMatch("(?i)(?:stuff|things?|files?) like (?:that|this|those)", $0) }
            }
            func bare(_ s: String) -> String { Rx.replace("(?i)^(?:my|the|a|an) |\\s+folder$", in: s, with: "") }
            var what = text("do").lowercased(), files = texts("files")
            let except = texts("except")
            var place = bare(text("in")), goal = bare(text("folder"))
            if Rx.fullMatch("(?i)(?:the )?(?:trash|bin|rubbish)(?: can)?", place) { place = "" }
            // it mixes these two up now and then: "to Big" is where files go
            if what == "move", goal.isEmpty, !place.isEmpty { (goal, place) = (place, "") }
            if !place.isEmpty, !says(place) || Planner.normalize(place) == Planner.normalize(current) { place = "" }

            // "photos by month": it makes up a folder for them
            if what == "move", !text("by").isEmpty, !says(goal) { (what, goal) = ("sort", "") }
            // "one called Money for bank and tax stuff": it says Money twice
            if what == "move", files.allSatisfy({ Planner.normalize($0) == Planner.normalize(goal) }), let better = Self.meant(for: goal, in: said) { files = better }

            var made: [Request] = []
            switch what {
            case "undo": undo = true; continue
            case "skip": skip += files; continue
            case "move":
                guard !goal.isEmpty, says(goal) || goal.contains("/") || Rx.has("(?i) (?:in|on) ", goal) else { continue }
                made = Self.requests(files)
                let by = text("by").lowercased()
                for i in made.indices {
                    made[i].send(to: goal)
                    if by.contains("month"), says("month") { made[i].byDate = .month } else if by.contains("year"), says("year") { made[i].byDate = .year }
                }
            case "sort":
                made = Self.requests(files)
                let by = text("by").lowercased()
                for i in made.indices { if by.contains("month") || by.contains("date") { made[i].byDate = .month } else if by.contains("year") { made[i].byDate = .year } else if by.contains("topic") || by.contains("categor") { made[i].byTopic = true } }
            case "rename":
                made = Self.requests(files)
                let name = text("name"), naming = Self.naming(name)
                for i in made.indices {
                    made[i].stay = true
                    if let naming { made[i].naming = naming; made[i].keepNames = true }
                    else if !name.isEmpty, says(name), !Rx.has("(?i)\\b(?:better|clear|clearer|proper|good|nice|nicer|sensible|readable|what|inside|contents?)\\b", name) { made[i].naming = .numbers(Rules.cleanName(name, maxLength: 60)); made[i].keepNames = true }
                }
            case "duplicates":
                var r = Request("delete duplicates" + (text("keep").isEmpty ? "" : " but keep " + text("keep")))
                // which copy stays is only up to them
                if r.keepNewest, !Rx.has("(?i)\\b(?:new\\w*|latest|last|recent\\w*)\\b", words) { r.keepNewest = false }
                let of = Self.requests(files.filter { !Rx.has("(?i)\\b(?:\(Request.doubles)|cop(?:y|ies))\\b|^(?:all|everything|files?)$", $0) })
                if of.count == 1, of[0].about.isEmpty { (r.types, r.exts, r.apps) = (of[0].types, of[0].exts, of[0].apps); (r.dates, r.datesText) = (of[0].dates, of[0].datesText) }
                if let keep = r.keepIn, !says(keep) { r.keepIn = nil }
                r.toTrash = deletes && (step["trash"] as? Bool ?? false)
                (r.next, r.cant) = (nil, nil)
                made = [r]
            case "trash":
                guard deletes else { continue }
                made = files.map { f in
                    var r = Request("delete " + f)
                    r.next = nil
                    if r.action != .storage { r.cant = r.cant ?? "I can't tell which files that is." }
                    return r
                }
            default: continue
            }
            kept.append(step)
            for i in made.indices {
                if !place.isEmpty { made[i].place = place }
                if !except.isEmpty, made[i].notAbout.isEmpty, Rx.has("(?i)\\b(?:not|no|but|except|don'?t|without|leave|skip|ignore|keep|never|other than|besides|stay)\\b", words) {
                    made[i].leave(out: except)
                }
                if made[i].action == .storage, !made[i].notAbout.isEmpty { made[i].cant = "I can't tell for sure which files are about “\(made[i].notAbout)”, so I won't put any of them in the Trash."; made[i].action = .organize }
                // these are said once for all of them
                if made[i].action == .organize, whole.keepNames, whole.naming == nil, made[i].naming == nil { made[i].keepNames = true }
                if whole.flat { made[i].flat = true }
                // "rename them" after "put them in Misc"
                if let p = made[i].place, !there(p), made[i].stay, let j = all.lastIndex(where: { $0.into.map(Planner.normalize) == Planner.normalize(p) }) {
                    if let n = made[i].naming { all[j].naming = n; all[j].keepNames = true }
                    continue
                }
                // "find the duplicates, and then delete them" is one step
                if made[i].clutter == [.duplicates], let j = all.lastIndex(where: { $0.clutter == [.duplicates] && $0.place == made[i].place }) { all[j].toTrash = all[j].toTrash || made[i].toTrash; continue }
                all.append(made[i])
            }
        }
        // dates and sizes are read from the message itself, so one step can't lose them
        if all.count == 1, all[0].action == .organize, whole.next == nil {
            if all[0].dates == nil { (all[0].dates, all[0].datesText) = (whole.dates, whole.datesText) }
            if all[0].bigger == nil, all[0].smaller == nil { (all[0].bigger, all[0].smaller) = (whole.bigger, whole.smaller) }
            if all[0].count == nil { (all[0].count, all[0].oldest, all[0].bySize) = (whole.count, whole.oldest, whole.bySize) }
            if all[0].place == nil, let p = whole.place, ![all[0].into, all[0].to].contains(where: { $0.map(Planner.normalize) == Planner.normalize(p) }) { all[0].place = p }
            if all[0].to == nil, let to = whole.to, all[0].into != nil { all[0].to = to }
        }
        lastWord()
        whereThey(said, folders)
        for i in all.indices {
            if let p = all[i].place, Rx.has("(?i)\\b(?:move|put|take|get|pull|send|throw|\\w+)\\b[^,;]*\\s(?:(?:from|out of) (?:my |the )?" + NSRegularExpression.escapedPattern(for: p) + "\\b|in (?:my |the )?" + NSRegularExpression.escapedPattern(for: p) + "(?: folder)? (?:in)?to\\b)", said) { all[i].takenOut = true }
        }
        for i in all.indices where !all[i].notExts.isEmpty || !all[i].notTypes.isEmpty { all[i].notExts.subtract(all[i].exts) }
        for i in all.indices { all[i].text = "organize " + Rx.replace(" in $", in: all[i].summary(in: all[i].place ?? ""), with: "") }
        // a step that was dropped above is a part that is missing
        let json = (try? JSONSerialization.data(withJSONObject: kept)).flatMap { String(data: $0, encoding: .utf8) } ?? s
        if !all.isEmpty { missed = Self.missed(said, in: json + Self.state(all), all) }
    }

    /// The files for a folder: "one called Money for bank and tax stuff" -> bank, tax stuff
    private static func meant(for folder: String, in said: String) -> [String]? {
        let name = NSRegularExpression.escapedPattern(for: folder)
        guard !folder.isEmpty, let g = Rx.groups("(?i)\\b\(name)[\"”]?(?:\\s+folder)?\\s+(?:is\\s+)?(?:for|with)\\s+(.+?)(?=\\s*(?:[,;.!?]|$|\\b(?:and|then|also)\\s+(?:then\\s+|also\\s+)?(?:one|a|an|another|put|move|delete|trash|rename|sort)\\b))", in: said) else { return nil }
        let files = Rx.replace("(?i)\\s+(?:and|or|plus)\\s+", in: g[1], with: "\n").components(separatedBy: "\n").map { Rx.replace("(?i)^(?:all\\s+)?(?:of\\s+)?(?:my|the)?\\s+(?=\\S)|^all\\s+", in: " " + $0, with: "").trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return files.isEmpty ? nil : files
    }

    /// "lease in Food, no wait lease in Home": a file can only go to one place, and what they said last counts.
    private mutating func lastWord() {
        func plain(_ r: Request) -> Bool { r.action == .organize && r.into != nil && r.dates == nil && r.count == nil && r.bigger == nil && r.smaller == nil && r.inName.isEmpty && r.fileNames.isEmpty && !r.rest && !r.either && r.notAbout.isEmpty && r.notTop == nil }
        for j in all.indices.reversed() where plain(all[j]) {
            for i in all.indices where i < j && plain(all[i]) && all[i].place == all[j].place && all[i].into != all[j].into {
                let (a, b) = (all[i], all[j])
                if a.kinds == nil, b.kinds == nil, !b.about.isEmpty {
                    let left = a.about.components(separatedBy: " or ").filter { !b.about.lowercased().components(separatedBy: " or ").contains($0.lowercased()) }
                    if left.isEmpty { all[i].cant = "gone" } else { all[i].about = left.joined(separator: " or ") }
                } else if a.about.isEmpty, b.about.isEmpty, a.kinds != nil, b.kinds != nil {
                    all[i].types.subtract(b.types); all[i].exts.subtract(b.exts); all[i].apps.subtract(b.apps)
                    if all[i].kinds == nil { all[i].cant = "gone" }
                }
            }
        }
        all.removeAll { $0.cant == "gone" }
    }

    /// "the photos from Trip" says where they are, and the AI forgets that now and then.
    private mutating func whereThey(_ said: String, _ folders: [String]) {
        let clauses = Self.parts(said)
        for f in folders where !all.contains(where: { $0.place.map(Planner.normalize) == Planner.normalize(f) }) {
            let name = NSRegularExpression.escapedPattern(for: f)
            for c in clauses where Rx.has("(?i)\\b(?:from|in|inside|out of|within)\\s+(?:my |the |that )?\(name)\\b", c) {
                let q = Request(c)
                for i in all.indices where all[i].place == nil && !all[i].rest && all[i].into.map(Planner.normalize) != Planner.normalize(f) {
                    let same = !all[i].types.isDisjoint(with: q.types) || !all[i].exts.isDisjoint(with: q.exts) || !all[i].about.isEmpty && all[i].about.components(separatedBy: " or ").contains { c.range(of: $0, options: .caseInsensitive) != nil }
                    if same { all[i].place = f }
                }
            }
        }
    }

    /// The answer as an object. It has a bracket too many or too few now and then.
    static func object(_ s: String) -> [String: Any]? {
        func read(_ s: String) -> [String: Any]? { try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] }
        if let b = s.lastIndex(of: "}"), let o = read(String(s[...b])) { return o }
        for dropping in [true, false] {
            var out = "", open: [Character] = [], quoted = false, escaped = false
            for c in s {
                if quoted {
                    out.append(c)
                    if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { quoted = false }
                    continue
                }
                if c == "\"" { quoted = true }
                if c == "{" || c == "[" { open.append(c) }
                if c == "}" || c == "]" {
                    let mine: Character = c == "}" ? "{" : "["
                    if open.last != mine {
                        guard !dropping, open.contains(mine) else { continue }
                        while let last = open.last, last != mine { out.append(last == "{" ? "}" : "]"); open.removeLast() }
                    }
                    open.removeLast()
                }
                out.append(c)
                if open.isEmpty { break }
            }
            for last in open.reversed() { out.append(last == "{" ? "}" : "]") }
            if let o = read(out) { return o }
        }
        return nil
    }

    /// Steps for a part that was left out before.
    mutating func add(_ more: [Request]) {
        for r in more {
            let line = r.line(in: "")
            if all.contains(where: { $0.line(in: "") == line }) { continue }
            if r.action == .storage, let i = all.firstIndex(where: { $0.action == .storage && $0.clutter == r.clutter && $0.place == r.place && r.clutter == [.duplicates] }) { all[i].toTrash = all[i].toTrash || r.toTrash; continue }
            // the names were for these files, and not for the ones that should stay
            if r.stay, let i = all.firstIndex(where: { a in a.stay && a.naming?.text == r.naming?.text && !a.about.isEmpty && all.contains { $0.notAbout == a.about } }) { all[i] = r; continue }
            all.insert(r, at: all.firstIndex { $0.rest } ?? all.count)
        }
    }

    /// The steps after they changed the plan. A step that is gone without a word about it was forgotten, so it stays.
    static func kept(_ old: [Request], _ new: [Request], _ said: String) -> [Request] {
        guard !Rx.has("(?i)\\b(?:only|just|nothing|everything|all of (?:it|them)|start over|from scratch)\\b", said) else { return new }
        func same(_ n: Request, _ o: Request) -> Bool {
            n.action == o.action && n.types.isSuperset(of: o.types) && n.exts.isSuperset(of: o.exts) && (o.about.isEmpty || n.about == o.about) && n.rest == o.rest && (n.naming == nil) == (o.naming == nil)
        }
        var out = new
        // "put the videos in Movies instead": the others go to new folders here, so this one does too
        for i in out.indices where out[i].into == nil && old.contains(where: { same(out[i], $0) && $0.into != nil && $0.to == nil }) {
            if let to = out[i].to, !to.contains("/") { (out[i].into, out[i].to) = (to, nil) }
        }
        let cancels = Rx.has("(?i)\\b(?:forget|drop|don'?t|do not|skip|no|not|without|remove|cancel|leave|instead|never)\\b", said), known = Planner.normalize(said)
        for (i, o) in old.enumerated() where !new.contains(where: { n in
            same(n, o) || n.action == o.action && (o.into != nil && n.into.map(Planner.normalize) == o.into.map(Planner.normalize) || o.action == .storage && n.clutter == o.clutter)
        }) {
            // "forget the photos" is about that step
            let words = (o.about.components(separatedBy: " or ") + [o.into ?? ""]).filter { !$0.isEmpty }, q = Request("organize " + Rx.replace("(?i)\\b(?:no|not|forget|drop|skip|leave|don'?t|without|remove|cancel)\\b", in: said, with: ""))
            let named = words.contains { known.contains(Planner.normalize($0)) } || !q.types.isDisjoint(with: o.types) || !q.exts.isDisjoint(with: o.exts) || o.action == .storage && Rx.has("(?i)\\b(?:delet\\w*|trash\\w*|cop(?:y|ies)|\(Request.doubles))\\b", said)
            if !(cancels && named) { out.insert(o, at: min(i, out.count)) }
        }
        return out
    }

    /// Groups of files. One that has its own dates, size or number is a request of its own.
    static func requests(_ files: [String]) -> [Request] {
        var plain: [String] = [], out: [Request] = []
        for whole in files {
            let (f, except) = halves(whole)
            var q = Request("organize " + f)
            if q.rest { out.append(q) }
            else if !except.isEmpty {
                if q.action != .organize || q.isEmpty || q.into != nil || q.to != nil { q = Request(""); q.about = f }
                q.leave(out: except)
                out.append(q)
            }
            else if q.action == .organize, q.cant == nil, q.dates != nil || q.bigger != nil || q.smaller != nil || q.count != nil || !q.inName.isEmpty || !q.notInName.isEmpty || !q.nameStart.isEmpty || !q.fileNames.isEmpty { out.append(q) }
            else if !Rx.fullMatch("(?i)(?:everything|all(?: (?:the |my )?files)?|files?|anything)", f) { plain.append(f) }
        }
        if !plain.isEmpty || out.isEmpty { out.insert(plain.isEmpty ? Request("") : Request.groups(plain), at: 0) }
        for i in out.indices { (out[i].next, out[i].cant, out[i].action) = (nil, nil, .organize) }
        return out
    }

    /// "videos but the huge one" -> "videos" and ["the huge one"]. Without the words that say nothing.
    static func halves(_ s: String) -> (String, [String]) {
        var f = Rx.replace("(?i)^(?:(?:every|any)\\s*thing|all|stuff|things|files|whatever|the ones?|the files)\\s+(?:that\\s*'?s|that\\s+(?:is|are)|which\\s+(?:is|are)|what'?s)\\s+(?:(?:an?|in|about)\\s+)?(?=\\S)", in: s.replacingOccurrences(of: "’", with: "'"), with: "")
        if let g = Rx.groups("(?i)^(\\S+ .+?|\\S{4,}?),?\\s+(?:like|such as|for example|e\\.?g\\.?)\\s+.+$", in: f), !Request("organize " + g[1]).isEmpty { f = g[1] }
        guard !Rx.has("(?i)\\bin (?:the|their|its) (?:file ?)?names?\\b", f), let g = Rx.groups("(?i)^(.+?)[,\\s]+(?:but(?: not| without)?|except(?: for)?|besides|other than|apart from|without|minus|not|that (?:aren'?t|isn'?t|are not))\\s+(.+)$", in: f) else { return (f, []) }
        return (g[1], g[2].components(separatedBy: " and "))
    }

    private static func naming(_ name: String) -> Request.Naming? {
        guard !name.isEmpty else { return nil }
        for s in [name, "rename the files to " + name, "rename the files " + name, "rename the files to the " + Rx.replace("(?i)^(?:by|with|to|after) (?:the |their )?", in: name, with: "")] { if let n = Request(s).naming { return n } }
        return nil
    }

    // MARK: checking that nothing is left out

    private static let noise: Set<String> = Set("""
        basically literally actually really everywhere somewhere anywhere place inside stuff those these whole together away around please maybe probably think thinks thought trying
        still already because since while after before first second third last finally later next right good great nice neat clean better proper there here where over under with without
        each every both same only other another folder folders file files called named name names naming rename renamed renaming call move moved moving throw toss dump stick drop shove put
        delete deleted remove erase trash find search look looking show want wanted need needed should would could have that this them they their from into onto that's it's don't i'm
        gonna wanna gotta kinda like just also then goes going keep keeping leave leaving left rest else ones thing things something anything everything nothing sort sorted organize organized
        group grouped tidy open sure make making made create copies copy copied extra original orginal orignal duplicate duplicates dupes some many much more most very specific messy mess dont doesnt thats touch alone untouched stay stays belongs belong anymore longer useless junk
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// The message cut at every comma, "and" and "then".
    static func parts(_ said: String) -> [String] {
        Rx.replace("(?i)[,;.!?]+(?=\\s|$)|\\b(?:and|then|also|plus|but)\\b", in: said, with: "\n").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The words of a part that say something, and that are in none of the steps.
    private static func unknown(_ part: String, in json: String, _ all: [Request]) -> (gone: [String], count: Int) {
        let have = Rx.all("[\\p{L}\\p{N}]+", in: json.lowercased())
        let types = Set(all.flatMap { $0.types.union($0.notTypes) }), exts = Set(all.flatMap { $0.exts.union($0.notExts).union(Request.endings($0.apps)) })
        let twice = all.contains { $0.clutter.contains(.duplicates) }
        func known(_ w: String) -> Bool {
            if twice, Rx.fullMatch("(?i)(?:\(Request.doubles)|cop(?:y|ies)|originals?|orginals?|extras?)", w) { return true }
            let stem = w.count > 4 ? String(w.prefix(max(4, w.count - 2))) : w
            if have.contains(where: { $0.hasPrefix(stem) || $0.count > 3 && w.hasPrefix($0) }) { return true }
            let q = Request("organize " + w)
            return q.kinds != nil && q.types.isSubset(of: types) && q.exts.union(Request.endings(q.apps)).isSubset(of: exts)
        }
        let words = Rx.all("[\\p{L}\\p{N}'’]+", in: part.lowercased()).map { $0.replacingOccurrences(of: "’", with: "'") }.filter { !noise.contains($0) && !Request.filler.contains($0) }
        return (words.filter { !known($0) }, words.filter { $0.count > 3 || Int($0) != nil }.count)
    }

    /// Parts of a message that are in none of the steps. Kinds of files and numbers always count, and other words if a part has nothing else.
    static func missed(_ said: String, in json: String, _ all: [Request]) -> [String] {
        // "school stuff like homework and that essay" is one part with examples
        // and "i want 3 folders" only says how many there are
        let said = Rx.replace("(?i)\\b(?:\\d+|two|three|four|five|six)\\s+(?:new |different |separate )*folders\\b", in: Rx.replace("(?i)\\b(stuff|things|files|papers|everywhere)\\s+(?:like|such as)\\s+[^,;.]+", in: said, with: "$1"), with: "folders")
        return parts(said).filter { p in
            if Rx.has("(?i)\\b(?:(?:any|every|no)?thing else|all else|the (?:rest|others?)|nothing)\\b", p), Rx.has("(?i)\\b(?:leave|keep|don'?t|do not|nothing|ignore|skip)\\b", p) { return false }
            let (gone, count) = unknown(p, in: json, all)
            if gone.contains(where: { Int($0) != nil || Request("organize " + $0).kinds != nil }) { return true }
            return count > 0 && gone.filter { $0.count > 3 || Int($0) != nil }.count == count
        }
    }

    /// True if every word of a message is in these steps, so the AI isn't needed to read it.
    static func covers(_ said: String, _ all: [Request]) -> Bool {
        unknown(said, in: state(all), all).gone.isEmpty && !Rx.has("(?i)\\b(?:aren'?t|isn'?t|unless|if)\\b", said)
    }

    /// The steps the way the AI writes them, so it can change them.
    static func state(_ all: [Request]) -> String {
        let list = all.map { r -> [String: Any] in
            var files = r.kinds.map { Rx.replace(" and ", in: $0, with: ", ").components(separatedBy: ", ") } ?? []
            if !r.about.isEmpty { if r.either || files.isEmpty { files += r.about.components(separatedBy: " or ") } else { files = files.map { $0 + " about " + r.about } } }
            if files.isEmpty { files = [r.rest ? "everything else" : "everything"] }
            var extras: [String] = r.datesText.isEmpty ? [] : [r.datesText]
            if let n = r.count {
                let which = r.bySize ? (r.oldest ? "smallest" : "biggest") : (r.oldest ? "oldest" : "newest")
                extras.append("only the \(n) \(which)")
            }
            if let b = r.bigger { extras.append("over " + Request.size(b)) }
            if let b = r.smaller { extras.append("under " + Request.size(b)) }
            if !r.inName.isEmpty { extras.append("with \(r.inName) in the name") }
            if !extras.isEmpty { files = files.map { ([$0] + extras).joined(separator: " ") } }
            var o: [String: Any] = [:]
            if r.clutter == [.duplicates] {
                let keep: String = r.keepNewest ? "the newest" : r.keepIn.map { "the one in " + $0 } ?? ""
                o = ["do": "duplicates", "trash": r.toTrash, "keep": keep]
            } else {
                let what: String = r.action == .storage ? "trash" : r.stay ? "rename" : r.into == nil && (r.byDate != nil || r.to == nil) ? "sort" : "move"
                o = ["do": what, "files": files]
            }
            var except = r.notAbout.isEmpty ? [] : r.notAbout.components(separatedBy: " or ")
            if let not = Request.name(r.notExts, r.notTypes) { except.append(not) }
            if let t = r.notTop { except.append("the \(t.n) \(Request.rank(t))") }
            if !except.isEmpty { o["except"] = except }
            if let p = r.place { o["in"] = p }
            if let f = r.into { o["folder"] = f + (r.to.map { " in " + Request.placeName($0) } ?? "") } else if let to = r.to { o["folder"] = Request.placeName(to) }
            if let d = r.byDate { o["by"] = d.rawValue }
            if let n = r.naming { o["name"] = n.text }
            return o
        }
        return (try? JSONSerialization.data(withJSONObject: ["steps": list], options: [.sortedKeys, .withoutEscapingSlashes])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}

extension Request {
    /// "Taxes", "Documents", "Taxes in Documents" or "Documents/Taxes"
    mutating func send(to goal: String) {
        func standard(_ s: String) -> String? { Place.standard.first { $0.name.lowercased() == s.lowercased() || $0.name == "Downloads" && s.lowercased() == "download" }?.name }
        var name = goal
        if goal.hasPrefix("~") || goal.hasPrefix("/") { to = goal; return }
        if let p = standard(goal) { to = p; return }
        if let g = Rx.groups("(?i)^(.+?)\\s+(?:folder\\s+)?(?:in|on|inside)\\s+(?:my |the )?(\\w+)$", in: goal), let p = standard(g[2]) { (name, to) = (g[1], p) }
        else if let g = Rx.groups("^(\\w+)/(.+)$", in: goal), let p = standard(g[1]) { (name, to) = (g[2], p) }
        name = Rules.cleanName(name, maxLength: 60)
        guard !name.isEmpty else { return }
        into = Taxonomy.type(name)?.name ?? name
        together = true
    }

    /// "but not the beach photo", "except the biggest one"
    mutating func leave(out except: [String]) {
        var others: [String] = []
        for e in except {
            if let g = Rx.groups("(?i)^(?:the |my )?(?:(\\d+|one|two|three|four|five) )?(biggest|largest|huge|heaviest|longest|smallest|tiniest|shortest|newest|latest|most recent|oldest)(?: \\w+)?$", in: e.trimmingCharacters(in: .whitespaces)) {
                let w = g[2].lowercased(), n = Int(g[1]) ?? ["two": 2, "three": 3, "four": 4, "five": 5][g[1].lowercased()] ?? 1
                notTop = Top(n: n, bySize: !["newest", "latest", "most recent", "oldest"].contains(w), oldest: ["smallest", "tiniest", "shortest", "oldest"].contains(w))
            } else { others.append(e) }
        }
        guard !others.isEmpty else { return }
        let e = Request.groups(others)
        notTypes.formUnion(e.types.subtracting(types))
        notExts.formUnion(e.exts.union(Request.endings(e.apps)).subtracting(exts))
        if notAbout.isEmpty { notAbout = e.about }
    }

    /// One line for the list of what was understood: "Duplicates in Downloads, to the Trash"
    func line(in folder: String) -> String {
        let s = action == .storage ? clutterText(in: place ?? folder) + (keepNewest ? ", keeping the newest one" : keepIn.map { ", keeping the one in \($0)" } ?? (clutter == [.duplicates] && toTrash ? ", keeping one of each" : "")) + (toTrash ? ", to the Trash" : "")
            : summary(in: place ?? folder)
        return s.prefix(1).uppercased() + s.dropFirst()
    }
}
