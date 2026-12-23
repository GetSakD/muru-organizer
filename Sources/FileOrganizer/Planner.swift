import Foundation
import AppKit
import UniformTypeIdentifiers

// MARK: - Planner: AI answers -> Type › Branch › file

enum Planner {
    static func normalize(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func matchCourse(_ answer: String, _ courses: [String]) -> String? {
        let a = answer.lowercased().trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty else { return nil }
        if let exact = courses.first(where: { $0.lowercased() == a }) { return exact }
        for c in courses {
            let code = c.split(separator: " ").prefix(2).joined(separator: " ").lowercased()
            if a.contains(code) || a.replacingOccurrences(of: " ", with: "").contains(code.replacingOccurrences(of: " ", with: "")) { return c }
        }
        return nil
    }

    /// The branch the AI picked, if it is a real one: a class, a branch from the list, or a folder the person's rules name.
    static func branchName(_ answer: String, courses: [String], rules: [String]) -> String {
        if let c = matchCourse(answer, courses) { return Rules.cleanName(c, maxLength: 60) }
        if let b = Taxonomy.branches.first(where: { normalize($0.name) == normalize(answer) }) { return b.name }
        let asked = Rules.cleanName(answer, maxLength: 60)
        return CustomRules.mention(asked, in: rules) && Taxonomy.type(asked) == nil && !CustomRules.isPlace(asked) ? Rules.titleCase(asked) : ""
    }

    /// Type › category inside the folder that is being organized.
    static func folder(_ root: URL, _ top: String, _ branch: String) -> URL {
        let d = root.appendingPathComponent(top)
        return branch.isEmpty || normalize(branch) == normalize(top) ? d : d.appendingPathComponent(branch)
    }

    static func build(root: URL, answers: [(OrgUnit, AIAnswer, Date)], courses: [String], rules: [String], into: String? = nil, keepNames: Bool = false, stay: Bool = false, byDate: Request.Period? = nil, loose: Bool = false, flat: Bool = false, naming: Request.Naming? = nil) -> [PlanItem] {
        let period = DateFormatter()
        period.locale = Locale(identifier: "en_US"); period.dateFormat = byDate == .year ? "yyyy" : "MMMM yyyy"
        var items: [PlanItem] = []
        // "Trip 1" is the oldest one
        var number: [String: Int] = [:]
        if naming != nil { for (i, a) in answers.filter({ !$0.0.isFolder }).sorted(by: { ($0.2, $0.0.url.lastPathComponent) < ($1.2, $1.0.url.lastPathComponent) }).enumerated() { number[a.0.url.path] = i + 1 } }
        for (u, a, date) in answers {
            if !rules.isEmpty && a.leaveAlone { continue }
            var unsure = a.confidence < 0.35 && a.typed == nil
            var top = Taxonomy.typeName(for: u)
            let asked = Rules.cleanName(a.folder, maxLength: 60)
            if CustomRules.asksFor(asked, in: rules) { top = Taxonomy.type(asked)?.name ?? Rules.titleCase(asked) }
            let ownFolder = Taxonomy.type(top) == nil
            var branch = unsure ? "" : branchName(a.branch, courses: courses, rules: rules)
            // the AI said School, but the title names the class
            if branch == "School", let c = matchCourse(a.title, courses) { branch = Rules.cleanName(c, maxLength: 60) }
            if let c = a.chosen { branch = c }
            // a folder the person asked for stays flat, unless their rules name what goes inside it
            if ownFolder && !CustomRules.mention(branch, in: rules) { branch = "" }
            if let into { top = Taxonomy.type(into)?.name ?? Rules.titleCase(into); branch = "" }       // they said where it goes
            if flat { branch = "" }
            if byDate != nil { branch = period.string(from: date) }
            let dest = stay ? u.url.deletingLastPathComponent() : loose ? root : folder(root, top, branch)
            if stay && u.isFolder { continue }
            // a folder can't move into itself (someone's own "Photos" folder that is one big shoot)
            if u.isFolder && (dest.path.lowercased() + "/").hasPrefix(u.url.path.lowercased() + "/") { continue }

            let stem = u.isFolder ? Taxonomy.withoutNumber(u.url.lastPathComponent) : Rules.baseStem(u.url)
            // "Guide.docx.pdf", or "Guide.docx 2026-02-01.pdf" from an older version
            let origStem = u.isFolder ? stem : Rules.withoutExt(Rx.replace("(?i)\\.(?:pdf|docx?|pptx?|xlsx?)(?= \\d{4}-\\d{2}-\\d{2})", in: stem, with: ""))
            let clean = Rules.titleCase(Rules.withoutExt(Rules.cleanName(a.title, maxLength: 80)))
            var title = clean
            if title.count < 3 || (!Rules.isJunk(origStem) && !Rules.keepsIdentity(original: origStem, title: title)) {
                title = Rules.isJunk(origStem) && title.count >= 3 ? title : Rules.titleCase(Rules.withoutExt(Rules.cleanName(origStem)))
            }
            if title.isEmpty { title = u.isFolder ? "Folder" : Rules.simpleTitle(for: u.url) }

            var note = unsure ? "AI wasn't sure what this is. Rename it here or untick it." : ""
            let name: String
            if let naming, !u.isFolder {
                let ext = Rules.fullExt(u.url), new = naming.name(Rules.baseStem(u.url), date: date, n: number[u.url.path] ?? 1)
                name = new == Rules.baseStem(u.url) ? u.url.lastPathComponent : ext.isEmpty ? new : "\(new).\(ext)"
            } else if keepNames && a.typed == nil {
                name = u.url.lastPathComponent
                if unsure { note = into == nil ? "AI wasn't sure what this is. Pick a category or untick it." : "" }
            } else if u.isFolder {
                name = a.typed ?? (Rules.isJunk(origStem) ? title : origStem)
                if note.isEmpty { note = "Whole \(u.kind.rawValue), moved as one piece. Nothing inside changes." }
            } else {
                let ext = Rules.fullExt(u.url)
                let sorted = Rules.finalFilename(title: clean, date: date, ext: "")
                if let typed = a.typed { name = ext.isEmpty ? typed : "\(typed).\(ext)" }
                // it already has the name it gets, or that name with the " 2" of a file that shares it
                else if Rx.replace(" \\d+$", in: stem, with: "") == sorted { name = u.url.lastPathComponent }
                else { name = Rules.finalFilename(title: title, date: date, ext: ext) }
                if !u.companions.isEmpty { note = "+ \(u.companions.count) companion file\(u.companions.count == 1 ? "" : "s") move with it" }
            }
            if keepNames && (into != nil || byDate != nil || loose) || stay { unsure = false; note = "" }          // nothing was guessed
            let item = PlanItem(unit: u, newName: name, suggested: name, destDir: dest, include: true, note: note, type: top, unsure: unsure, branch: branch,
                                why: branch.isEmpty || byDate != nil || loose ? "" : a.chosen != nil ? "you chose it" : a.why ?? "", canChoose: into == nil && !ownFolder && !stay && !loose && byDate == nil)
            if item.changes { items.append(item) }
        }
        // folder by folder, and by name inside each one
        let folders = Dictionary(grouping: items) { $0.destDir.path }
        return folders.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .flatMap { folders[$0]!.sorted { ($0.newName.lowercased(), $0.source.path) < ($1.newName.lowercased(), $1.source.path) } }
    }
}

// MARK: - MoveLog: the undo record of a cleanup that is still running

/// Every move is written down here before it happens, one line each, so a crash or a forced quit can still be undone.
/// The finished record in History replaces it.
final class MoveLog {
    private let url: URL
    private let handle: FileHandle
    private static func url(_ file: String, in dir: URL) -> URL { dir.appendingPathComponent(file + ".moving") }

