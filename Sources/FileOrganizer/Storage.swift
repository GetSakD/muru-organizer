import Foundation
import CryptoKit

/// A file that takes up space and might not be needed.
struct StoredFile: Identifiable, Hashable {
    let url: URL
    let size: Int64            // what it takes up on the disk
    let length: Int64          // how long its contents are
    let created: Date
    let modified: Date
    let inside: String?        // part of something that belongs together, like a code project
    var id: String { url.path }

    /// Reads it again to see whether it is still the file that was scanned.
    var unchanged: Bool {
        guard let now = StoredFile(url, inside: inside) else { return false }
        return now.length == length && abs(now.modified.timeIntervalSince(modified)) < 1
    }

    init?(_ url: URL, inside: String?) {
        let u = URL(fileURLWithPath: url.path)          // a new URL, because an old one remembers old values
        guard let v = try? u.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey, .creationDateKey, .contentModificationDateKey]),
              let length = v.fileSize, let modified = v.contentModificationDate else { return nil }
        self.url = url
        self.length = Int64(length)
        self.size = Int64(v.totalFileAllocatedSize ?? length)
        self.created = v.creationDate ?? modified
        self.modified = modified
        self.inside = inside
    }
}

/// What a storage scan found. Every file is in one list only.
struct StorageReport {
    var installers: [StoredFile] = []
    var duplicates: [[StoredFile]] = []     // each set has the same contents; the first one is the best to keep
    var large: [StoredFile] = []
    var skippedSmall = false                // the whole home folder has too many small files to compare
    var asked: [StoredFile] = []            // the ones someone described: "screenshots older than a year"

    var all: [StoredFile] { installers + duplicates.flatMap { $0 } + large + asked }
    var isEmpty: Bool { all.isEmpty }

    /// What they asked to get rid of: all copies but the best one, old installers, and files they described. Huge files are for the person to pick.
    var spare: Set<String> { Set((duplicates.flatMap { $0.dropFirst() } + installers + asked).map(\.id)) }

    /// What it found, in words. `ticked` is what goes to the Trash after a yes.
    func words(_ r: Request, in folder: String, ticked: Set<String>) -> String {
        func size(_ f: [StoredFile]) -> String { ByteCountFormatter.string(fromByteCount: f.reduce(0) { $0 + $1.size }, countStyle: .file) }
        func part(_ f: [StoredFile], _ one: String, _ many: String) -> String? { f.isEmpty ? nil : "\(f.count) \(f.count == 1 ? one : many) (\(size(f)))" }
        let copies = duplicates.flatMap { $0.dropFirst() }
        let parts = [part(asked, "file", "files"), part(copies, "extra copy", "extra copies"), part(large, r.count == nil ? "huge file" : "file", r.count == nil ? "huge files" : "files"),
                     part(installers, "old installer", "old installers")].compactMap { $0 }
        let what = r.clutterText(in: folder), small = skippedSmall && r.clutter.contains(.duplicates) ? " I left out files under 100 KB. Name a folder, and I'll compare those too." : ""
        guard !parts.isEmpty else {
            return r.clutter == [.duplicates] ? "There are no \(what): no two files have the same contents." + small : r.clutter == [.asked] ? "I didn't find any files like that. I looked for: \(what)." : "I didn't find any \(what)."
        }
        var s = "I found \(Dialog.list(parts))" + (r.filters ? ". I looked for: \(what)." : " in \(folder).")
        // a few are named, so nobody has to look for them
        if (1...3).contains(copies.count) { s += " \(copies.count == 1 ? "It's" : "They're") \(Dialog.list(copies.map { "“\($0.url.lastPathComponent)”" }))." }
        s += small
        guard !ticked.isEmpty else { return s + " \(copies.count + large.count + installers.count + asked.count == 1 ? "It's" : "They're") on the screen. Tick what should go to the Trash and press Move to Trash." }
        if !copies.isEmpty { s += " One of each stays: " + (r.keepIn.map { "the one in \($0) if there is one." } ?? (r.keepNewest ? "the newest one." : "the oldest one with the cleanest name.")) }
        return s + " Should I move the \(ticked.count) ticked file\(ticked.count == 1 ? "" : "s") to the Trash? You can put them back from there."
    }

    mutating func remove(_ gone: Set<String>) {
        installers.removeAll { gone.contains($0.id) }
        large.removeAll { gone.contains($0.id) }
        asked.removeAll { gone.contains($0.id) }
        duplicates = duplicates.map { $0.filter { !gone.contains($0.id) } }.filter { $0.count > 1 }
    }
}

/// Looks for files that take up space. It only reads; `trash` is the one step that moves anything.
enum StorageScan {
    static let largeSize: Int64 = 200_000_000
    static let duplicateSize: Int64 = 100_000        // smaller copies aren't worth going through
    static let installerAge: TimeInterval = 30 * 24 * 3600
    private static let skipNames: Set<String> = ["Library", "Applications", "node_modules", "venv"]

