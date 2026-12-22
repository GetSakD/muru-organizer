import Foundation

/// Finds a file from a few words: "where's my passport?", "the lease I signed", "photos from the beach in June".
/// It looks through what the app remembers (names, first names, categories, a few words from inside) and asks Spotlight for
/// the rest, which knows the text in most files. That takes a moment, not minutes, and nothing is opened.
struct Lookup {
    struct Hit: Identifiable, Equatable {
        let url: URL
        let why: String             // empty if the name says it
        let score: Double
        var id: String { url.path }
        var name: String { Rx.replace("\\s*\\b20\\d{2}-\\d{2}-\\d{2}\\b", in: Rules.baseStem(url), with: "") }
    }

    let request: Request
    var hits: [Hit]
    var total = 0                   // how many fit, which can be more than are listed
    static let most = 60
    var guessing = false            // the AI thinks about other words for it
    var guessed: [String] = []      // the words it came up with
    /// The name of the first one has everything they asked for.
    var isSure: Bool { hits.first.map { $0.score >= 3 } ?? false }

    /// What people call things, and what they are often called in a file's name.
    private static let alike: [[String]] = [
        ["resume", "cv", "curriculum vitae"], ["lease", "rental agreement", "tenancy", "rent agreement"], ["payslip", "pay stub", "paycheck", "paystub"],
        ["tax", "taxes", "w-2", "w2", "1099", "1040"], ["license", "licence", "driver's license"], ["passport"], ["invoice", "bill"], ["receipt", "order confirmation"],
        ["ticket", "boarding pass", "itinerary"], ["cover letter"], ["transcript", "grades"], ["syllabus", "course outline"], ["contract", "agreement"], ["id card", "identity card"],
        ["bank statement", "account statement"], ["slides", "presentation", "deck"], ["homework", "assignment", "worksheet", "problem set"],
    ]

