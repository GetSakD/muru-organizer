import Foundation

/// A folder to work in.
struct Place: Identifiable, Hashable {
    let name: String
    let url: URL
    var id: String { url.path }
    static let standard: [Place] = ["Desktop", "Downloads", "Documents", "Pictures", "Movies"].map {
        Place(name: $0, url: Rules.home.appendingPathComponent($0))
    }
    static let everything = Place(name: "Everything", url: Rules.home)

    init(name: String, url: URL) { self.name = name; self.url = url }
    init(_ url: URL) { self = Self.standard.first { $0.url.path == url.path } ?? Place(name: url.lastPathComponent, url: url) }
}

/// What someone asked for in plain words: "put last week's bank statements from Downloads in a folder called Taxes".
/// Folder, file types and dates are read here, so files that don't fit are never opened. Whatever is left ("bank
/// statements") is what the files should be about, and the AI picks those by what the app knows about each file.
struct Request {
    enum Action { case organize, storage, undo }

    var text: String
    var action = Action.organize
    var place: String?                      // the folder to look in
    var types: Set<String> = []             // top folders, like PDFs
    var notTypes: Set<String> = []
    var exts: Set<String> = []              // exact kinds of file, like stl
    var notExts: Set<String> = []
    var dates: ClosedRange<Date>?
    var datesText = ""
    var about = ""                          // empty: everything that fits the rest
    var into: String?                       // the folder it should go in
    var elsewhere: String?                  // it asks to move files to another place, like Desktop to Documents
    var together = false                    // all in one folder
    var byTopic = false                     // in folders by category
    var keepNames = false

    var isEmpty: Bool {
        place == nil && types.isEmpty && notTypes.isEmpty && exts.isEmpty && notExts.isEmpty && dates == nil && about.isEmpty && into == nil
            && !together && !byTopic && !keepNames
    }

    /// "STL files", "PDFs and Photos". nil if it can be any kind.
    var kinds: String? { Self.name(exts, types) }
    private static func name(_ exts: Set<String>, _ types: Set<String>) -> String? {
        let shown = exts.filter { e in !same.contains { $0.contains(e) && $0[0] != e && exts.contains($0[0]) } }       // jpg stands for jpeg too
        let all = shown.sorted().map { $0.uppercased() + " files" } + types.sorted()
        return all.isEmpty ? nil : Dialog.list(all)
    }

    /// What one folder for all of them would be called.
    var groupName: String? {
        if !about.isEmpty { return Rules.titleCase(Rules.cleanName(about, maxLength: 40)) }
        return kinds.map { Rules.titleCase(Rules.cleanName($0, maxLength: 40)) }
    }

    /// "my school stuff" is just a category.
    var category: String? { Taxonomy.branches.first { Planner.normalize($0.name) == Planner.normalize(about) }?.name }

    /// Shown on screen, so a misunderstanding is easy to spot.
    func summary(in folder: String) -> String {
        var s = kinds ?? "Everything"
        if let not = Self.name(notExts, notTypes) { s += " except " + not }
        if !about.isEmpty { s += " about “\(about)”" }
        s += " in \(folder)"
        if !datesText.isEmpty { s += ", \(datesText)" }
        if let into { s += ", into a folder called \(into)" }
        if keepNames { s += ", with the names they have" }
        return s
    }

    // MARK: reading it

