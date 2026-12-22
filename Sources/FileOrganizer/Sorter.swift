import Foundation

/// Decides the category of every file. The AI's pick is only one vote, because a small AI looks at a few files at a time
/// and answers the same question differently from one batch to the next. The votes are:
///   1. the category the person chose, which always wins
///   2. clear signs in the name, the text and the site it came from ("worksheet", "invoice", "passport")
///   3. the AI's pick
///   4. what the most similar files are, most of all the ones the person corrected
/// Copies and versions of the same file always end up together. No file is opened and no AI is asked, so this takes a moment.
enum Sorter {
    struct Item {
        var name: String            // its first name and the title the AI gave it
        var stem: String            // its first name only
        var text: String            // the site it came from and a few words from inside
        var type: String            // Photos, PDFs…
        var pick: String            // the AI's category, "" if it had none
        var chosen: String? = nil   // the person's own category
    }

    struct Verdict: Equatable {
        var branch: String
        var why: String
    }

    static let names = Taxonomy.branches.map(\.name)

    // MARK: 2. signs

    private struct Sign { let branch: String; let weight: Double; let pattern: String }

    private static func sign(_ branch: String, _ weight: Double, _ words: String...) -> Sign {
        Sign(branch: branch, weight: weight, pattern: "(?i)(?<![\\p{L}\\p{N}])(?:" + words.joined(separator: "|") + ")(?![\\p{L}\\p{N}])")
    }

    /// Looked for in the name and in the text.
    private static let signs: [Sign] = [
        sign("School", 4, "syllabus", "home ?work", "work ?sheets?", "mid-?terms?", "problem sets?", "lecture(?: notes)?", "lab (?:reports?|notebook|manual|procedure)",
             "transcripts?", "study (?:guide|notes|sheet)", "flash ?cards?", "answer key", "practice (?:exam|final|test|problems|quiz)",
             "final (?:exam|review)", "exam (?:topics|review|solutions?)", "formula sheet", "graphing calculator", "personal statement", "group ?work", "class ?work", "course ?work", "review problems", "reading assignment"),
        sign("School", 3, "(?:exam|quiz|lab|lesson|assignment) ?#?\\d+[a-z]?", "section \\d+\\.\\d+", "(?:hw|ws) ?#?\\d+(?:\\.\\d+)?", "ex ?\\d (?:solns?|solutions?|key)",
             "(?:transfer|college|university) admissions?", "scholarly", "textbook", "\\d+(?:st|nd|rd|th) edition", "university press", "project muse", "jstor", "author\\(s\\)", "professor"),
        sign("School", 2, "calculus", "differential equations?", "algebra", "chemistry", "biology", "physics", "statistics", "engineering", "literature", "essay", "whiteboard", "(?:class|handwritten) notes",
             "scholarship", "tuition", "thesis", "dissertation", "studies", "poets?", "solns?", "excerpt"),
        sign("School", 1.5, "(?:chapter|week|unit) ?#?\\d+[a-z]?", "course", "novel", "assignment"),
        sign("Work", 5, "resumes?", "résumés?", "cover letter", "curriculum vitae", "offer letter", "background (?:checks?|report)", "job (?:application|offer|description)"),
        sign("Work", 4, "employment", "employee", "internship", "interview", "non-? ?disclosure", "nda", "non-? ?solicitation", "non-? ?compete", "onboarding", "performance review",
             "contractor", "work schedule"),
        sign("Work", 3, "sales report", "quarterly report", "meeting (?:agenda|notes|minutes)", "client"),
        sign("Money", 5, "invoices?", "w-?[29]", "1099(?:-\\w+)?", "1040", "tax return", "(?:bank|account|billing|credit card) statement", "pay ?(?:stub|slip|check)s?", "payroll",
             "(?:utility|water|electric|electricity|power|phone|internet|gas|medical|hospital|sewer) bill", "bill (?:summary|statement)"),
        sign("Money", 3, "receipts?", "refund", "order confirmation", "purchase order", "packing slip", "payments?", "(?:credit|debit) card", "mortgage", "loan", "warranty", "rma", "budget", "direct deposit",
             "tuition", "tax(?:es)?", "statement of (?:account|charges)"),
        sign("Money", 1.5, "statement", "bill", "insurance"),
        sign("Personal", 6, "passports?", "visa (?:application|appointment|form|confirmation|photo|interview|page)", "driv(?:er|ing)'?s? licen[cs]e", "driv(?:er|ing)-licen[cs]e", "learner'?s? licen[cs]e",
             "green ?card", "permanent resident", "(?:birth|marriage|death) certificate", "social security card", "aadha?a?r", "e-?pan", "pan (?:card|services)", "power of attorney",
             "affidavit", "immigrant", "naturalization", "consulate", "embassy"),
        sign("Personal", 4, "proof of delivery", "shipping label", "delivery confirmation", "boarding pass", "itinerary", "(?:blood|lab) (?:tests?|results)", "car title", "hotel reservation", "infraction", "municipal court",
             "traffic (?:ticket|citation)", "lease", "prescription", "vaccin(?:e|ation)", "immuni[sz]ation", "medical records?", "id card", "vehicle registration", "carpool"),
        sign("Personal", 3, "application (?:receipt|confirmation)"),
        sign("Personal", 2, "birthday", "bday", "wedding", "family", "graduation", "anniversary", "vacation", "wallpaper", "signature", "nutrition", "recipe", "visa", "patient", "flight", "trip"),
        sign("Projects", 4, "pitch deck", "wire ?frames?", "mock ?ups?", "prototype", "app (?:icon|plan)", "logo", "3d (?:prints?|printable|models?|design)", "stl", "gcode", "keychain",
             "read ?me", "(?:cover|interior) draft", "colou?r ?grade", "photo ?shoot", "portrait shoot", "costume shoot", "storyboard", "business plan", "landing page"),
        sign("Projects", 2, "design", "render", "headshots?", "senior (?:photos?|portrait)", "sequence", "rough edit", "brand", "cover art", "script", "podcast"),
    ]