    init(file: String, in dir: URL) throws {
        url = Self.url(file, in: dir)
        try Data().write(to: url)
        handle = try FileHandle(forWritingTo: url)
    }

    func add(_ step: RunRecord) throws {
        let end = try handle.offset()
        do { try handle.write(contentsOf: JSONEncoder().encode(step) + Data("\n".utf8)) } catch {
            // half a line would spoil the next one
            try? handle.truncate(atOffset: end)
            throw error
        }
    }

    func finish() {
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
    }

    /// Turns what an interrupted cleanup left behind into a normal record. Undo skips a move that was written down but never happened.
    static func recover(in dir: URL, save: (RunRecord) -> Bool) {
        let fm = FileManager.default
        for url in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where url.pathExtension == "moving" {
            let finished = fm.fileExists(atPath: url.deletingPathExtension().path)
            guard let data = try? Data(contentsOf: url) else { continue }
            // a line cut off by the crash doesn't decode, and its move never started
            let steps = data.split(separator: UInt8(ascii: "\n")).compactMap { try? JSONDecoder().decode(RunRecord.self, from: Data($0)) }
            if !finished, var rec = steps.first {
                rec.moves = steps.flatMap(\.moves)
                rec.createdFolders = steps.flatMap(\.createdFolders)
                guard save(rec) else { continue }
            }
            try? fm.removeItem(at: url)
        }
    }
}

// MARK: - Applier: does the moves, records everything for undo, decorates the tree

enum Applier {
    struct Result {
        var record: RunRecord
        var moved = 0
        var failed = 0
        var why: [String: Int] = [:]
        mutating func stays(_ reason: String) { failed += 1; why[reason, default: 0] += 1 }
        /// The reason most of them have.
        var reason: String { why.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? "" }
    }