    static let places = "desktop|downloads?|documents|pictures|movies"
    private static let typeWords: [(String, String)] = [
        ("screen ?shots?|screen captures?|screen recordings?", "Screenshots"),
        ("pdf(?:'?s)? files?|pdf'?s?|p\\.? ?d\\.? ?f\\.?'?s?", "PDFs"),
        ("photos?|pictures?|images?|pics?", "Photos"),
        ("videos?|movies?|clips?|footage", "Videos"),
        ("music|songs?|audio|mp3s?", "Music"),
        ("documents?|docs?|word files?|word docs?|spreadsheets?|excel files?|slides|powerpoints?|presentations?", "Documents"),
        ("designs?|3d models?|3d prints?|photoshop files?|cad files?", "Design"),
        ("code|code files?|coding projects?|scripts?", "Code"),
        ("installers?|dmgs?|apps?", "Apps"),
        ("zips?|zip files?|archives?", "Zips"),
    ]
    /// The same kind of file with two spellings. The first one is shown.
    private static let same = [["jpg", "jpeg"], ["tif", "tiff"], ["html", "htm"], ["step", "stp"], ["heic", "heif"]]
    /// These are words too, so they only count as a kind of file in ".key" or "step files".
    private static let onlyWithDot: Set<String> = ["key", "go", "part", "temp", "tmp", "download", "partial", "log", "alias", "numbers", "pages"]
    private static let onlyWithFiles: Set<String> = ["ai", "ts", "step", "fig", "sketch", "obj", "raf", "swift", "php", "dart", "java", "md", "css", "sql", "pef", "m4a", "log", "ogg", "ini"]
    private static let knownExts: Set<String> = Rules.imageExt.union(Rules.videoExt).union(Rules.audioExt).union(Rules.designExt).union(Rules.installerExt)
        .union(Rules.archiveExt).union(Rules.documentExt).union(Rules.codeExt).union(Rules.textExt).subtracting(["pdf", "zip", "doc"])
    private static func list(_ s: Set<String>) -> String { s.sorted { ($1.count, $0) < ($0.count, $1) }.joined(separator: "|") }
    private static let extPattern: String = {
        let plain = knownExts.subtracting(onlyWithDot).subtracting(onlyWithFiles).filter { $0.count > 2 || $0 == "7z" }
        let withFiles = knownExts.subtracting(onlyWithDot).filter { $0.count > 1 }
        return "(?<![\\w.])(?:\\.(\(list(knownExts)))(?:'?s)?(?:\\s+files?)?|(\(list(withFiles)))\\s+files?|(\(list(plain)))(?:'?s)?)\\b"
    }()
    private static func ext(_ g: [String]) -> [String] {
        let e = g.dropFirst().first { !$0.isEmpty }?.lowercased() ?? ""
        return same.first { $0.contains(e) } ?? [e]
    }