    /// Looked for in the site it came from.
    private static let sites: [Sign] = [
        Sign(branch: "School", weight: 5, pattern: "instructure|inscloudgate|gradescope|webassign|chegg|coursehero|studocu|quizlet|jstor|muse\\.jhu|mheducation|wileyplus|blackboard|openstax|ally-production"),
        Sign(branch: "School", weight: 2, pattern: "\\.edu$"),
        Sign(branch: "Work", weight: 4, pattern: "brassring|greenhouse\\.io|lever\\.co|myworkday|indeed\\.|ziprecruiter|glassdoor|fadv\\.com|hireright|checkr"),
        Sign(branch: "Work", weight: 2, pattern: "linkedin"),
        Sign(branch: "Money", weight: 4, pattern: "chase\\.com|bankofamerica|wellsfargo|paypal|intuit|irs\\.gov|capitalone|americanexpress|stripe"),
        Sign(branch: "Personal", weight: 5, pattern: "vfs|uscis|travel\\.state\\.gov|passport|mychart"),
        Sign(branch: "Personal", weight: 3, pattern: "fedex|ups\\.com|usps|dhl"),
    ]

    /// A class code such as "CHEM 142" or "CSE 143B". Only in capitals, because "room 215" isn't one.
    private static let classCode = "(?<![\\p{L}\\p{N}])(?!(?:IMG|DSC|DSCN|MVI|INV|RMA|ISO|USB|USA|PDF|JAN|FEB|MAR|APR|MAY|JUN|JUL|AUG|SEP|OCT|NOV|DEC|FY|VOL|NO)[ -]?\\d)(?:[A-Z] )?[A-Z]{2,7}[ -]?\\d{3}[A-Z]?(?![\\p{L}\\p{N}])"

    private struct Votes {
        var score = [String: Double]()
        var why = [String: (Double, String)]()       // the strongest reason for each category
        mutating func add(_ branch: String, _ weight: Double, _ reason: String) {
            score[branch, default: 0] += weight
            if weight > why[branch]?.0 ?? 0 { why[branch] = (weight, reason) }
        }
        /// The best category and how far it is ahead of the next one. A tie goes to the earlier name in the list.
        var best: (branch: String, lead: Double)? {
            let s = Sorter.names.compactMap { n in score[n].map { (n, $0) } }
            guard let top = s.max(by: { $0.1 < $1.1 }), top.1 > 0 else { return nil }
            return (top.0, top.1 - (s.filter { $0.0 != top.0 }.map(\.1).max() ?? 0))
        }
    }

