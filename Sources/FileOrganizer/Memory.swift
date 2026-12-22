import Foundation
import CryptoKit

/// What the app remembers about every file it has sorted, so it never has to read the same file twice.
///
/// A sorted file carries a small invisible tag: a random id that says nothing about the file. Its name, category and a
/// short hint are kept next to that id in Applications/File Organizer/Data/memory.json. The tag travels with the file, so
/// the app knows it again after an undo, or when someone renames it or drags it somewhere else.
/// A file that was edited since is read again.
final class Memory {
    struct Entry: Codable {
        var path: String
        var stamp: String                   // changes when the file is edited
        var was: String                     // its name when the app first read it
        var hint: String                    // a few words from inside, for rules that are added later
        var backup: Bool                    // answered by a stand-in AI because Qwen wasn't ready
        var typed: String? = nil            // a name the person typed in the review
        var chosen: String? = nil           // a category the person chose in the review
        var unopened: Bool? = nil           // sorted by its name alone, so nothing is known about what's inside
        var answer: AIAnswer                // the newest answer
        var sorted: [String: AIAnswer]      // answers by the rules and classes they were given for

        /// What it is without any rule. nil if that isn't known: the last category came from a rule or from a class that is
        /// gone, or it is schoolwork that could belong to one of the classes.
        func withoutRules(courses: [String]) -> AIAnswer? {
            var a = answer
            guard let branch = Taxonomy.branches.first(where: { $0.name == a.branch })?.name ?? Planner.matchCourse(a.branch, courses),
                  courses.isEmpty || branch != "School" else { return nil }
            a.folder = ""
            a.leaveAlone = false
            return a
        }
        func answer(for rules: String) -> AIAnswer? { sorted[rules].map(named) }
        func named(_ a: AIAnswer) -> AIAnswer { var a = a; a.typed = typed; a.chosen = chosen; return a }
    }

    static let url = Rules.home.appendingPathComponent("Applications/File Organizer/Data/memory.json")
    static let tagKey = "com.fileorganizer.id"
    private static let forgotten = "forgotten-"

    private var entries: [String: Entry] = [:]
    private var byPath: [String: String] = [:]
    private var dirty = false
    private var lastSave = Date.distantPast
    var count: Int { entries.values.filter { !$0.stamp.hasPrefix(Self.forgotten) }.count }

    /// `history` is only used once, to bring over what older versions remembered.
    init(history: [RunRecord]) {
        if let d = try? Data(contentsOf: Self.url), let e = try? JSONDecoder().decode([String: Entry].self, from: d) {
            entries = e
            for (id, e) in entries { byPath[e.path] = id }
        } else {
            importOldIndex(history: history)
        }
    }

    // MARK: remembering

    /// The entry for this file, unless the file was edited since.
    func find(_ u: URL, isFolder: Bool) -> Entry? {
        let stamp = Self.stamp(u, isFolder: isFolder)
        for id in [Self.tag(of: u), byPath[u.path]].compactMap({ $0 }) {
            guard let e = entries[id], e.stamp == stamp else { continue }
            if e.path != u.path { place(id, at: u.path) }
            return entries[id]
        }
        return nil
    }

    func store(_ u: URL, isFolder: Bool, _ a: AIAnswer, rules: String, hint: String = "", backup: Bool = false, unopened: Bool? = nil) {
        guard FileManager.default.fileExists(atPath: u.path) else { return }       // it was moved in the meantime
        let stamp = Self.stamp(u, isFolder: isFolder)
        if let id = byPath[u.path], var e = entries[id], e.stamp == stamp {
            if e.sorted.count > 10 { e.sorted = [:] }      // rules that were tried once and dropped
            e.answer = a
            e.sorted[rules] = a
            e.backup = backup
            if !hint.isEmpty { e.hint = hint }
            e.unopened = unopened
            entries[id] = e
        } else {
            var new = Entry(path: u.path, stamp: stamp, was: u.lastPathComponent, hint: hint, backup: backup, unopened: unopened, answer: a, sorted: [rules: a])
            if let old = byPath[u.path], let e = entries.removeValue(forKey: old), e.stamp == Self.forgotten + stamp {
                (new.was, new.typed, new.chosen) = (e.was, e.typed, e.chosen)
            }
            let id = UUID().uuidString
            entries[id] = new
            byPath[u.path] = id
        }
        dirty = true
    }

    /// The person typed this name in the review, so it is used from now on.
    func rename(_ u: URL, _ name: String) {
        guard let id = byPath[u.path] else { return }
        entries[id]?.typed = name
        dirty = true
    }

    /// The person chose this category in the review. Similar files follow it from now on.
    func choose(_ u: URL, _ branch: String) {
        guard let id = byPath[u.path] else { return }
        entries[id]?.chosen = branch
        dirty = true
    }

    /// Someone dragged a sorted file from one category to another in Finder, for example from PDFs › Money to PDFs › Personal.
    /// That says the same as choosing it in the review.
    func learnFromFinder(in root: URL) {
        let fm = FileManager.default
        for type in Taxonomy.types.map({ root.appendingPathComponent($0.name) }) where FinderLook.isOurs(type) {
            for branch in Taxonomy.branches.map(\.name) {
                let dir = type.appendingPathComponent(branch)
                for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !name.hasPrefix(".") {
                    let u = dir.appendingPathComponent(name)
                    guard let id = Self.tag(of: u), let old = entries[id]?.path, !fm.fileExists(atPath: old) else { continue }
                    let from = (old as NSString).deletingLastPathComponent as NSString
                    guard from.deletingLastPathComponent == type.path, from.lastPathComponent != branch else { continue }
                    place(id, at: u.path)
                    choose(u, branch)
                }
            }
        }
    }