    static func words(_ s: String) -> [String] {
        Rx.all("[\\p{L}\\p{N}]+", in: s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).replacingOccurrences(of: "'s ", with: " "))
    }

    /// The words that count, without endings: "the lease I signed" -> ["lease", "signed"]
    static func wanted(_ about: String) -> [String] {
        let all = words(about).filter { !Request.filler.contains($0) || $0.count > 2 && Int($0) != nil }
        return all.map { $0.count > 3 && $0.hasSuffix("s") && !$0.hasSuffix("ss") ? String($0.dropLast()) : $0 }
    }

    /// How well a word fits: 1 the same, less for a longer word or a typo, 0 for no.
    private static func fit(_ w: String, in have: [String], typos: Bool = false) -> Double {
        var best = 0.0
        for h in have {
            if h == w || h == w + "s" || h == w + "es" { return 1 }
            if w.count >= 4 && h.hasPrefix(w) { best = max(best, 0.8) }
            else if w.count >= 5 && h.contains(w) { best = max(best, 0.6) }
            else if typos && w.count >= 6 && abs(h.count - w.count) <= 1 && h.first == w.first && Request.distance(w, h) <= 1 { best = max(best, 0.7) }
        }
        return best
    }

    private struct Known { let e: Memory.Entry?, url: URL, inside: Bool }

    /// `memory` is what the app remembers, `more` finds other files on the Mac: by name, or by the text in them.
    static func search(_ r: Request, memory: [Memory.Entry], more: ([[String]], URL) -> [URL], home: URL = Rules.home) -> [Hit] {
        let root = r.place == nil ? home : r.folder(current: home) ?? home
        let about = [r.about, r.inName, r.nameStart].filter { !$0.isEmpty }.joined(separator: " ")
        let want = wanted(about)
        // each word with the other words for it. "bank statement" is one thing, so both words are replaced together
        var ways = [want]
        let text = " " + words(about).joined(separator: " ") + " "
        for group in alike {
            for a in group where text.contains(" " + words(a).joined(separator: " ")) {
                for b in group where b != a { ways.append(wanted(text.replacingOccurrences(of: words(a).joined(separator: " "), with: b))) }
                break
            }
        }
        ways = ways.filter { !$0.isEmpty }.prefix(6).map { $0 }

        var all: [String: Known] = [:]
        for e in memory where e.path.hasPrefix(root.path + "/") { all[e.path] = Known(e: e, url: URL(fileURLWithPath: e.path), inside: false) }
        for u in ways.isEmpty ? files(in: r.place == nil ? Place.standard.map(\.url) : [root]) : more(ways, root) where all[u.path] == nil { all[u.path] = Known(e: nil, url: u, inside: true) }

        return Array(all.values).parallel { k -> Hit? in
            guard FileManager.default.fileExists(atPath: k.url.path) else { return nil }
            let isFolder = Inventory.isDir(k.url)
            var plain = r
            (plain.inName, plain.nameStart) = ("", "")
            guard plain.fits(OrgUnit(url: k.url, kind: isFolder ? .project : .file)) else { return nil }
            if ways.isEmpty { return Hit(url: k.url, why: "", score: 1) }        // "photos from last week"
            let name = words(k.url.lastPathComponent), title = words([k.e?.typed, k.e?.answer.title].compactMap { $0 }.joined(separator: " "))
            let was = words(k.e?.was ?? ""), place = words(k.url.deletingLastPathComponent().path.replacingOccurrences(of: home.path, with: "")), hint = words(k.e?.hint ?? "")
            var best: Hit?
            for (n, way) in ways.enumerated() {
                var sum = 0.0, missing = 0, why = ""
                for w in way {
                    let fits = [(max(fit(w, in: name, typos: true), fit(w, in: title)) * 3, ""), (fit(w, in: was) * 2.4, "it was called \(k.e?.was ?? "")"),
                                (fit(w, in: place) * 1.8, "it's in \(k.url.deletingLastPathComponent().lastPathComponent)"),
                                (max(fit(w, in: hint) * 1.6, k.inside ? 1.2 : 0), "it says “\(w)” inside")]
                    let top = fits.max { $0.0 < $1.0 }!
                    if top.0 == 0 { missing += 1 }
                    sum += top.0
                    if !top.1.isEmpty { why = top.1 }
                }
                // with three words or more, one may be missing: "the pdf about the robot lab report"
                guard missing == 0 || way.count >= 3 && missing == 1 && !k.inside else { continue }
                let score = sum / Double(way.count) * (n == 0 ? 1 : 0.95) - (missing > 0 ? 0.5 : 0)
                if score > best?.score ?? 0 { best = Hit(url: k.url, why: missing > 0 ? "it fits most of the words" : why, score: score) }
            }
            return best
        }
        .compactMap { $0 }
        .map { ($0, r.bigger != nil ? Double((try? $0.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) : Rules.fileDate($0.url).timeIntervalSince1970 * (r.oldest ? -1 : 1)) }
        .sorted { a, b in
            // the best fit first, and then the newest, or the biggest if that's what they asked for
            let step = r.count == nil ? 4.0 : 0.5           // "my newest resume": any good fit, and then the date
            let (x, y) = ((a.0.score * step).rounded(), (b.0.score * step).rounded())
            return x != y ? x > y : a.1 != b.1 ? a.1 > b.1 : a.0.id < b.0.id
        }
        .prefix(r.count ?? .max).map(\.0)
    }

    /// Every file in these folders, for "show me the photos from last week", which has no words to search for.
    private static func files(in folders: [URL], most: Int = 60_000) -> [URL] {
        var out: [URL] = []
        for f in folders {
            guard let e = FileManager.default.enumerator(at: f, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let u as URL in e {
                if out.count >= most { return out }
                if Inventory.isDir(u) { if u.lastPathComponent == "node_modules" { e.skipDescendants() } } else if u.lastPathComponent != "Icon\r" { out.append(u) }
            }
        }
        return out
    }

    // MARK: other words for it, from the AI

    static func prompt(_ r: Request) -> String {
        """
        A person is looking for a file on their computer: "\(r.text)"
        Which single words are likely in that file's name or in its text? Give up to 8, the most likely first. Use words that a \
        document would use, not words about searching. For "the thing I signed for my apartment" that is ["lease", "rental", "tenant", "agreement"].
        Reply with ONLY a JSON array of words.
        """
    }

    static func parse(_ s: String) -> [String] {
        guard let g = Rx.groups("\\[([^\\]]*)\\]", in: s) else { return [] }
        var seen = Set<String>()
        return Rx.all("\"([^\"]+)\"", in: g[1]).flatMap(wanted).filter { $0.count > 2 && seen.insert($0).inserted }.prefix(8).map { $0 }
    }

    /// Files that fit the AI's words, best first. Two of its words count for more than one.
    static func guess(_ r: Request, _ list: [String], memory: [Memory.Entry], more: ([[String]], URL) -> [URL]) -> [Hit] {
        var sum: [String: Hit] = [:]
        for (i, w) in list.enumerated() {
            var one = r
            (one.about, one.inName, one.nameStart) = (w, "", "")
            for h in search(one, memory: memory, more: more).prefix(most) {
                let s = h.score / Double(i + 2)
                sum[h.id] = Hit(url: h.url, why: sum[h.id]?.why ?? (h.why.isEmpty ? "it's about “\(w)”" : h.why), score: (sum[h.id]?.score ?? 0) + s)
            }
        }
        return sum.values.filter { $0.score >= 0.5 }.sorted { ($0.score, $1.id) > ($1.score, $0.id) }.prefix(20).map { Hit(url: $0.url, why: $0.why, score: min($0.score, 2.9)) }
    }
}
