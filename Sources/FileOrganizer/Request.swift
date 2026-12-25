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
    var apps: Set<String> = []              // programs whose files are meant, like Bambu Studio
    var either = false                      // "the PDFs and the tax stuff": one of the two is enough
    var dates: ClosedRange<Date>?
    var datesText = ""
    var notDates: ClosedRange<Date>?        // "but keep the ones from 2025 where they are"
    var notDatesText = ""
    var about = ""                          // empty: everything that fits the rest
    var notAbout = ""                       // "but not the ones about work"
    var fileNames: [String] = []            // files by their whole names, like report.pdf
    var fileName: String { Dialog.list(fileNames) }
    var newName: String?                    // the name it should get: "rename IMG_2041.jpg to Beach Day"
    var into: String?                       // the folder it should go in
    var to: String?                         // the other place the files should move to, like Documents
    var takenOut = false                    // "from Trip into Vacation": the new folder is next to Trip, not in it
    var whole: String?                      // a folder that moves in one piece: "move my Robotics folder to Documents"
    var loose: Bool?                        // right in that place, not in folders by type. nil: whatever fits the place
    var together = false                    // all in one folder
    var byTopic = false                     // in folders by category
    var keepNames = false
    var rename = false                      // "move them to Documents and rename them"
    var stay = false                        // only better names, nothing moves
    enum Period: String { case month, year }
    var byDate: Period?                     // in folders by month or year
    var looseOnly = false                   // leaves folders and what's in them alone
    var inName = ""                         // files with this in their name
    var nameStart = ""
    var bigger: Int64?                      // only files of this size or more
    var smaller: Int64?
    var count: Int?                         // only this many: "the 5 newest PDFs"
    var oldest = false                      // the oldest ones instead of the newest
    var bySize = false                      // the biggest ones, or the smallest with `oldest`
    struct Top { var n: Int, bySize: Bool, oldest: Bool }
    var notTop: Top?                        // "all my videos but the biggest one"
    var flat = false                        // no categories inside the folders
    var notInName = ""                      // files without this in their name
    var naming: Naming?                     // an exact way to name them
    var next: String?                       // what comes after it, in their words: "… and PDFs to Documents"
    var rest = false                        // "everything else": what the steps before it leave over
    var unread = ""                         // words about storage it can't place
    var part: String?                       // the words before `next`
    var cant: String?                       // the part it can't do, said in full

    /// What to look for when it's about space on the disk, and if they want it gone. `asked` is files they described: "screenshots older than a year".
    enum Clutter: String, CaseIterable { case duplicates, large = "huge files", installers = "old installers", asked = "files" }
    static let allClutter: Set<Clutter> = [.duplicates, .large, .installers]
    var clutter: Set<Clutter> = []
    var toTrash = false
    var keepNewest = false                  // of a set of copies. Else the oldest with the cleanest name
    var keepIn: String?                     // the folder whose copy stays

    static func clutterName(_ c: Set<Clutter>) -> String { Dialog.list(Clutter.allCases.filter(c.contains).map(\.rawValue)) }

    /// "duplicates among PDFs in Downloads"
    func clutterText(in folder: String, all: String? = nil) -> String {
        if clutter == [.asked] { return files(in: folder) }
        var name = all != nil && clutter == Self.allClutter ? all! : Self.clutterName(clutter)
        if clutter == [.large], let count { name = count == 1 ? "the biggest file" : "the \(count) biggest files" }
        var one = self
        one.count = nil
        return one.filters ? "\(name) among \(one.files(in: folder))" : "\(name) in \(folder)"
    }

    /// Something says exactly which files are meant, without the AI.
    var filters: Bool { kinds != nil || !notTypes.isEmpty || !notExts.isEmpty || dates != nil || notDates != nil || bigger != nil || smaller != nil || !inName.isEmpty || !notInName.isEmpty || !nameStart.isEmpty || looseOnly || count != nil }

    /// A name they described: "rename them to Trip 1, Trip 2", "put the date in front".
    enum Naming: Equatable {
        case date, dateFirst, numbers(String), before(String), after(String), without(String), replace(String, String), lower, upper

        var text: String {
            switch self {
            case .date: return "named by their date"
            case .dateFirst: return "with the date in front of the name"
            case .numbers(let s): return s.isEmpty ? "numbered from the oldest" : "named “\(s) 1”, “\(s) 2” and so on, from the oldest"
            case .before(let s): return "with “\(s)” in front of the name"
            case .after(let s): return "with “\(s)” at the end of the name"
            case .without(let s): return "without “\(s)” in the name"
            case .replace(let a, let b): return "with “\(b)” instead of “\(a)” in the name"
            case .lower: return "with names in small letters"
            case .upper: return "with names in capital letters"
            }
        }

        /// The new name without the extension. `n` counts from 1, from the oldest file.
        func name(_ stem: String, date: Date, n: Int) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
            let day = f.string(from: date)
            func tidy(_ s: String) -> String { Rx.replace("\\s{2,}", in: s, with: " ").trimmingCharacters(in: CharacterSet(charactersIn: " -_")) }
            var new = stem
            switch self {
            case .date: new = day
            case .dateFirst: new = day + " " + tidy(stem.replacingOccurrences(of: day, with: " "))
            case .numbers(let s): new = s.isEmpty ? "\(n)" : "\(s) \(n)"
            case .before(let s): new = stem.lowercased().hasPrefix(s.lowercased()) ? stem : s + " " + stem
            case .after(let s): new = stem.lowercased().hasSuffix(s.lowercased()) ? stem : stem + " " + s
            case .without(let s): new = tidy(stem.replacingOccurrences(of: s, with: " ", options: .caseInsensitive))
            case .replace(let a, let b): new = tidy(stem.replacingOccurrences(of: a, with: b, options: .caseInsensitive))
            case .lower: new = stem.lowercased()
            case .upper: new = stem.uppercased()
            }
            new = tidy(new)
            // it already has that name, or that name with the " 2" of a file that shares it
            return new.isEmpty || Rx.replace(" \\d+$", in: stem, with: "") == new ? stem : new
        }
    }

    var isEmpty: Bool {
        place == nil && to == nil && whole == nil && types.isEmpty && notTypes.isEmpty && exts.isEmpty && notExts.isEmpty && apps.isEmpty && dates == nil && about.isEmpty && into == nil
            && !together && !byTopic && !keepNames && !stay && !looseOnly && byDate == nil && inName.isEmpty && nameStart.isEmpty
            && bigger == nil && smaller == nil && count == nil && notDates == nil && notAbout.isEmpty && fileNames.isEmpty
            && !rest && !flat && notInName.isEmpty && naming == nil
    }

    /// No kind of file or topic was named.
    var isEverything: Bool { kinds == nil && about.isEmpty }

    /// True if someone has to know what the files are about, so the AI picks them.
    var needsPick: Bool { !about.isEmpty || !notAbout.isEmpty }

    /// "STL files", "PDFs and Photos". nil if it can be any kind.
    var kinds: String? { Self.name(exts, types, apps) }
    static func name(_ exts: Set<String>, _ types: Set<String>, _ apps: Set<String> = []) -> String? {
        var left = exts, all = apps.sorted().map { $0 + " files" }
        for (_, name, group) in programs where !group.isEmpty && left.isSuperset(of: group) { all.append(name); left.subtract(group) }
        left = left.filter { e in !same.contains { $0.contains(e) && $0[0] != e && exts.contains($0[0]) } }       // jpg stands for jpeg too
        all = left.sorted().map { $0.uppercased() + " files" } + all + types.sorted()
        return all.isEmpty ? nil : Dialog.list(all)
    }

    /// What one folder for all of them would be called.
    var groupName: String? {
        for s in [inName, nameStart] where !s.isEmpty { return Rules.titleCase(Rules.cleanName(s, maxLength: 40)) }
        if either, !about.isEmpty, let kinds {
            let all = [kinds] + about.components(separatedBy: " or ").map { Rx.replace("(?i)^(?:my|the) ", in: $0, with: "") }, name = Dialog.list(all)
            return Rules.titleCase(Rules.cleanName(name.count <= 40 ? name : Dialog.list(Array(all.prefix(2))), maxLength: 40))
        }
        if !about.isEmpty { return Rules.titleCase(Rules.cleanName(about.replacingOccurrences(of: " or ", with: " and "), maxLength: 40)) }
        return kinds.map { Rules.titleCase(Rules.cleanName($0, maxLength: 40)) }
    }

    /// "my school stuff" is just a category.
    var category: String? { Self.category(about) }
    var notCategory: String? { Self.category(notAbout) }
    private static func category(_ s: String) -> String? { Taxonomy.branches.first { Planner.normalize($0.name) == Planner.normalize(s) }?.name }

    /// Shown on screen, so a misunderstanding is easy to spot.
    func summary(in folder: String) -> String {
        if let whole { return "The folder \(Self.placeName(whole))" + (to.map { ", moved to \(Self.placeName($0))" } ?? "") }
        if !fileNames.isEmpty { return "The file\(fileNames.count == 1 ? "" : "s") \(Dialog.list(fileNames.map { "“\($0)”" })) in \(folder)" + (newName.map { ", renamed to “\($0)”" } ?? "") + (to.map { ", moved to \(Self.placeName($0))" } ?? "") + (into.map { ", into a folder called \($0)" } ?? "") }
        var s = kinds ?? (rest ? "Everything else" : "Everything")
        if let not = Self.name(notExts, notTypes) { s += " except " + not }
        if !inName.isEmpty { s += " with “\(inName)” in the name" }
        if !notInName.isEmpty { s += " without “\(notInName)” in the name" }
        if !nameStart.isEmpty { s += " whose name starts with “\(nameStart)”" }
        if !about.isEmpty { s += (either ? ", and everything" : "") + " about “\(about.replacingOccurrences(of: " or ", with: "” or “"))”" + (either ? "," : "") }
        if !notAbout.isEmpty { s += ", except what is about “\(notAbout)”," }
        if let bigger { s += " of \(Self.size(bigger)) or more" }
        if let smaller { s += " under \(Self.size(smaller))" }
        s += " in \(folder)"
        if let to { s += ", moved to \(Self.placeName(to))" }
        if !datesText.isEmpty { s += ", \(datesText)" }
        if let count { s += ", only the \(count == 1 ? "" : "\(count) ")\(bySize ? oldest ? "smallest" : "biggest" : oldest ? "oldest" : "newest")\(count == 1 ? " one" : "")" }
        if let notTop { s += ", but not the \(notTop.n == 1 ? "" : "\(notTop.n) ")\(Self.rank(notTop))\(notTop.n == 1 ? " one" : " ones")" }
        if notDates != nil { s += ", except what is \(notDatesText)" }
        if looseOnly && !rest { s += ", without the folders in it" }
        if stay { s += ", " + (naming?.text ?? "only better names") }
        if let byDate { s += ", sorted by \(byDate.rawValue)" }
        if let into { s += ", into a folder called \(into)" }
        if flat { s += ", without categories" }
        if let naming { s += stay ? "" : ", " + naming.text } else if keepNames { s += ", keeping their names" } else if rename && to != nil { s += ", with better names" }
        return s
    }

    static func rank(_ t: Top) -> String { t.bySize ? (t.oldest ? "smallest" : "biggest") : (t.oldest ? "oldest" : "newest") }

    static func size(_ n: Int64) -> String { n >= 1_000_000_000 && n % 100_000_000 == 0 ? "\(n % 1_000_000_000 == 0 ? "\(n / 1_000_000_000)" : String(format: "%.1f", Double(n) / 1e9)) GB" : n >= 1_000_000 ? "\(n / 1_000_000) MB" : "\(n / 1000) KB" }

    /// Only which files it is about: "PDFs in Downloads, from last week".
    func files(in folder: String, topic: Bool = true) -> String {
        guard whole == nil else { return summary(in: folder) }
        var one = self
        (one.into, one.keepNames, one.stay, one.byDate, one.to, one.naming, one.flat) = (nil, false, false, nil, nil, nil, false)
        if !topic { one.about = "" }
        return one.summary(in: folder)
    }

    /// "~/Documents/School" is School.
    static func placeName(_ s: String) -> String { s.contains("/") ? (s as NSString).lastPathComponent : s }

    /// In one line, for the tests.
    var reading: String {
        switch action {
        case .undo: return "undo"
        case .storage: return clutterText(in: place ?? "here", all: "storage") + (keepNewest ? ", keeping the newest" : "") + (keepIn.map { ", keeping the ones in \($0)" } ?? "") + (toTrash ? ", to the Trash" : "") + (cant.map { ". " + $0 } ?? "") + (next.map { ". Then: " + $0 } ?? "")
        case .find: return "find: " + summary(in: place ?? "all folders")
        case .organize: break
        }
        if saysNothing { return "nothing" }
        if let cant, isEmpty { return cant }
        return summary(in: place ?? "here") + (byTopic ? ", by topic" : "") + (cant.map { ". " + $0 } ?? "") + (next.map { ". Then: " + $0 } ?? "")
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
        ("3-?d[ -]?(?:prints?|printing|printed|printable|printer)(?: (?:files?|models?|stuff|things?|parts?|projects?))?|3-?d models?(?: files?)?|(?:(?:files?|stuff|things?|ones?|everything|what)\\s+)?(?:that |which )?i(?:'ve| have)? made (?:on|with|using) (?:my|the) (?:3-?d )?printer", "3D print files", ["stl", "3mf", "obj", "step", "stp", "gcode"]),
    ]
    /// Programs whose files are known by their ending or by the program's name in theirs.
    private static let programFiles: [(String, String, Set<String>, String)] = [
        ("bam?bu(?:[ -]?labs?)?(?:[ -]?studios?)?", "Bambu Studio", ["3mf", "gcode"], "bambu"),
        ("orca[ -]?slicer", "OrcaSlicer", ["3mf", "gcode"], "orca"),
        ("prusa[ -]?slicer", "PrusaSlicer", ["3mf", "gcode"], "prusa"),
        ("(?:ultimaker )?cura", "Cura", ["3mf", "gcode"], "cura"),
        ("(?:autodesk )?fusion(?: ?360)?", "Fusion 360", ["f3d"], "fusion"),
        ("(?:auto ?cad)", "AutoCAD", ["dwg", "dxf"], "autocad"),
        ("blender", "Blender", ["blend"], "blender"),
        ("figma", "Figma", ["fig"], "figma"),
        ("(?:adobe )?in ?design", "InDesign", ["indd"], "indesign"),
        ("(?:adobe )?premiere(?: pro)?", "Premiere", ["prproj"], "premiere"),
        ("(?:adobe )?after ?effects", "After Effects", ["aep"], "after effects"),
    ]
    static func endings(_ apps: Set<String>) -> Set<String> { programFiles.filter { apps.contains($0.1) }.reduce(into: []) { $0.formUnion($1.2) } }
    /// True if the item is one of the kinds or belongs to one of the programs that were asked for.
    func isKind(_ u: OrgUnit) -> Bool {
        let ext = u.isFolder ? "" : u.url.pathExtension.lowercased()
        if exts.contains(ext) || !types.isEmpty && types.contains(Taxonomy.typeName(for: u)) { return true }
        return Self.programFiles.contains { apps.contains($0.1) && ($0.2.contains(ext) || u.url.lastPathComponent.lowercased().contains($0.3)) }
    }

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
        thats that's there here it its is are was were be been have has had do does did can could would will you your u please pls hey hi ok okay so just only
        go ahead want wanna need like lets let's get got make sure organize organise orangize organized organizing sort sorted sorting tidy clean cleanup
        cleaning up out put move file files folder folders stuff things thing items item new old recent some which what where when then now also them
        hello contents content separately other others more many lot lots thanks thank find gather collect combine show nevermind mind never leave rest
        about alone but separate different own category categories group groups type types kind kinds help look find take called named name right away quickly neatly nicely properly computer mac laptop downloaded saved made created added today redo clear empty whatever through split took taken goes again wait instead actually yes yeah yep no nope sure whats what's
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let numbers = ["a": 1, "an": 1, "one": 1, "couple": 2, "couple of": 2, "two": 2, "few": 3, "three": 3, "four": 4, "five": 5, "six": 6,
                                  "seven": 7, "eight": 8, "nine": 9, "ten": 10, "twelve": 12]
    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]

    init(_ typed: String, now: Date = Date()) {
        // "…, rename the photos to Pic 1, Pic 2 and so on, then put them in Album": the names end there, and the rest is another part
        if let (names, others) = Self.numbered(typed) {
            self = Request(names, now: now)
            (part, next) = (names, others)
            return
        }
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
        /// Changes the first match into other words. `$1` is its first group.
        func turn(_ pattern: String, into new: String) {
            let ns = t as NSString
            guard let m = Rx.re("(?i)" + pattern).firstMatch(in: t, range: NSRange(location: 0, length: ns.length)) else { return }
            t = ns.replacingCharacters(in: m.range, with: Rx.re("(?i)" + pattern).replacementString(for: m, in: t, offset: 0, template: new))
        }

        // "please" and "thanks" would end up in the name of a folder
        while take("^\\s*(?:hey|hi|hello|yo|ok|okay|please|pls|plz|thanks|thank you)\\b[ ,.!]*(?=\\S)|[ ,.!]*\\b(?:please|pls|plz|thanks|thank you|thx)[ .!]*$") != nil {}
        t = " " + t.trimmingCharacters(in: .whitespaces) + " "

        // "in downloads, I want you to put…", "go in my downloads and take…"
        var front: String?
        if let g = Rx.groups("(?i)^\\W*(?:(?:i\\s+(?:want|need)\\s+you\\s+to|can you|could you|just|now)\\s+)*(?:(?:(?:go|look)\\s+)?(?:in|into|to|inside|through)|open(?: up)?)\\s+(?:my |the )?(\(Self.places))(?:\\s+folder)?\\b[\\s,]*(?:(?:and|then|i\\s+(?:want|need)\\s+you\\s+to|please|can you|could you|just|to|in (?:there|it)|in (?:my |the )?(?:\(Self.places)))\\b[\\s,]*)*((?:\(Self.verbs)|take|find|get|remove|keep|pick|bring|send)\\b.*)$", in: t),
           !Rx.has("(?i)\\b(?:from|in|on|inside|out of)\\s+(?:my |the )?(?:desktop|downloads?)\\b", g[2]) {
            front = g[1].lowercased().hasPrefix("download") ? "Downloads" : g[1].capitalized
            t = " " + g[2]
        }
        // "open the Robotics folder and find…"
        if front == nil, let g = Rx.groups("(?i)^\\W*(?:(?:i\\s+(?:want|need)\\s+you\\s+to|can you|could you|just|now)\\s+)*(?:(?:go|look)\\s+(?:in|into|to|inside|through)|open(?: up)?|in|inside)\\s+(?:my |the )?(?:folder\\s+(?:called |named )?[\"“]?([^,.\"”]+?)[\"”]?|[\"“]?((?:(?!(?:and|then|folder)\\b)[^,.\"”\\s]+\\s+){1,5}?)folder)[\\s,]*(?:(?:\\b(?:and|then|i\\s+(?:want|need)\\s+you\\s+to|please|can you|could you|just|to|in (?:there|it))\\b)[\\s,]*)+((?:\(Self.verbs)|take|find|get|remove|keep|pick|bring|send|show|look for)\\b.*)$", in: t),
           !Rx.has("(?i)^(?:this|that|a|one|every|each|same|new)\\b", (g[1] + g[2]).trimmingCharacters(in: .whitespaces)), !Rx.has("(?i)\\b(?:from|on|inside|out of)\\s+(?:my |the )?(?:desktop|downloads?)\\b", g[3]) {
            front = clean(g[1] + g[2])
            t = " " + g[3]
        }
        t = Rx.replace("(?i)[ ,]*\\b(?:(?:but|and)\\s+)?(?:keep|with|make|have)\\s+(?:sub-?)?folders?\\s+(?=by\\b)", in: t, with: " ")
        t = Rx.replace("(?i)\\b(every|each|any) (?:single|last)\\b", in: t, with: "$1")
        t = Rx.replace("(?i)\\bout of (?=(?:my |the )?(?:\(Self.places))\\b)", in: t, with: "from ")
        t = Rx.replace("(?i)\\b(folder)\\s+((?:on|in|inside)\\s+(?:my |the )?(?:\(Self.places))(?:\\s+folder)?)\\s+(?:that(?:'s| is)\\s+)?((?:called|named)\\s+[^,.]+?)(?=\\s*(?:$|[,.!]|\\band\\b|\\bbut\\b))", in: t, with: "$1 $3 $2")
        t = Rx.replace("(?i)\\b(?:file ?)names?\\s+(?=(?:that |which )?(?:starts?|starting|begins?|beginning|ends?|ending|contains?|containing|have|has|with)\\b)", in: t, with: "files ")
        t = Rx.replace("(?i)\\b(?:that |which )?(?:have|has|contains?|containing|includes?|including|mentions?|mentioning|with|says?)\\s+(?:the words?\\s+)[\"“']?([\\w -]+?)[\"”']?\\s+(?:in|inside)\\s+(?:it|them|the (?:text|file|document|pdf))\\b", in: t, with: "about $1")
        if Rx.has("(?i)\\b(?:longer|shorter|more|less|over|under)\\s+(?:than\\s+)?(?:\\d+|an?|one|two|five|ten|half an)\\s*(?:seconds?|secs?|minutes?|mins?|hours?|hrs?|pages?)\\b(?!\\s+(?:old|ago))", t) {
            cant = "I can't go by how long a video or a document is yet. I can go by its size, age, kind and name. For example: videos bigger than 500 MB."
            return
        }

        // which copy stays: "but keep the newest one", "except the original", "keep the ones in Documents"
        if Rx.has("(?i)\\b(?:\(Self.doubles)|copies)\\b", t) {
            let but = "[ ,]*(?:\\b(?:and|but|then|so|just|only|always|make sure to|be sure to)\\b[ ,]*)*\\b(?:keep(?:ing)?|leave|leaving|save|except(?: for)?|but(?: not)?|not|apart from|other than)\\s+(?:(?:only|just|me)\\s+)*"
            let rest = "(?:\\s+(?:ones?|copy|copies|versions?|files?|in place|there|alone))*(?:\\s+(?:of|for|from)\\s+(?:it|them|each|every|those|these)(?:\\s+(?:one|file|set|of them))?)?"
            if let g = take(but + "(?:the\\s+)?(?:ones?|copy|copies|versions?|files?|originals?)\\s+(?:(?:that|which)(?:'s| is| are)\\s+)?(?:in|on|inside|from)\\s+(?:my |the )?(.+?)(?:\\s+folder)?(?=\\s*(?:$|[,.!]|\\band\\b|\\bthen\\b))"), !Rx.has("(?i)^(?:it|them|each|every)\\b", g[1]) { keepIn = clean(g[1]); keepIn = Place.standard.first { $0.name.lowercased() == keepIn!.lowercased() }?.name ?? keepIn }
            else if let g = take(but + "(?:the |a |my )?(newest|latest|most recent|last|biggest|largest|oldest|first|or\\w*g\\w*nals?|one|1|single|best)\\b" + rest) { keepNewest = Rx.has("(?i)^(?:newest|latest|most|last)", g[1]) }
        }

        // names they describe: "rename them to Trip 1, Trip 2", "put the date in front of the name"
        let theName = "(?:(?:of|in|from|to)\\s+)?(?:(?:the|their|its|all|each|every|my|of)\\s+)*(?:file\\s*)?names?"
        let also = "(?:[ ,]*\\b(?:and|then|also)\\b)*[ ,]*\\b"
        let toFront = "(?:in front|at the (?:start|front|beginning)|to the (?:start|front|beginning)|before|first)", toEnd = "(?:at the end|to the end|after|behind)"
        if take(also + "(?:put|add|write|place)\\s+(?:the |their |its )?dates?(?: (?:they|it) (?:was|were) \\w+)?\\s+\(toFront)(?:\\s+\(theName))?\\b") != nil || take("[ ,]*\\b(?:so(?: that)?|and make)\\s+(?:the |their )?dates?\\s+(?:comes?|is|are|goes?|go|be)?\\s*(?:first|in front|at the (?:start|front|beginning))\\b(?:\\s+\(theName))?") != nil { naming = .dateFirst }
        else if let g = take(also + "(?:rename|name|call)\\s+(.*?)\\s*\\b(?:to|by|after|with|as|using)\\s+(?:only |just )?(?:the |their |its )?(?:(?:exact|own|creation|capture)\\s+)?dates?(?:\\s+(?:and time|when|that|on which|of when))*(?:\\s+(?:(?:they|it|i|each|the (?:photo|picture|file)s?)(?: one)?\\s+)?(?:(?:was|were|is|are)\\s+)?(?:taken|took|made|created|saved|added|downloaded))?(?: on)?(?=\\s*(?:$|[,.!]|\\b(?:in|on|from|and|then)\\b))") { naming = .date; t = " " + g[1] + t }
        else if let g = take(also + "(?:rename|name|call|number)\\s+(.*?)\\s*\\b(?:to|as|like|with|into)\\s+[\"“]?([^,\"”]*?[^,\"”\\d\\s-])[ -]*0*1[\"”]?\\s*(?:,|\\band\\b)[\\s,]*(?:and\\s+)?[\"“]?\\2[ -]*0*2\\b[\"”]?.*?(?:etc\\.?|and so on|(?:\\2[ -]*\\d+))?[\"”.…]*\\s*$") { naming = .numbers(clean(g[2])); t = " " + g[1] + " " }
        else if let g = take("^\\W*(?:rename|name|call)\\s+((?:all\\s+|every\\s+|the\\s+|my\\s+|these\\s+|those\\s+).+?)\\s+(?:to|as)\\s+[\"“]?([^,.\"”]+?)[\"”]?\\s*(?:,|\\band\\b|\\bwith\\b|\\bplus\\b)\\s*(?:(?:and|then|a)\\s+)*(?:number(?:s|ed|ing)?|count)\\b.*$") { naming = .numbers(clean(g[2])); t = " " + g[1] + " " }
        else if let g = take("^\\W*number\\s+((?:all|every|the|my|these|those)\\s+.+)$") { naming = .numbers(""); t = " " + g[1] + " " }
        else if let g = take(also + "(?:add|put|write)\\s+(?:the (?:word|text)\\s+)?(?:[\"“'](.+?)[\"”']|(\\S+))\\s+(?:(\(toFront))|\(toEnd))\\s+\(theName)\\b") { let w = g[1].isEmpty ? g[2] : g[1]; naming = g[3].isEmpty ? .after(w) : .before(w) }
        else if let g = take(also + "(?:remove|delete|take(?: out)?|get rid of|drop|cut|strip)\\s+(?:the (?:words?|text)\\s+)?(?:[\"“'](.+?)[\"”']|(\\S+))\\s+(?:out of|from|in)\\s+\(theName)\\b") { naming = .without(g[1].isEmpty ? g[2] : g[1]) }
        else if let g = take(also + "(?:replace|change|swap)\\s+(?:the (?:words?|text)\\s+)?(?:[\"“'](.+?)[\"”']|(\\S+))\\s+(?:with|to|by|for)\\s+(?:[\"“'](.*?)[\"”']|(\\S+))\\s+in\\s+\(theName)\\b") { naming = .replace(g[1].isEmpty ? g[2] : g[1], g[3].isEmpty ? g[4] : g[3]) }
        else if let g = take(also + "(?:make|change|turn|write|put)\\s+\(theName)\\b(.*?)\\s+(?:(?:in|to|into|all)\\s+)*(lower ?case|small letters|upper ?case|all caps|caps|capitals?(?: letters)?)\\b") { naming = Rx.has("(?i)^(?:lower|small)", g[2]) ? .lower : .upper; t = " " + g[1] + t }
        if naming != nil {
            keepNames = true
            if !Rx.has("\\S", t) || Rx.has("(?i)^\\W*(?:of|for|in|on)?\\W*(?:them|it|these|those)?\\W*$", t) { t = " all files " }
        }

        // one file by its name: "rename IMG_2041.jpg to Beach Day", "put report final v2.docx in Documents"
        let oneFile = "[\"“]?((?:(?!\\b(?:and|in|from|to|with|all|every|except)\\b)[^,/\"”])*[^\\s,/\"”]\\.(?:pdf|zip|doc|\(Self.list(Self.knownExts))))[\"”]?(?=\\s|$)"
        let named = "\\s+(?:my |the |this )?(?:(?:file|document|photo|picture)\\s+)?(?:(?:called|named)\\s+)?"
        if let g = Rx.groups("(?i)^\\W*(?:rename|name|call|change the name of)" + named + "(?:" + oneFile + "|[\"“]([^\"”]+)[\"”])\\s+(?:to|as|into)\\s+[\"“]?(.+?)[\"”]?[\\s.!]*$", in: t) {
            fileNames = [g[1].isEmpty ? g[2] : g[1]]
            let ext = (fileNames[0] as NSString).pathExtension
            newName = clean(ext.isEmpty ? g[3] : Rx.replace("(?i)\\.\(NSRegularExpression.escapedPattern(for: ext))$", in: g[3], with: ""))
            if newName!.isEmpty { newName = nil }
            stay = true
            return
        }
        if let g = Rx.groups("(?i)^\\W*(?:name|call)" + named + oneFile + "\\s+(?!(?:to|as|into)\\b)[\"“]?(\\S.*?)[\"”]?[\\s.!]*$", in: t) {
            (fileNames, newName, stay) = ([g[1]], clean(g[2]), true)
            return
        }
        let several = Rx.all("(?i)[^\\s,/\"“”]+\\.(?:pdf|zip|doc|\(Self.list(Self.knownExts)))(?=[\\s,\"”]|$)", in: t)
        if several.count > 1 {
            fileNames = several
            for f in several { if let at = t.range(of: f) { t.replaceSubrange(at, with: "file") } }
            while Rx.has("(?i)\\bfile\\W+(?:and )?file\\b", t) { turn("\\bfile\\W+(?:and )?file\\b", into: "file") }
        } else if let g = Rx.groups("(?i)^\\W*(?:put|move|send|file|transfer|bring|take|copy|organi[sz]e|sort)" + named + oneFile, in: t), !Rx.has("(?i)^(?:node|next|vue|react|three)\\.js$", g[1]), let at = t.range(of: g[1]) {
            fileNames = [g[1]]
            t.replaceSubrange(at, with: "file")
        }

        // how people type: "pics n vids", "pdfs thats old", "so they make sense"
        t = Rx.replace("(?i)(?<=\\w) (?:n|&|'n'?) (?=\\w)", in: t, with: " and ")
        t = Rx.replace("(?i)\\b(?:that'?s|thats|that are|which are|that is|which is)\\s+(?=older|newer|bigger|larger|smaller|over|under|from|about|in\\b|on\\b)", in: t, with: "")
        t = Rx.replace("(?i)[ ,]+so (?:that )?(?:they|it|i|we|the names?)\\b(?: \\w+){0,4} (?:sense|clear|clearer|better|nice|neat|tidy|find (?:them|it|things|stuff|everything))[ .!]*$", in: t, with: " ")

        // words around it: "…, it's got like 300 files in it", "…, I trust you"
        turn("[ ,]+(?:it'?s got|it has|there(?:'s| is| are)|i have|i've got)\\s+(?:like |about |over |around |almost |more than |so )*(?:many|\\d+|a (?:lot|ton|bunch)|tons|lots|hundreds|thousands)\\b.*$", into: " ")
        turn("[ ,]*\\b(?:i trust you|you decide|you choose|(?:do )?(?:whatever|however|what) you (?:think(?: is best)?|want|like)|(?:it's |its )?up to you|surprise me)\\b", into: " ")
        turn("\\b(?:goes|go|belongs?)\\s+(?=(?:in|into|to)\\b)", into: " ")
        if let g = Rx.groups("(?i)^\\W*i\\s+(?:don't|dont|do not)\\s+want\\s+(.+?)\\s+(?:renamed|to be renamed|to change names?)\\W*$", in: t) { t = " \(g[1]) "; keepNames = true }
        if let g = Rx.groups("(?i)^\\W*name\\s+((?:my|the|these|all)\\s+.+?)\\s+(?:properly|better|clearly|correctly|nicely)\\W*$", in: t) { t = " rename \(g[1]) " }
        if Rx.has("(?i)\\bi\\s+(?:don't|dont|do not|never|no longer|haven't|havent|have not|barely|hardly)\\s+(?:even )?(?:use|used|need|open|opened|touch|touched)\\b", t) {
            cant = "I can't see which files you still use, but I can go by their age. Ask for the ones older than 6 months, for example."
            return
        }

        turn("\\b(?:put|move|send|throw|drag|drop)\\s+(\\S.*?)\\s+(?:in|to|into)\\s+(?:the |my )?(?:trash(?: ?can)?|(?:recycle |rubbish )?bin)\\b", into: "delete $1")
        turn("\\b(?:the |all )*(?:contents?|insides?) of\\s+(?=(?:my |the )?\\S)", into: "everything in ")
        turn("\\b(?:and|then)\\s+(?:inside|in it|in there|there|inside it),?\\s+(?=(?:put|move|add)\\b)", into: "and ")
        // folders that a cleanup empties go away by themselves
        if Rx.has("(?i)\\S.*\\b(?:and|then)\\b.*\\bempty\\b", t) { _ = take("[ ,]*(?:\\b(?:and|then|also)\\s+)+(?:\(Self.gone))\\s+(?:(?:the|all|any|my|those|leftover|left over|old|now)\\s+)*empty\\s+folders?(?:\\s+(?:that are |that's )?(?:left|after(?:wards)?|behind|over))*") }
        if Rx.has("(?i)\\bno\\s+(?:sub-?folders?|categor(?:y|ies)|folders? (?:in|inside) folders?)\\b", t) || Rx.has("(?i)\\bwithout\\s+(?:categor(?:y|ies)|(?:making |creating )(?:any )?sub-?folders)\\b", t) {
            _ = take("[ ,]*(?:\\b(?:and|but|with)\\s+)*\\b(?:no|without)\\s+(?:making |creating )?(?:any )?(?:sub-?folders?|categor(?:y|ies)|folders? (?:in|inside) folders?)\\b")
            flat = true
        }

        // the other way around: "leave everything alone except PDFs", "touch only the PDFs", "everything but the PDFs", "don't organize the photos"
        let alone = "(?:alone|untouched|as (?:it|they) (?:is|are)|as is|unchanged|where (?:it is|they are)|in place)"
        turn("^\\W*(?:(?:leave|keep)\\s+(?:everything|all(?: (?:of it|(?:the |my )?files))?|anything)(?:\\s+\(alone))?|(?:don't|dont|do not|never)\\s+(?:touch|move|organi[sz]e|sort|change)\\s+(?:anything|everything|any (?:of it|files?))|nothing)\\s+(?:except|but|besides|other than|apart from)\\s+(?:for\\s+)?(?=\\S)", into: " organize ")
        turn("^\\W*(?:make sure\\s+(?:that\\s+)?)?nothing\\s+((?:in|on|from)\\s+(?:my |the )?\\w+(?: folder)?\\s+)?(?:(?:gets?|is|are|should be|must be|will be)\\s+)?(?:touched|moved|changed|organi[sz]ed|sorted)\\s+(?:except|but|besides|other than|apart from)\\s+(?:for\\s+)?(\\S.*)$", into: " organize $2 $1 ")
        turn("^\\W*(?:(?:only|just)\\s+touch|touch\\s+(?:only|just|nothing but))\\s+(?=\\S)", into: " organize ")
        turn("\\b((?:everything|anything|all(?: (?:of|the|my|files|it))*)(?:\\s+(?:in|on|from)\\s+(?:my |the )?\\w+(?: folder)?)?),?\\s+but\\s+(?:not\\s+)?(?!(?:leave|keep|skip|ignore|don't|dont|do|not|without|put|move|only|just|with|for each|group|sort|rename|make|also|first|in|on|by|give|i|it|they|we|you|please)\\b)(?=\\S)", into: "$1 except ")
        turn("^\\W*(?:don't|dont|do not|never)\\s+(?:organi[sz]e|sort|touch|move|include|clean(?: up)?|tidy(?: up)?)\\s+(?!(?:it|them|this|that|any(?:thing)?|everything)\\b)(?=\\S)", into: " organize everything except ")
        turn("(?:[,;]|\\b(?:and|but)\\b|\\s)\\s*\\b(?:skip|skipping|ignore|ignoring|exclude|excluding|leave out|leaving out|not including|not counting|minus)\\s+(?=\\S)(?!(?:(?:the|all|any|my|other)\\s+)*(?:rest|others?|(?:sub)?folders?|(?:files|ones?|those|anything|everything|stuff|things)(?!\\s+(?:about|for|from|on|with|related|that|in)\\b))\\b)", into: " except ")
        turn("^\\W*(?:let'?s\\s+)?(?:start|begin)\\s+with\\s+(?=\\S)", into: " organize ")
        turn("(?:[,;]|\\b(?:and|but)\\b)\\s*(?:(?:don't|dont|do not|never|not)\\s+(?:move|touch|organi[sz]e|sort|include|change)|leave|keep)\\s+(?!(?:(?:the|all|any|my|other|their|its)\\s+)*(?:rest|others?|(?:sub)?folders?|(?:\\w+ )?names?|it|them|this|that|\\w*thing)\\b)(?=\\S)((?:(?!\\b(?:from|in|since|before|older|newer|made|saved)\\b).)+?)(?:\\s+\(alone)|\\s+there|\\s+out)?\\s*[.!]?\\s*$", into: " except $1 ")
        // "my desktop is a mess, fix it"
        turn("\\b(?:is|are|looks?|has become|got)\\s+(?:(?:such|a|an|really|so|very|too|total|totally|complete|completely|huge|big|all|always|just)\\s+)*(?:mess|messy|disaster|chaos|chaotic|nightmare|cluttered|disorgani[sz]ed|unorgani[sz]ed|untidy|full)\\b", into: " ")
        turn("[ ,]+(?:(?:can you|could you|please|and|so)\\s+)*(?:fix|sort|clean|organi[sz]e|tidy)\\s+(?:it|this|that)(?:\\s+(?:up|out|for me))*[ .!?]*$", into: " ")
        turn("\\b(?:all |the |this |that )+mess\\b", into: " ")
        turn("[ ,]*\\b(?:and|but)?\\s*make sure\\s+(?:that\\s+)?(?:the(?:ir)?|all(?: the)?)\\s+(?:file ?)?names\\s+(?:are|look|make|stay)\\s+(?:\\w+\\s+)?(?:clear|good|nice|better|clean|neat|sense|readable)\\b", into: " ")
        turn("\\b(?:go|look|dig|run) through\\s+((?:my |the |all )*[^,]+?)\\s+and\\s+(?=(?:\(Self.verbs))\\b)", into: " from $1 ")
        turn("^\\W*(?:i\\s+)?(?:need|want|get|have)\\s+((?:my |the )[^,.]+?\\s+folder|(?:my |the )?(?:\(Self.places)))\\s+(?:to be\\s+)?(?:cleaned|organi[sz]ed|sorted|tidied|tidy|clean)(?:\\s+(?:up|out))?[\\s.!]*$", into: " organize $1 ")
        turn("^\\W*fix\\s+(?!.*\\bnames?\\b)(?=\\S)", into: " organize ")

        if Rx.has("(?i)^\\W*(?:(?:don't|dont|do not|never)\\s+(?:do|move|organi[sz]e|touch|sort|change)\\s+(?:anything|everything|it|them|this|that|my files|the files)|stop(?: it)?|do nothing|nothing|cancel|start over|(?:leave|keep)\\s+(?!.*\\b(?:and|but|then|except)\\b).+?\\s+\(alone))[\\s.!]*$", t) {
            cant = "OK. Nothing moves until you say so."
            return
        }

        // things it doesn't do
        if let g = Rx.groups("(?i)^\\W*(hide|compress|zip|unzip|convert|encrypt|lock|share|e-?mail|upload|back ?up|print|edit|translate|play|crop|resize|shrink|tag|colou?r)\\s+(?!(?:and|or)\\b)", in: t), !Rx.has("(?i)^\\W*zip\\s+(?:files?|folders?|archives?|in|from|on)\\b", t) {
            cant = "I can't \(g[1].lowercased()) files. I can sort them, give them better names, move them to another folder and find them."
            return
        }

        // it gives everything better names anyway: "sort and rename my photos"
        turn("\\b(organi[sz]e|sort|clean|tidy|move|group)\\s+(?:up\\s+)?and\\s+rename\\b", into: "$1")
        turn("\\brename\\s+and\\s+(?=(?:organi[sz]e|sort|clean|tidy|move|group)\\b)", into: "")
        if take("[ ,]*\\b(?:and|then)\\s+(?:then\\s+)?rename\\s+(?:it|them|those|these|all of them)\\b(?!\\s+(?:to|as|into)\\b)") != nil { rename = true }

        var later: String?              // what it has to say about a part it can't do
        defer { if cant == nil { cant = later } }

        // two things at once: "move photos to Pictures and PDFs to Documents", "clean Downloads and move the photos to Pictures"
        let named2 = "(?:new )?folder (?:called|named)\\s+[^,]+?"
        let goal = "\\b(?:(?:into|to)\\s+(?:my |the |a )?(?:(?:\(Self.places))\\b(?:\\s+folder)?|\(named2)|\\S+)|in\\s+(?:my |the |a )?(?:(?:documents|pictures|movies)\\b(?:\\s+folder)?|\(named2)|(?!(?:my|the|a|one|separate|\(Self.places))\\b)\\w+))"
        let between = "\\s*(?:,|;|\\band\\b|\\bthen\\b|\\bbut\\b|\\bwhile\\b)[\\s,]*(?:(?:and|then|also|but|put|move)\\s+)*"
        if let g = Rx.groups("(?i)^(.*?\(goal))\(between)((?:the rest|everything else|the others?|(?!(?:them|it|those|these|folder)\\b)(?:\\w+\\s+){0,7}?\\w+)\\s+\(goal)(?=\\W|$).*)$", in: t),
           !Rx.has("(?i)^\\s*(?:name|call|rename|sort|organi[sz]e|leave|keep|group|from|in|on)\\b|^(?:\\w+\\s+){0,2}(?:them|it|those|these)\\b", g[2]), Rx.has("(?i)\\b(?:put|move|send|file|transfer|bring|take)\\b|^\\W*(?:\\w+\\s+){1,4}(?:in)?to\\s+(?:my |the )?(?:\(Self.places))\\b", g[1]) {
            t = g[1] + " "
            next = Rx.has("(?i)^(?:put|move|send|transfer|bring|take)\\b", g[2]) ? g[2] : "put " + g[2]
            // "school stuff in School, …": with more than one of them, that is a folder
            func folder(_ s: String) -> String { Rx.replace("(?i)\\bin\\s+(?!(?:my|the|a|one|it|there|here|folders?|order|documents|pictures|movies|desktop|downloads?)\\b)(\\w+)[\\s.!]*$", in: s, with: "in a folder called $1") }
            t = folder(t) + " "
            next = folder(next!)
        } else if let g = Rx.groups("(?i)^(\\W*(?:\(Self.verbs))\\s+(?:up\\s+)?(\\S.*?))(?:,\\s*(?:and\\s+)?(?:then\\s+)?|\\s+and\\s+(?:then\\s+)?|\\s+then\\s+)((?:move|put|group|sort|organi[sz]e|clean(?: up)?|tidy(?: up)?|rename|find(?=\\s+(?:(?:all|the|my|any|extra)\\s+)*(?:\(Self.doubles)|copies)\\b)|\(Self.gone)|unzip|compress|e-?mail|upload|convert)\\s+(?!(?:them|it|those|these|by|into|in|together|up)\\b)\\S.*)$", in: t),
                  !Rx.has("(?i)^(?:up|out|and|or|then|it|them)\\b", g[2]), !Rx.has("(?i)^\\W*(?:make|create)\\b", g[1]) {
            // only if both halves say which files or which folder, so "clean up and sort my desktop" stays one thing
            let second = Request(g[3], now: now), first = Request(g[1], now: now)
            func says(_ r: Request) -> Bool { r.place != nil || r.kinds != nil || r.to != nil || !r.about.isEmpty || r.into != nil || r.action == .storage || r.byDate != nil || r.byTopic || r.naming != nil }
            if first.action != .organize || !first.isEmpty, first.cant == nil, says(first) {
                if second.cant == nil || second.action == .storage || !second.isEmpty, says(second) || first.toTrash && Rx.has("(?i)\\b(?:rest|everything|left)\\b", g[3]) { t = g[1] + " "; next = Rx.replace("(?i)\\b(?:the rest|everything else|what'?s left|what is left)\\b", in: g[3], with: "everything") }
                // the part it can't do is said, not left out
                else if let no = second.cant, second.isEmpty { t = g[1] + " "; later = "I can't do this part: “\(g[3].trimmingCharacters(in: CharacterSet(charactersIn: " .!")))”. " + no }
            }
        }
        else if next == nil, let g = Rx.groups("(?i)^(.*\\bby\\s+\\w+)\(between)((?!(?:by|then)\\b)(?:\\w+\\s+){1,3}by\\s+\\w+)\\W*$", in: t) { t = g[1] + " "; next = "sort " + g[2] }
        next = next.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " .!,")) }
        if next != nil { part = t.trimmingCharacters(in: .whitespaces) }
        if take("\\bloose\\b|\\b(?:that (?:are|is) )?not in (?:a |any )?folders?\\b") != nil { looseOnly = true }

        // names someone chose stay as they typed them
        if let g = Rx.groups("(?i)^(.*?)(\\b(?:called|named|into)\\b.*|[\"“].*)$", in: t) { t = Self.spell(g[1]) + g[2] } else { t = Self.spell(t) }
        // "slt files"
        if let g = Rx.groups("(?i)(?<![\\w.])([a-z0-9]{3})\\s+files?\\b", in: t), !Self.knownExts.contains(g[1].lowercased()), !Self.filler.contains(g[1].lowercased()),
           !["pdf", "zip", "doc", "big", "tax", "few", "two", "job", "car", "dad", "mom", "lab", "bad"].contains(g[1].lowercased()),
           let right = ["stl", "psd", "jpg", "png", "obj", "mp4", "mp3", "csv", "dmg", "svg", "mov", "3mf", "pdf"].first(where: { $0.sorted() == g[1].lowercased().sorted() }),
           let at = t.range(of: g[1]) { t.replaceSubrange(at, with: right) }

        if Rx.has("(?i)^\\W*(?:please |can you |could you |would you )*(undo|put (?:it|them|everything|all of it) back|put back|bring (?:it|them|everything) back|bring back|restore|revert)\\b|^\\W*go back\\W*$|[,.] *(?:please )?(?:undo|put) (?:it|them|that|everything)(?: back)?\\W*$", t) { action = .undo; return }
        readSize(take)
        // "the 10 biggest videos"
        let doing = Rx.has("(?i)\\b(?:put|move|send|bring|transfer|rename|organi[sz]e|sort|group|gather|\(Self.gone))\\b", t)
        if doing || Rx.has("(?i)\\b(?:\\d+|two|three|four|five|six|seven|eight|nine|ten|twelve)\\s+(?:biggest|largest|heaviest)\\b", t),
           let g = take("\\b(?:(?:the|my|all|only|just|top)\\s+)*(?:(\\d+|\(Self.numbers.keys.sorted { $0.count > $1.count }.joined(separator: "|")))\\s+)?(biggest|largest|heaviest|smallest|tiniest)\\s+(?:(\\d+)\\s+)?(?=(\\w+))") {
            let n = g[1].isEmpty ? g[3] : g[1]
            count = Int(n) ?? Self.numbers[n.lowercased()] ?? (g[4].hasSuffix("s") ? 10 : 1)
            if count == 0 { count = nil }
            (bySize, oldest) = (true, Rx.has("(?i)^(?:smallest|tiniest)", g[2]))
        }
        let ranked = bySize
        if ranked && !doing {
            (action, clutter) = (.storage, [.large])
            _ = take("^\\W*(?:(?:find|show|list|what|which|give|get|see|are|is|me)\\b\\W*)+")
        } else if bigger == nil, !ranked, Rx.has("(?i)\\b(\(Self.doubles)|free (up )?(some )?(disk )?space|(huge|large|big|biggest|largest) files?|old installers?|storage)\\b|\\b(?:which|what)(?:'?s| (?:files?|things?|folders?))? (?:are |is |takes? |taking |use |uses |using |eating ).*\\b(?:biggest|largest|(?:most|all|up) .*space)\\b", t) || Rx.has("(?i)\\b(?:\(Self.gone))\\b.*\\bcopies\\b", t) {
            action = .storage
            if Rx.has("(?i)\\b(?:\(Self.doubles)|copies)\\b", t) { clutter.insert(.duplicates) }
            if Rx.has("(?i)\\b(?:huge|large|big|biggest|largest)\\b", t) { clutter.insert(.large) }
            if Rx.has("(?i)\\binstallers?\\b", t) { clutter.insert(.installers) }
            if clutter.isEmpty || Rx.has("(?i)\\bspace\\b", t) { clutter = Self.allClutter }
            let never = Rx.has("(?i)\\b(?:don't|dont|do not|without|never)\\s+(?:\(Self.gone))\\b", text)
            toTrash = Rx.has("(?i)\\b(?:\(Self.gone))\\b|\\btrash\\b|\\bkeep (?:only )?(?:one|1|the (?:originals?|newest|latest|oldest))\\b|\\bonly keep\\b", text) && !never
            if clutter == [.duplicates] {
                if !toTrash, Rx.has("(?i)\\b(?:put|move)\\s+(?:them|those|the (?:copies|extras?|rest)|all(?: the \\w+)?|\(Self.doubles))\\b.*\\b(?:in|to|into)\\b", t) { cant = "I can't put the copies in a folder, but I can move them to the Trash if you ask for that." }
                // "the copies of my resume"
                if let g = take("\\b(?:\(Self.doubles)|copies)\\s+(?:of|called|named)\\s+(?:(?:my|the|all)\\s+)*(?!(?:it|them|each|every|one|same|files?|everything|anything|all|these|those|(?:\(Self.typeWords.map(\.0).joined(separator: "|"))))\\b)[\"“]?(\\S+(?: \\S+){0,3}?)[\"”]?(?=\\s*(?:$|[,.!]|\\b(?:in|on|from|and|then|but)\\b))") { inName = g[1] }
            }
            while take("\\b(?:\(Self.doubles)|copies)\\b") != nil {}
        }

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
        let theRest = "\\b(?:everything else|all else|(?:(?:all|everything) )?(?:of )?the rest(?: of (?:it|them|the files|my files))?|(?:all )?the others?(?: files| ones)?|(?:everything |all )?(?:that'?s|that is|what'?s|what is|whatever is|whatever's|whats|thats) (?:left|over)(?: over)?)\\b"
        if let at = Rx.re("(?i)" + theRest).firstMatch(in: t, range: NSRange(location: 0, length: (t as NSString).length)) {
            // "leave the zips and organize the rest": that's everything except the zips
            let first = (t as NSString).substring(to: at.range.location)
            _ = take(theRest)
            if !Rx.has("(?i)\\b(?:leave|keep|ignore|skip|except|without|but not|(?:don't|dont|do not) (?:touch|move|change|open))\\b", first) { (rest, looseOnly) = (true, true) }
            t = " all files " + t
        }
        if take(before + "\\b(?:(?:don't|dont|do not|without) (?:renam\\w+(?: (?:them|it|any(?:thing)?))?|chang\\w+ (?:the |their |any )?(?:file ?)?names?)|keep(?:ing)? (?:the |their )?(?:\\w+ )?(?:file ?)?names?)(?: the same| as they are)?\\b(?:\\s+(?:of|for)\\s+(?:the |my |all )*\\w+)?") != nil { keepNames = true }
        if take(before + "\\b(?:leave|keep|ignore|skip|(?:don't|dont|do not) (?:touch|move|change|open)|without|not|except)\\s+(?:any |all )?(?:of )?(?:the |my |other |existing )*(?:sub)?folders?\\b(?! (?:called|named|by|for|per))(?:\\s+(?:untouched|alone|as (?:it|they) (?:is|are)|as is|where they are|in place|out))?") != nil { looseOnly = true }
        if let g = take("(?:[ ,]*\\b(?:and|but)\\s+)?(?:\\b(?:that|which)\\s+)?\\b(?:without|(?:don't|dont|do not|doesn't|doesnt|does not)\\s+(?:have|contain|include))\\s+(?:the word\\s+)?[\"“']?([^\"”]+?)[\"”']?\\s+in\\s+(?:the|their|its)\\s+(?:file ?)?names?\\b") { notInName = g[1] }
        if let g = take("(?:\\b(?:that|which)\\s+)?\\b(?:with|have|has|having|contain(?:s|ing)?|includ(?:es?|ing))\\s+(?:the word\\s+)?[\"“']?([^\"”]+?)[\"”']?\\s+in\\s+(?:the|their|its)\\s+(?:file ?)?names?\\b") { inName = g[1] }
        if inName.isEmpty, let g = take("\\b(?:whose|where the)\\s+(?:file ?)?names?\\s+(?:contains?|includes?|has|have|says?)\\s+(?:the word\\s+)?(?:[\"“'](.+?)[\"”']|(\\S+))") { inName = g[1].isEmpty ? g[2] : g[1] }
        if inName.isEmpty, let g = take("(?:\\b(?:that|which|whose names?)\\s+)?\\bend(?:s|ing)?\\s+(?:in|with)\\s+(?:the word\\s+)?(?:[\"“'](.+?)[\"”']|(\\w+))") { inName = g[1].isEmpty ? g[2] : g[1] }
        if let g = take("(?:\\b(?:that|which|whose names?)\\s+)?\\b(?:start(?:s|ing)?|begin(?:s|ning)?)\\s+with\\s+(?:the word\\s+)?(?:[\"“'](.+?)[\"”']|(\\S+))") { nameStart = g[1].isEmpty ? g[2] : g[1] }
        if Rx.has("(?i)\\b(?:rename|(?:bad|ugly|messy|weird|random|unclear) names?|(?:better|clearer|nicer|good|proper|new|clean) names?|(?:fix|clean up|change|improve) (?:the |their |my )*(?:file ?)?names?)\\b", t), !Rx.has("(?i)\\b(?:organi[sz]e|sort|put|move|group)\\b", t) {
            _ = take("\\b(?:rename|give|(?:fix|clean up|change|improve) (?:the |their |my )*(?:file ?)?names?(?: of| for)?)\\b")
            _ = take("\\bto (?:something|be) (?:\\w+ )?(?:better|clearer|nicer|useful|sensible|readable|good|clear)\\b")
            _ = take("\\b(?:with |have |a |some )*(?:bad|ugly|messy|weird|random|unclear|better|clearer|nicer|good|proper|new|clean) names?\\b")
            stay = true
        }
        if let g = take("(?:\\b(?:in|into)\\s+(?:separate\\s+)?folders\\s+)?\\b(?:by|for each|per|in order of)\\s+(?:the\\s+|their\\s+)?(months?|dates?|years?|time|when\\b.*)(?=\\W|$)") { byDate = g[1].lowercased().hasPrefix("year") ? .year : .month }
        // "by year, then by month": the months have the year in their name
        if byDate != nil, let g = take("[ ,]*(?:\\b(?:and|then)\\s+)*\\b(?:by\\s+)?(?:the\\s+)?(months?|years?)\\b(?=\\s*(?:$|[,.!]))") {
            if byDate == .month || g[1].lowercased().hasPrefix("month") { byDate = .month; cant = "Each month gets one folder with the year in its name." }
        }
        if byDate != nil { _ = take("[ ,]*\\b(?:and|then)\\s+(?:then\\s+)?(?:sort|organi[sz]e|group)\\s+(?:them|those|these|it)\\b") }
        // "a folder for each class", "group school files and work files separately"
        if let g = take("\\b(?:(?:make|create|start)\\s+(?:me\\s+)?)?(?:(?:in|into|with)\\s+)?(?:(?:a|an|one|its own|their own|separate|different|new)\\s+)*folders?\\s+(?:for|per)\\s+(?:each|every|all (?:of )?(?:the|my))\\s+(?:different\\s+)?(class(?:es)?|courses?|subjects?|topics?|categor\\w+|projects?|kinds?|types?|persons?|people|artists?|clients?|customers?)\\b(?:\\s+(?:for|with)\\s+(?=\\S))?") {
            byTopic = true
            if Rx.has("(?i)^(?:person|people|artist|client|customer)", g[1]) { cant = "I can't make a folder for each \(Rx.replace("(?i)s$", in: g[1].lowercased(), with: "").replacingOccurrences(of: "people", with: "person")) yet, so I'd sort them by topic." }
        }
        if take("\\bseparately\\b") != nil { byTopic = true }
        if take("\\b(?:alphabetically|in alphabetical order|(?:from )?a(?: to |-)z)\\b") != nil { cant = "Finder can already list files by name, so I'd sort them by topic."; byTopic = true }
        if let g = take("\\bby\\s+(?:the\\s+)?(days?|weeks?|persons?|people|who\\b.*|sizes?|names?|colou?rs?|places?|locations?|artists?|albums?|authors?|genres?|senders?|importance|alphabet\\w*)\\b") {
            cant = "I can't sort by \(g[1].lowercased()) yet, so I'd sort them by topic."
        }
        if let g = take("\\bby\\s+((?:the\\s+)?(?:first|last|starting|second)\\s+(?:\\w+\\s+)?(?:words?|letters?|parts?|numbers?|characters?)(?:\\s+(?:of|in)\\s+(?:the|their|its)(?:\\s+file)?\\s*names?)?)") {
            cant = "I can't sort by \(g[1].lowercased()) yet, so I'd sort them by topic."
        }
        if let g = Rx.groups("(?i)^\\s*(?:separate|split)\\s+(.+?)\\s+(?:from|and)\\s+(.+)$", in: t) { t = " \(g[1]) and \(g[2]) "; byTopic = true }
        if Rx.has("(?i)\\bby (?:topic|categor|subject|class|course|project|what)|\\b(?:separate|different) (?:folders|groups|categories)\\b", t) {
            byTopic = true
            _ = take("\\bby (?:topics?|categor\\w+|subjects?|class(?:es)?|courses?|projects?|what they(?:'re| are) about)\\b")
        }
        if let g = take("\\b(?:in|into|to|inside)\\s+(?:one|1|a single|the same)\\s+(?:new |big )?folder (?:called|named)\\s+[\"“]?(.+?)[\"”]?(?=\\s*(?:[,.!?]|\\bfrom\\b|\\b(?:in|on)\\s+(?:my |the )?(?:\(Self.places))\\b|$))") { into = clean(g[1]) }
        // "… in one folder and name it Homework"
        if into == nil, Rx.has("(?i)\\bfolder\\b|\\btogether\\b", t), let g = take("[ ,]*\\b(?:and|then)\\s+(?:then\\s+)?(?:name|call)\\s+(?:it|that|this|the folder)\\s+[\"“]?(.+?)[\"”]?(?=\\s*(?:[,.!?]|\\bfrom\\b|\\b(?:in|on)\\s+(?:my |the )?(?:\(Self.places))\\b|$))") { into = clean(g[1]) }
        if fileNames.count == 1, let g = take("[ ,]*\\b(?:and|then)\\s+(?:then\\s+)?(?:(?:name|call)\\s+(?:it|that|this)|rename\\s+(?:it|that|this)\\s+(?:to|as))\\s+[\"“]?(.+?)[\"”]?[\\s.!]*$") { newName = clean(g[1]); rename = true }
        else if into == nil, take("[ ,]*\\b(?:and|then)\\s+(?:then\\s+)?(?:name|call)\\s+(?:it|that|this|them|these)\\s+.+$") != nil { cant = "You can type any name you like in the plan, before anything moves." }
        while take("\\b(?:all )?(?:together|(?:in|into|to|inside) (?:one|1|a single|the same|a separate|a different|a new|another|its own|their own)(?: single| big| new)? (?:folder|place|group|pile))\\b(?! (?:called|named))|\\bin one\\b") != nil { together = !byTopic }
        // "find my resumes and put them…" says nothing more about which files
        _ = take("\\b(?:and|then)\\s+(?:then\\s+)?(?:put|move|group|gather|collect|place|store|keep)\\s+(?:all\\s+)?(?:of\\s+)?(?:them|those|these|it|everything)\\b(?:\\s+all)?")

        // "delete screenshots older than 6 months". Only what can be told apart without guessing
        var deleting = false
        if action == .organize, Rx.has("(?i)\\b(?:delete|erase|trash|get rid of|throw (?:away|out|them away|it away))\\b|^\\W*(?:remove|clear out|clean out|(?:empty|wipe)(?!.*\\b(?:in)?to\\b))\\b|\\b(?:and|then)\\s+remove\\s+(?:them|those|these)\\b", t) {
            cant = "I never delete files for good. I can move them to the Trash if you say exactly which ones, by kind, age, size or name. For example: delete screenshots older than 6 months."
            if Rx.has("(?i)\\bfolders?\\b.*\\bempty\\b|\\bempty\\b.*\\bfolders?\\b", t) { cant = "I can't delete empty folders yet." }
            guard Rx.has("(?i)^\\W*(?:(?:can|could|would) you |i want (?:you )?to |i need (?:you )?to |go (?:to|in|into) .+? and |just |now )*(?:\(Self.gone))\\b|\\b(?:and|then)\\s+(?:then\\s+)?(?:\(Self.gone))\\s+(?:all\\s+(?:of\\s+)?)?(?:them|those|these|it)\\b", t),
                  !Rx.has("(?i)\\bfolders\\b|\\b(?:don't|dont|do not|never)\\b", t) else { (types, exts, keepNames) = ([], [], false); return }
            deleting = true
            _ = take("\\b(?:and|then)\\s+(?:then\\s+)?(?:\(Self.gone))\\s+(?:all\\s+(?:of\\s+)?)?(?:them|those|these|it)\\b") ?? take("\\b(?:\(Self.gone))\\b")
            _ = take("^\\W*(?:go (?:to|in|into)|open)\\b(?=.*\\band\\b)")
            _ = take("^\\W*(?:find|look for|search for|get|take)\\b")
        }

        if action == .organize, place == nil, Rx.has("(?i)\\b(?:combine|merge|join)\\b.*\\bfolders\\b", t) {
            cant = "I can't merge folders yet. You can move one into the other: move the files from Notes to Documents."
            return
        }
        if action == .organize, let g = take("\\b(?:my |the |this )?(?:whole|entire|complete) (?:mac|computer|laptop|macbook|system|home folder|drive|disk)\\b") {
            cant = "I sort one folder at a time, not \(g[0].trimmingCharacters(in: .whitespaces)) at once. Downloads is a good one to start with."
        }

        // where it moves to: "move the PDFs from Desktop to Documents"
        let standard = "(?:my |the )?(\(Self.places))\\b(?:\\s+folder\\b)?(?!\\s+(?:folder )?(?:called|named))"
        func known(_ s: String) -> String { s.lowercased().hasPrefix("download") ? "Downloads" : s.capitalized }
        if action == .organize, Rx.has("(?i)\\b(?:put|move|send|file|transfer|bring|copy|take)\\b|\\bfrom\\s+(?:my |the )?(?:\(Self.places))\\s+(?:folder\\s+)?(?:in)?to\\s+(?:my |the )?(?:\(Self.places))\\b|\\b(?:want|need)\\b.*\\bfrom\\s+(?:my |the )?(?:\(Self.places))\\b.*\\bin(?:to|side)?\\s+(?:my |the )?(?:\(Self.places))\\b|^[^,]*\\S\\s+(?:in)?to\\s+(?:my |the )?(?:\(Self.places))(?:\\s+folder)?[\\s.!]*$", t) {
            let hasFrom = Rx.has("(?i)\\b(?:from|out of)\\s+(?:my |the )?(?:\(Self.places))\\b", t)
            if let path = Rx.groups("(?i)\\b(?:to|into)\\s+[\"“']?(~?/[^\"”',]+?)[\"”']?(?=\\s*(?:$|,)|\\s+from\\b)", in: t) {
                var p = path[1].trimmingCharacters(in: .whitespaces)
                // the sentence can go on after it: "to ~/Documents/Prints and sort them"
                while !Inventory.isDir(URL(fileURLWithPath: Self.full(p))), let cut = Rx.groups("(?i)^(.*\\S)\\s+(?:and|then|but|by|without|except|with|in|as)\\b.*$", in: p) { p = cut[1] }
                to = p
                t = t.replacingOccurrences(of: p, with: "\u{1}")
                _ = take("\\b(?:to|into)\\s+[\"“']?\u{1}[\"”']?")
            // "everything in my Old Stuff folder on the desktop into Downloads" says where they are first
            } else if let g = take("\\b(?:in|from|inside)\\s+(?:the |my )?(?!(?:the|my|\(Self.places))\\b)((?:(?!in\\b|into\\b|to\\b|from\\b)[^,.\\s]+\\s+){1,4}?)folder\\s+(?:in|on|inside)\\s+(?:my |the )?(?:\(Self.places))\\b(?:\\s+folder)?(?=\\s+(?:in)?to\\s+(?:my |the )?(?:\(Self.places))\\b)") {
                place = clean(g[1])
                if let g = take("\\b(?:in)?to\\s+" + standard) { to = known(g[1]) }
            } else if let g = take("\\b(?:to|into|in|inside)\\s+(?:the |my )?(?!(?:the|my|\(Self.places))\\b)((?:(?!in\\b|into\\b|to\\b|from\\b)[^,.\\s]+\\s+){1,4}?)folder\\s+(?:in|on|inside)\\s+" + standard) {
                into = clean(g[1])
                to = known(g[2])
            } else if let g = take("\\b(?:over\\s+)?(?:in)?to\\s+" + standard) { to = known(g[1]) }
            // "in downloads" says where the files are, "in documents" where they should go
            else if !together, !byTopic, let g = take("\\b(?:in|inside|under\(hasFrom ? "|on" : ""))\\s+" + (hasFrom ? standard : "(?:my |the )?(documents|pictures|movies)\\b(?:\\s+folder\\b)?(?!\\s+(?:folder )?(?:called|named))") + "(?=\\s*(?:$|[,.!]|\\bfrom\\b|\\binto\\b|\\b(?:in|inside|under)\\s+a\\s+(?:new )?folder\\b))") { to = known(g[1]) }
            if to != nil, let g = Rx.groups("(?i)^\\W*(?:put|move|send|transfer|bring|take)\\s+(?:the |my |this )?(?:whole |entire )?(?:folder (?:called |named )?[\"“]?([^,.\"”]+?)[\"”]?|[\"“]?([^,.\"”]+?)[\"”]?\\s+folder)(?:\\s+(?:from|in|on)\\s+(?:my |the )?(\(Self.places))(?:\\s+folder)?)?\\W*$", in: t),
               !Rx.has("(?i)^(?:\(Self.places))$|\\b(?:in|into|to|from|on|with|about)\\b", g[1] + g[2]) {
                whole = g[1] + g[2]
                place = g[3].isEmpty ? nil : known(g[3])
                return
            }
            if to != nil, Rx.has("(?i)^\\s*copy\\b", t) { cant = "I move files, I don't make copies." }
            if to != nil { _ = take("^\\s*(?:send|transfer|bring|copy|take)\\b") }
            if to != nil { _ = take("\\b(?:and|then)\\s+(?:organi[sz]e|sort)\\s+(?:it|them|those)(?:\\s+there)?\\b").map { _ in loose = false } }
        }

        if into == nil, !byTopic, take("\\b(?:in|into|to|inside)\\s+(?:a|1)\\s+(?:new |separate |single )?folder\\b(?=\\s*(?:$|[,.!]|\\b(?:and|from|on|in)\\b))(?!\\s+(?:in|on)\\s+\\w+\\s+folder)") != nil { together = true }
        // where it goes: "in a folder called Taxes", "into my Taxes folder"
        if action == .organize, place == nil, let g = take("(?<=organize |organise |sort |clean |up |tidy )(?:my |the )folder (?:called |named )[\"“]?(.+?)[\"”]?(?=\\s*(?:[,.!?]|\\b(?:in|on|from|inside|by|and|but)\\b|$))(?:\\s+(?:in|on|from|inside)\\s+(?:my |the )?(?:\(Self.places))\\b)?") { place = clean(g[1]) }
        if place == nil, to == nil, !Rx.has("(?i)\\b(?:put|move|(?<!\\b(?:every|each|the|all|any|this|one|a) )file|group|collect|gather|send|together)\\b", t), let g = take("(?:\\b(?:everything|stuff|(?:all )?(?:the )?files|what'?s|what is)\\s+)?\\b(?:in|inside|from)\\s+(?:the|my)\\s+folder (?:called|named)\\s+[\"“]?(.+?)[\"”]?(?=\\s*(?:[,.!?]|\\b(?:in|on|by|and|but|into)\\b|$))") { place = clean(g[1]) }
        // "into school and work" are topics, not one folder
        let beforeTopics = t
        if into == nil, let g = take("\\binto\\s+(?!(?:a|an|the|my|one|folder)\\b)([^\\s,]+(?:(?:,| and|, and) [^\\s,]+)+?)(?:\\s+(?:folders|categories|groups|piles))?\\s*[.!]?\\s*$") {
            if Rx.all("[\\w]+", in: g[1]).filter({ $0.lowercased() != "and" }).allSatisfy({ Self.category($0) != nil }) { byTopic = true } else { t = beforeTopics }
        }
        let end = "(?=\\s*(?:[,.!?]|\\bfrom\\b|\\b(?:except|excluding|besides|apart from|other than|but(?: not)?)\\b|\\b(?:in|on)\\s+(?:my |the )?(?:\(Self.places))\\b|$))"
        if into == nil, let g = take("\\b(?:(?:in|into|to|inside|under)\\s+)?(?:a |the |my )?(?:new )?folder (?:called|named)\\s+[\"“]?(.+?)[\"”]?" + end) { into = clean(g[1]) }
        let moving = action != .find && Rx.has("(?i)\\b(?:put|move|(?<!\\b(?:every|each|the|all|any|this|one|a) )file)\\b", text)
        if into == nil, let g = take("\\binto\\s+(?:a |the |my )?(?:new )?(?!(?:separate |different |their own )?(?:folders?|categor\\w*|groups?|types?|order|piles?)\\b)(.+?)(?:\\s+folder)?" + end) { into = clean(g[1]) }
        if into == nil, moving, let g = take("\\b(?:in|to|under)\\s+(?:a |the |my )?(?:new )?(?!(?:\(Self.places))\\b)([^,.]+?)\\s+folder\\b") { into = clean(g[1]) }
        // "in a School folder" is a new one. "In my School folder" is one that's there
        if into == nil, action == .organize, let g = take("\\b(?:in|to|under)\\s+an?\\s+(?:new )?(?!(?:\(Self.places)|new|separate|single|different|big|folder)\\b)([^,.]+?)\\s+folder\\b") { into = clean(g[1]) }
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
        if place != nil {} else if let g = take("(?<=organize |organise |sort |clean |up |tidy )(?:my |the )?(?!(?:\(Self.places))\\b)((?:(?!(?:in|on|from|inside|into|to|folder)\\b)[^,.\\s]+\\s+){1,3}?)folder\\s+(?:in|on|inside)\\s+(?:my |the )?(?:\(Self.places))\\b(?:\\s+folder)?") {
            place = clean(g[1])
        } else if let g = take("\\b(?:in|on|from|inside)\\s+(?:my |the )?(?!(?:\(Self.places))\\b)([^,.]+?)\\s+folder\\s+(?:in|on|inside)\\s+(?:my |the )?(?:\(Self.places))\\b(?:\\s+folder)?") {
            place = clean(g[1])
        } else if let g = take("\\b(?:in|on|from|inside|of|off(?: of)?)?\\s*(?:my |the )?(?:whole |entire )?\\b(\(Self.places))\\s+folder\\b")
            ?? take("\\b(?:in|on|from|inside|off(?: of)?)\\s+(?:my |the )?(?:whole |entire )?(\(Self.places))\\b")
            ?? take("\\b(?:my |the )(?:whole |entire )?(desktop|downloads)\\b") ?? take("\\b(desktop|downloads)\\b") {
            let p = g[1].lowercased()
            place = p.hasPrefix("download") ? "Downloads" : p.prefix(1).uppercased() + p.dropFirst()
        } else if let g = take("\\b(?:in|on|from|inside)\\s+(?:my |the )?([^,.]+?)\\s+folder\\b") { place = clean(g[1]) }
        else if let g = take("(?<=organize |organise |sort |clean |up |tidy )(?:my |the )(?!\\w+ (?:in|on|from) )([^,.]+?)\\s+folder\\b") { place = clean(g[1]) }

        if let p = place, Rx.fullMatch("(?i)(?:this|that|the same|same|the current|current|this one)", p) { place = nil }
        if place == nil { place = front }
        if let p = place, let g = take("(?:\\b(?:and|or)|,)\\s+(?:(?:and|then|also)\\s+)*(?:(?:in|on|from|inside)\\s+)?(?:my |the )?(desktop|downloads)\\b") {
            // one folder at a time
            next = "the same for \(g[1].lowercased().hasPrefix("download") ? "Downloads" : "Desktop")"
        }
        let asTyped = t
        if let g = take("(?:(?:[,;]|\\b(?:but|and|except)\\b)\\s*)+(?:(?:keep|leave|skip|ignore|not|except|without|(?:don't|dont|do not) (?:move|touch|include))\\s+)?(?:for\\s+)?(?:(?:the|any|all)\\s+)*(?:ones?|files?|those|anything|everything|stuff|things)\\s+((?:from|in|since|before|older|newer|made|saved)\\b.+?)(?:\\s+(?:where (?:it is|they are)|alone|out|there|as (?:it is|they are)))?\\s*$"),
           Rx.has("(?i)\\b(?:keep|leave|skip|ignore|not|except|without|don't|dont)\\b", g[0]) {
            let not = Request("organize files " + g[1], now: now)
            if let d = not.dates, not.about.isEmpty { notDates = d; notDatesText = not.datesText } else { t = asTyped }
        } else { t = asTyped }
        readDates(take, now: now)
        if bySize {} else if dates == nil, take("\\b(?:the |my )*last\\s+(?=(?:pdf|photo|picture|video|screen ?shot|file|document|image|movie|song|download)\\b)") != nil { count = 1 }
        else if dates == nil, let g = take("\\b(?:(?:the|my|only|just|all)\\s+)*(?:(?:(\\d+|\\w+)\\s+)?(newest|latest|most recent|oldest)|(last|(?:first|top)(?=\\s+\\w+\\s+(?:files?|things|items|\(Self.typeWords.map(\.0).joined(separator: "|")))\\b))\\s+(\\d+|two|three|four|five|six|seven|eight|nine|ten))\\b(?!\\s+(?:version|cleanup))") {
            let n = g[1] + g[4]
            // "the newest PDFs" without a number
            count = Int(n) ?? Self.numbers[n.lowercased()] ?? (Rx.has("(?i)^\\s*(?:\\w+\\s+)?\\w+s\\b", String(t.dropFirst(asTyped.commonPrefix(with: t).count))) ? 10 : 1)
            if count == 0 { count = nil }
            if Int(n) == nil, Self.numbers[n.lowercased()] == nil, !g[1].isEmpty { t = " " + g[1] + t }
            oldest = g[2].lowercased() == "oldest"
        }
        if dates == nil, action == .organize, !deleting || !Rx.has("(?i)\\bold installers?\\b", text), let g = take("\\b(?:old|ancient|outdated)\\s+(?=(?:files?|stuff|things|\(Self.typeWords.map(\.0).joined(separator: "|")))\\b)"), !g.isEmpty {
            dates = Date.distantPast...(Calendar.current.date(byAdding: .month, value: -6, to: now) ?? now); datesText = "older than 6 months"
        }

        // "the file I just downloaded" is the newest one in Downloads
        if action == .find, place == nil, let g = take("\\b(?:that |which )?i(?:'ve| have)?\\s+(?:(just)\\s+|recently\\s+)?downloaded\\b") {
            place = "Downloads"
            if !g[1].isEmpty, dates == nil { count = 1 }
        }
        // "files I downloaded" are in Downloads
        if action == .organize, place == nil, !Rx.has("(?i)\\b(?:here|this folder)\\b", t), take("\\b(?:that |which )?i(?:'ve| have)?\\s+(?:just\\s+|recently\\s+)?downloaded\\b(?:\\s+recently)?") != nil { place = "Downloads" }

        // "everything except screenshots"
        if let g = take("\\b(?:except|but not|not|other than|besides|apart from|without|don't touch|leave)\\b(?: for)?(.+)$") {
            var rest = g[1]
            while let e = Rx.groups("(?i)" + Self.extPattern, in: rest), let at = rest.range(of: e[0]) { notExts.formUnion(Self.ext(e)); rest.replaceSubrange(at, with: " ") }
            for (words, _, group) in Self.programs where Rx.has("(?i)\\b(?:\(words))\\b", rest) { notExts.formUnion(group); rest = Rx.replace("(?i)\\b(?:\(words))\\b", in: rest, with: " ") }
            for (words, _, group, _) in Self.programFiles where Rx.has("(?i)\\b(?:\(words)) (?:files?|projects?|stuff|ones?)\\b", rest) { notExts.formUnion(group) }
            for (words, type) in Self.typeWords where Rx.has("(?i)\\b(?:\(words))\\b", rest) { notTypes.insert(type) }
            if notTypes.isEmpty && notExts.isEmpty {                    // it was about something else, so the AI decides
                let sure = Rx.has("(?i)^(?:except|but not|other than|besides|apart from)", g[0]) || Rx.has("(?i)^\\s*(?:for\\s+)?(?:the\\s+|any\\s+)*(?:ones?|files?|those|anything|everything|stuff|things)\\b", g[1])
                let what = Self.meaning(Rx.replace("(?i)^\\s*(?:for\\s+)?(?:(?:the|any|my|all)\\s+)*(?:ones?|those)\\b", in: g[1], with: " "))
                if sure && !what.isEmpty { notAbout = what } else { t += g[0] }
            }
        }
        let whole = t
        for (words, name, _, _) in Self.programFiles {
            while take("\\b(?:\(words))(?:[ -](?:files?|projects?|stuff|things?|ones?|prints?|models?))\\b|(?<=\\b(?:from|with|in|made in|made with) )(?:\(words))\\b") != nil { apps.insert(name) }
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

        about = Self.meaning(t)
        if deleting {
            (into, to, byDate, byTopic, together, stay, naming, keepNames, next) = (nil, nil, nil, false, false, false, nil, false, next)
            let exact = kinds != nil || dates != nil || bigger != nil || smaller != nil || !inName.isEmpty || !nameStart.isEmpty || count != nil
            guard about.isEmpty, notAbout.isEmpty, exact, fileNames.isEmpty else {
                // nothing is guessed when it's about the Trash
                if !about.isEmpty, fileNames.isEmpty { cant = "I can't tell for sure which files are about “\(about)”, so I won't put them in the Trash. " + cant! }
                (types, exts, apps, notTypes, notExts, dates, notDates, about, notAbout, inName, notInName, nameStart, bigger, smaller, count, looseOnly, place, fileNames, either, flat) =
                    ([], [], [], [], [], nil, nil, "", "", "", "", "", nil, nil, nil, false, nil, [], false, false)
                return
            }
            (cant, action, clutter, toTrash) = (nil, .storage, [.asked], true)
            return
        }
        if action == .storage {
            unread = Self.meaning(Rx.replace("(?i)\\b(?:huge|large|big|biggest|largest|files?|free|up|disk|space|old|installers?|storage|taking|takes?|using|uses|eating|copy|cop(?:y|ies)|each|open|first|both|originals?|one|single|exact|extras?|same|so|mac|there|here|look|list|only|specific|\(Self.gone))\\b", in: about, with: " "))
            // "find duplicates in Robotics": it's never fine to look somewhere else and say nothing
            if place == nil, let g = Rx.groups("(?i)\\b(?:in|inside|from)\\s+(?:my |the )?(?!(?:here|there|it|this|that|these|them|all|general|total|case|order|one|a|an|every|each|my|the)\\b)([\\p{L}\\p{N}&'-]+(?: [\\p{L}\\p{N}&'-]+){0,3})\\W*$", in: t.replacingOccurrences(of: "  ", with: " ")) { place = clean(g[1]); unread = "" }
            (into, to, byDate, byTopic, together, stay, naming, keepNames, about, notAbout, fileNames, either) = (nil, nil, nil, false, false, false, nil, false, "", "", [], false)
            if clutter != [.duplicates] && clutter != [.large] { (types, exts, apps, dates, count) = ([], [], [], nil, nil) }
            if clutter == [.duplicates] { count = nil }
            return
        }
        if !about.isEmpty, action == .organize, kinds != nil { either = Self.areTwo(whole) }
        if !fileNames.isEmpty { (types, exts, about, notAbout, count) = ([], [], "", "", nil) }
        if action == .find {
            if !fileNames.isEmpty { about = fileNames.joined(separator: " ") }
            (fileNames, notAbout) = ([], "")
            (to, into, together, stay, keepNames, byDate, byTopic, cant) = (nil, nil, false, false, false, nil, false, nil)
            // "where should I start" has nothing to look for
            if isEmpty || place != nil && !Rx.has("(?i)^\\W*how many\\b", text) && kinds == nil && dates == nil && about.isEmpty && inName.isEmpty && nameStart.isEmpty && bigger == nil && smaller == nil && count == nil { action = .organize }
            return
        }
        if together && into == nil { into = groupName ?? "All Files" }
        if stay { byDate = nil }
        if naming != nil { stay = into == nil && to == nil && byDate == nil && !byTopic }
        if let i = into { together = true; stay = false; into = Taxonomy.type(i)?.name ?? i }
        if onlyThat && together { keepNames = true }
    }

    /// "the PDFs and the tax stuff" are two groups of files. "The PDFs about taxes and school" and "beach and mountain photos" are one.
    private static func areTwo(_ s: String) -> Bool {
        let parts = Rx.replace("(?i),|\\b(?:and|plus|as well as|also)\\b", in: s, with: "\n").split(separator: "\n").map(String.init)
        guard parts.count > 1 else { return false }
        var kind = false, topic = false
        for p in parts {
            guard !Rx.has("(?i)^\\W*(?:(?:the )?ones? )?(?:about|of|from|with|for|in|on|that|which)\\b", p) else { return false }
            var left = p
            for w in programFiles.map(\.0) + programs.map(\.0) + typeWords.map(\.0) { left = Rx.replace("(?i)\\b(?:\(w))\\b", in: left, with: " ") }
            left = Rx.replace("(?i)" + extPattern, in: left, with: " ")
            let hasKind = left != p, hasTopic = !meaning(left).isEmpty
            if hasKind && hasTopic { return false }
            if hasKind { kind = true } else if hasTopic { topic = true }
        }
        return kind && topic
    }

    /// The words that say what files are about. Drops the filler at both ends, but keeps what's between: "that lab with the robot".
    private static func meaning(_ s: String) -> String {
        let s = Rx.replace("(?i)(?<=\\w)\\s+(?:files?|stuff|things)(?=\\s+(?:and|or)\\s)", in: s, with: "")
        let words = s.components(separatedBy: CharacterSet(charactersIn: " ,.!?;:\"“”()")).filter { !$0.isEmpty }
        let real = words.indices.filter { !filler.contains(words[$0].lowercased()) }
        guard !real.isEmpty else { return "" }
        // "the ones about work" are about work
        return Rx.replace("(?i)^(?:ones?|files?|stuff|things?|anything|everything)\\s+(?:all )?about\\s+(?=\\S)", in: words[real.first!...real.last!].joined(separator: " "), with: "")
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

        // "from December 5", "after june 1 2025", "between dec 1 and dec 10", "before March"
        let names = "(" + Self.months.map { $0 == "may" ? $0 : $0 == "september" ? "september|sept|sep" : $0 + "|" + $0.prefix(3) }.joined(separator: "|") + ")\\.?"
        let day = "(?:the\\s+)?(?:\(names)\\s+(\\d{1,2})(?:st|nd|rd|th)?\\b(?!\\s*(?:gb|mb|kb|files?))|(\\d{1,2})(?:st|nd|rd|th)?\\s+(?:of\\s+)?\(names)\\b)(?:,?\\s+(20\\d{2})\\b)?"
        /// `g` is month, day, day, month, year. Without a year it's the last one that has been.
        func date(_ g: [String], year: Int? = nil) -> Date? {
            let name = (g[0].isEmpty ? g[3] : g[0]).lowercased(), d = Int(g[1].isEmpty ? g[2] : g[1]) ?? 0
            guard let m = Self.months.firstIndex(where: { $0.hasPrefix(name.prefix(3)) }) else { return nil }
            let y = Int(g[4]) ?? year ?? cal.component(.year, from: now)
            guard let on = cal.date(from: DateComponents(year: y, month: m + 1, day: d)), cal.component(.day, from: on) == d else { return nil }
            return on > now && g[4].isEmpty && year == nil ? cal.date(from: DateComponents(year: y - 1, month: m + 1, day: d)) : on
        }
        func shown(_ d: Date) -> String { let c = cal.dateComponents([.year, .month, .day], from: d); return "\(Self.months[c.month! - 1].capitalized) \(c.day!), \(c.year!)" }
        func after(_ d: Date) -> Date { cal.date(byAdding: .day, value: 1, to: d) ?? d }
        if Rx.has("(?i)\\b(?:from|between)\\s+\(day)\\s*(?:and|to|through|until|till|-)\\s*\(day)", " " + text),
           let g = take("\\b(?:(?:made|taken|saved|created|downloaded|added)\\s+)?(?:from|between)\\s+\(day)\\s*(?:and|to|through|until|till|-)\\s*\(day)"),
           let b = date(Array(g[6...10])), var a = date(Array(g[1...5]), year: cal.component(.year, from: b)) {
            if a > b { a = cal.date(byAdding: .year, value: -1, to: a) ?? a }
            guard a <= b else { return }
            dates = a...min(after(b), max(now, a)); datesText = "from \(shown(a)) to \(shown(b))"
            return
        }
        if let g = take("\\b(?:(?:made|taken|saved|created|downloaded|added)\\s+)?(on|from|since|after|before|until|older than|newer than)\\s+\(day)"), let d = date(Array(g[2...6])), d <= now {
            switch g[1].lowercased() {
            case "before", "until", "older than": dates = Date.distantPast...d; datesText = "before \(shown(d))"
            case "since": dates = d...now; datesText = "since \(shown(d))"
            case "after", "newer than": dates = min(after(d), now)...now; datesText = "after \(shown(d))"
            default: dates = d...min(after(d).addingTimeInterval(-1), max(now, d)); datesText = "from \(shown(d))"
            }
            return
        }
        if let g = take("\\b(before|after)\\s+(\(Self.months.joined(separator: "|")))(?:\\s+(20\\d{2}))?\\b") {
            let m = Self.months.firstIndex(of: g[2].lowercased())! + 1
            var year = Int(g[3]) ?? cal.component(.year, from: now)
            if g[3].isEmpty && m > cal.component(.month, from: now) { year -= 1 }
            guard let first = cal.date(from: DateComponents(year: year, month: m, day: 1)), let next = cal.date(byAdding: .month, value: 1, to: first), first <= now else { return }
            let before = g[1].lowercased() == "before"
            dates = before ? Date.distantPast...first : min(next, now)...now; datesText = "\(before ? "before" : "after") \(g[2].capitalized) \(year)"
            return
        }
        if let g = take("\\b(?:between|from)\\s+((?:19|20)\\d{2})\\s*(?:and|to|through|until|-)\\s*((?:19|20)\\d{2})\\b"), let a = Int(g[1]), let b = Int(g[2]), a <= b,
           let first = cal.date(from: DateComponents(year: a)), let end = cal.date(from: DateComponents(year: b + 1)), first <= now {
            dates = first...min(end, now); datesText = "from \(a) to \(b)"
            return
        }
        if let g = take("\\b(?:newer|less|younger) than\\s+(?:a )?\(n)\\s+(days?|weeks?|months?|years?)(?:\\s+(?:ago|old))?\\b") {
            dates = back(number(g[1]), g[2].lowercased())...now; datesText = "from the last \(number(g[1])) \(g[2].lowercased())"
            return
        }
        if let g = take("\\b(?:older than|over(?=\\s+(?:a |\\w+ )(?:days?|weeks?|months?|years?)\\s+old)|more than(?=\\s+(?:a |\\w+ )(?:days?|weeks?|months?|years?)\\s+old)|before the last|from (?:over|more than))\\s+(?:a )?\(n)\\s+(days?|weeks?|months?|years?)(?:\\s+(?:ago|old))?\\b") {
            dates = Date.distantPast...back(number(g[1]), g[2].lowercased()); datesText = "older than \(number(g[1])) \(g[2].lowercased())"
        } else if let g = take(start + "(?:last|past)\\s+\(n)\\s+(days?|weeks?|months?|years?)\\b") {
            dates = back(number(g[1]), g[2].lowercased())...now; datesText = "from the last \(number(g[1])) \(g[2].lowercased())"
        } else if take("\\b(?:from )?today(?:'s)?\\b") != nil {
            dates = today...now; datesText = "from today"
        } else if take("\\bsince yesterday\\b") != nil {
            dates = back(1, "day")...now; datesText = "from yesterday and today"
        } else if take("\\b(?:from )?yesterday(?:'s)?\\b") != nil {
            dates = back(1, "day")...today.addingTimeInterval(-1); datesText = "from yesterday"
        } else if let g = take(start + "(?:last|past)\\s+(week|month|year)(?:'s)?\\b") {
            dates = back(1, g[1].lowercased())...now
            datesText = "from the last " + (["week": "7 days", "month": "month", "year": "year"][g[1].lowercased()] ?? "")
        } else if let g = take(start + "this\\s+(week|month|year)(?:'s)?\\b") {
            let u: Calendar.Component = g[1].lowercased() == "week" ? .weekOfYear : g[1].lowercased() == "month" ? .month : .year
            dates = (cal.dateInterval(of: u, for: now)?.start ?? today)...now; datesText = "from this \(g[1].lowercased())"
        } else if take("\\b(?:from |in |during )?this\\s+(?:semester|term|quarter)(?:'s)?\\b") != nil {
            // schools start in January and August
            let m = cal.component(.month, from: now) >= 8 ? 8 : cal.component(.month, from: now) >= 6 ? 6 : 1
            dates = (cal.date(from: DateComponents(year: cal.component(.year, from: now), month: m, day: 1)) ?? today)...now; datesText = "since \(Self.months[m - 1].capitalized)"
        } else if let g = take("\\b(?:from|in|between)\\s+(\(Self.months.joined(separator: "|")))(?:\\s+(20\\d{2}))?\\s+(?:and|to|through|until|till|-)\\s+(\(Self.months.joined(separator: "|")))(?:\\s+(20\\d{2}))?\\b") {
            let a = Self.months.firstIndex(of: g[1].lowercased())! + 1, b = Self.months.firstIndex(of: g[3].lowercased())! + 1
            var end = Int(g[4]) ?? Int(g[2]) ?? cal.component(.year, from: now)
            if g[4].isEmpty && g[2].isEmpty && b > cal.component(.month, from: now) { end -= 1 }
            let begin = Int(g[2]) ?? (a > b ? end - 1 : end)
            guard let first = cal.date(from: DateComponents(year: begin, month: a, day: 1)), let last = cal.date(from: DateComponents(year: end, month: b, day: 1)),
                  let next = cal.date(byAdding: .month, value: 1, to: last), first < min(next, now) else { return }
            dates = first...min(next, now); datesText = "from \(g[1].capitalized)\(begin == end ? "" : " \(begin)") to \(g[3].capitalized) \(end)"
        } else if let g = take("\\b(from|in|since)\\s+(\(Self.months.joined(separator: "|")))(?:\\s+(20\\d{2}))?\\b") {
            let m = Self.months.firstIndex(of: g[2].lowercased())! + 1
            var year = Int(g[3]) ?? cal.component(.year, from: now)
            if g[3].isEmpty && m > cal.component(.month, from: now) { year -= 1 }
            guard let first = cal.date(from: DateComponents(year: year, month: m, day: 1)), first <= now,
                  let next = cal.date(byAdding: .month, value: 1, to: first) else { return }
            let since = g[1].lowercased() == "since"
            dates = first...(since ? now : min(next, now)); datesText = "\(since ? "since" : "from") \(g[2].capitalized) \(year)"
        } else if action != .find || Rx.has("(?i)\\b(?:photos?|pics?|pictures?|images?|videos?|movies?|screen ?shots?)\\b", text), let g = take("\\b(?:(?:made|taken|saved|created|downloaded)\\s+)?(from|in|since|before|after|older than|newer than)\\s+(?:the year\\s+)?((?:19|20)\\d{2})\\b") {
            guard let year = Int(g[2]), let first = cal.date(from: DateComponents(year: year)), first <= now, let next = cal.date(byAdding: .year, value: 1, to: first) else { return }
            let word = ["older than": "before", "newer than": "after"][g[1].lowercased()] ?? g[1].lowercased()
            if word == "after" { dates = min(next, now)...now; datesText = "after \(year)"; return }
            dates = word == "before" ? Date.distantPast...first : first...(word == "since" ? now : min(next, now))
            datesText = "\(["since", "before"].contains(word) ? word : "from") \(year)"
        }
    }

    /// "bigger than 100 MB", "big videos". "Big files" alone is for the Storage page.
    private mutating func readSize(_ take: (String) -> [String]?) {
        func bytes(_ n: String, _ unit: String) -> Int64 {
            let by: Double = unit.lowercased().hasPrefix("g") ? 1e9 : unit.lowercased().hasPrefix("m") ? 1e6 : 1e3
            return Int64(min(max(Double(n) ?? 1, 0), 1e6) * by)
        }
        let size = "(\\d+(?:\\.\\d+)?)\\s*(gb|gigs?|gigabytes?|mb|megs?|megabytes?|kb|kilobytes?)\\b"
        if let g = take("\\b(?:bigger|larger|more|greater|heavier|over|above|at least)\\s+(?:than\\s+)?\(size)") { bigger = bytes(g[1], g[2]) }
        if let g = take("\\b(?:smaller|less|under|below|at most)\\s+(?:than\\s+)?\(size)") { smaller = bytes(g[1], g[2]) }
        if bigger == nil, smaller == nil, let g = take("\\b(?:between|from)\\s+(\\d+(?:\\.\\d+)?)\\s*(gb|mb|kb)?\\s*(?:and|to|-)\\s*\(size)") { bigger = bytes(g[1], g[2].isEmpty ? g[4] : g[2]); smaller = bytes(g[3], g[4]) }
        if bigger == nil, let g = take("\\b(?:huge|large|big|giant)\\s+(?=(photos?|pics?|pictures?|images?|pdfs?|screen ?shots?|documents?|videos?|movies?|zips?|songs?)\\b)") {
            bigger = Rx.has("(?i)^(?:video|movie|zip)", g[1]) ? 200_000_000 : 10_000_000
        }
    }

    /// "where's my passport?" -> "my passport". nil if they don't look for a file.
    static func lookingFor(_ s: String) -> String? {
        let t = Rx.replace("(?i)^\\W*(?:(?:hey|hi|ok|okay|so|um+|uh+|please|now|can you|could you|would you|will you|help me|i (?:need|want|have|'d like)(?: you)? to|i (?:can'?t|cannot|couldn'?t|can not))\\b[ ,]*)+(?=\\S)", in: s, with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ?!.,\n"))
        if let g = Rx.groups("(?i)^where\\s+(?:did|has|have)\\s+(.+?)\\s+(?:go|gone|went|disappear(?:ed)?|end(?:ed)? up)$", in: t), !Rx.has("(?i)^(?:it|they|them|that|those|everything|all)\\b", g[1]) { return g[1] }
        if let g = Rx.groups("(?i)^what\\s+(?:did|have)\\s+i\\s+(?:just\\s+)?(download|save|make|get|create|add)(?:ed|d)?\\b(.*)$", in: t), !g[2].trimmingCharacters(in: .whitespaces).isEmpty {
            return "files" + (g[1].lowercased() == "download" ? " in downloads" : "") + g[2]
        }
        if let g = Rx.groups("(?i)^what(?:'?s| is) new\\b(.*)$", in: t) { return "files" + (g[1].isEmpty ? " from this week" : g[1]) }
        // "find my resumes and put them together" is something to organize, and "where do my photos go" is about the app
        guard !Rx.has("(?i)\\b(?:and|then|to|so (?:that )?(?:i|you) can)\\s+(?:then\\s+|please\\s+)?(?:\(verbs))\\b", t),
              !Rx.has("(?i)^(?:where|which|what)(?:\\s+\\w+)?\\s+(?:should|would|will|does)\\b|^(?:where|which|what)\\s+do\\s+(?!i\\b)|^(?:where|which|what)\\b.*(?:\\b(?:will|should|would|do|does|are|is)\\b.*\\b(?:go|goes|going|end up)$|\\byou (?:put|move|sort)\\b)|\\b(?:plan|history|settings|category|categories|version)$", t) else { return nil }
        let the = "(?:(?:all|any|every|some)\\s+)?(?:of\\s+)?"
        let patterns = [
            "^where(?:'s|s| is| are| was| were| have| has)\\s+(.+?)(?:\\s+(?:gone|at|saved|stored|located|now))?$",
            "^where\\s+(?:did|have|had|could|can)\\s+(?:i|we|you)\\s+(?:put|save|saved|store|stored|leave|left|find|download|downloaded)\\s+(.+)$",
            "^(?:find|locate|look(?:ing)? for|look up|search(?: for)?|show(?: me)?|pull up|bring up|get me|give me|open)\\s+(?:up\\s+|me\\s+)?\(the)(.+)$",
            "^(?:do|did) i (?:still )?(?:have|save|download)\\s+(?:a |an )?\(the)(.+)$",
            "^(?:is|are) there\\s+(?:a |an )?\(the)(.+)$",
            "^(?:which|what)\\s+(.+?)\\s+(?:do i have\\b|did i (?:save|download|make|get)\\b|are\\b|is\\b|have\\b|has\\b|mentions?\\b|talks?\\b|says?\\b)(.*)$",
        ]
        if let g = Rx.groups("(?i)^how many\\s+(.+?)(?:\\s+(?:do|did|have|are|is|were)\\s+(?:(?:i|we|there)\\b\\s*)?(?:(?:have|got|save|saved|download|downloaded|take|make)\\b)?(?:\\s*\\bthere\\b)?(.*))?$", in: t), !Rx.has("(?i)\\b(?:you|minutes?|hours?|seconds?|days?|weeks?|times|left|gb|gigabytes)\\b", t) { return g[1] + " " + g[2] }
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

    static let doubles = "dup(?:li|il|l)?(?:cates?|cats?|catess?)|dupes?|double files|doubles"
    static let gone = "delete|deleting|erase|trash|remove|get rid of|throw (?:away|out)|clean out|clear out"

    var isQuestion: Bool { action == .organize && Rx.has("(?i)^\\W*(?:what|which|why|how|who|when|where|did|does|are|is)\\b", text) }

    /// "do the same for Downloads" -> "Downloads". nil if it says something else.
    static func same(_ s: String) -> String? {
        Rx.groups("(?i)^\\W*(?:(?:now|and|then|okay|ok|please|can you)\\b[ ,]*)*(?:do\\s+)?(?:it |that |(?:the |exactly the )?same(?: thing)?)\\s*(?:again\\s+)?(?:but\\s+)?(?:for|in|on|with|to|but)\\s+(.+?)[\\s.!?]*$", in: s)?[1]
    }

    /// Nothing to go on, like "hello" or "what can you do".
    var saysNothing: Bool { isQuestion || action == .organize && cant == nil && isEmpty && !Rx.has("(?i)\\b(?:\(Self.verbs)|everything|all)\\b", text) }

    /// Files that were just saved count too, unless something is still writing to them.
    static let quiet: TimeInterval = 10

    /// The items that fit, before the AI has a look.
    func pick(from units: [OrgUnit], in folder: URL) -> [OrgUnit] {
        let here = Self.spellings(folder)
        var all = units.filter { fits($0) && (!looseOnly || !$0.isFolder && here.contains($0.url.deletingLastPathComponent().path)) }
        if let notTop, all.count > notTop.n {
            let out = Set(Self.ranked(all, notTop).prefix(notTop.n).map(\.id))
            all.removeAll { out.contains($0.id) }
        }
        if !fileNames.isEmpty {
            let exact = all.filter { [$0.url.lastPathComponent, $0.url.deletingPathExtension().lastPathComponent].contains { n in fileNames.contains { $0.caseInsensitiveCompare(n) == .orderedSame } } }
            return exact.isEmpty || fileNames.count > 1 ? all : exact
        }
        guard let count, all.count > count, !needsPick else { return all }
        return Array(Self.ranked(all, Top(n: count, bySize: bySize, oldest: oldest)).prefix(count))
    }

    /// The biggest, newest and so on first.
    private static func ranked(_ all: [OrgUnit], _ by: Top) -> [OrgUnit] {
        if by.bySize {
            func size(_ u: OrgUnit) -> Int { u.isFolder ? 0 : (try? URL(fileURLWithPath: u.url.path).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
            return zip(all, all.map(size)).filter { !$0.0.isFolder }.sorted { by.oldest ? $0.1 < $1.1 : $0.1 > $1.1 }.map(\.0)
        }
        return zip(all, all.parallel { Rules.fileDate($0.url) }).sorted { by.oldest ? $0.1 < $1.1 : $0.1 > $1.1 }.map(\.0)
    }

    /// One folder can have two paths: /var is a link to /private/var.
    static func spellings(_ folder: URL) -> Set<String> {
        let real = folder.resolvingSymlinksInPath().path
        return [folder.path, real, "/private" + real]
    }

    /// True if the type and date fit. The AI isn't needed for this.
    func fits(_ u: OrgUnit) -> Bool {
        let ext = u.isFolder ? "" : u.url.pathExtension.lowercased()
        if notExts.contains(ext) { return false }
        let name = u.url.lastPathComponent
        func has(_ words: String) -> Bool { words.components(separatedBy: " or ").contains { name.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil } }
        if !inName.isEmpty && !has(inName) || !notInName.isEmpty && has(notInName) { return false }
        if !fileNames.isEmpty && !fileNames.contains(where: { Planner.normalize(name).contains(Planner.normalize($0)) }) { return false }
        if !nameStart.isEmpty && name.range(of: nameStart, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) == nil { return false }
        if !(either && !about.isEmpty), !(exts.isEmpty && types.isEmpty && apps.isEmpty), !isKind(u) { return false }
        if !notTypes.isEmpty && notTypes.contains(Taxonomy.typeName(for: u)) { return false }
        if bigger != nil || smaller != nil {
            guard !u.isFolder, let size = try? URL(fileURLWithPath: u.url.path).resourceValues(forKeys: [.fileSizeKey]).fileSize else { return false }
            if Int64(size) < bigger ?? 0 || Int64(size) >= smaller ?? .max { return false }
        }
        guard dates != nil || notDates != nil else { return true }
        let v = try? u.url.resourceValues(forKeys: [.creationDateKey, .addedToDirectoryDateKey])
        // "from last week" is when it was made or when it landed in the folder; "older than" needs both to be old
        let days = [v?.creationDate, v?.addedToDirectoryDate].compactMap { $0 }
        if let notDates, notDates.lowerBound == .distantPast ? days.allSatisfy(notDates.contains) : days.contains(where: notDates.contains) { return false }
        guard let dates else { return true }
        return dates.lowerBound == .distantPast ? days.allSatisfy(dates.contains) : days.contains(where: dates.contains)
    }

    /// "rename everything in Misc": if there is a folder called Misc, that is where the files are. "Put them in Misc" says where they go.
    static func withFolder(_ text: String, near current: URL) -> String {
        let named = "(?i)\\b(?:in|inside|from)\\s+(?:my |the )?(?!(?:\(places)|a|an|one|it|them|there|here|this|that|folder)\\b)([\\p{L}\\p{N}&'-]+(?: [\\p{L}\\p{N}&'-]+){0,4}?)(?=\\s*(?:$|[,.!?]|\\b(?:to|into|in|on|by|and|then|but|with|without|except|that|which|from|so|older|newer|bigger|smaller)\\b))"
        let ns = text as NSString
        guard Request(text).place == nil, let m = Rx.re(named).firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return text }
        let before = ns.substring(to: m.range.location), after = ns.substring(from: m.range.location + m.range.length), at = m.range(at: 1), name = ns.substring(with: at)
        if Rx.has("(?i)\\b(?:put|move|send|dump|group|collect|gather|throw|store|combine)\\b", before), !Rx.has("(?i)^\\W*(?:(?:in)?to\\b|in an?\\b)", after) { return text }
        // also next to the folder they were in last
        let near = around(current)
        let there = near.contains { d in
            ((try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
                .contains { Planner.normalize($0.lastPathComponent) == Planner.normalize(name) && Inventory.isDir($0) && !Inventory.isBundle($0) }
        }
        return there ? ns.substring(to: m.range.location) + "in my \(name) folder" + after : text
    }

    /// The folder they're in, the one around it, and the usual places.
    private static func around(_ current: URL) -> [URL] {
        let up = current.deletingLastPathComponent()
        return [current] + (up.path == Rules.home.path || up.pathComponents.count < 3 ? [] : [up]) + Place.standard.map(\.url)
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
            if r.loose! && !r.rename { r.keepNames = true }
        }
        return r
    }

    /// Everything the request is about in this folder, and what had to be skipped.
    func scan(_ folder: URL, openFolders: Bool, redo: Bool = true) -> Inventory.Result {
        if let whole { return Inventory.Result(units: [OrgUnit(url: URL(fileURLWithPath: whole), kind: .plainFolder)]) }
        var r = Inventory.scan(folder, openFolders: openFolders, redo: redo, quiet: Self.quiet)
        r.units = pick(from: r.units, in: folder)
        // what is already there doesn't move
        if let to, to.hasPrefix("/") {
            let there = folder.path.hasPrefix(to + "/") ? to + "/" + (into ?? "") + "/" : to + "/"
            r.units.removeAll { $0.url.path.hasPrefix(there) && !(into == nil && folder.path.hasPrefix(to + "/")) }
        }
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
        var level = around(current)
        if let hit = level.dropFirst().first(where: { $0.path == current.deletingLastPathComponent().path }).map({ $0.appendingPathComponent(place) }), Inventory.isDir(hit) { return hit }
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

    private static func numbered(_ typed: String) -> (String, String)? {
        let names = "(?i)\\b(?:rename|name|call|number)\\s+(?:(?!\\b(?:put|move|rename|name|call)\\b)[^,;])*?\\s(?:to|as|like|with|into)\\s+[\"“]?([^,;\"”]*?[^,;\"”\\d\\s-])[ -]*0*1[\"”]?\\s*(?:,|\\band\\b)[\\s,]*(?:and\\s+)?[\"“]?\\1[ -]*0*2\\b[\"”]?(?:[\\s,]*(?:(?:and\\s+)?[\"“]?\\1[ -]*0*\\d+\\b[\"”]?|and so (?:on|forth)|etc\\b\\.?|\\.\\.+|…))*"
        let ns = typed as NSString
        guard let m = Rx.re(names).firstMatch(in: typed, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let edge = CharacterSet(charactersIn: " ,;.\n")
        let before = Rx.replace("(?i)(?:[\\s,]*\\b(?:and|then|also|oh)\\b)+\\s*$", in: ns.substring(to: m.range.location), with: "").trimmingCharacters(in: edge)
        let after = Rx.replace("(?i)^(?:\\s*\\b(?:and|then|also|oh)\\b[\\s,]*)+", in: ns.substring(from: m.range.location + m.range.length).trimmingCharacters(in: edge), with: "")
        guard Request.hasVerb(before) || Request.hasVerb(after) else { return nil }
        return (ns.substring(with: m.range), [before, after].filter { !$0.isEmpty }.joined(separator: ", then "))
    }

    private static func hasVerb(_ s: String) -> Bool { Rx.has("(?i)\\b(?:\(verbs)|goes?|name|call)\\b", s) }

    private static let lineSays = "what it is | category | first name | words from inside"

    /// Asks which files the request means, from what the app already knows about them. The AI is good with names and bad with numbers,
    /// so it answers with names. Of eight ways to ask this one found the most right files and the fewest wrong ones (tests/picks.py).
    func pickPrompt(_ names: [String], _ lines: [String]) -> String {
        """
        Files on a computer. Each line is: \(Self.lineSays)

        \(zip(names, lines).map { "- " + ([$0] + $1.components(separatedBy: " | ").dropFirst()).joined(separator: " | ") }.joined(separator: "\n"))

        A person said: "the files about \(about)". Which of these files do they mean? Only the ones that really are about that.
        Reply with ONLY a JSON array of what they are, copied from the start of their lines. If there are none, reply [].
        """
    }

    /// A second look at one file: which of all the groups they asked for is it in, or in none? The answer is a letter.
    static func groupPrompt(_ line: String, _ topics: [String]) -> String {
        """
        A person sorts files. Which group is this file in?

        File: \(line)
        (\(lineSays))

        \((topics + ["something else"]).enumerated().map { "\(letter($0.offset)). \($0.element)" }.joined(separator: "\n"))

        Reply with one letter.
        """
    }
    static func letter(_ i: Int) -> String { String(UnicodeScalar(UInt8(65 + min(i, 25)))) }

    /// Numbers in an answer. nil if it can't be read.
    static func parsePick(_ s: String, count: Int) -> Set<Int>? {
        guard let g = Rx.groups("\\[([\\d\\s,\"]*)\\]", in: s) else { return nil }
        return Set(Rx.all("\\d+", in: g[1]).compactMap { Int($0) }.filter { (1...count).contains($0) }.map { $0 - 1 })
    }

    /// What a line of the list starts with. Files with the same title get their first name added, so every one is different.
    static func pickNames(_ lines: [String]) -> [String] {
        let parts = lines.map { $0.components(separatedBy: " | ") }
        let count = Dictionary(parts.map { ($0[0].lowercased(), 1) }, uniquingKeysWith: +)
        return parts.map { p in count[p[0].lowercased()]! > 1 && p.count > 2 ? "\(p[0]) (\(p[2]))" : p[0] }.map { $0.replacingOccurrences(of: "\"", with: "'") }
    }

    /// nil if the answer can't be read.
    static func parsePick(_ s: String, names: [String]) -> Set<Int>? {
        guard let a = s.firstIndex(of: "["), let g = Rx.groups("(?s)^\\[(.*?)(?:\\]\\W*$|$)", in: String(s[a...])) else { return nil }
        let low = names.map { Planner.normalize($0) }
        var hits: Set<Int> = []
        for said in Rx.all("\"[^\"]+\"", in: g[1]) {
            let whole = said.trimmingCharacters(in: CharacterSet(charactersIn: "\"- ")), n = Planner.normalize(whole.components(separatedBy: " | ")[0])
            if let i = low.firstIndex(of: n) { hits.insert(i) } else if n.count > 5 { hits.formUnion(low.indices.filter { low[$0].hasPrefix(n) || n.hasPrefix(low[$0]) && low[$0].count > 5 }) }
        }
        return hits
    }

    /// Files that have the topic in their title or name, so nobody has to guess about them. With `inside`, also in the words from inside.
    static func named(_ topic: String, in lines: [String], inside: Bool = false) -> Set<Int> {
        func stem(_ w: String) -> String { w.count < 4 ? w : w.hasSuffix("ies") ? w.dropLast(3) + "y" : Rx.has("(?:x|s|z|ch|sh)es$", w) ? String(w.dropLast(2)) : w.hasSuffix("s") && !w.hasSuffix("ss") ? String(w.dropLast()) : w }
        func words(_ s: String) -> Set<String> { Set(Rx.all("[\\p{L}\\p{N}]+", in: s.lowercased()).map(stem)) }
        let want = words(topic).subtracting(filler.union(["paper", "document", "photo", "picture", "about"]))
        guard !want.isEmpty else { return [] }
        return Set(lines.indices.filter { i in
            let p = lines[i].components(separatedBy: " | ")
            return want.isSubset(of: words(p[0] + " " + (p.count > 2 ? p[2] : "") + " " + (inside ? p.dropFirst(3).joined(separator: " ") : "")))
        })
    }
}
