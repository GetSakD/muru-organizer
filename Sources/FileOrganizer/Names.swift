import Foundation

/// What a file's name already says. A file with a good name is sorted from its name alone and never opened,
/// which is what makes a folder with thousands of files quick.
enum Names {
    /// "Chem Lab Report 3" says what a file is. "IMG_4821", "scan (2)", "receipt-46370157" and "8f3a9c21d0b4" don't, so those are opened.
    static func isClear(_ stem: String) -> Bool {
        guard !Rules.isJunk(stem) else { return false }
        var words = 0, others = 0
        for t in Rx.all("[\\p{L}\\p{N}]+", in: plain(stem)) {
            let letters = t.filter(\.isLetter).count, digits = t.count - letters, low = t.lowercased()
            if digits >= 5 || (digits > 0 && t.count >= 8 && !Rx.fullMatch("\\p{L}{3,}\\d{1,3}(?:p\\d{1,3})?|\\d{1,3}\\p{L}{3,}", t)) { return false }      // an id
            if digits == 0 && letters >= 3 && Rules.junkWords.contains(low) { continue }
            if digits == 0 && letters >= 3 {
                let spoken = Rx.has("[aeiouy]|[^\\x00-\\x7F]", low)
                if !spoken && letters > 5 || Rx.has("\\p{Ll}\\p{Lu}+\\p{Ll}?\\p{Lu}", t) && !Rx.fullMatch("(?:\\p{Lu}?\\p{Ll}{2,}|\\p{Lu}{2,})+", t) { return false }   // "REFhK"
                if spoken { words += 1 } else { others += 1 }
            } else if letters > 0 || digits < 4 { others += 1 }
        }
        return words >= 2 || (words == 1 && others >= 1)
    }

    /// Without dates and times, "(2)", underscores, and "printApplicationReceipt" in three words.
    static func plain(_ stem: String) -> String {
        var s = Rx.replace("\\s*\\(\\d+\\)", in: stem, with: "").replacingOccurrences(of: "_", with: " ")
        s = Rx.replace("(?<!\\d)(?:19|20)\\d{2}[-. ]?(?:0[1-9]|1[0-2])[-. ]?(?:0[1-9]|[12]\\d|3[01])(?!\\d)(?:[T ,-]*(?:at )?\\d{1,2}[-.: ]\\d{2}(?:[-.: ]\\d{2})?(?: ?[AP]M)?Z?)?", in: s, with: " ")
        let split = Rx.all("\\S+", in: s).map { t in
            Rx.fullMatch("\\p{Lu}?\\p{Ll}{2,}(?:\\p{Lu}\\p{Ll}{2,}){2,}", t) ? Rx.replace("(?<=\\p{Ll})(?=\\p{Lu})", in: t, with: " ") : t
        }
        return split.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " -.,"))
    }

    /// The new name: the same words, tidied up.
    static func title(_ stem: String) -> String { Rules.titleCase(Rules.withoutExt(Rules.cleanName(plain(stem), maxLength: 80))) }

    /// "Beach Trip 12" and "Beach Trip 13" share this, so the AI is asked about them once.
    static func pattern(_ line: String) -> String { Rx.replace("\\d+", in: line.lowercased(), with: "#") }

    // MARK: asking the AI about names only

    static let batchSize = 25

    static let instructions = """
    You sort a person's files into categories by their names, so the files don't have to be opened. \
    Answer with one line per file: its number, then one category from the list. \
    If a name doesn't make the category clear, answer ? for that file and it will be opened. Never guess.
    """

    static func fixed(courses: [String], lessons: [String]) -> String {
        instructions + "\n\n" + Prompt.categories(courses: courses, lessons: lessons) + "\n\nReply with ONLY one line per file, like these, in order:\n1 School\n2 ?"
    }

    /// `lines` look like "PDF: Rent Agreement Signed (from the folder Apartment)".
    static func prompt(_ lines: [String]) -> String {
        "Files:\n" + lines.enumerated().map { "\($0 + 1). \($1)" }.joined(separator: "\n") + "\n\nReply with ONLY \(lines.count) line\(lines.count == 1 ? "" : "s")."
    }

    /// The answers by line. A line without a real category isn't in it, so that file is opened.
    static func parse(_ s: String, count: Int, courses: [String]) -> [Int: String] {
        var out: [Int: String] = [:]
        for l in s.split(separator: "\n") {
            guard let g = Rx.groups("^\\W*(\\d+)\\W+(.+?)\\W*$", in: String(l)), let n = Int(g[1]), (1...count).contains(n), out[n - 1] == nil else { continue }
            let b = Planner.branchName(g[2], courses: courses, rules: [])
            if !b.isEmpty { out[n - 1] = b }
        }
        return out
    }
}