    /// Moves nothing if the undo log can't be written. Call `log.finish()` once the record is saved.
    /// `from` is the folder the files are in, `root` the one they go to. That is the same folder in most cases.
    static func run(plan: [PlanItem], from: URL, root: URL, openLog: (String) throws -> MoveLog, tell: (Int) -> Void = { _ in }) throws -> (Result, MoveLog) {
        let fm = FileManager.default
        var number = Int(Date().timeIntervalSince1970)
        while fm.fileExists(atPath: Organizer.dataDir.appendingPathComponent("\(number).json").path) { number += 1 }      // two in the same second
        var rec = RunRecord(file: "\(number).json", date: Date(timeIntervalSince1970: Double(number)), folder: from.path,
                            moves: [], createdFolders: [], undone: false)
        let log = try openLog(rec.file)
        var res = Result(record: rec)
        var touchedParents: [String: String] = [:], numbers: [String: Int] = [:]

        for (n, item) in plan.enumerated() {
            tell(n)
            let src = item.source
            guard fm.fileExists(atPath: src.path) else { res.stays(Disk.gone); continue }
            // keep the original extension no matter what was typed
            var name = item.newStem
            let root = item.root ?? root
            guard !name.isEmpty else { res.stays("they have no name"); continue }
            let ext = item.unit.isFolder ? "" : Rules.fullExt(src)
            if !ext.isEmpty { name += "." + ext }
            if item.newName == src.lastPathComponent { name = item.newName }        // it keeps its name, to the letter

            var missing: [String] = []
            var p = item.destDir
            while !fm.fileExists(atPath: p.path) && p.path.hasPrefix(root.deletingLastPathComponent().path) { missing.append(p.path); p = p.deletingLastPathComponent() }
            do { try fm.createDirectory(at: item.destDir, withIntermediateDirectories: true) } catch { res.stays(Disk.reason(error)); continue }
            rec.createdFolders += missing

            let same = item.destDir.path + "/" + name.lowercased(), stays = item.destDir.path == src.deletingLastPathComponent().path
            let (target, number) = Rules.uniqueURL(folder: item.destDir, filename: name, current: src, after: stays ? 1 : numbers[same] ?? 1)
            numbers[same] = number
            if target.path == src.path { continue }
            var pairs = [(src, target)]
            let targetStem = item.unit.isFolder ? "" : String(target.lastPathComponent.dropLast(Rules.fullExt(src).count + 1))
            for c in item.unit.companions {
                pairs.append((c, item.destDir.appendingPathComponent(targetStem + "." + c.pathExtension.lowercased())))
            }
            if pairs.dropFirst().contains(where: { fm.fileExists(atPath: $0.1.path) }) { res.stays("something with the same name is already there"); continue }
            var step = rec
            step.moves = pairs.map { Move(from: $0.0.path, to: $0.1.path) }
            step.createdFolders = missing
            do { try log.add(step) } catch { res.stays(Disk.reason(error)); continue }
            var trouble: String?
            for (from, to) in pairs {
                do {
                    try Disk.move(from.path, to: to.path)        // never overwrites
                    rec.moves.append(Move(from: from.path, to: to.path))
                    if item.destDir.path != root.path { FinderLook.tag(to, type: item.type) }
                } catch { trouble = Disk.reason(error) }
            }
            if let trouble { res.stays(trouble) } else { res.moved += 1 }
            touchedParents[src.deletingLastPathComponent().path] = (item.from ?? from).path
        }

        // folders emptied by this cleanup go away (undo brings their files back and recreates them)
        var removed: [String] = []
        for (parent, from) in touchedParents.sorted(by: { $0.key.count > $1.key.count }) {
            var d = URL(fileURLWithPath: parent)
            while d.path.hasPrefix(from + "/") {
                guard let items = try? fm.contentsOfDirectory(atPath: d.path),
                      items.allSatisfy({ $0 == ".DS_Store" || $0 == "Icon\r" || $0 == ".localized" }) else { break }
                if (try? fm.removeItem(at: d)) != nil { removed.append(d.path) } else { break }
                d = d.deletingLastPathComponent()
            }
        }
        rec.removedFolders = removed
        if res.failed > 0 { removeEmpty(rec.createdFolders) }       // made for something that then couldn't move
        // the folders right inside each place that files went to
        var tops: [(url: URL, type: String)] = []
        for item in plan {
            let root = item.root ?? root, url = root.appendingPathComponent(item.type)
            if item.destDir.path != root.path, !tops.contains(where: { $0.url.path == url.path }) { tops.append((url, item.type)) }
        }
        rec.marked = tops.map(\.url).filter { Inventory.isDir($0) && !FinderLook.isOurs($0) && !rec.createdFolders.contains($0.path) }.map(\.path)
        for top in tops { FinderLook.decorate(top.url, type: top.type) }
        // the map described the numbered folders; once they are gone it has nothing to describe
        let left = (try? fm.contentsOfDirectory(atPath: from.path)) ?? []
        if !left.contains(where: Taxonomy.isOldNumbered) { try? fm.removeItem(at: from.appendingPathComponent(Taxonomy.oldMap)) }
        res.record = rec
        return (res, log)
    }