    private static let sure = 3.0, aiVote = 2.5

    private static func ownVotes(_ item: Item) -> Votes {
        var v = Votes()
        let name = item.name.replacingOccurrences(of: "_", with: " ")
        let site = String(item.text.prefix { $0 != " " }).lowercased()
        let isSite = site.contains(".") && Rx.fullMatch("[a-z0-9.-]+\\.[a-z]{2,}", site)
        let text = isSite ? String(item.text.dropFirst(site.count)) : item.text
        for s in signs {
            if let hit = Rx.first(s.pattern, in: name) { v.add(s.branch, s.weight, "the name says “\(hit)”") }
            else if let hit = Rx.first(s.pattern, in: text) { v.add(s.branch, s.weight * 0.7, "it says “\(hit)” inside") }
        }
        if let hit = Rx.first(classCode, in: name) ?? Rx.first(classCode, in: text) { v.add("School", 3, "it's from the class \(hit)") }
        if isSite { for s in sites where Rx.has(s.pattern, site) { v.add(s.branch, s.weight, "it came from \(site)") } }
        if item.type == "Design" { v.add("Projects", 3, "it's a design file") }
        if names.contains(item.pick) {
            // the AI calls any picture of a student School
            if item.pick == "School", ["Photos", "Videos"].contains(item.type), v.score["School"] == nil { v.add("Personal", aiVote, "it's a picture without any classwork in it") }
            else { v.add(item.pick, aiVote, "it's the AI's pick") }
        }
        return v
    }

    /// The category when the name and the site alone leave no doubt, so nobody has to be asked.
    static func clear(_ item: Item) -> Verdict? {
        let v = ownVotes(item)
        guard let b = v.best, b.lead >= sure else { return nil }
        return Verdict(branch: b.branch, why: v.why[b.branch]!.1)
    }

    /// The categories that something in the name or the site speaks for.
    static func hints(_ item: Item) -> Set<String> { Set(ownVotes(item).score.keys) }

    // MARK: 4. similar files

    /// Words that say something about a file. Words that half of the files share are left out later.
    private static func words(_ item: Item) -> [String] {
        // in a fixed order, so adding up gives the same result every time
        Set(Rx.all("\\p{L}{3,}", in: item.name.lowercased() + " " + item.text.lowercased()).filter { !Rules.junkWords.contains($0) }).sorted()
    }

    /// Copies and versions of the same file share this: "Rent Form (2)", "rent_form_final" -> "rent form"
    static func family(_ item: Item) -> String? {
        guard !Rules.isJunk(item.stem) else { return nil }
        let extra: Set<String> = ["final", "fixed", "copy", "draft", "edited", "edit", "version", "new", "old", "hq", "updated", "finished", "upscale", "v"]
        let w = Rx.all("\\p{L}+", in: item.stem.lowercased()).filter { !extra.contains($0) }
        return w.joined().count >= 5 ? item.type + "|" + w.joined(separator: " ") : nil
    }

    /// Numbered sets share this: "slide_01_title", "slide_02_problem" -> "slide"
    static func series(_ item: Item) -> String? {
        guard let g = Rx.groups("^(\\p{L}{3,})[ _-]*\\d", in: item.stem.lowercased()), !Rules.junkWords.contains(g[1]) else { return nil }
        return item.type + "|" + g[1] + "|#"
    }

    // MARK: the decision

