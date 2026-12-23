import Foundation

/// What the AI made of a whole message. It only says what someone means: what it says is checked here and turned into a
/// `Request`, so the worst it can do is a wrong plan, which nobody has to accept.
struct Understood {
    enum Kind: String { case organize, ask, answer, other, skip, only, move }

    var kind = Kind.answer
    var say = ""
    var files: [String] = []            // each group of files, in short words
    var except: [String] = []
    var place = ""
    var to = ""
    var folder = ""
    var sort = ""

    static let instructions = """
    You are the part of File Organizer, a Mac app, that reads what people write. Organizing files is the only thing the app does. \
    You work out what they mean, even with typos, missing words or a long story around it. You never move files yourself. Answer with JSON only.
    """

    /// Someone who asks for something else gets this, whatever the AI would like to say.
    static let onlyFiles = "I only organize files, so I can't help with that. Tell me which files, and where they should go."

    static func prompt(_ said: String, facts: String, request: Request?, reviewing: Bool, talk: String) -> String {
        """
        Facts:
        \(facts)
        \(request.map { "What they asked for so far: " + state($0) } ?? "They haven't asked for anything yet.")

        The conversation so far:
        \(talk.isEmpty ? "(it just started)" : talk)

        The person just said: "\(said)"

        Reply with ONLY one JSON object: {"do": "", "files": [], "except": [], "in": "", "to": "", "folder": "", "sort": "", "say": ""}
        "do" is one of:
        - "organize": they want files put somewhere, sorted or named\(request == nil ? "" : ", or they correct or add to what they asked for. Then give the whole request as it is now, with everything that stays the same")
        \(reviewing ? """
        - "skip": some files in the plan should stay where they are. "files" says which
        - "only": only some files in the plan should move. "files" says which
        - "move": some files in the plan belong in another category. "files" says which and "folder" is the category

        """ : "")- "ask": you can't tell which files they mean. "say" is one short question
        - "answer": they ask about the app, their files or the plan. "say" is the answer, one or two short sentences, only from the facts
        - "other": anything that isn't about organizing files, like general questions, writing, jokes or code
        For "organize":
        - "files": one entry for every group they name, never leave one out. "my tax papers and all the photos" is ["tax papers", "photos"]. \
        "photos of the beach" is one group: ["photos of the beach"]. Name the kind of file if they only describe it: "what I made on my 3D printer" is ["3D print files"]. If they mean everything in the folder it is []
        - "except": groups that should stay where they are, mostly []
        - "in": the folder the files are in now, only if they say it
        - "to": Desktop, Downloads, Documents, Pictures or Movies, only if the files should move there
        - "folder": the name for one new folder that everything goes into, only if they want that
        - "sort": "together", "topic", "month", "year" or "names" (only better names, nothing moves), "" if they don't say
        """
    }