    static func removeEmpty(_ folders: [String]) {
        let fm = FileManager.default
        for d in folders.sorted(by: { $0.count > $1.count }) {
            if let items = try? fm.contentsOfDirectory(atPath: d), items.allSatisfy({ $0 == ".DS_Store" || $0 == "Icon\r" }) {
                try? fm.removeItem(atPath: d)
            }
        }
    }
}

// MARK: - Colors in Finder: tags + colored folder icons + the index file

enum FinderLook {
    static let tagKey = "com.apple.metadata:_kMDItemUserTags"
    static let markKey = "com.fileorganizer.folder"
    /// Tags this app adds, including the ones older versions used.
    static let ourTagNames: Set<String> = Set(Taxonomy.types.map(\.name))
        .union(["System", "School", "Creative", "Code and Tech", "Life Admin", "Work and Career", "Media and Reference", "Archive"])

    /// A top folder this app made or filled. Later cleanups leave it alone.
    static func isOurs(_ url: URL) -> Bool { getxattr(url.path, markKey, nil, 0, 0, XATTR_NOFOLLOW) >= 0 }
    static func unmark(_ url: URL) { removexattr(url.path, markKey, XATTR_NOFOLLOW) }
    static func mark(_ url: URL) { _ = setxattr(url.path, markKey, "1", 1, 0, XATTR_NOFOLLOW) }

