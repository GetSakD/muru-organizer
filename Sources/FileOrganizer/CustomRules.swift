import Foundation

/// The rules people type in their own words ("put receipts in a folder called Taxes").
enum CustomRules {
    static let maxLength = 300

    /// Asks which files the rules could be about, from what is known without opening them.
    static func prompt(_ lines: [String], rules: [String]) -> String {
        """
        A person has these rules for their files:
        \(rules.map { "- \($0)" }.joined(separator: "\n"))

        Which of these items could one of the rules be about? If you aren't sure about an item, include it.
        Each line is: number. what it is | category, file name or words from inside

        \(lines.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"))

        Reply with ONLY a JSON array of the numbers, for example [2, 5]. If no rule is about any of them, reply [].
        """
    }

    /// "From now on, put receipts in Taxes" is a rule. nil if it's something to do once.
    static func fromWords(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Rx.has("(?i)^(?:always|never(?! ?mind)|from now on|remember (?:to|that))\\b", t) else { return nil }
        let rule = tidy(Rx.replace("(?i)^(?:from now on|remember (?:to|that))[ ,]*", in: t, with: ""))
        return rule.isEmpty ? nil : rule
    }

    static func tidy(_ s: String) -> String {
        String(Rx.replace("\\s+", in: s, with: " ").trimmingCharacters(in: .whitespaces).prefix(maxLength))
    }

    /// True if a rule says to put things in this folder. "organize the PDF in my downloads" names a type and a place, not a folder to make.
    static func asksFor(_ folder: String, in rules: [String]) -> Bool {
        guard mention(folder, in: rules), !isPlace(folder) else { return false }
        let name = NSRegularExpression.escapedPattern(for: folder)
        let small = "(?:(?:a|an|the|my|its|their|own|new|folder|called|named)\\s+)*[\"“]?"
        return rules.contains { Rx.has("(?i)\\b(?:in|into|inside|to|under|called|named|make|create)\\s+\(small)\(name)\\b|\\b\(name)[\"”]?\\s+folder\\b", $0) }
    }

    static func isPlace(_ s: String) -> Bool { Rx.has("(?i)^(\(Request.places))$", s) }

    /// True if the person's rules mention this folder by name, so the AI can't make folders up.
    static func mention(_ folder: String, in rules: [String]) -> Bool {
        func words(_ s: String) -> String { " " + Rx.all("[\\p{L}\\p{N}]+", in: s.lowercased()).joined(separator: " ") + " " }
        let f = words(folder)
        return f.count > 2 && rules.contains { words($0).contains(f) }
    }
}
