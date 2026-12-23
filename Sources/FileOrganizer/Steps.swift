import Foundation

/// A whole message as a list of steps. The AI reads all of it first and says what the steps are. Every step is then checked against
/// the person's own words here, and a part of the message that no step is about is noticed instead of dropped.
struct Steps {
    var all: [Request] = []
    var say = ""
    var skip: [String] = []             // files in the plan on the screen that should stay
    var undo = false
    var missed: [String] = []           // parts of the message in their words

    static let instructions = """
    You are the part of File Organizer, a Mac app, that reads what people write. Organizing files is the only thing the app does. \
    Read the WHOLE message first, work out everything they want, then write the steps in the order they should happen. \
    You never touch files yourself. Answer with JSON only.
    """

    static func prompt(_ said: String, folder: String, folders: [String], talk: String, now: String?, missed: [String]) -> String {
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
        ["everything else"] for what earlier steps leave over. Use "in" only when they name a folder the files are in. A folder that files go to is always "folder", never "in". \
        "biggest", "older than", numbers and dates stay in the words of "files". Name every group of files they mention, never leave one out. \
        If it isn't about files, steps is [] and "say" is "I only organize files." \
        Files are in the folder they are looking at unless they name another, so never ask where the files are. They see the plan and say yes before anything happens, \
        so never ask for a confirmation or a detail you can leave empty. Only when no files and no folder are named at all is steps [] and "say" one short question.\(now == nil ? "" : " If they change the plan or add to it, write all its steps again with the change.")

        Examples (other folders, only to show the form):
        "receipts go in Money, my drawings in Art, leave the rest" -> {"steps":[{"do":"move","files":["receipts"],"folder":"Money"},{"do":"move","files":["drawings"],"folder":"Art"}],"say":""}
        "call everything in Holiday Day 1, Day 2 and so on" -> {"steps":[{"do":"rename","files":["everything"],"in":"Holiday","name":"Day 1, Day 2 and so on"}],"say":""}
        "toss the extra copies in Downloads, keep the newest, then my recipes and the shopping lists together in Kitchen but not the cake one" -> \
        {"steps":[{"do":"duplicates","in":"Downloads","trash":true,"keep":"the newest"},{"do":"move","files":["recipes","shopping lists"],"except":["cake recipe"],"folder":"Kitchen"}],"say":""}
        "the 3 oldest songs to Old Music, that thing for grandma goes in Family, and name the zips by date" -> \
        {"steps":[{"do":"move","files":["3 oldest songs"],"folder":"Old Music"},{"do":"move","files":["thing for grandma"],"folder":"Family"},{"do":"rename","files":["zips"],"name":"by date"}],"say":""}
        "put those away" -> {"steps":[],"say":"Which files do you mean?"}\(missed.isEmpty ? "" : "\n\nYou read this message before and left out this part: \"\(missed.joined(separator: "\", \""))\". Write all the steps again with that part in them.")
        """
    }

    /// nil if it can't be read. `folders` are the ones that are there, and `earlier` is what the person said before this.
    init?(_ s: String, said: String, earlier: String = "", folder current: String = "", folders: [String] = []) {
        guard let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}"), a < b,
              let o = try? JSONSerialization.jsonObject(with: Data(s[a...b].utf8)) as? [String: Any], let list = o["steps"] as? [[String: Any]] else { return nil }
        say = Understood.honest((o["say"] as? String) ?? "")
        let words = said + " " + earlier, known = Planner.normalize(words), whole = Request(said)
        func says(_ name: String) -> Bool { !Planner.normalize(name).isEmpty && known.contains(Planner.normalize(name)) }
        func there(_ name: String) -> Bool { (folders + Place.standard.map(\.name)).contains { Planner.normalize($0) == Planner.normalize(name) } }
        let deletes = Rx.has("(?i)\\b(?:\(Request.gone)|toss|dump|bin|trash|only keep|keep (?:only )?(?:one|1|the))\\b", words)

        for step in list.prefix(12) {
            func text(_ k: String) -> String { ((step[k] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            func texts(_ k: String) -> [String] {
                (step[k] as? [Any] ?? (text(k).isEmpty ? [] : [text(k)])).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && !Rx.fullMatch("(?i)(?:stuff|things?|files?) like (?:that|this|those)", $0) }
            }
            func bare(_ s: String) -> String { Rx.replace("(?i)^(?:my|the|a|an) |\\s+folder$", in: s, with: "") }
            let what = text("do").lowercased(), files = texts("files"), except = texts("except")
            var place = bare(text("in")), goal = bare(text("folder"))
            // it mixes these two up now and then: "to Big" is where files go
            if what == "move", goal.isEmpty, !place.isEmpty { (goal, place) = (place, "") }
            if !place.isEmpty, !says(place) || Planner.normalize(place) == Planner.normalize(current) { place = "" }

            var made: [Request] = []
            switch what {
            case "undo": undo = true; continue
            case "skip": skip += files; continue
            case "move":
                guard !goal.isEmpty, says(goal) || goal.contains("/") || Rx.has("(?i) (?:in|on) ", goal) else { continue }
                made = Self.requests(files)
                for i in made.indices { made[i].send(to: goal) }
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
            for i in made.indices {
                if !place.isEmpty { made[i].place = place }
                if !except.isEmpty, made[i].notAbout.isEmpty, Rx.has("(?i)\\b(?:not|no|but|except|don'?t|without|leave|skip|ignore|keep|never|other than|besides|stay)\\b", words) {
                    let e = Request.groups(except)
                    made[i].notTypes = e.types.subtracting(made[i].types)
                    made[i].notExts = e.exts.union(Request.endings(e.apps)).subtracting(made[i].exts)
                    made[i].notAbout = e.about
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
            if all[0].place == nil, let p = whole.place { all[0].place = p }
            if all[0].to == nil, let to = whole.to, all[0].into != nil { all[0].to = to }
        }
        for i in all.indices where !all[i].notExts.isEmpty || !all[i].notTypes.isEmpty { all[i].notExts.subtract(all[i].exts) }
        for i in all.indices { all[i].text = "organize " + Rx.replace(" in $", in: all[i].summary(in: all[i].place ?? ""), with: "") }
        if !all.isEmpty { missed = Self.missed(said, in: s) }
    }

    /// Groups of files. One that has its own dates, size or number is a request of its own.
    static func requests(_ files: [String]) -> [Request] {
        var plain: [String] = [], out: [Request] = []
        for f in files {
            let q = Request("organize " + f)
            if q.rest { out.append(q) }
            else if q.action == .organize, q.cant == nil, q.dates != nil || q.bigger != nil || q.smaller != nil || q.count != nil || !q.inName.isEmpty || !q.notInName.isEmpty || !q.nameStart.isEmpty || !q.fileNames.isEmpty { out.append(q) }
            else if !Rx.fullMatch("(?i)(?:everything|all(?: (?:the |my )?files)?|files?|anything)", f) { plain.append(f) }
        }
        if !plain.isEmpty || out.isEmpty { out.insert(plain.isEmpty ? Request("") : Request.groups(plain), at: 0) }
        for i in out.indices { (out[i].next, out[i].cant, out[i].action) = (nil, nil, .organize) }
        return out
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
        group grouped tidy open sure make making made create copies copy copied extra original orginal orignal duplicate duplicates dupes some many much more most very specific messy mess
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// Parts of a message that are in none of the steps. Kinds of files and numbers always count, and other words if a part has nothing else.
    static func missed(_ said: String, in json: String) -> [String] {
        let have = Rx.all("[\\p{L}\\p{N}]+", in: json.lowercased())
        func known(_ w: String) -> Bool {
            let stem = w.count > 4 ? String(w.prefix(max(4, w.count - 2))) : w
            return have.contains { $0.hasPrefix(stem) || $0.count > 3 && w.hasPrefix($0) }
        }
        let parts = Rx.replace("(?i)[,;.!?]+(?=\\s|$)|\\b(?:and|then|also|plus|but)\\b", in: said, with: "\n").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return parts.filter { p in
            let words = Rx.all("[\\p{L}\\p{N}'’]+", in: p.lowercased()).map { $0.replacingOccurrences(of: "’", with: "'") }.filter { !noise.contains($0) && !Request.filler.contains($0) }
            let count = words.filter { $0.count > 3 || Int($0) != nil }
            let gone = words.filter { !known($0) }
            if gone.contains(where: { w in Int(w) != nil || Request("organize " + w).kinds != nil && !have.contains(where: { Request("organize " + $0).kinds == Request("organize " + w).kinds }) }) { return true }
            return !count.isEmpty && count.allSatisfy { !known($0) }
        }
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
            if !r.notAbout.isEmpty { o["except"] = r.notAbout.components(separatedBy: " or ") }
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

    /// One line for the list of what was understood: "Duplicates in Downloads, to the Trash"
    func line(in folder: String) -> String {
        let s = action == .storage ? clutterText(in: place ?? folder) + (keepNewest ? ", keeping the newest one" : keepIn.map { ", keeping the one in \($0)" } ?? (clutter == [.duplicates] && toTrash ? ", keeping one of each" : "")) + (toTrash ? ", to the Trash" : "")
            : summary(in: place ?? folder)
        return s.prefix(1).uppercased() + s.dropFirst()
    }
}