    static func readTags(_ url: URL) -> [String] {
        let len = getxattr(url.path, tagKey, nil, 0, 0, XATTR_NOFOLLOW)
        guard len > 0 else { return [] }
        var data = Data(count: len)
        let n = data.withUnsafeMutableBytes { getxattr(url.path, tagKey, $0.baseAddress, len, 0, XATTR_NOFOLLOW) }
        guard n > 0 else { return [] }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String]) ?? []
    }

    static func writeTags(_ url: URL, _ tags: [String]) {
        guard let data = try? PropertyListSerialization.data(fromPropertyList: tags, format: .binary, options: 0) else { return }
        if tags.isEmpty { removexattr(url.path, tagKey, XATTR_NOFOLLOW); return }
        _ = data.withUnsafeBytes { setxattr(url.path, tagKey, $0.baseAddress, data.count, 0, XATTR_NOFOLLOW) }
    }

    /// Adds the type's color tag (e.g. "PDFs" in red). Keeps any tags you added yourself.
    static func tag(_ url: URL, type: String) {
        var tags = readTags(url).filter { !ourTagNames.contains($0.components(separatedBy: "\n")[0]) }
        if let t = Taxonomy.type(type) { tags.append("\(t.name)\n\(t.tagColor)") }
        writeTags(url, tags)
    }

    static func removeOurTags(_ url: URL) {
        let tags = readTags(url)
        let kept = tags.filter { !ourTagNames.contains($0.components(separatedBy: "\n")[0]) }
        if kept.count != tags.count { writeTags(url, kept) }
    }

    /// Colored folder icon with a symbol on it.
    static func icon(color: NSColor, symbol: String, light: Bool) -> NSImage {
        let size = NSSize(width: 512, height: 512)
        let img = NSImage(size: size)
        img.lockFocus()
        let base = NSWorkspace.shared.icon(for: .folder)
        base.size = size
        base.draw(in: NSRect(origin: .zero, size: size))
        (light ? color.withAlphaComponent(0.55) : color.withAlphaComponent(0.85)).set()
        NSRect(origin: .zero, size: size).fill(using: .sourceAtop)
        if let sym = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 150, weight: .semibold)) {
            let tinted = NSImage(size: sym.size)
            tinted.lockFocus()
            sym.draw(in: NSRect(origin: .zero, size: sym.size))
            NSColor.white.withAlphaComponent(0.92).set()
            NSRect(origin: .zero, size: sym.size).fill(using: .sourceAtop)
            tinted.unlockFocus()
            let r = NSRect(x: (size.width - sym.size.width) / 2, y: (size.height - sym.size.height) / 2 - 30,
                           width: sym.size.width, height: sym.size.height)
            tinted.draw(in: r)
        }
        img.unlockFocus()
        return img
    }

    /// Marks a top folder as ours and gives it a colored icon. Icons you set yourself are never replaced.
    static func decorate(_ dir: URL, type: String) {
        guard Inventory.isDir(dir) else { return }
        mark(dir)
        tag(dir, type: type)
        guard !FileManager.default.fileExists(atPath: dir.appendingPathComponent("Icon\r").path) else { return }
        let t = Taxonomy.type(type)
        NSWorkspace.shared.setIcon(icon(color: t?.color ?? .systemGray, symbol: t?.symbol ?? "folder.fill", light: false),
                                   forFile: dir.path, options: [])
    }
}