    /// Everything, or only what `asked` is about. Someone who asks means small copies too, unless it's about the whole home folder.
    /// nil when it was cancelled.
    static func run(_ root: URL, asked: Request? = nil, progress: (String) -> Void = { _ in }) -> StorageReport? {
        let what = asked?.clutter ?? Request.allClutter
        let smallest = asked == nil || root.path == Rules.home.path ? duplicateSize : 1
        var files: [StoredFile] = []
        progress("Looking through \(root.lastPathComponent)…")
        walk(root, inside: nil, quiet: asked == nil ? 5 * 60 : Request.quiet, into: &files, progress: progress)

        var report = StorageReport(skippedSmall: asked != nil && smallest > 1)
        if let asked, asked.filters {
            let here = Request.spellings(root)
            files = files.filter { f in
                asked.fits(OrgUnit(url: f.url, kind: .file)) && (!asked.looseOnly || here.contains(f.url.deletingLastPathComponent().path))
            }
            // what belongs to a project or an app's data isn't clutter
            if what != [.large] { files.removeAll { $0.inside != nil } }
        }
        if what == [.asked] {
            report.asked = first(asked!, of: files)
            return Task.isCancelled ? nil : report
        }
        let old = Date().addingTimeInterval(-installerAge)
        var rest: [StoredFile] = []
        for f in files {
            if what.contains(.installers) && f.inside == nil && Rules.installerExt.contains(f.url.pathExtension.lowercased()) && f.created < old { report.installers.append(f) } else { rest.append(f) }
        }
        if what.contains(.duplicates) { report.duplicates = duplicates(rest, smallest: smallest, asked: asked, progress: progress) }
        let copies = Set(report.duplicates.flatMap { $0 }.map(\.id))
        if what.contains(.large) {
            // "the 5 biggest PDFs" can be small ones
            report.large = asked?.count != nil ? first(asked!, of: rest) : rest.filter { $0.size >= largeSize && !copies.contains($0.id) }.sorted { $0.size > $1.size }
        }
        report.installers.sort { $0.size > $1.size }
        return Task.isCancelled ? nil : report
    }

    /// "the 10 biggest", "the 5 oldest", or all of them.
    private static func first(_ r: Request, of files: [StoredFile]) -> [StoredFile] {
        let sorted = files.sorted { a, b in
            r.bySize || r.count == nil ? (r.oldest ? a.length < b.length : a.length > b.length) : (r.oldest ? a.created < b.created : a.created > b.created)
        }
        return r.count.map { Array(sorted.prefix($0)) } ?? sorted
    }

