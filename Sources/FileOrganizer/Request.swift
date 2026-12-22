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
    enum Action { case organize, storage, undo, find }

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
    var to: String?                         // the other place the files should move to, like Documents
    var whole: String?                      // a folder that moves in one piece: "move my Robotics folder to Documents"
    var loose: Bool?                        // right in that place, not in folders by type. nil: whatever fits the place
    var together = false                    // all in one folder
    var byTopic = false                     // in folders by category
    var keepNames = false
    var stay = false                        // only better names, nothing moves
    enum Period: String { case month, year }
    var byDate: Period?                     // in folders by month or year
    var looseOnly = false                   // leaves folders and what's in them alone
    var inName = ""                         // files with this in their name
    var nameStart = ""
    var cant: String?                       // the part it can't do, said in full

    var isEmpty: Bool {
        place == nil && to == nil && whole == nil && types.isEmpty && notTypes.isEmpty && exts.isEmpty && notExts.isEmpty && dates == nil && about.isEmpty && into == nil
            && !together && !byTopic && !keepNames && !stay && !looseOnly && byDate == nil && inName.isEmpty && nameStart.isEmpty
    }

    /// "STL files", "PDFs and Photos". nil if it can be any kind.
    var kinds: String? { Self.name(exts, types) }
    private static func name(_ exts: Set<String>, _ types: Set<String>) -> String? {
        var left = exts, all: [String] = []
        for (_, name, group) in programs where !group.isEmpty && left.isSuperset(of: group) { all.append(name); left.subtract(group) }
        left = left.filter { e in !same.contains { $0.contains(e) && $0[0] != e && exts.contains($0[0]) } }       // jpg stands for jpeg too
        all = left.sorted().map { $0.uppercased() + " files" } + all + types.sorted()
        return all.isEmpty ? nil : Dialog.list(all)
    }

    /// What one folder for all of them would be called.
    var groupName: String? {
        for s in [inName, nameStart] where !s.isEmpty { return Rules.titleCase(Rules.cleanName(s, maxLength: 40)) }
        if !about.isEmpty { return Rules.titleCase(Rules.cleanName(about, maxLength: 40)) }
        return kinds.map { Rules.titleCase(Rules.cleanName($0, maxLength: 40)) }
    }

    /// "my school stuff" is just a category.
    var category: String? { Taxonomy.branches.first { Planner.normalize($0.name) == Planner.normalize(about) }?.name }

    /// Shown on screen, so a misunderstanding is easy to spot.
    func summary(in folder: String) -> String {
        if let whole { return "The folder \(Self.placeName(whole))" + (to.map { ", moved to \(Self.placeName($0))" } ?? "") }
        var s = kinds ?? "Everything"
        if let not = Self.name(notExts, notTypes) { s += " except " + not }
        if !inName.isEmpty { s += " with “\(inName)” in the name" }
        if !nameStart.isEmpty { s += " whose name starts with “\(nameStart)”" }
        if !about.isEmpty { s += " about “\(about)”" }
        s += " in \(folder)"
        if let to { s += ", moved to \(Self.placeName(to))" }
        if !datesText.isEmpty { s += ", \(datesText)" }
        if looseOnly { s += ", without the folders in it" }
        if stay { s += ", only better names" }
        if let byDate { s += ", sorted by \(byDate.rawValue)" }
        if let into { s += ", into a folder called \(into)" }
        if keepNames { s += ", with the names they have" }
        return s
    }

    /// Only which files it is about: "PDFs in Downloads, from last week".
    func files(in folder: String, topic: Bool = true) -> String {
        guard whole == nil else { return summary(in: folder) }
        var one = self
        (one.into, one.keepNames, one.stay, one.byDate, one.to) = (nil, false, false, nil, nil)
        if !topic { one.about = "" }
        return one.summary(in: folder)
    }

    /// "~/Documents/School" is School.
    static func placeName(_ s: String) -> String { s.contains("/") ? (s as NSString).lastPathComponent : s }

    /// In one line, for the tests.
    var reading: String {
        switch action {
        case .undo: return "undo"
        case .storage: return "storage in \(place ?? "here")"
        case .find: return "find: " + summary(in: place ?? "all folders")
        case .organize: break
        }
        if saysNothing { return "nothing" }
        if let cant, isEmpty { return cant }
        return summary(in: place ?? "here") + (byTopic ? ", by topic" : "") + (cant.map { ". " + $0 } ?? "")
    }

    // MARK: reading it

    static let places = "desktop|downloads?|documents|pictures|movies"
    private static let typeWords: [(String, String)] = [
        ("screen ?shots?|screen captures?|screen recordings?", "Screenshots"),
        ("pdf(?:'?s)? files?|pdf'?s?|p\\.? ?d\\.? ?f\\.?'?s?", "PDFs"),
        ("photos?|pictures?|images?|pics?", "Photos"),
        ("videos?|movies?|clips?|footage", "Videos"),
        ("music|songs?|audio|mp3s?", "Music"),
        ("documents?|docs?", "Documents"),
        ("designs?|3d models?|3d prints?|cad files?", "Design"),
        ("code|code files?|coding projects?|scripts?", "Code"),
        ("installers?|dmgs?|apps?", "Apps"),
        ("zips?|zip files?|archives?", "Zips"),
    ]
    /// Kinds of files that go by the name of their program. The bigger groups come first.
    private static let programs: [(String, String, Set<String>)] = [
        ("spreadsheets?", "Spreadsheets", ["xls", "xlsx", "csv", "tsv", "numbers"]),
        ("(?:slides|slide ?shows?|slide ?decks?|presentations?)(?: files?)?", "Presentations", ["ppt", "pptx", "key"]),
        ("(?:ms |microsoft )?word (?:files?|docs?|documents?)", "Word files", ["doc", "docx"]),
        ("(?:ms |microsoft )?excels?(?: (?:files?|sheets?|spreadsheets?|docs?|documents?))?", "Excel files", ["xls", "xlsx"]),
        ("(?:ms |microsoft )?power ?points?(?: (?:files?|slides|presentations?))?", "PowerPoint files", ["ppt", "pptx"]),
        ("keynotes?(?: (?:files?|presentations?|slides))?", "Keynote files", ["key"]),
        ("numbers (?:files?|spreadsheets?|sheets?|docs?|documents?)", "Numbers files", ["numbers"]),
        ("pages (?:files?|docs?|documents?)", "Pages files", ["pages"]),
        ("photoshop (?:files?|docs?|documents?)", "Photoshop files", ["psd"]),
        ("illustrator (?:files?|docs?|documents?)", "Illustrator files", ["ai"]),
        ("(?:text|txt) (?:files?|docs?|documents?)", "Text files", ["txt"]),
        ("(?:e-?books?|epubs?)(?: files?)?", "Ebooks", ["epub"]),
    ]

    /// Words with a typo that would change what the request means: "gorup the pdfs in my downlaods togther".
    private static let spelled = ["organize", "downloads", "download", "desktop", "documents", "document", "pictures", "screenshots", "screenshot", "together",
                                  "folder", "folders", "group", "everything", "anything", "untouched", "except", "videos", "called", "please", "rename",
                                  "nothing", "duplicates", "category", "images", "photos"]
    private static let fine: Set<String> = ["groups", "photo", "video", "image", "called", "caller", "calls", "colder", "holder", "older", "grout", "cellar", "expect", "accept", "picture", "phonos",
                                            "renamed", "renames", "organized", "organizes", "organizer", "organise", "organised", "documented", "downloaded", "downloader", "imaged", "imager", "filled", "filed"]
    static func spell(_ s: String) -> String {
        s.split(separator: " ", omittingEmptySubsequences: false).map { part -> String in
            let w = String(part), core = w.trimmingCharacters(in: .punctuationCharacters), low = core.lowercased()
            guard low.count >= 5, !spelled.contains(low), !fine.contains(low), low.allSatisfy(\.isLetter) else { return w }
            let best = spelled.first { $0.first == low.first && abs($0.count - low.count) <= 2 && distance(low, $0) <= (min($0.count, low.count) >= 7 ? 2 : 1) }
            return best.map { w.replacingOccurrences(of: core, with: $0) } ?? w
        }.joined(separator: " ")
    }
    /// How many letters were missed, added, changed or swapped.
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var d = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in 1...max(a.count, 1) where i <= a.count {
            for j in 1...max(b.count, 1) where j <= b.count {
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1) }
            }
        }
        return d[a.count][b.count]
    }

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
    static let filler: Set<String> = Set("""
        a an the my me i im i'm all any every each everything anything of in on at from to into inside within under for and or with by that this these those
        there here it its is are was were be been have has had do does did can could would will you your u please pls hey hi ok okay so just only
        go ahead want wanna need like lets let's get got make sure organize organise orangize organized organizing sort sorted sorting tidy clean cleanup
        cleaning up out put move file files folder folders stuff things thing items item new old recent some which what where when then now also them
        hello contents content separately other others more many lot lots thanks thank find gather collect combine show nevermind mind never leave rest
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

        // "please" and "thanks" would end up in the name of a folder
        while take("^\\s*(?:hey|hi|hello|ok|okay|please|pls|thanks|thank you)\\b[ ,.!]*(?=\\S)|[ ,.!]*\\b(?:please|pls|thanks|thank you|thx)[ .!]*$") != nil {}
        t = " " + t.trimmingCharacters(in: .whitespaces) + " "

        // names someone chose stay as they typed them
        if let g = Rx.groups("(?i)^(.*?)(\\b(?:called|named|into)\\b.*|[\"“].*)$", in: t) { t = Self.spell(g[1]) + g[2] } else { t = Self.spell(t) }
        // "slt files"
        if let g = Rx.groups("(?i)(?<![\\w.])([a-z0-9]{3})\\s+files?\\b", in: t), !Self.knownExts.contains(g[1].lowercased()), !Self.filler.contains(g[1].lowercased()),
           !["pdf", "zip", "doc", "big", "tax", "few", "two", "job", "car", "dad", "mom", "lab", "bad"].contains(g[1].lowercased()),
           let right = ["stl", "psd", "jpg", "png", "obj", "mp4", "mp3", "csv", "dmg", "svg", "mov", "3mf", "pdf"].first(where: { $0.sorted() == g[1].lowercased().sorted() }),
           let at = t.range(of: g[1]) { t.replaceSubrange(at, with: right) }

        if Rx.has("(?i)^\\W*(?:please |can you |could you |would you )*(undo|put (it|them|everything|all of it) back)\\b", t) { action = .undo; return }
        if Rx.has("(?i)\\b(duplicates?|free (up )?(some )?(disk )?space|(huge|large|big|biggest|largest) files?|old installers?|storage)\\b", t) { action = .storage }

        if action == .organize, let what = Self.lookingFor(t) {
            action = .find
            t = " " + what + " "
        }

        // "make a folder called Robots and put the robot files in it" is "put the robot files in a folder called Robots"
        let make = "^\\s*(?:make|create|start|add)\\s+(?:me\\s+)?(?:a |one |the )?(?:new |single )?folder\\s+"
        if let g = take(make + "(?:(?:called|named)\\s+[\"“]?(.+?)[\"”]?|for\\s+(?:all )?(?:my |the )?(.+?))[ ,]+(?:and|then)\\s+(?:then\\s+)?((?:put|move|add)\\b.+?)(?:\\s+(?:in|into|inside|to)\\s+(?:it|there|that folder)|\\s+there|\\s+inside)?\\s*[.!]?\\s*$")
            ?? take(make + "(?:called|named)\\s+[\"“]?(.+?)[\"”]?()\\s+(?:for|with)\\s+(.+)$") {
            into = clean(g[1].isEmpty ? Rules.titleCase(g[2]) : g[1])
            t = " " + g[3] + " "
        }

        // "nothing else, leave everything else untouched" is how it always works, so it says nothing about which files are meant
        var onlyThat = false
        let before = "(?:[,;.\\s]|\\b(?:and|but|then|so)\\b)*"
        if take(before + "\\bnothing else\\b(?: at all)?") != nil { onlyThat = true }
        while take(before + "\\b(?:leave|keep|ignore|skip|(?:don't|dont|do not) (?:touch|move|change))\\s+(?:(?:all\\s+)?(?:of\\s+)?the\\s+(?:rest|others?)|\\w*thing\\s+else|all\\s+else|(?:all|any)\\s+others?)(?:\\s+(?:files?|folders?|stuff|things))?(?:\\s+(?:untouched|alone|unchanged|as (?:it|they) (?:is|are)|as is|the same|where (?:it is|they are)|in place|out))?") != nil {}
        if take(before + "\\b(?:(?:don't|dont|do not|without) (?:renam\\w+(?: (?:them|it|any(?:thing)?))?|chang\\w+ (?:the |their |any )?(?:file ?)?names?)|keep(?:ing)? (?:the |their )?(?:\\w+ )?(?:file ?)?names?)(?: the same| as they are)?\\b") != nil { keepNames = true }
        if take(before + "\\b(?:leave|keep|ignore|skip|(?:don't|dont|do not) (?:touch|move|change|open)|without|not|except)\\s+(?:any |all )?(?:of )?(?:the |my |other |existing )*(?:sub)?folders?\\b(?! (?:called|named))(?:\\s+(?:untouched|alone|as (?:it|they) (?:is|are)|as is|where they are|in place|out))?") != nil { looseOnly = true }
        if let g = take("(?:\\b(?:that|which)\\s+)?\\b(?:with|have|has|having|contain(?:s|ing)?|includ(?:es?|ing))\\s+(?:the word\\s+)?[\"“']?([^\"”]+?)[\"”']?\\s+in\\s+(?:the|their|its)\\s+(?:file ?)?names?\\b") { inName = g[1] }
        if let g = take("(?:\\b(?:that|which|whose names?)\\s+)?\\b(?:start(?:s|ing)?|begin(?:s|ning)?)\\s+with\\s+(?:the word\\s+)?(?:[\"“'](.+?)[\"”']|(\\S+))") { nameStart = g[1].isEmpty ? g[2] : g[1] }
        if Rx.has("(?i)\\b(?:rename|(?:bad|ugly|messy|weird|random|unclear) names?|(?:better|clearer|nicer|good|proper|new|clean) names?|(?:fix|clean up|change|improve) (?:the |their |my )*(?:file ?)?names?)\\b", t), !Rx.has("(?i)\\b(?:organi[sz]e|sort|put|move|group)\\b", t) {
            _ = take("\\b(?:rename|give|(?:fix|clean up|change|improve) (?:the |their |my )*(?:file ?)?names?(?: of| for)?)\\b")
            _ = take("\\b(?:with |have |a |some )*(?:bad|ugly|messy|weird|random|unclear|better|clearer|nicer|good|proper|new|clean) names?\\b")
            stay = true
        }
        if let g = take("(?:\\b(?:in|into)\\s+(?:separate\\s+)?folders\\s+)?\\b(?:by|for each|per|in order of)\\s+(?:the\\s+|their\\s+)?(months?|dates?|years?|time|when\\b.*)(?=\\W|$)") { byDate = g[1].lowercased().hasPrefix("year") ? .year : .month }
        if let g = take("\\bby\\s+(?:the\\s+)?(days?|weeks?|persons?|people|who\\b.*|sizes?|names?|colou?rs?|places?|locations?)\\b") {
            cant = "I can't sort by \(g[1].lowercased()) yet, so I'd sort them by topic."
        }
        if let g = Rx.groups("(?i)^\\s*(?:separate|split)\\s+(.+?)\\s+(?:from|and)\\s+(.+)$", in: t) { t = " \(g[1]) and \(g[2]) "; byTopic = true }
        if Rx.has("(?i)\\bby (?:topic|categor|subject|what)|\\b(?:separate|different) (?:folders|groups|categories)\\b", t) {
            byTopic = true
            _ = take("\\bby (?:topics?|categor\\w+|subjects?|what they(?:'re| are) about)\\b")
        }
        if let g = take("\\b(?:in|into|to|inside)\\s+(?:one|1|a single|the same)\\s+(?:new |big )?folder (?:called|named)\\s+[\"“]?(.+?)[\"”]?(?=\\s*(?:[,.!?]|\\bfrom\\b|\\b(?:in|on)\\s+(?:my |the )?(?:\(Self.places))\\b|$))") { into = clean(g[1]) }
        while take("\\b(?:all )?(?:together|(?:in|into|to|inside) (?:one|1|a single|the same|a separate|its own|their own)(?: single| big)? (?:folder|place|group|pile))\\b(?! (?:called|named))|\\bin one\\b") != nil { together = !byTopic }
        // "find my resumes and put them…" says nothing more about which files
        _ = take("\\b(?:and|then)\\s+(?:then\\s+)?(?:put|move|group|gather|collect|place|store|keep)\\s+(?:all\\s+)?(?:of\\s+)?(?:them|those|these|it|everything)\\b(?:\\s+all)?")

        if action == .organize, Rx.has("(?i)\\b(?:delete|erase|trash|get rid of)\\b|^\\W*remove\\b", t) {
            cant = "I never delete files. The Storage page finds duplicates, old installers and huge files, and you can move those to the Trash there."
            return
        }

        // where it moves to: "move the PDFs from Desktop to Documents"
        let standard = "(?:my |the )?(\(Self.places))\\b(?:\\s+folder\\b)?(?!\\s+(?:folder )?(?:called|named))"
        func known(_ s: String) -> String { s.lowercased().hasPrefix("download") ? "Downloads" : s.capitalized }
        if action == .organize, Rx.has("(?i)\\b(?:put|move|send|file|transfer|bring|copy|take)\\b", t) {
            let hasFrom = Rx.has("(?i)\\b(?:from|out of)\\s+(?:my |the )?(?:\(Self.places))\\b", t)
            if let path = Rx.groups("(?i)\\b(?:to|into)\\s+[\"“']?(~?/[^\"”',]+?)[\"”']?(?=\\s*(?:$|,)|\\s+from\\b)", in: t) {
                var p = path[1].trimmingCharacters(in: .whitespaces)
                // the sentence can go on after it: "to ~/Documents/Prints and sort them"
                while !Inventory.isDir(URL(fileURLWithPath: Self.full(p))), let cut = Rx.groups("(?i)^(.*\\S)\\s+(?:and|then|but|by|without|except|with|in|as)\\b.*$", in: p) { p = cut[1] }
                to = p
                t = t.replacingOccurrences(of: p, with: "\u{1}")
                _ = take("\\b(?:to|into)\\s+[\"“']?\u{1}[\"”']?")
            } else if let g = take("\\b(?:to|into|in|inside)\\s+(?:the |my )?(?!(?:the|my|\(Self.places))\\b)((?:(?!in\\b|into\\b|to\\b|from\\b)[^,.\\s]+\\s+){1,4}?)folder\\s+(?:in|on|inside)\\s+" + standard) {
                into = clean(g[1])
                to = known(g[2])
            } else if let g = take("\\b(?:over\\s+)?(?:in)?to\\s+" + standard) { to = known(g[1]) }
            // "in downloads" says where the files are, "in documents" where they should go
            else if !together, !byTopic, let g = take("\\b(?:in|inside|under)\\s+" + (hasFrom ? standard : "(?:my |the )?(documents|pictures|movies)\\b(?:\\s+folder\\b)?(?!\\s+(?:folder )?(?:called|named))") + "(?=\\s*(?:$|[,.!]|\\bfrom\\b|\\binto\\b))") { to = known(g[1]) }
            if to != nil, let g = Rx.groups("(?i)^\\W*(?:put|move|send|transfer|bring|take)\\s+(?:the |my |this )?(?:whole |entire )?(?:folder (?:called |named )?[\"“]?([^,.\"”]+?)[\"”]?|[\"“]?([^,.\"”]+?)[\"”]?\\s+folder)(?:\\s+(?:from|in|on)\\s+(?:my |the )?(\(Self.places))(?:\\s+folder)?)?\\W*$", in: t),
               !Rx.has("(?i)^(?:\(Self.places))$|\\b(?:in|into|to|from|on|with|about)\\b", g[1] + g[2]) {
                whole = g[1] + g[2]
                place = g[3].isEmpty ? nil : known(g[3])
                return
            }
            if to != nil { _ = take("^\\s*(?:send|transfer|bring|copy|take)\\b") }
            if to != nil { _ = take("\\b(?:and|then)\\s+(?:organi[sz]e|sort)\\s+(?:it|them|those)(?:\\s+there)?\\b").map { _ in loose = false } }
        }

        // where it goes: "in a folder called Taxes", "into my Taxes folder"
        let end = "(?=\\s*(?:[,.!?]|\\bfrom\\b|\\b(?:in|on)\\s+(?:my |the )?(?:\(Self.places))\\b|$))"
        if into == nil, let g = take("\\b(?:(?:in|into|to|inside|under)\\s+)?(?:a |the |my )?(?:new )?folder (?:called|named)\\s+[\"“]?(.+?)[\"”]?" + end) { into = clean(g[1]) }
        let moving = action != .find && Rx.has("(?i)\\b(put|move|file)\\b", text)
        if into == nil, let g = take("\\binto\\s+(?:a |the |my )?(?:new )?(?!(?:separate |different |their own )?(?:folders?|categor\\w*|groups?|types?|order|piles?)\\b)(.+?)(?:\\s+folder)?" + end) { into = clean(g[1]) }
        if into == nil, moving, let g = take("\\b(?:in|to|under)\\s+(?:a |the |my )?(?:new )?(?!(?:\(Self.places))\\b)([^,.]+?)\\s+folder\\b") { into = clean(g[1]) }
        if into?.isEmpty == true { into = nil }

        // where to look. "~/Documents/School" is as clear as it gets
        if let g = Rx.groups("(?:^|\\s)(~?/[^\"”,]+?)(?=\\s*(?:$|[\"”,]))", in: t), let r = t.range(of: g[1]) {
            // it may be followed by other words, and folder names have spaces
            var path = g[1]
            while !path.isEmpty, !Inventory.isDir(URL(fileURLWithPath: Self.full(path))) {
                guard let cut = path.lastIndex(of: " ") else { path = ""; break }
                path = String(path[..<cut])
            }
            if !path.isEmpty { place = path; t.replaceSubrange(t.range(of: path) ?? r, with: " ") }
        }
        // "the School folder in Documents" is the School folder
        if place != nil {} else if let g = take("\\b(?:in|on|from|inside)\\s+(?:my |the )?(?!(?:\(Self.places))\\b)([^,.]+?)\\s+folder\\s+(?:in|on|inside)\\s+(?:my |the )?(?:\(Self.places))\\b(?:\\s+folder)?") {
            place = clean(g[1])
        } else if let g = take("\\b(?:in|on|from|inside|of)?\\s*(?:my |the )?(?:whole |entire )?\\b(\(Self.places))\\s+folder\\b")
            ?? take("\\b(?:in|on|from|inside)\\s+(?:my |the )?(?:whole |entire )?(\(Self.places))\\b")
            ?? take("\\b(?:my |the )(?:whole |entire )?(desktop|downloads)\\b") ?? take("\\b(desktop|downloads)\\b") {
            let p = g[1].lowercased()
            place = p.hasPrefix("download") ? "Downloads" : p.prefix(1).uppercased() + p.dropFirst()
        } else if let g = take("\\b(?:in|on|from|inside)\\s+(?:my |the )?([^,.]+?)\\s+folder\\b") { place = clean(g[1]) }
        else if let g = take("(?<=organize |organise |sort |clean |up |tidy )(?:my |the )(?!\\w+ (?:in|on|from) )([^,.]+?)\\s+folder\\b") { place = clean(g[1]) }

        if let p = place, let g = take("\\b(?:and|or|,)\\s+(?:(?:in|on|from|inside)\\s+)?(?:my |the )?(desktop|downloads)\\b") {
            cant = "I work in one folder at a time, so I'd start with \(p). Ask again for \(g[1].capitalized) after that."
        }
        readDates(take, now: now)

        // "everything except screenshots"
        if let g = take("\\b(?:except|but not|not|other than|besides|apart from|without|don't touch|leave)\\b(?: for)?(.+)$") {
            var rest = g[1]
            while let e = Rx.groups("(?i)" + Self.extPattern, in: rest), let at = rest.range(of: e[0]) { notExts.formUnion(Self.ext(e)); rest.replaceSubrange(at, with: " ") }
            for (words, _, group) in Self.programs where Rx.has("(?i)\\b(?:\(words))\\b", rest) { notExts.formUnion(group); rest = Rx.replace("(?i)\\b(?:\(words))\\b", in: rest, with: " ") }
            for (words, type) in Self.typeWords where Rx.has("(?i)\\b(?:\(words))\\b", rest) { notTypes.insert(type) }
            if notTypes.isEmpty && notExts.isEmpty { t += g[0] }        // it was about something else, so the AI decides
        }
        for (words, _, group) in Self.programs.reversed() { while take("\\b(?:\(words))\\b") != nil { exts.formUnion(group) } }
        while let g = take(Self.extPattern) { exts.formUnion(Self.ext(g)) }
        // "tax documents" can be PDFs and photos too, "the documents" can't
        while let g = Rx.groups("(?i)(\\S+)\\s+(?:documents?|docs?)\\b", in: t), !["word", "and", "or"].contains(g[1].lowercased()),
              !Self.filler.contains(g[1].lowercased()), !types.isEmpty || !Self.typeWords.contains(where: { Rx.has("(?i)^(?:\($0.0))$", g[1]) }),
              let at = t.range(of: g[0]) { t.replaceSubrange(at, with: g[1] + " ") }
        for (words, type) in Self.typeWords {
            while take("\\b(?:\(words))\\b") != nil { types.insert(type) }
        }

        let words = t.components(separatedBy: CharacterSet(charactersIn: " ,.!?;:\"“”()")).filter { !$0.isEmpty }
        if words.contains(where: { !Self.filler.contains($0.lowercased()) }) {
            // drop the filler at both ends, but keep what's between: "that lab with the robot"
            let real = words.indices.filter { !Self.filler.contains(words[$0].lowercased()) }
            about = words[real.first!...real.last!].joined(separator: " ")
        }
        if action == .find {
            (to, into, together, stay, keepNames, byDate, byTopic, cant) = (nil, nil, false, false, false, nil, false, nil)
            // "where should I start" has nothing to look for
            if isEmpty || place != nil && kinds == nil && dates == nil && about.isEmpty && inName.isEmpty && nameStart.isEmpty { action = .organize }
            return
        }
        if together && into == nil { into = groupName ?? "All Files" }
        if stay { byDate = nil }
        if let i = into { together = true; stay = false; byDate = nil; into = Taxonomy.type(i)?.name ?? i }
        if onlyThat && together { keepNames = true }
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

    /// "where's my passport?" -> "my passport". nil if they don't look for a file.
    static func lookingFor(_ s: String) -> String? {
        let t = Rx.replace("(?i)^\\W*(?:(?:hey|hi|ok|okay|so|um+|uh+|please|now|can you|could you|would you|will you|help me|i (?:need|want|have|'d like)(?: you)? to|i (?:can't|cannot|couldn't|can not))\\b[ ,]*)+(?=\\S)", in: s, with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ?!.,\n"))
        // "find my resumes and put them together" is something to organize, and "where do my photos go" is about the app
        guard !Rx.has("(?i)\\b(?:and|then|to|so (?:that )?(?:i|you) can)\\s+(?:then\\s+|please\\s+)?(?:\(verbs))\\b", t),
              !Rx.has("(?i)^(?:where|which|what)\\b.*\\b(?:should|would|will|going|does|do they|go|goes|you (?:put|move|sort))\\b|\\b(?:plan|history|settings|category|categories|version)$", t) else { return nil }
        let the = "(?:(?:all|any|every|some)\\s+)?(?:of\\s+)?"
        let patterns = [
            "^where(?:'s|s| is| are| was| were| have| has)\\s+(.+?)(?:\\s+(?:gone|at|saved|stored|located|now))?$",
            "^where\\s+(?:did|have|had|could|can)\\s+(?:i|we|you)\\s+(?:put|save|saved|store|stored|leave|left|find|download|downloaded)\\s+(.+)$",
            "^(?:find|locate|look(?:ing)? for|look up|search(?: for)?|show(?: me)?|pull up|bring up|get me|give me|open)\\s+(?:up\\s+|me\\s+)?\(the)(.+)$",
            "^(?:do|did) i (?:still )?(?:have|save|download)\\s+(?:a |an )?\(the)(.+)$",
            "^(?:is|are) there\\s+(?:a |an )?\(the)(.+)$",
            "^(?:which|what)\\s+(.+?)\\s+(?:do i have\\b|did i (?:save|download|make|get)\\b|are\\b|is\\b|have\\b|has\\b|mentions?\\b|talks?\\b|says?\\b)(.*)$",
        ]
        for p in patterns {
            guard let g = Rx.groups("(?i)" + p, in: t) else { continue }
            let what = Rx.replace("(?i)^\\s*(?:(?:a|the|my|any)\\s+)?(?:copy|scan|picture|photo|version) of\\s+(?=\\S)", in: g.dropFirst().joined(separator: " "), with: "")
            // "show me how it works" and "find a place for these" aren't files
            return Rx.has("(?i)^\\s*(?:how|why|what|who|(?:a |the )?(?:place|home|spot|folder|way) (?:for|to))\\b", what) ? nil : what
        }
        return nil
    }

    // MARK: using it

    /// Words that ask for something to be sorted.
    static let verbs = "organi[sz]e|orangize|sort|tidy|clean|put|move|group|rename|gather|collect|combine|separate|delete|trash|(?:make|create) (?:me )?(?:a |one )?(?:new )?folder"

    var isQuestion: Bool { action == .organize && Rx.has("(?i)^\\W*(?:what|why|how|who|when|where|did|does|are|is)\\b", text) }

    /// Nothing to go on, like "hello" or "what can you do".
    var saysNothing: Bool { isQuestion || action == .organize && cant == nil && isEmpty && !Rx.has("(?i)\\b(?:\(Self.verbs)|everything|all)\\b", text) }

    /// Files that were just saved count too, unless something is still writing to them.
    static let quiet: TimeInterval = 10

    /// The items that fit, before the AI has a look.
    func pick(from units: [OrgUnit], in folder: URL) -> [OrgUnit] {
        units.filter { fits($0) && (!looseOnly || !$0.isFolder && $0.url.deletingLastPathComponent().path == folder.path) }
    }

    /// True if the type and date fit. The AI isn't needed for this.
    func fits(_ u: OrgUnit) -> Bool {
        let ext = u.isFolder ? "" : u.url.pathExtension.lowercased()
        if notExts.contains(ext) { return false }
        let name = u.url.lastPathComponent
        if !inName.isEmpty && name.range(of: inName, options: [.caseInsensitive, .diacriticInsensitive]) == nil { return false }
        if !nameStart.isEmpty && name.range(of: nameStart, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) == nil { return false }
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
    func folder(current: URL) -> URL? { place.map { Self.find($0, near: current) } ?? current }

    /// Where the files should move to. A path that doesn't exist yet is made if the folder above it exists.
    func target(current: URL) -> URL? { to.flatMap { Self.find($0, near: current) } }

    enum Trouble: Error { case text(String) }

    /// With its folders looked up: `place` is taken care of, and `to` and `whole` are full paths.
    func aimed(from folder: URL) throws -> Request {
        var r = self
        r.place = nil
        guard let to else { return r }
        guard let goal = target(current: folder), Inventory.isDir(goal) || goal.path.contains("/") && Inventory.isDir(goal.deletingLastPathComponent()) else {
            throw Trouble.text("I couldn't find the folder \(Self.placeName(to)). Write where it is, for example ~/Documents/School.")
        }
        if let whole {
            guard let w = Self.find(whole, near: folder), Inventory.isDir(w) else { throw Trouble.text("I couldn't find a folder called \(Self.placeName(whole)).") }
            if Place.standard.contains(where: { $0.url.path == w.path }) || Rules.home.path.hasPrefix(w.path) { throw Trouble.text("\(w.lastPathComponent) belongs to macOS, so it has to stay where it is.") }
            if w.deletingLastPathComponent().path == goal.path { throw Trouble.text("\(w.lastPathComponent) is already in \(goal.lastPathComponent).") }
            if (goal.path + "/").hasPrefix(w.path + "/") { throw Trouble.text("A folder can't move into itself.") }
            (r.whole, r.loose, r.keepNames) = (w.path, true, true)
        } else if goal.path == folder.path {
            // "put them in a folder called Taxes in Documents", asked in Documents
            if r.into != nil { r.to = nil; return r }
            throw Trouble.text("They're already in \(goal.lastPathComponent). Say where they are now, for example: move the PDFs from Downloads to \(goal.lastPathComponent).")
        }
        r.to = goal.path
        if r.loose == nil {
            // a place that was organized before stays that way
            let tidy = ((try? FileManager.default.contentsOfDirectory(at: goal, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []).contains(where: FinderLook.isOurs)
            r.loose = into == nil && byDate == nil && !byTopic && !tidy
            if r.loose! { r.keepNames = true }
        }
        return r
    }

    /// Everything the request is about in this folder, and what had to be skipped.
    func scan(_ folder: URL, openFolders: Bool, redo: Bool = true) -> Inventory.Result {
        if let whole { return Inventory.Result(units: [OrgUnit(url: URL(fileURLWithPath: whole), kind: .plainFolder)]) }
        var r = Inventory.scan(folder, openFolders: openFolders, redo: redo, quiet: Self.quiet)
        r.units = pick(from: r.units, in: folder)
        // what is already there doesn't move
        if let to, to.hasPrefix("/") { r.units.removeAll { $0.url.path.hasPrefix(to + "/") } }
        return r
    }

    private static func find(_ place: String, near current: URL) -> URL? {
        if place.hasPrefix("/") || place.hasPrefix("~") { return URL(fileURLWithPath: full(place)).standardizedFileURL }
        if Rx.has("^(?i)(\(places))$", place) { return Rules.home.appendingPathComponent(place) }
        // "my photo folder" is Pictures
        for (words, name) in [("(?:photos?|pictures?|images?)", "Pictures"), ("(?:videos?|movies?)", "Movies"), ("(?:documents?|docs)", "Documents")] where Rx.fullMatch("(?i)" + words, place) {
            if !Inventory.isDir(current.appendingPathComponent(place)) { return Rules.home.appendingPathComponent(name) }
        }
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

    private static func full(_ path: String) -> String { path.hasPrefix("~") ? Rules.home.path + path.dropFirst() : path }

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
