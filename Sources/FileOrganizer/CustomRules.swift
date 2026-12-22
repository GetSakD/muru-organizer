import Foundation

/// The rules people type in their own words ("put receipts in a folder called Taxes").
enum CustomRules {
    static let maxLength = 300

    static func tidy(_ s: String) -> String {
        String(Rx.replace("\\s+", in: s, with: " ").trimmingCharacters(in: .whitespaces).prefix(maxLength))
    }

    /// True if the person's rules mention this folder by name, so the AI can't make folders up.
    static func mention(_ folder: String, in rules: [String]) -> Bool {
        func words(_ s: String) -> String { " " + Rx.all("[\\p{L}\\p{N}]+", in: s.lowercased()).joined(separator: " ") + " " }
        let f = words(folder)
        return f.count > 2 && rules.contains { words($0).contains(f) }
    }
}