    private static func walk(_ dir: URL, inside: String?, quiet: TimeInterval, into files: inout [StoredFile], progress: (String) -> Void) {
        if Task.isCancelled { return }
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey],
                                                                  options: [.skipsHiddenFiles])) ?? []
        for u in items {
            if (try? u.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { continue }
            if Inventory.isDir(u) {
                if skipNames.contains(u.lastPathComponent) || Inventory.isBundle(u) { continue }
                let everyday = dir.path == Rules.home.path && ["Desktop", "Downloads", "Documents", "Pictures", "Movies", "Music"].contains(u.lastPathComponent)
                walk(u, inside: inside ?? (everyday ? nil : Inventory.wholeKind(u)?.rawValue), quiet: quiet, into: &files, progress: progress)
            } else if Rules.skipReason(u, quiet: quiet) == nil, let f = StoredFile(u, inside: inside) {
                files.append(f)
                if files.count % 500 == 0 { progress("Looked at \(files.count) files…") }
            }
        }
    }

    // MARK: duplicates

    /// Files with exactly the same contents. Copies inside projects, photo sets and backups are left out: those need every file.
    private static func duplicates(_ files: [StoredFile], smallest: Int64, asked: Request?, progress: (String) -> Void) -> [[StoredFile]] {
        var seen = Set<String>()
        let candidates = files.filter { f in
            guard f.inside == nil, f.length >= smallest else { return false }
            // two names for the same file on the disk take up space only once
            guard let a = try? FileManager.default.attributesOfItem(atPath: f.url.path), let n = a[.systemFileNumber] as? NSNumber else { return false }
            return seen.insert("\(a[.systemNumber] ?? "") \(n)").inserted
        }
        let sameSize = Dictionary(grouping: candidates, by: \.length).values.filter { $0.count > 1 }
        var out: [[StoredFile]] = []
        for (i, set) in sameSize.enumerated() {
            if Task.isCancelled { return [] }
            progress("Comparing files… \(i + 1) of \(sameSize.count)")
            // the first bytes rule out most of them, so only real copies are read to the end
            for part in same(set, limit: 65_536) { out += same(part, limit: nil) }
        }
        func rank(_ f: StoredFile) -> Int { asked?.keepIn.map { p in f.url.deletingLastPathComponent().pathComponents.contains { $0.caseInsensitiveCompare(p) == .orderedSame } ? 0 : 1 } ?? 0 }
        func best(_ a: StoredFile, _ b: StoredFile) -> Bool {
            if rank(a) != rank(b) { return rank(a) < rank(b) }
            return asked?.keepNewest == true && a.created != b.created ? a.created > b.created : keepFirst(a, b)
        }
        return out.map { $0.sorted(by: best) }.sorted { extra($0) > extra($1) }
    }

    /// Exact copies by the first one's path, for a clean-up: one look is enough for all of them.
    static func copies(_ units: [OrgUnit]) -> [String: [OrgUnit]] {
        let sized = units.filter { $0.kind == .file }.compactMap { u in
            (try? u.url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { (u, $0) }
        }
        var out: [String: [OrgUnit]] = [:]
        // comparing huge files takes longer than looking at them twice
        for (size, set) in Dictionary(grouping: sized, by: \.1) where set.count > 1 && size > 0 && size < 300_000_000 {
            for limit in Dictionary(grouping: set.map(\.0), by: { hash($0.url, limit: 65_536) ?? $0.url.path }).values where limit.count > 1 {
                for same in Dictionary(grouping: limit, by: { size <= 65_536 ? "" : hash($0.url, limit: nil) ?? $0.url.path }).values where same.count > 1 {
                    // the one with a real name says the most
                    let first = same.first { !Rules.isJunk(Rules.baseStem($0.url)) } ?? same[0]
                    out[first.url.path] = same.filter { $0.id != first.id }
                }
            }
        }
        return out
    }

    private static func same(_ files: [StoredFile], limit: Int?) -> [[StoredFile]] {
        var by: [String: [StoredFile]] = [:]
        for f in files { if let h = hash(f.url, limit: limit) { by[h, default: []].append(f) } }
        return by.values.filter { $0.count > 1 }
    }

    /// nil when it can't be read to the end, so a file that only looks the same is never called a copy.
    private static func hash(_ u: URL, limit: Int?) -> String? {
        guard let h = try? FileHandle(forReadingFrom: u) else { return nil }
        defer { try? h.close() }
        var sha = SHA256()
        var left = limit ?? Int.max
        while left > 0 {
            if Task.isCancelled { return nil }
            var done = false, failed = false
            autoreleasepool {
                do {
                    guard let d = try h.read(upToCount: min(1 << 20, left)), !d.isEmpty else { done = true; return }
                    sha.update(data: d)
                    left -= d.count
                } catch { failed = true }
            }
            if failed { return nil }
            if done { break }
        }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Keep the one with a clean name, outside Downloads, that is oldest.
    static func keepFirst(_ a: StoredFile, _ b: StoredFile) -> Bool {
        func rank(_ f: StoredFile) -> (Int, Int, Date, String) {
            (Rx.has("(?i)( copy( \\d+)?|\\(\\d+\\)| \\d{1,2})$", Rules.baseStem(f.url)) ? 1 : 0, f.url.path.contains("/Downloads/") ? 1 : 0, f.created, f.id)
        }
        return rank(a) < rank(b)
    }

    /// The space a set would free if one copy stays.
    static func extra(_ set: [StoredFile]) -> Int64 { set.dropFirst().reduce(0) { $0 + $1.size } }

    // MARK: the Trash

    struct Trashed {
        var gone = Set<String>()
        var bytes: Int64 = 0
        var left = 0                // changed, missing or not allowed

        var words: String {
            "Moved \(gone.count) file\(gone.count == 1 ? "" : "s") (\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))) to the Trash. The space is free once you empty it."
                + (left > 0 ? " \(left) stayed because \(left == 1 ? "it" : "they") changed or couldn't be moved." : "")
        }
    }

    /// Moves the ticked files to the Trash. A file that changed since the scan stays, and so does the last copy of a set.
    static func trash(_ ticked: Set<String>, in report: StorageReport, move: (URL) throws -> Void) -> Trashed {
        var r = Trashed()
        func go(_ f: StoredFile) {
            guard f.unchanged, (try? move(f.url)) != nil else { r.left += 1; return }
            r.gone.insert(f.id)
            r.bytes += f.size
        }
        for f in report.installers + report.large + report.asked where ticked.contains(f.id) { go(f) }
        for set in report.duplicates {
            let chosen = set.filter { ticked.contains($0.id) }
            guard !chosen.isEmpty else { continue }
            if set.contains(where: { !ticked.contains($0.id) && $0.unchanged }) { chosen.forEach(go) } else { r.left += chosen.count }
        }
        return r
    }
}