    /// One verdict per item. `known` are files from other folders that help to compare.
    static func sort(_ items: [Item], known: [Item] = []) -> [Verdict] {
        let all = items + known
        var votes = all.parallel(ownVotes)
        func first(_ i: Int) -> (branch: String, trust: Double)? {
            if let c = all[i].chosen { return names.contains(c) ? (c, 3) : nil }
            return votes[i].best.map { ($0.branch, $0.lead >= sure ? 1 : 0.4) }
        }
        let start = all.indices.map(first)
        let clear = votes.map { ($0.best?.lead ?? 0) >= sure }        // no need to look at other files

        // the 8 most similar files vote too
        let bags = all.parallel(words)
        var ids: [String: Int] = [:], files: [[Int]] = []           // words as numbers: thousands of files are compared
        let bag = bags.enumerated().map { i, b in
            b.map { w in
                let id = ids[w] ?? files.count
                if id == files.count { ids[w] = id; files.append([]) }
                if start[i] != nil { files[id].append(i) }
                return id
            }
        }
        let most = max(8, all.count / 6)
        let rare = files.map { $0.count > 1 && $0.count <= most ? log(Double(all.count + 1) / Double($0.count)) : 0 }
        let size = bag.map { b in b.reduce(0.0) { $0 + pow(rare[$1], 2) }.squareRoot() }
        let step = 128
        let near = stride(from: 0, to: items.count, by: step).map { $0..<min($0 + step, items.count) }.parallel { part in
            var score = [Double](repeating: 0, count: all.count), seen: [Int] = []
            return part.map { i -> [(Int, Double)] in
                guard size[i] > 0 else { return [] }
                for w in bag[i] where rare[w] > 0 {
                    let r = rare[w] * rare[w]
                    for j in files[w] where j != i {
                        if score[j] == 0 { seen.append(j) }
                        score[j] += r
                    }
                }
                defer { for j in seen { score[j] = 0 }; seen.removeAll(keepingCapacity: true) }
                return Array(seen.map { ($0, score[$0] / (size[i] * size[$0])) }.filter { $0.1 >= 0.25 }
                    .sorted { ($0.1, $1.0) > ($1.1, $0.0) }.prefix(8))
            }
        }.flatMap { $0 }
        for (i, top) in near.enumerated() {
            guard let closest = top.first?.1 else { continue }
            let weights = top.map { (j, s) in (j, s * start[j]!.trust) }
            let total = max(weights.reduce(0) { $0 + $1.1 }, 1)
            for (j, w) in weights {
                let mine = all[j].chosen != nil
                votes[i].add(start[j]!.branch, (mine ? 6 : 3) * min(1, closest / 0.6) * w / total, "\(like)\(j)")
            }
        }
        /// The name of the similar file is only written out for the reason that gets shown.
        func say(_ why: String) -> String {
            guard why.hasPrefix(like), let j = Int(why.dropFirst(like.count)) else { return why }
            return "it's like “\(short(all[j]))”" + (all[j].chosen != nil ? ", which you put there" : "")
        }

        // copies and versions of one file stay together, unless a file has clear signs of its own
        var sets: [String: [Int]] = [:]
        for (i, keys) in all.parallel({ [family($0), series($0)] }).enumerated() { for key in keys { if let key { sets[key, default: []].append(i) } } }
        var together: [Int: (String, String)] = [:]
        for (_, list) in sets.sorted(by: { ($0.value.count, $0.key) < ($1.value.count, $1.key) }) where list.count > 1 {     // the bigger set has the last word
            var sum = Votes()
            for i in list {
                if let c = all[i].chosen, names.contains(c) { sum.add(c, 100, "you put another version there") }
                else { for (b, s) in votes[i].score { sum.add(b, s, votes[i].why[b]?.1 ?? "") } }
            }
            guard let b = sum.best else { continue }
            for i in list { together[i] = (b.branch, sum.why[b.branch]!.1) }
        }

        return items.indices.map { i in
            if let c = items[i].chosen { return Verdict(branch: c, why: "you chose it") }
            guard let own = votes[i].best, clear[i] || names.contains(items[i].pick) || own.lead >= sure else { return Verdict(branch: together[i]?.0 ?? "", why: say(together[i]?.1 ?? "")) }
            if let t = together[i], t.0 != own.branch, !clear[i] || t.1.hasPrefix("you") { return Verdict(branch: t.0, why: t.1.hasPrefix("you") ? say(t.1) : "it's kept with other versions of it") }
            return Verdict(branch: own.branch, why: say(votes[i].why[own.branch]!.1))
        }
    }

    private static let like = "like #"

    private static func short(_ item: Item) -> String {
        let s = Rules.cleanName(item.stem)
        return s.count > 40 ? s.prefix(38).trimmingCharacters(in: .whitespaces) + "…" : s
    }
}