    /// The request the way the AI writes it, so it can change a part of it.
    private static func state(_ r: Request) -> String {
        var files = r.kinds.map { Rx.replace(" and ", in: $0, with: ", ").components(separatedBy: ", ") } ?? []
        if !r.about.isEmpty {
            if r.either || files.isEmpty { files += r.about.components(separatedBy: " or ") } else { files = files.map { $0 + " about " + r.about } }
        }
        let o: [String: Any] = ["files": files, "except": r.notAbout.isEmpty ? [] : r.notAbout.components(separatedBy: " or "), "in": r.place ?? "",
                                "to": r.to.map(Request.placeName) ?? "", "folder": r.into ?? "",
                                "sort": r.into != nil ? "together" : r.byDate?.rawValue ?? (r.stay ? "names" : "")]
        return (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// nil if it can't be read.
    init?(_ s: String) {
        guard let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}"), a < b,
              let o = try? JSONSerialization.jsonObject(with: Data(s[a...b].utf8)) as? [String: Any] else { return nil }
        func text(_ k: String) -> String { ((o[k] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func list(_ k: String) -> [String] {
            let all = o[k] as? [Any] ?? (text(k).isEmpty ? [] : [text(k)])
            return all.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        kind = Kind(rawValue: text("do").lowercased()) ?? .answer
        (files, except) = (Array(list("files").prefix(8)), Array(list("except").prefix(8)))
        (place, to, folder, sort) = (text("in"), text("to"), text("folder"), text("sort").lowercased())
        say = Self.honest(text("say"))
    }

    /// The AI can't do anything itself, so it can't have done anything.
    static func honest(_ s: String) -> String {
        let say = Rx.replace("[*_#`]", in: String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(400)), with: "")
        return Rx.has("(?i)\\bI(?:'ve|’ve| have)?(?: just| already)? (?:moved|deleted|organi[sz]ed|sorted|renamed|removed|cleaned|put)\\b", say) ? "I haven't changed anything. Tell me which files and which folder, and I'll make a plan first." : say
    }

    /// The AI sometimes leaves out one of the groups: "the apartment thing, and job application papers". If more were named than
    /// it gave back, the ones it says nothing about are added.
    private func forgotten(_ said: String) -> [String] {
        guard !files.isEmpty, said.split(separator: " ").count <= 25 else { return [] }
        let parts = Rx.replace("(?i),|\\b(?:and|plus|also)\\b", in: said, with: "\n").split(separator: "\n").map { Request("organize " + $0) }
            .filter { $0.action == .organize && $0.cant == nil && !$0.isEverything }
        let have = (files + except + [folder, place, to]).joined(separator: " ").lowercased()
        let missing = parts.filter { q in
            let words = Rx.all("\\p{L}{4,}", in: q.about.lowercased())
            return q.kinds == nil && q.into == nil && q.to == nil && q.place == nil && words.count > 0 && words.count <= 4 && !words.contains { have.contains($0.prefix(max(4, $0.count - 2))) }
        }
        return parts.count > files.count ? Array(missing.map(\.about).prefix(parts.count - files.count)) : []
    }

    /// The whole request. Dates, sizes and folders are read from the words themselves, because those are never a matter of
    /// opinion; which files are meant comes from the AI. `earlier` is all the person has said, so it can't make up a folder.
    func request(_ said: String, changing old: Request?, earlier: String) -> Request {
        let fresh = Request(said)
        var r = old ?? fresh
        if old != nil { r.take(fresh) }
        r.action = .organize
        (r.cant, r.next) = (nil, fresh.next)
        let all = (earlier + " " + said).lowercased(), known = Planner.normalize(all)
        func says(_ words: String) -> Bool { !Planner.normalize(words).isEmpty && known.contains(Planner.normalize(words)) }
        let madeUp = r.into != nil && r.into == r.groupName           // named after the files, so it changes with them

        let files = old == nil ? files + forgotten(said) : files
        if !files.isEmpty || old == nil && fresh.place == nil || Rx.has("(?i)\\b(?:everything|all (?:of it|of them|files|my files))\\b", said) { r.setFiles(files) }
        if !except.isEmpty, Rx.has("\\b(?:not|no|but|except|don'?t|without|leave|skip|ignore|keep|never|other than|besides|stay)\\b", all) {
            let e = Request.groups(except)
            (r.notTypes, r.notExts, r.notAbout) = (e.types, e.exts.union(Request.endings(e.apps)), e.about)
            r.notTypes.subtract(r.types); r.notExts.subtract(r.exts)
        } else if except.isEmpty, old != nil, fresh.notAbout.isEmpty { r.notAbout = "" }

        // "dump them in Desk Stuff" names a new folder, wherever the AI wrote it
        var (place, folder) = (place, folder)
        if folder.isEmpty, fresh.into == nil {
            for p in [place, to] where says(p) && !Place.standard.contains(where: { $0.name.lowercased() == p.lowercased() }) &&
                Rx.has("(?i)\\b(?:put|move|dump|throw|stick|chuck|drop|toss|shove|place|store|group|gather|keep)\\b.*\\b(?:in|into|to)\\s+(?:an? |one |my |the )?(?:folder (?:called |named )?)?\(NSRegularExpression.escapedPattern(for: p))\\b", said) {
                folder = p
                if p == place { place = "" }
            }
        }
        if fresh.place == nil, !place.isEmpty, says(place) { r.place = Rx.replace("(?i)^(?:my|the) |\\s+folder$", in: place, with: "") }
        if fresh.to == nil, let p = Place.standard.first(where: { $0.name.lowercased() == to.lowercased() }), says(to), p.name != r.place { r.to = p.name }

        if fresh.into == nil || madeUp {
            let name = Rx.replace("(?i)\\s+folder$", in: Rules.cleanName(folder, maxLength: 60), with: "")
            let isPlace = Place.standard.contains { $0.name.lowercased() == name.lowercased() }
            if !name.isEmpty, !isPlace, says(name) { r.into = name }
            else if madeUp || (sort == "together" || Rx.has("(?i)\\bgroup\\b", said)) && r.into == nil && r.to == nil && fresh.byDate == nil && !fresh.byTopic { r.into = r.groupName ?? "All Files" }
        }
        if fresh.byDate == nil, ["month", "year"].contains(sort), Rx.has("\\b(?:months?|years?|dates?|when|time)\\b", all) { r.byDate = Request.Period(rawValue: sort); r.into = nil }
        if sort == "topic", fresh.into == nil, r.into != nil, Rx.has("(?i)\\b(?:topics?|separate\\w*|categor\\w+|subjects?|class(?:es)?|different)\\b", said) { r.into = nil; r.byTopic = true; r.together = false }
        if sort == "names", !r.keepNames, Rx.has("\\b(?:names?|rename|named|call|called)\\b", all), r.into == nil, r.to == nil { r.stay = true }
        if r.into != nil { (r.stay, r.byTopic, r.together) = (false, false, true); if fresh.byDate == nil { r.byDate = nil } }
        r.text = old == nil ? fresh.text : "organize " + Rx.replace(" in $", in: r.summary(in: r.place ?? ""), with: "")
        return r
    }
}

extension Request {
    /// Several groups of files in one: "tax papers" and "photos". Kinds of files count as they are, and the rest is what they're about.
    static func groups(_ all: [String]) -> Request {
        let each = all.map { s -> Request in
            var q = Request("organize " + s)
            // "the resume I sent to my boss" is one thing, whatever else could be read in it
            if q.action != .organize || q.cant != nil || q.isEmpty || q.into != nil || q.to != nil { q = Request(""); q.about = Rx.replace("(?i)\\s+files?$", in: s, with: "") }
            return q
        }.filter { !Rx.has("(?i)^(?:everything|all|anything|files?)$", $0.about) }
        guard each.count != 1 else { return each[0] }
        var r = Request("")
        var about: [String] = []
        for (q, s) in zip(each, all) {
            if q.about.isEmpty { r.types.formUnion(q.types); r.exts.formUnion(q.exts); r.apps.formUnion(q.apps) }
            else { about.append(q.kinds == nil ? q.about : Rx.replace("(?i)^(?:all|the|my|any)\\s+", in: s, with: "")) }
        }
        r.about = about.joined(separator: " or ")
        r.either = !about.isEmpty && r.kinds != nil
        return r
    }

    mutating func setFiles(_ all: [String]) {
        guard fileNames.isEmpty, whole == nil else { return }
        let g = Self.groups(all)
        (types, exts, apps, about, either) = (g.types, g.exts, g.apps, g.about, g.either)
        if dates == nil { (dates, datesText) = (g.dates, g.datesText) }
        if count == nil { (count, oldest, bySize) = (g.count, g.oldest, g.bySize) }
    }

    /// Everything a newer message says about anything but which files are meant.
    mutating func take(_ new: Request) {
        if new.place != nil { place = new.place }
        if new.to != nil { to = new.to; loose = nil }
        if new.dates != nil { dates = new.dates; datesText = new.datesText }
        if new.notDates != nil { notDates = new.notDates; notDatesText = new.notDatesText }
        if new.bigger != nil || new.smaller != nil { bigger = new.bigger; smaller = new.smaller }
        if new.count != nil { count = new.count; oldest = new.oldest; bySize = new.bySize }
        // "not the PDFs either"
        notTypes = notTypes.union(new.notTypes).subtracting(new.types)
        notExts = notExts.union(new.notExts).subtracting(new.exts)
        if !new.notAbout.isEmpty { notAbout = new.notAbout }
        if new.keepNames { keepNames = true }
        if new.naming != nil { naming = new.naming }
        if new.flat { flat = true }
        if !new.inName.isEmpty { inName = new.inName }
        if !new.notInName.isEmpty { notInName = new.notInName }
        if !new.nameStart.isEmpty { nameStart = new.nameStart }
        if new.looseOnly { looseOnly = true }
        if new.into != nil, !(new.together && new.into == (new.groupName ?? "All Files")) { into = new.into }
        if new.byDate != nil { byDate = new.byDate; into = new.into } else if new.byTopic { into = nil; byDate = nil; byTopic = true }
        else if new.together { into = new.kinds == nil && new.about.isEmpty && new.into == "All Files" ? groupName ?? new.into : new.into }
        if new.stay { stay = true; into = nil }
        if into != nil, new.byDate == nil { byDate = nil }
    }
}