    /// Words that say nothing about which files are meant.
    private static let filler: Set<String> = Set("""
        a an the my me i im i'm all any every each everything anything of in on at from to into inside within under for and or with by that this these those
        there here it its is are was were be been have has had do does did can could would will you your u please pls hey hi ok okay so just only
        go ahead want wanna need like lets let's get got make sure organize organise orangize organized organizing sort sorted sorting tidy clean cleanup
        cleaning up out put move file files folder folders stuff things thing items item new old recent some which what where when then now also them
        about alone but separate different own category categories group groups type types kind kinds help look find take called named name right away quickly neatly nicely properly computer mac laptop downloaded saved made created added today
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let numbers = ["a": 1, "an": 1, "one": 1, "couple": 2, "couple of": 2, "two": 2, "few": 3, "three": 3, "four": 4, "five": 5, "six": 6,
                                  "seven": 7, "eight": 8, "nine": 9, "ten": 10, "twelve": 12]
    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]

    init(_ typed: String, now: Date = Date()) {
        text = CustomRules.tidy(typed)
        var t = " " + text.replacingOccurrences(of: "’", with: "'") + " "

        /// Cuts the first match out of the text and returns its groups.
        func take(_ pattern: String) -> [String]? {
            let ns = t as NSString
            guard let m = Rx.re("(?i)" + pattern).firstMatch(in: t, range: NSRange(location: 0, length: ns.length)) else { return nil }
            let g = (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
            t = ns.replacingCharacters(in: m.range, with: " ")
            return g
        }
        func clean(_ s: String) -> String { Rules.cleanName(s, maxLength: 60) }

        if Rx.has("(?i)^\\W*(please )?(undo|put (it|them|everything|all of it) back)\\b", t) { action = .undo; return }
        if Rx.has("(?i)\\b(duplicates?|free (up )?(some )?(disk )?space|(huge|large|big|biggest|largest) files?|old installers?|storage)\\b", t) { action = .storage }

        // "nothing else, leave everything else untouched" is how it always works, so it says nothing about which files are meant
        let before = "(?:[,;.\\s]|\\b(?:and|but|then|so)\\b)*"
        if take(before + "\\bnothing else\\b(?: at all)?") != nil { keepNames = true }
        while take(before + "\\b(?:leave|keep|ignore|skip|(?:don't|dont|do not) (?:touch|move|change))\\s+(?:(?:all\\s+)?(?:of\\s+)?the\\s+(?:rest|others?)|\\w*thing\\s+else|all\\s+else|(?:all|any)\\s+others?)(?:\\s+(?:files?|folders?|stuff|things))?(?:\\s+(?:untouched|alone|unchanged|as (?:it|they) (?:is|are)|as is|the same|where (?:it is|they are)|in place|out))?") != nil {}
        if take(before + "\\b(?:(?:don't|dont|do not|without) (?:renam\\w+(?: (?:them|it|any(?:thing)?))?|chang\\w+ (?:the |their |any )?(?:file ?)?names?)|keep(?:ing)? (?:the |their )?(?:\\w+ )?(?:file ?)?names?)(?: the same| as they are)?\\b") != nil { keepNames = true }
        if Rx.has("(?i)\\bby (?:topic|categor|subject|what)|\\b(?:separate|different) (?:folders|groups|categories)\\b", t) {
            byTopic = true
            _ = take("\\bby (?:topics?|categor\\w+|subjects?|what they(?:'re| are) about)\\b")
        }
        if take("\\b(?:all )?(?:together|(?:in|into|to|inside) (?:one|1|a single|the same|a separate|its own|their own)(?: single| big)? (?:folder|place|group|pile))\\b(?! (?:called|named))") != nil { together = !byTopic }

        if let g = Rx.groups("(?i)\\b(?:in)?to (?:my |the )?(\(Self.places))\\b(?! folder (?:called|named))", in: t), Rx.has("(?i)\\b(put|move|send|file|transfer)\\b", t) {
            elsewhere = g[1].capitalized
        }

        // where it goes: "in a folder called Taxes", "into my Taxes folder"
        let end = "(?=\\s*(?:[,.!?]|\\bfrom\\b|\\b(?:in|on)\\s+(?:my |the )?(?:\(Self.places))\\b|$))"
        if let g = take("\\b(?:(?:in|into|to|inside|under)\\s+)?(?:a |the |my )?(?:new )?folder (?:called|named)\\s+[\"“]?(.+?)[\"”]?" + end) { into = clean(g[1]) }
        let moving = Rx.has("(?i)\\b(put|move|file)\\b", t)
        if into == nil, let g = take("\\binto\\s+(?:a |the |my )?(?:new )?(?!(?:separate |different |their own )?(?:folders?|categor\\w*|groups?|types?|order|piles?)\\b)(.+?)(?:\\s+folder)?" + end) { into = clean(g[1]) }
        if into == nil, moving, let g = take("\\b(?:in|to|under)\\s+(?:a |the |my )?(?:new )?(?!(?:\(Self.places))\\b)([^,.]+?)\\s+folder\\b") { into = clean(g[1]) }
        if into?.isEmpty == true { into = nil }

        // where to look
        if let g = take("\\b(?:in|on|from|inside|of)?\\s*(?:my |the )?(?:whole |entire )?\\b(\(Self.places))\\s+folder\\b")
            ?? take("\\b(?:in|on|from|inside)\\s+(?:my |the )?(?:whole |entire )?(\(Self.places))\\b")
            ?? take("\\b(?:my |the )(?:whole |entire )?(desktop|downloads)\\b") ?? take("\\b(desktop|downloads)\\b") {
            let p = g[1].lowercased()
            place = p.hasPrefix("download") ? "Downloads" : p.prefix(1).uppercased() + p.dropFirst()
        } else if let g = take("\\b(?:in|on|from|inside)\\s+(?:my |the )?([^,.]+?)\\s+folder\\b") { place = clean(g[1]) }
        else if let g = take("(?<=organize |organise |sort |clean |up |tidy )(?:my |the )(?!\\w+ (?:in|on|from) )([^,.]+?)\\s+folder\\b") { place = clean(g[1]) }

        readDates(take, now: now)

        // "everything except screenshots"
        if let g = take("\\b(?:except|but not|not|other than|besides|apart from|without|don't touch|leave)\\b(?: for)?(.+)$") {
            var rest = g[1]
            while let e = Rx.groups("(?i)" + Self.extPattern, in: rest), let at = rest.range(of: e[0]) { notExts.formUnion(Self.ext(e)); rest.replaceSubrange(at, with: " ") }
            for (words, type) in Self.typeWords where Rx.has("(?i)\\b(?:\(words))\\b", rest) { notTypes.insert(type) }
            if notTypes.isEmpty && notExts.isEmpty { t += g[0] }        // it was about something else, so the AI decides
        }
        while let g = take(Self.extPattern) { exts.formUnion(Self.ext(g)) }
        for (words, type) in Self.typeWords {
            while take("\\b(?:\(words))\\b") != nil { types.insert(type) }
        }

        let words = t.components(separatedBy: CharacterSet(charactersIn: " ,.!?;:\"“”()")).filter { !$0.isEmpty }
        if words.contains(where: { !Self.filler.contains($0.lowercased()) }) {
            // drop the filler at both ends, but keep what's between: "that lab with the robot"
            let real = words.indices.filter { !Self.filler.contains(words[$0].lowercased()) }
            about = words[real.first!...real.last!].joined(separator: " ")
        }
        if together && into == nil { into = groupName }
        if into != nil { together = true }
    }

    private mutating func readDates(_ take: (String) -> [String]?, now: Date) {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let start = "\\b(?:(?:from|in|since|over|during|within)\\s+)?(?:the )?"
        func back(_ n: Int, _ unit: String) -> Date {
            let u: Calendar.Component = unit.hasPrefix("day") ? .day : unit.hasPrefix("week") ? .weekOfYear : unit.hasPrefix("month") ? .month : .year
            return cal.date(byAdding: u, value: -n, to: today) ?? today
        }
        func number(_ s: String) -> Int { Int(s) ?? Self.numbers[s.lowercased()] ?? 1 }
        let n = "(\\d+|couple of|couple|" + Self.numbers.keys.filter { !$0.hasPrefix("couple") }.sorted { $0.count > $1.count }.joined(separator: "|") + ")"

        if let g = take("\\b(?:older than|before the last|from (?:over|more than))\\s+(?:a )?\(n)\\s+(days?|weeks?|months?|years?)(?:\\s+(?:ago|old))?\\b") {
            dates = Date.distantPast...back(number(g[1]), g[2].lowercased()); datesText = "older than \(number(g[1])) \(g[2].lowercased())"
        } else if let g = take(start + "(?:last|past)\\s+\(n)\\s+(days?|weeks?|months?|years?)\\b") {
            dates = back(number(g[1]), g[2].lowercased())...now; datesText = "from the last \(number(g[1])) \(g[2].lowercased())"
        } else if take("\\b(?:from )?today(?:'s)?\\b") != nil {
            dates = today...now; datesText = "from today"
        } else if take("\\b(?:from |since )?yesterday(?:'s)?\\b") != nil {
            dates = back(1, "day")...now; datesText = "from yesterday and today"
        } else if let g = take(start + "(?:last|past)\\s+(week|month|year)(?:'s)?\\b") {
            dates = back(1, g[1].lowercased())...now
            datesText = "from the last " + (["week": "7 days", "month": "month", "year": "year"][g[1].lowercased()] ?? "")
        } else if let g = take(start + "this\\s+(week|month|year)(?:'s)?\\b") {
            let u: Calendar.Component = g[1].lowercased() == "week" ? .weekOfYear : g[1].lowercased() == "month" ? .month : .year
            dates = (cal.dateInterval(of: u, for: now)?.start ?? today)...now; datesText = "from this \(g[1].lowercased())"
        } else if let g = take("\\b(from|in|since)\\s+(\(Self.months.joined(separator: "|")))(?:\\s+(20\\d{2}))?\\b") {
            let m = Self.months.firstIndex(of: g[2].lowercased())! + 1
            var year = Int(g[3]) ?? cal.component(.year, from: now)
            if g[3].isEmpty && m > cal.component(.month, from: now) { year -= 1 }
            guard let first = cal.date(from: DateComponents(year: year, month: m, day: 1)), first <= now,
                  let next = cal.date(byAdding: .month, value: 1, to: first) else { return }
            let since = g[1].lowercased() == "since"
            dates = first...(since ? now : min(next, now)); datesText = "\(since ? "since" : "from") \(g[2].capitalized) \(year)"
        }
    }

    // MARK: using it

    /// True if the type and date fit. The AI isn't needed for this.
    func fits(_ u: OrgUnit) -> Bool {
        let ext = u.isFolder ? "" : u.url.pathExtension.lowercased()
        if notExts.contains(ext) { return false }
        if !exts.isEmpty && !exts.contains(ext) && !types.contains(Taxonomy.typeName(for: u)) { return false }
        if exts.isEmpty && !types.isEmpty || !notTypes.isEmpty {
            let type = Taxonomy.typeName(for: u)
            if exts.isEmpty && !types.isEmpty && !types.contains(type) { return false }
            if notTypes.contains(type) { return false }
        }
        guard let dates else { return true }
        let v = try? u.url.resourceValues(forKeys: [.creationDateKey, .addedToDirectoryDateKey])
        // "from last week" is when it was made or when it landed in the folder; "older than" needs both to be old
        let days = [v?.creationDate, v?.addedToDirectoryDate].compactMap { $0 }
        return dates.lowerBound == .distantPast ? days.allSatisfy(dates.contains) : days.contains(where: dates.contains)
    }

    /// The folder it names. Looks in the usual places, a few levels down. nil if there is no such folder.
    func folder(current: URL) -> URL? {
        guard let place else { return current }
        if Rx.has("^(?i)(\(Self.places))$", place) { return Rules.home.appendingPathComponent(place) }
        let wanted = Planner.normalize(place)
        var level = [current] + ["Desktop", "Downloads", "Documents", "Pictures", "Movies"].map { Rules.home.appendingPathComponent($0) }
        for _ in 0..<4 {
            if let hit = level.first(where: { Planner.normalize($0.lastPathComponent) == wanted }) { return hit }
            level = level.flatMap { d in
                ((try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
                    .filter { Inventory.isDir($0) && !Inventory.isBundle($0) && $0.lastPathComponent != "node_modules" }
            }
        }
        return nil
    }

    static let pickSize = 40

    /// Asks which files the request means, from what the app already knows about them.
    func pickPrompt(_ lines: [String]) -> String {
        """
        A person said: "\(text)"
        Which of these items do they mean? Their folder, file type and dates were already checked, so only judge what each item is about: \(about)
        Each line is: number. what it is | category | first name | words from inside

        \(lines.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"))

        Reply with ONLY a JSON array of the numbers that match, for example [2, 5]. If none match, reply [].
        """
    }

    /// nil if the answer can't be read.
    static func parsePick(_ s: String, count: Int) -> Set<Int>? {
        guard let g = Rx.groups("\\[([\\d\\s,\"]*)\\]", in: s) else { return nil }
        return Set(Rx.all("\\d+", in: g[1]).compactMap { Int($0) }.filter { (1...count).contains($0) }.map { $0 - 1 })
    }
}