    /// Everything it can compare a file with.
    var all: [Entry] { entries.values.sorted { $0.path < $1.path } }

    /// The files the person put in another category than the app did.
    var corrected: [Entry] { entries.values.filter { !($0.chosen ?? "").isEmpty }.sorted { $0.path < $1.path } }

    /// Call after a file moved, for a cleanup and for an undo.
    func moved(from: String, to: String) {
        guard let id = byPath[from] else { return }
        Self.setTag(id, on: to)
        place(id, at: to)
    }

    /// Every file is read again. What the person corrected stays, because that can't be read from a file.
    func forgetAll() {
        entries = entries.filter { $0.value.chosen != nil || $0.value.typed != nil }.mapValues { e in
            var e = e
            if !e.stamp.hasPrefix(Self.forgotten) { e.stamp = Self.forgotten + e.stamp }
            return e
        }
        byPath = Dictionary(entries.map { ($0.value.path, $0.key) }, uniquingKeysWith: { a, _ in a })
        dirty = true
        save()
    }

    /// `soon` skips the write if there was one in the last 10 seconds, and doesn't wait for it: thousands of files take a moment.
    func save(soon: Bool = false) {
        guard dirty, !soon || Date().timeIntervalSince(lastSave) > 10 else { return }
        dirty = false
        lastSave = Date()
        let now = entries
        // one after the other, so an older list never replaces a newer one
        if soon { Self.disk.async { _ = Self.write(now) } }
        else if !Self.disk.sync(execute: { Self.write(now) }) { dirty = true }
    }

    private static let disk = DispatchQueue(label: "memory", qos: .utility)

    private static func write(_ entries: [String: Entry]) -> Bool {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let d = try? JSONEncoder().encode(entries) else { return false }
        return (try? d.write(to: url, options: .atomic)) != nil
    }

    private func place(_ id: String, at path: String) {
        if let old = entries[id]?.path, byPath[old] == id { byPath[old] = nil }
        if let other = byPath[path], other != id { entries[other] = nil }
        entries[id]?.path = path
        byPath[path] = id
        dirty = true
    }

    // MARK: the tag and the stamp

    static func tag(of u: URL) -> String? {
        var buf = [UInt8](repeating: 0, count: 64)
        let n = getxattr(u.path, tagKey, &buf, buf.count, 0, XATTR_NOFOLLOW)
        return n > 0 ? String(decoding: buf[0..<n], as: UTF8.self) : nil
    }

    private static func setTag(_ id: String, on path: String) {
        let b = Array(id.utf8)
        _ = setxattr(path, tagKey, b, b.count, 0, XATTR_NOFOLLOW)      // a file that can't be tagged is still known by its path
    }

    /// Files: size and date. Folders: the names inside, because Finder touches a folder's own date.
    static func stamp(_ u: URL, isFolder: Bool) -> String {
        if isFolder {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: u.path)) ?? []).filter { !$0.hasPrefix(".") && $0 != "Icon\r" }
            return "folder-" + digest(names.sorted().joined(separator: "/"))
        }
        let v = try? FileManager.default.attributesOfItem(atPath: u.path)
        return fileStamp((v?[.size] as? NSNumber)?.int64Value ?? 0, (v?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
    }

    private static func fileStamp(_ size: Int64, _ modified: Double) -> String { "\(size)-\(Int(modified))" }

    static func digest(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: versions before 3.1

    /// They kept answers by path and lost track of a file when a cleanup was undone, so History says where those files are now.
    private func importOldIndex(history: [RunRecord]) {
        let old = Self.url.deletingLastPathComponent().appendingPathComponent("index-v3.json")
        guard let d = try? Data(contentsOf: old), let all = try? JSONSerialization.jsonObject(with: d) as? [String: [String: Any]] else { return }
        var now: [String: String] = [:]        // path in the old index -> path today
        for path in all.keys { now[path] = path }
        for run in history.sorted(by: { $0.date > $1.date }) {
            for m in run.moves where run.isRestored(m) {
                if now[m.to] == m.to, all[m.from] == nil, !FileManager.default.fileExists(atPath: m.to) { now[m.to] = m.from }
            }
        }
        for (path, e) in all {
            guard let a = e["answer"] as? [String: Any], let title = a["title"] as? String, let here = now[path] else { continue }
            let u = URL(fileURLWithPath: here)
            let stamp = Self.fileStamp((e["size"] as? NSNumber)?.int64Value ?? 0, (e["modified"] as? NSNumber)?.doubleValue ?? 0)
            guard Self.stamp(u, isFolder: false) == stamp else { continue }
            var answer = AIAnswer()
            answer.title = title
            answer.branch = a["branch"] as? String ?? ""
            answer.folder = a["folder"] as? String ?? ""
            answer.leaveAlone = a["leaveAlone"] as? Bool ?? false
            answer.confidence = (a["confidence"] as? NSNumber)?.doubleValue ?? 0
            // 3.0 wrote "model#rules"; the numbered versions had other branches, so those only bring their titles
            let key = (e["model"] as? String)?.split(separator: "#").dropFirst().first.map(String.init)
            let id = UUID().uuidString
            entries[id] = Entry(path: here, stamp: stamp, was: (path as NSString).lastPathComponent, hint: "", backup: false,
                                answer: answer, sorted: a["branch"] is String ? key.map { [$0: answer] } ?? [:] : [:])
            byPath[here] = id
            dirty = true
        }
        save()
    }
}
