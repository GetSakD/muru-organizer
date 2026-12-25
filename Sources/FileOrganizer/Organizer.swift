import Foundation
import IOKit
import IOKit.ps
import AppKit
import SwiftUI

/// One proposed change, shown in the review before anything happens.
struct PlanItem: Identifiable {
    let id = UUID()
    let unit: OrgUnit
    var newName: String          // editable
    let suggested: String        // the name before anyone edited it
    var destDir: URL             // folder it goes into
    var include: Bool
    var note: String
    var type: String
    var unsure: Bool
    var branch = ""              // its category, "" for none
    var why = ""                 // the reason for its category
    var canChoose = true         // false when a rule or a request already said where it goes
    var chosen: String? = nil    // the category picked in this review
    var given = false            // they said this name in their request
    var root: URL? = nil         // the place it goes to and the folder it's from, if a plan has several
    var from: URL? = nil
    var source: URL { unit.url }
    /// The new name, cleaned up and without the extension.
    var newStem: String {
        var name = newName.trimmingCharacters(in: .whitespaces)
        let ext = unit.isFolder ? "" : Rules.fullExt(source)
        if !ext.isEmpty, name.lowercased().hasSuffix("." + ext) { name = String(name.dropLast(ext.count + 1)) }
        return Rules.cleanName(name, maxLength: 140)
    }
    var changes: Bool { source.deletingLastPathComponent().path != destDir.path || source.lastPathComponent != newName }
}

struct Move: Codable { let from: String; let to: String }

struct RunRecord: Codable, Identifiable {
    var id: String { file }
    let file: String
    let date: Date
    let folder: String
    var moves: [Move]
    var createdFolders: [String]
    var undone: Bool
    var restored: [String]? = nil
    var removedFolders: [String]? = nil
    var marked: [String]? = nil          // folders that were already there and became ours in this cleanup

    func isRestored(_ m: Move) -> Bool { undone || (restored ?? []).contains(m.to) }
    var byFolder: [FolderGroup] {
        Dictionary(grouping: moves, by: { ($0.to as NSString).deletingLastPathComponent })
            .map { FolderGroup(folder: $0.key, moves: $0.value) }
            .sorted { $0.folder.localizedStandardCompare($1.folder) == .orderedAscending }
    }
}

struct FolderGroup: Identifiable {
    let folder: String
    let moves: [Move]
    var id: String { folder }
}

enum Phase: Equatable {
    case idle, scanning, review, applying
    case done(String)
}

@MainActor
final class Organizer: ObservableObject {
    @Published var phase: Phase = .idle
    @Published var plan: [PlanItem] = []
    @Published var progress: Double = 0
    @Published var current = ""
    @Published var found = 0
    @Published private(set) var asked = ""          // what a typed request was understood as
    @Published var askProblem = ""
    @Published var known = 0          // how many of them it remembers
    @Published var byName = 0         // how many were sorted without opening them
    @Published var minutesLeft: Int?
    @Published private(set) var remembered = 0
    @Published var history: [RunRecord] = []
    @Published var lastRun: RunRecord?
    @Published private(set) var didMove = false       // the last clean-up changed something
    @Published var section: SidebarItem? = .cleanUp
    @Published var openRun: String?
    @Published var place = Place.standard[0]        // the folder picked on the Clean Up page
    private(set) var target = Rules.home.appendingPathComponent("Desktop")       // where the files of the plan go: the same folder, unless they move to another place
    @Published var root: URL = Rules.home.appendingPathComponent("Desktop")

    @Published var coursesText = UserDefaults.standard.string(forKey: "courses") ?? "" {
        didSet { UserDefaults.standard.set(coursesText, forKey: "courses") }
    }
    @Published private(set) var rules = UserDefaults.standard.stringArray(forKey: "rules") ?? [] {
        didSet { UserDefaults.standard.set(rules, forKey: "rules") }
    }
    /// Also sort what earlier cleanups already put away (for when the rules changed).
    @Published var redo = false
    @Published var reviewFirst = UserDefaults.standard.object(forKey: "reviewFirst") as? Bool ?? true {
        didSet { UserDefaults.standard.set(reviewFirst, forKey: "reviewFirst") }
    }
    /// Open up your own folders and re-sort what's inside (projects, shoots, models, apps always stay whole).
    @Published var openFolders = UserDefaults.standard.object(forKey: "openFolders") as? Bool ?? true {
        didSet { UserDefaults.standard.set(openFolders, forKey: "openFolders") }
    }

    var isBusy: Bool {
        switch phase {
        case .scanning, .review, .applying: return true
        case .idle, .done: return false
        }
    }

    let ai = AIEngine()
    private let memory: Memory
    private var scanTask: Task<Void, Never>?

    static let dataDir: URL = {
        let d = Rules.home.appendingPathComponent("Applications/File Organizer/History", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    var courses: [String] {
        coursesText.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    func addRule(_ text: String) {
        let r = CustomRules.tidy(text)
        if !r.isEmpty && !rules.contains(r) { rules.append(r) }
    }
    func removeRule(_ r: String) { rules.removeAll { $0 == r } }

    func saveMemory() { memory.save() }
    func forgetFiles() { memory.forgetAll(); remembered = 0 }

    init(prepareAI: Bool = true) {
        MoveLog.recover(in: Self.dataDir, save: { Self.saveRecord($0) })
        let runs = Self.readHistory()
        memory = Memory(history: runs)
        history = runs
        remembered = memory.count
        if prepareAI {
            Quit.org = self
            Task { await ai.prepare() }
            Task { await watchForNewFiles() }       // also while the window is closed
        }
    }

    // MARK: - Scan

    func startScan(folder: URL) {
        scanTask = Task {
            await scan(folder: folder)
            if case .review = phase, !reviewFirst { await apply() }
        }
    }

    /// The files that fit a request, before the AI has a look, and what to say about ones that can't be sorted right now.
    nonisolated static func fitting(_ r: Request, in folder: URL, openFolders: Bool) async -> ([URL], String?) {
        await Task.detached {
            let all = r.scan(folder, openFolders: openFolders)
            func skipped(_ why: (String) -> Bool) -> Int { r.pick(from: all.skipped.filter { why($0.1) }.map { OrgUnit(url: $0.0, kind: .file) }, in: folder).count }
            let cloud = skipped { $0 == Rules.inCloud }, busy = skipped { $0.hasPrefix("changed") }
            var later: [String] = []
            if cloud > 0 { later.append("\(cloud) more \(cloud == 1 ? "is" : "are") only in iCloud. Download \(cloud == 1 ? "it" : "them") in Finder first.") }
            if busy > 0 { later.append("\(busy) more \(busy == 1 ? "was" : "were") saved a few seconds ago. Ask again in a moment.") }
            return (all.units.map(\.url), later.isEmpty ? nil : later.joined(separator: " "))
        }.value
    }

    // MARK: - Finding files

    /// What someone is looking for and the files that fit.
    @Published private(set) var lookup: Lookup?
    private var looking: Task<Void, Never>?

    /// Shows what fits right away. If no name fits, the AI thinks of other words for it: "the thing I signed for my apartment" is a lease.
    func find(_ r: Request) {
        askProblem = ""
        looking?.cancel()
        looking = Task { await look(r) }
    }

    /// Shows a file in Finder. The window sets this.
    var reveal: (URL) -> Void = { _ in }
    func closeLookup() { looking?.cancel(); lookup = nil }
    /// Waits for the search that is running.
    func lookupDone() async { await looking?.value }

    private func look(_ r: Request) async {
        lookup = Lookup(request: r, hits: [], guessing: true)
        let all = memory.all
        let hits = await Task.detached { Lookup.search(r, memory: all, more: Spotlight.search) }.value
        guard !Task.isCancelled else { return }
        var now = Lookup(request: r, hits: Array(hits.prefix(Lookup.most)), total: hits.count)
        now.guessing = !r.about.isEmpty && !now.isSure && ai.isReady && !isBusy
        lookup = now
        guard now.guessing else { return }
        await stopPreparing()
        let words = (try? await ai.ask(Lookup.prompt(r), images: [], maxTokens: 80)).map(Lookup.parse) ?? []
        let more = words.isEmpty ? [] : await Task.detached { Lookup.guess(r, words, memory: all, more: Spotlight.search) }.value
        guard !Task.isCancelled else { return }
        let have = Set(hits.map(\.id))
        now.hits += more.filter { !have.contains($0.id) }
        now.total = max(now.total, now.hits.count)
        now.guessed = words
        now.guessing = false
        lookup = now
    }

    /// The last thing they asked for, so "do the same for Downloads" works.
    private var lastAsk: Request?
    /// "Do the same for Downloads"
    func understood(_ text: String) -> Request {
        if let lastAsk, let what = Request.same(text), let r = Dialog.corrected(lastAsk, by: what) { return r }
        return Request(Request.withFolder(text, near: place.url))
    }

    /// The folder a request names. A folder inside the one on the screen is only for that request, so "in here" stays what it was.
    func visit(_ folder: URL) {
        let standard = Place.standard.contains { $0.url.path == folder.path }
        if standard || !folder.path.hasPrefix(place.url.path + "/") { place = Place(folder) }
    }

    /// Does what someone typed. Always shows the review, because words can be misunderstood.
    func ask(_ steps: [Request]) {
        let current = place.url
        askProblem = ""
        guard let first = steps.first else { return }
        if steps.count == 1, let cant = first.cant, first.isEmpty, first.action != .storage { askProblem = cant; return }
        lastAsk = steps.count == 1 ? first : nil
        scanTask = Task {
            var todo: [(URL, Request)] = [], problems: [String] = []
            for var r in steps {
                if let cant = r.cant, r.isEmpty, r.action != .storage { problems.append(cant); continue }
                guard let folder = await Task.detached(operation: { r.folder(current: current) }).value else {
                    problems.append("I couldn't find a folder called \(r.place ?? "")." + (steps.count == 1 ? " Pick it in the message box, then ask again without the folder name." : ""))
                    continue
                }
                if r.action == .storage { todo.append((folder, r)); continue }
                // "from Trip into Vacation": out of Trip, and not into a folder in it
                if r.takenOut, r.to == nil, r.into != nil, Request.spellings(current).contains(where: { folder.path.hasPrefix($0 + "/") }), current.path != Rules.home.path { r.to = current.path }
                do { todo.append((folder, try await Task.detached { try r.aimed(from: folder) }.value)) }
                catch Request.Trouble.text(let why) { problems.append(why) } catch {}
            }
            guard let start = todo.first(where: { $0.1.action != .storage })?.0 ?? todo.first?.0 else { askProblem = problems.joined(separator: " "); return }
            if steps.count == 1 { visit(start) }
            await scan(todo, in: start, problems: problems)
        }
    }

    // MARK: - Getting new files ready

    /// New files are named and sorted in memory while the app is open, so a cleanup of them is quick. This never moves anything.
    @Published var prepareAhead = UserDefaults.standard.object(forKey: "prepareAhead") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(prepareAhead, forKey: "prepareAhead")
            if !prepareAhead { preparing?.cancel(); ready = [] }
        }
    }
    struct Ready: Identifiable { let place: Place; let count: Int; var id: String { place.id } }
    @Published private(set) var ready: [Ready] = []
    private var preparing: Task<Void, Never>?
    private var lastUsed = Date()

    /// Looks for new files a minute after the app opens and then every 10 minutes.
    func watchForNewFiles() async {
        try? await Task.sleep(for: .seconds(60))
        while !Task.isCancelled {
            if prepareAhead && !isBusy && ai.kind == .qwen && Self.hasPowerToSpare && Date().timeIntervalSince(lastUsed) > 60 {
                let t = Task { await prepareNewFiles() }
                preparing = t
                await t.value
            }
            try? await Task.sleep(for: .seconds(600))
        }
    }

    /// The person is doing something, so the AI is theirs.
    func stopPreparing() async {
        lastUsed = Date()
        preparing?.cancel()
        await preparing?.value
    }

    /// Only folders that were organized before: macOS already lets the app in there, and the person wants them tidy.
    private var tidyFolders: [URL] {
        let all = Set(history.filter { !$0.undone }.prefix(20).map(\.folder)).filter { FileManager.default.fileExists(atPath: $0) }
        return all.filter { f in !all.contains { f != $0 && f.hasPrefix($0 + "/") } }.sorted().map { URL(fileURLWithPath: $0) }
    }

    func prepareNewFiles() async {
        var list: [Ready] = []
        let open = openFolders, courseList = courses, (leave, ruleList) = CustomRules.kinds(rules)
        for folder in tidyFolders {
            let units = await Task.detached(priority: .background) { Inventory.scan(folder, openFolders: open).units.filter { u in leave.allSatisfy { $0.fits(u) } } }.value
            if Task.isCancelled { return }
            let got = await settle(await answer(units, in: folder, courses: courseList, rules: ruleList, inside: false, background: true), courses: courseList, rules: ruleList)
            let n = await Task.detached { Planner.build(root: folder, answers: got, courses: courseList, rules: ruleList).count }.value
            if Task.isCancelled { return }
            if n > 0 { list.append(Ready(place: Place(folder), count: n)) }
        }
        ready = list
        remembered = memory.count
    }

    /// Plugged in, cool, not saving power, and with the lid open: a closed Mac may be in a bag, where it gets too hot.
    nonisolated static var hasPowerToSpare: Bool {
        let info = ProcessInfo.processInfo
        guard !info.isLowPowerModeEnabled, info.thermalState == .nominal, !lidIsClosed else { return false }
        guard let power = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return true }
        return IOPSGetProvidingPowerSourceType(power)?.takeUnretainedValue() as String? != "Battery Power"
    }

    nonisolated private static var lidIsClosed: Bool {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        defer { IOObjectRelease(s) }
        return IORegistryEntryCreateCFProperty(s, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool ?? false
    }

    /// Waits for the scan that is running.
    func scanDone() async { await scanTask?.value }

    /// macOS says the Mac is hot and slows it down. Going on would make it hotter and gain nothing.
    nonisolated static var isHot: Bool { [.serious, .critical].contains(ProcessInfo.processInfo.thermalState) }

    /// What the plan puts in the Trash, and which of those are ticked.
    @Published private(set) var trash = StorageReport()
    @Published var trashTicked: Set<String> = []
    /// Parts of a request that found nothing or can't be done, in full sentences.
    private(set) var problems: [String] = []
    /// The tests use a folder of their own.
    var toTrash: @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    /// Fills `plan`. Nothing moves.
    func scan(folder: URL, extraRules: [String] = [], request: Request? = nil) async {
        await scan([(folder, request)], in: folder, extraRules: extraRules)
    }

    /// One plan for all the steps. A file belongs to the first step that is about it, and "everything else" is what no step before it took.
    func scan(_ steps: [(URL, Request?)], in folder: URL, extraRules: [String] = [], problems found: [String] = []) async {
        root = folder
        target = folder
        closeLookup()
        plan = []; progress = 0; self.found = 0; known = 0; byName = 0; minutesLeft = nil; current = ""
        trash = StorageReport(); trashTicked = []; problems = found
        sets = steps.compactMap { $0.1 }.filter { !$0.about.isEmpty && $0.category == nil }.map { $0.about.components(separatedBy: " or ") }
        topics = sets.flatMap { $0 }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        phase = .scanning; didMove = false
        await stopPreparing()
        let several = steps.count > 1
        asked = steps.compactMap { f, r in r.map { several ? $0.line(in: f.lastPathComponent) : $0.summary(in: f.lastPathComponent) } }.joined(separator: "\n")
        askProblem = ""
        memory.learnFromFinder(in: folder)
        lessons = memory.corrected.suffix(12).map { "\"\($0.typed ?? $0.answer.title)\" goes in \($0.chosen!)" }

        // what goes to the Trash isn't moved first
        for (from, r) in steps { if let r, r.action == .storage { await findTrash(r, in: from); if Task.isCancelled { phase = .idle; return } } }
        var taken = trashTicked, named = Set<String>(), items: [PlanItem] = [], last = "", targets: [URL] = []
        for (from, r) in steps where r?.action != .storage {
            guard let (now, about, to, why) = await planned(r, in: from, extraRules: extraRules, without: r?.rest == true ? taken.union(named) : taken) else { phase = .idle; return }
            let onlyNames = r.map { $0.stay && $0.naming != nil } ?? false
            if let why { last = why; problems.append(several ? "This part has nothing to do: “\(r?.line(in: from.lastPathComponent) ?? "Everything")”. \(why.components(separatedBy: "\n")[0])" : why) }
            targets.append(to)
            for p in now {
                // "put them in Prints" and "name them by date" are about the same files, whichever comes first
                if let i = items.firstIndex(where: { $0.source.path == p.source.path }) {
                    if onlyNames { items[i].newName = p.newName; items[i].note = p.note }
                    else if named.contains(p.source.path) { let name = items[i].newName; items[i] = p; items[i].newName = name }
                } else { items.append(p) }
            }
            if onlyNames { named.formUnion(about) } else { taken.formUnion(about) }
        }
        if let to = targets.first, targets.allSatisfy({ $0.path == to.path }) { target = to }
        plan = items.map { var p = $0; if p.root?.path == target.path && !several { (p.root, p.from) = (nil, nil) }; return p }
        progress = 1; current = ""
        if !plan.isEmpty || !trashTicked.isEmpty { phase = .review; return }
        phase = .done(several ? problems.joined(separator: " ") : last.isEmpty ? "Those files are already in the right place." : last)
        if !several { problems = [] }
    }

    /// Copies, or files they described exactly.
    private func findTrash(_ r: Request, in folder: URL) async {
        let name = Place(folder).name
        guard r.toTrash, r.clutter != [.large] else { problems.append("\(r.line(in: name)): ask for that on its own, and I'll show them on the Storage page."); return }
        current = "\(r.clutterText(in: name))…"
        guard let got = await Task.detached(operation: { StorageScan.run(folder, asked: r) }).value else { return }
        if got.isEmpty { problems.append(got.words(r, in: name, ticked: [])); return }
        // a file is in one list only
        let had = Set(trash.all.map(\.id))
        trash.duplicates += got.duplicates.filter { set in !set.contains { had.contains($0.id) } }
        trash.installers += got.installers.filter { !had.contains($0.id) }
        trash.asked += got.asked.filter { !had.contains($0.id) }
        trashTicked = trash.spare
    }

    /// The part of the plan for one step, the files it is about, the place they go to, and why there is nothing if there is nothing. nil if it was cancelled.
    private func planned(_ request: Request?, in folder: URL, extraRules: [String], without taken: Set<String>) async -> (items: [PlanItem], about: [String], to: URL, why: String?)? {
        let open = openFolders, courseList = courses
        let onlyNames = request.map { $0.stay && $0.naming != nil } ?? false
        // "leave zip files alone" needs no AI. Someone who asks for zip files now wants them sorted after all
        let (off, ruleList) = CustomRules.kinds(rules + extraRules)
        let leave = request?.kinds == nil ? off : []
        // someone asking for certain files means the sorted ones too
        let again = redo || request.map { $0.needsPick || !$0.fileNames.isEmpty || $0.into != nil || $0.kinds != nil || $0.stay || $0.to != nil || !$0.inName.isEmpty || !$0.nameStart.isEmpty || $0.count != nil || $0.bigger != nil || $0.smaller != nil } ?? false
        current = "Looking through \(folder.lastPathComponent)…"
        let not = onlyNames ? trashTicked : taken      // a rename can be about files an earlier step moves
        let units = await Task.detached {
            (request?.scan(folder, openFolders: open, redo: again) ?? Inventory.scan(folder, openFolders: open, redo: again)).units
                .filter { u in leave.allSatisfy { $0.fits(u) } && !not.contains(u.url.path) }
                .sorted { ($0.isFolder ? 0 : 1) < ($1.isFolder ? 0 : 1) }
        }.value
        found += units.count
        // "the ones about my old job" needs to know what's inside
        let inside = request.map { !$0.about.isEmpty && $0.category == nil || !$0.notAbout.isEmpty && $0.notCategory == nil } ?? false
        // "put the STL files together" with the names they have: there is nothing to find out
        let simple = request?.newName != nil || request.map { ($0.into != nil || $0.byDate != nil || $0.loose == true || $0.stay && $0.naming != nil) && $0.keepNames && !$0.needsPick } ?? false && ruleList.isEmpty
        var answers = simple ? units.map { ($0, AIAnswer(confidence: 1), Self.date(of: $0)) }
            : await answer(units, in: folder, courses: courseList, rules: ruleList, inside: inside)
        remembered = memory.count
        if Task.isCancelled { return nil }
        if !simple { answers = await settle(answers, courses: courseList, rules: ruleList) }
        if let request, let name = request.newName {
            if answers.count > 1 {
                return ([], [], folder, "\(answers.count) files have “\(request.fileName)” in their name. Tell me the whole name of the one you mean.")
            }
            for i in answers.indices { answers[i].1.typed = name }
        }
        if let request, request.needsPick {
            guard let picked = await pick(request, from: answers, courses: courseList) else {
                return Task.isCancelled ? nil : ([], [], folder, "The AI couldn't tell which files you meant. Try again, or say it another way.")
            }
            answers = picked
        }
        let final = answers
        let to = request?.to.map { URL(fileURLWithPath: $0) } ?? folder, loose = request?.loose ?? false
        var items = await Task.detached { Planner.build(root: to, answers: final, courses: courseList, rules: ruleList, into: request?.into, keepNames: request?.keepNames ?? false, stay: request?.stay ?? false, byDate: request?.byDate, loose: loose, flat: request?.flat ?? false, naming: request?.naming) }.value
        for i in items.indices { (items[i].root, items[i].from) = (to, folder); if request?.newName != nil { items[i].given = true } }
        if Task.isCancelled { return nil }
        let why = !items.isEmpty ? nil : request == nil ? "Nothing to organize here. It's already tidy."
            : answers.isEmpty ? "I didn't find any files like that.\nI looked for: \(request?.files(in: folder.lastPathComponent) ?? "")." : "Those files are already in the right place."
        return (items, answers.map(\.0.url.path), to, why)
    }

    /// An answer for every item: remembered, from the name, or from looking inside. It remembers each one right away, so a
    /// scan that is stopped loses nothing. In the background it shows nothing on screen.
    private func answer(_ units: [OrgUnit], in folder: URL, courses courseList: [String], rules ruleList: [String], inside: Bool,
                        background: Bool = false) async -> [(OrgUnit, AIAnswer, Date)] {
        func show(_ change: () -> Void) { if !background { change() } }
        var stopped: Bool { Task.isCancelled || (background && !Self.hasPowerToSpare) }
        /// Waits while the Mac is hot, and then says if the scan was stopped.
        func rested() async -> Bool {
            if Self.isHot && !stopped {
                let t0 = Date()
                show { current = "Your Mac is hot, so this waits until it has cooled down…"; minutesLeft = nil }
                repeat { try? await Task.sleep(for: .seconds(5)) } while Self.isHot && !stopped
                ScanLog.note(String(format: "waited %.0fs for the Mac to cool down", Date().timeIntervalSince(t0)))
            }
            return !stopped
        }
        ScanLog.on = !background
        defer { ScanLog.on = true }
        var answers: [(OrgUnit, AIAnswer, Date)] = []

        // 1. anything it remembers is sorted right away: no reading, no AI
        let key = Memory.digest((ruleList + ["|"] + courseList).joined(separator: "\n"))
        let standIn = ai.kind == .apple || ai.kind == .ollama
        let dates = await Task.detached { units.parallel(Self.date) }.value
        var todo: [OrgUnit] = [], resort: [(OrgUnit, Memory.Entry)] = [], check: [(OrgUnit, Memory.Entry, AIAnswer)] = []
        for (u, date) in zip(units, dates) {
            var entry = memory.find(u.url, isFolder: u.isFolder)
            if entry?.backup == true && !standIn { entry = nil }       // Qwen can do better now
            if inside && entry?.unopened == true { entry = nil }
            if let a = entry?.answer(for: key) {
                answers.append((u, a, date))
            } else if let quick = Self.quickAnswer(u, rules: ruleList) {
                memory.store(u.url, isFolder: false, quick, rules: key)
                answers.append((u, entry?.named(quick) ?? quick, date))
            } else if let e = entry, let a = e.withoutRules(courses: courseList) {
                if ruleList.isEmpty {                   // a rule or class is gone, so there is nothing to ask
                    memory.store(u.url, isFolder: u.isFolder, a, rules: key, backup: e.backup, unopened: e.unopened)
                    answers.append((u, e.named(a), date))
                } else { check.append((u, e, a)) }
            } else if let entry { resort.append((u, entry)) } else { todo.append(u) }
        }
        let knew = units.count - todo.count
        show { known = knew }
        var done = answers.count
        show { progress = Double(done) / Double(max(units.count, 1)) }
        ScanLog.start(folder: folder, items: units.count, model: ai.choice.label)

        // 2. files with a good name are sorted by it, without opening them. A clear sign ("invoice", "worksheet") settles it
        //    right away; the AI gets the other names, 25 at a time, and the ones it isn't sure about are opened after all
        var named: [Named] = [], ask: [Named] = []
        if !inside {
            let all = todo
            named = await Task.detached { all.parallel(Named.init).compactMap { $0 } }.value
            let ids = Set(named.map(\.unit.id))
            todo.removeAll { ids.contains($0.id) }
        }
        var unopened = 0
        func keep(_ n: Named, _ branch: String, confidence: Double, folder: String = "", leaveAlone: Bool = false) {
            let a = AIAnswer(title: n.title, branch: branch, folder: folder, leaveAlone: leaveAlone, confidence: confidence)
            memory.store(n.unit.url, isFolder: false, a, rules: key, hint: n.site, backup: ai.kind != .qwen && ai.ollamaOnly == nil && confidence < 1, unopened: true)
            answers.append((n.unit, a, Self.date(of: n.unit)))
            done += 1
            unopened += 1
            show { byName = unopened }
        }
        // the files that have to be opened anyway are read while the AI loads and sorts the names
        let desk = Desk(), early = todo
        let reading = Task.detached(priority: .utility) {
            for batch in Self.makeBatches(Clusterer.group(early)).prefix(8) {
                if Task.isCancelled || Self.isHot { return }
                await desk.read(batch.map { $0[0] })
            }
        }
        defer { reading.cancel() }
        if !todo.isEmpty || !resort.isEmpty || !check.isEmpty || (!named.isEmpty && !ruleList.isEmpty) || named.contains(where: { $0.branch == nil }) {
            show { current = "Getting the AI ready…" }
            if !todo.isEmpty { Task.detached { Reader.warmUp() } }
            await ai.ready()
        }
        let backup = ai.kind != .qwen && ai.ollamaOnly == nil

        // the rules changed: the AI only looks again at the files that a rule could be about
        if !check.isEmpty {
            show { current = "Applying your rules to files it already knows…" }
            let hits = await ruled(check.map { line($0.0, $0.2.title, $0.2.branch) }, by: ruleList, goOn: rested)
            for (i, (u, e, a)) in check.enumerated() {
                if hits.contains(i) { resort.append((u, e)); continue }
                memory.store(u.url, isFolder: u.isFolder, a, rules: key, backup: e.backup, unopened: e.unopened)
                answers.append((u, e.named(a), Self.date(of: u)))
                done += 1
            }
            memory.save(soon: true)
            show { progress = Double(done) / Double(max(units.count, 1)) }
        }
        var toRule: [Named] = []
        if !ruleList.isEmpty && !named.isEmpty {
            show { current = "Checking your rules…" }
            let hits = await ruled(named.map { $0.line + " | " + $0.unit.url.lastPathComponent }, by: ruleList, goOn: rested)
            toRule = named.indices.filter(hits.contains).map { named[$0] }
            named = named.indices.filter { !hits.contains($0) }.map { named[$0] }
        }
        for n in named { if let b = n.branch { keep(n, b, confidence: 1) } else { ask.append(n) } }
        let clear = unopened
        show { progress = Double(done) / Double(max(units.count, 1)) }

        var different = 0
        for (list, withRules) in [(ask, false), (toRule, true)] {
            let groups = Dictionary(grouping: list, by: \.pattern).values.sorted { $0[0].unit.url.path < $1[0].unit.url.path }
            let size = withRules ? 12 : Names.batchSize
            different += groups.count
            for start in stride(from: 0, to: groups.count, by: size) {
                guard await rested() else { break }
                let part = Array(groups[start..<min(start + size, groups.count)])
                show { current = "Sorting by name: " + part.prefix(3).map(\.[0].title).joined(separator: ", ") + "…" }
                let t0 = Date()
                var got: [Int: AIAnswer]
                if withRules {
                    got = await askBatch(part.map { Self.unopened($0[0], root: folder) }, courses: courseList, rules: ruleList)
                    got = got.filter { $0.value.confidence >= 0.5 || $0.value.leaveAlone }
                } else {
                    got = await askNames(part.map(\.[0].line), courses: courseList).mapValues { AIAnswer(branch: $0, confidence: 0.8) }
                }
                for (i, group) in part.enumerated() {
                    if let a = got[i], group[0].believes(a) { for n in group { keep(n, a.branch, confidence: a.confidence, folder: a.folder, leaveAlone: a.leaveAlone) } }
                    else { todo += group.map(\.unit) }
                }
                ScanLog.batch("names \(start / size + 1)\(withRules ? " with rules" : "")", size: part.reduce(0) { $0 + $1.count }, seconds: Date().timeIntervalSince(t0), images: 0, waited: 0, speed: ai.lastSpeed)
                memory.save(soon: true)
                show { progress = Double(done) / Double(max(units.count, 1)) }
            }
        }
        // what it remembers and a rule could be about, without opening the files
        for start in stride(from: 0, to: resort.count, by: 12) {
            guard await rested() else { break }
            let part = Array(resort[start..<min(start + 12, resort.count)])
            show { current = "Applying your rules to files it already knows…" }
            let t0 = Date()
            let got = await askBatch(part.map { Self.recall($0.0, $0.1, root: folder) }, courses: courseList, rules: ruleList)
            for (i, (u, e)) in part.enumerated() {
                var a = e.answer
                if let new = got[i] {
                    if new.confidence >= 0.35 { a.branch = new.branch }
                    a.folder = new.folder
                    a.leaveAlone = new.leaveAlone
                    memory.store(u.url, isFolder: u.isFolder, a, rules: key, backup: backup, unopened: e.unopened)
                }
                answers.append((u, e.named(a), Self.date(of: u)))
            }
            ScanLog.batch("remembered \(start / 12 + 1)", size: part.count, seconds: Date().timeIntervalSince(t0), images: 0, waited: 0, speed: ai.lastSpeed)
            memory.save(soon: true)
            done += part.count
            show { progress = Double(done) / Double(max(units.count, 1)) }
        }
        // 3. the rest is opened. Look-alike photos and numbered series become one set each
        show { current = "Grouping look-alike files…" }
        let todoList = todo
        let twins = await Task.detached { StorageScan.copies(todoList) }.value
        let again = Set(twins.values.joined().map(\.id))
        let work = await Task.detached { Clusterer.group(todoList.filter { !again.contains($0.id) }) }.value
        // batches: up to 6 documents or 3 pictures per AI request; the next two batches are read while the AI works
        let batches = Self.makeBatches(work)
        ScanLog.note("\(knew) remembered or known by type (\(resort.count) asked again for new rules), \(clear) clear from the name, "
            + "\(unopened - clear) sorted by the AI from the name (\(different) different names), \(todo.count) opened, \(again.count) of them exact copies, \(work.count) after grouping look-alikes, \(batches.count) batches")
        var ahead: [Task<[Prepared], Never>] = []
        let opening = Date(), before = done
        defer { ahead.forEach { $0.cancel() } }
        for (bi, batch) in batches.enumerated() {
            guard await rested() else { break }
            let start = Date()
            while ahead.count < 3 && bi + ahead.count < batches.count {
                let b = batches[bi + ahead.count]
                ahead.append(Task { await Self.prepareAll(b, root: folder, desk: desk) })
            }
            let prepared = await ahead.removeFirst().value
            show { current = batch.map { $0[0].url.lastPathComponent + ($0.count > 1 ? " (+\($0.count - 1) like it)" : "") }.joined(separator: ", ") }
            let t0 = Date()
            let got = await askBatch(prepared, courses: courseList, rules: ruleList)
            ScanLog.batch("batch \(bi + 1)", size: batch.reduce(0) { $0 + $1.count }, seconds: Date().timeIntervalSince(t0),
                          images: prepared.filter { $0.image != nil }.count, waited: t0.timeIntervalSince(start), speed: ai.lastSpeed)
            for (k, p) in prepared.enumerated() {
                let base = got[k] ?? AIAnswer()      // no answer: confidence 0, so it is flagged in the review and asked again next time
                for (mi, m) in p.members.enumerated() {
                    var a = base
                    if p.members.count > 1 && Rules.isJunk(Rules.baseStem(m.url)) {
                        a.title = String(format: "%@ %02d", base.title, mi + 1)   // a set keeps its order
                    }
                    if got[k] != nil { memory.store(m.url, isFolder: m.isFolder, a, rules: key, hint: p.hint, backup: backup) }
                    answers.append((m, a, Self.date(of: m)))
                    for t in twins[m.url.path] ?? [] {
                        if got[k] != nil { memory.store(t.url, isFolder: false, a, rules: key, hint: p.hint, backup: backup) }
                        answers.append((t, a, Self.date(of: t)))
                        done += 1
                    }
                }
            }
            memory.save(soon: true)
            done += batch.reduce(0) { $0 + $1.count }
            if bi >= 2 && !background { minutesLeft = Int((Date().timeIntervalSince(opening) / Double(done - before) * Double(units.count - done) / 60).rounded(.up)) }
            show { progress = Double(done) / Double(max(units.count, 1)) }
        }
        ScanLog.finish()
        memory.save()
        return answers
    }

    /// Settles every category at once (see Sorter), so the same kind of file always goes to the same place.
    private func settle(_ answers: [(OrgUnit, AIAnswer, Date)], courses: [String], rules: [String]) async -> [(OrgUnit, AIAnswer, Date)] {
        /// A class counts as School here. nil: there is nothing to decide.
        @Sendable func item(_ a: AIAnswer, was: String, isFolder: Bool, hint: String, type: String) -> Sorter.Item? {
            let pick = a.confidence < 0.35 ? "" : Planner.branchName(a.branch, courses: courses, rules: rules)
            if a.chosen == nil {
                if a.branch.isEmpty && ["Apps", "Zips", "Music"].contains(type) { return nil }      // the type says enough
                if CustomRules.mention(pick, in: rules) { return nil }                     // one of their rules put it there
            }
            let stem = isFolder ? was : Rules.baseStem(URL(fileURLWithPath: "/" + was))
            let chosen = a.chosen.map { Planner.matchCourse($0, courses) != nil ? "School" : $0 }
            return Sorter.Item(name: stem + " " + a.title, stem: stem, text: hint, type: type, pick: Planner.matchCourse(pick, courses) != nil ? "School" : pick, chosen: chosen)
        }
        var out = answers, index: [Int] = [], items: [Sorter.Item] = [], here = Set<String>()
        let found = answers.map { memory.find($0.0.url, isFolder: $0.0.isFolder) }
        for (u, _, _) in answers { here.insert(u.url.path) }
        let others = memory.all.filter { !here.contains($0.path) }
        // asking macOS about thousands of files takes a moment, so the window doesn't wait for it
        let (types, known) = await Task.detached {
            (answers.parallel { Taxonomy.typeName(for: $0.0) }, others.parallel { e in
                item(e.named(e.answer), was: e.was, isFolder: e.stamp.contains("folder-"), hint: e.hint, type: Taxonomy.typeName(for: OrgUnit(url: URL(fileURLWithPath: e.path), kind: .file)))
            }.compactMap { $0 })
        }.value
        for (i, (u, a, _)) in answers.enumerated() {
            let e = found[i]
            out[i].1 = e?.named(a) ?? a
            if let x = item(out[i].1, was: e?.was ?? u.url.lastPathComponent, isFolder: u.isFolder, hint: e?.hint ?? "", type: types[i]) {
                index.append(i); items.append(x)
            }
        }
        let list = items
        let verdicts = await Task.detached { Sorter.sort(list, known: known) }.value
        for (i, v) in zip(index, verdicts) where out[i].1.chosen == nil {
            var a = out[i].1
            // a class is a more exact School, so it stays
            if v.branch != "School" || Planner.matchCourse(a.branch, courses) == nil { a.branch = v.branch }
            a.why = v.why
            // the AI had no idea, but the signs are clear and the file has a real name
            if a.confidence < 0.35 && !v.branch.isEmpty && !(a.title.isEmpty && Rules.isJunk(Rules.baseStem(out[i].0.url))) { a.confidence = 0.5 }
            out[i].1 = a
        }
        return out
    }

    /// What the person corrected before, for the AI. A few are enough: Sorter compares with all of them.
    /// Looked up once per cleanup, so every question to the AI starts the same and it only has to read that part once.
    private var lessons: [String] = []

    /// The person picked another category in the review. Other versions of the same file go along.
    func choose(_ branch: String, for id: PlanItem.ID) {
        guard let at = plan.firstIndex(where: { $0.id == id }) else { return }
        func family(_ p: PlanItem) -> String? {
            guard !p.unit.isFolder else { return nil }
            let was = memory.find(p.source, isFolder: false)?.was ?? p.source.lastPathComponent
            return Sorter.family(.init(name: "", stem: Rules.baseStem(URL(fileURLWithPath: "/" + was)), text: "", type: p.type, pick: ""))
        }
        let same = family(plan[at])
        for i in plan.indices where i == at || (same != nil && plan[i].chosen == nil && plan[i].canChoose && family(plan[i]) == same) {
            plan[i].destDir = Planner.folder(root, plan[i].type, branch)
            plan[i].branch = branch
            plan[i].why = i == at ? "you chose it" : "it goes with the one you changed"
            if i == at { plan[i].chosen = branch }
            if plan[i].unsure { plan[i].unsure = false; plan[i].note = "" }
        }
    }

    /// The files a request is about. nil if the AI can't say.
    private func pick(_ r: Request, from answers: [(OrgUnit, AIAnswer, Date)], courses: [String]) async -> [(OrgUnit, AIAnswer, Date)]? {
        func branch(_ a: AIAnswer) -> String { Planner.branchName(a.branch, courses: courses, rules: []) }
        if !r.notAbout.isEmpty {
            // first what they want, and then everything out of it that they don't
            var want = r, not = r
            want.notAbout = ""
            (not.about, not.notAbout, not.text) = (r.notAbout, "", "the files about \(r.notAbout)")
            guard let all = want.about.isEmpty ? answers : await pick(want, from: answers, courses: courses) else { return nil }
            var out: [(OrgUnit, AIAnswer, Date)] = []
            for topic in r.notAbout.components(separatedBy: " or ") {
                // "not the beach photo" is the one with beach in its name. The AI is only asked if no name says it
                let words = Rx.all("[\\p{L}\\p{N}]{2,}", in: topic.lowercased()).filter { !Request.filler.contains($0) }.map { $0.count > 4 && $0.hasSuffix("s") ? String($0.dropLast()) : $0 }
                func says(_ name: (OrgUnit, AIAnswer) -> String) -> [(OrgUnit, AIAnswer, Date)] { words.isEmpty ? [] : all.filter { a in words.allSatisfy { name(a.0, a.1).lowercased().contains($0) } } }
                // the real name counts before the title, which the AI can give to a whole set of photos
                var named = says { u, _ in u.url.lastPathComponent }
                if named.isEmpty { named = says { $1.title + " " + ($1.typed ?? "") } }
                if !named.isEmpty { out += named; continue }
                not.about = topic
                guard let some = await pick(not, from: all, courses: courses) else { return nil }
                // leaving out all of them can't be what they want
                if some.count < all.count || all.count == 1 { out += some }
            }
            let gone = Set(out.map(\.0.id))
            return all.filter { !gone.contains($0.0.id) }
        }
        if r.either, r.kinds != nil {               // these, and what is about that
            var rest = r
            (rest.either, rest.types, rest.exts, rest.apps, rest.text) = (false, [], [], [], "the files about \(r.about)")
            guard let picked = await pick(rest, from: answers.filter { !r.isKind($0.0) }, courses: courses) else { return nil }
            let ids = Set(picked.map(\.0.id))
            return answers.filter { r.isKind($0.0) || ids.contains($0.0.id) }
        }
        // "my school stuff" is just a category, so there is nothing to ask
        if let b = r.category {
            return answers.filter { let x = branch($0.1); return x == b || (b == "School" && Planner.matchCourse(x, courses) != nil) }
        }
        guard !answers.isEmpty else { return [] }
        current = "Picking the ones you meant…"
        return await pick(r, from: answers.map { u, a, _ in line(u, a.typed ?? (a.title.isEmpty ? u.url.lastPathComponent : a.title), branch(a)) })
            .map { $0.map { answers[$0] } }
    }

    /// The files in the plan that someone means, for example "the ones from my old job".
    func pickFromPlan(_ r: Request) async -> [Int] {
        await pick(r, from: plan.map { line($0.unit, $0.newStem, $0.branch) }) ?? []
    }

    /// How a file is described when the AI has to pick some.
    private func line(_ u: OrgUnit, _ title: String, _ branch: String) -> String {
        let e = memory.find(u.url, isFolder: u.isFolder)
        return [title, "\(Taxonomy.typeName(for: u)) \(branch)", e?.was ?? u.url.lastPathComponent, String((e?.hint ?? "").prefix(80))].joined(separator: " | ")
    }

    /// What the AI said about each file and topic, so "also the music" can't change which files are about taxes.
    private var picked: [String: Bool] = [:]

    private func pick(_ r: Request, from all: [String]) async -> [Int]? {
        let topics = r.about.components(separatedBy: " or ")
        // the answer depends on what else they asked for
        func key(_ topic: String, _ line: String) -> String { topic.lowercased() + "\n" + self.topics.joined(separator: "\n").lowercased() + "\n" + line }
        // one topic at a time is clearer for the AI. With many files that would take too long
        if topics.count > 1 && topics.count * all.count <= 400 {
            var out: Set<Int> = []
            for t in topics {
                var one = r
                (one.about, one.text) = (t, "the files about \(t)")
                guard let hits = await pick(one, from: all) else { return nil }
                out.formUnion(hits)
            }
            return out.sorted()
        }
        let known = all.map { picked[key(r.about, $0)] }
        if !known.contains(nil) { return all.indices.filter { known[$0] == true } }
        guard let hits = await askWhich(r, from: all) else { return nil }
        for i in all.indices { picked[key(r.about, all[i])] = hits.contains(i) }
        return hits
    }

    private func askWhich(_ r: Request, from all: [String]) async -> [Int]? {
        await ai.ready()
        var out: [Int] = []
        for start in stride(from: 0, to: all.count, by: Request.pickSize) {
            let lines = Array(all[start..<min(start + Request.pickSize, all.count)])
            var hits: Set<Int>?
            for _ in 0..<2 where hits == nil && !Task.isCancelled { hits = await which(r, lines) }
            guard var hits, !Task.isCancelled else { return nil }
            if hits.count == lines.count && hits.count > 1 { hits = await doubted(r, lines) }
            // the ones that don't say it in their name get a second look
            let sure = Request.named(r.about, in: lines), maybe = hits.union(Request.named(r.about, in: lines, inside: true)).subtracting(sure)
            if maybe.count <= 15 { hits = await checked(r.about, maybe, lines) } else { hits = maybe }
            // "job application papers" is in no name. It finds the cover letter and forgets the resume, so the ones next to it are looked at too
            if sure.isEmpty, maybe.count <= 15 {
                func kind(_ i: Int) -> String { lines[i].components(separatedBy: " | ").dropFirst().first ?? "" }
                let kinds = Set(hits.map(kind)), near = Set(lines.indices.filter { kinds.contains(kind($0)) }).subtracting(maybe)
                if near.count <= 10 { hits.formUnion(await checked(r.about, near, lines, unsure: false)) }
            }
            if Task.isCancelled { return nil }
            out += lines.indices.filter(hits.union(sure).contains).map { $0 + start }
        }
        return out
    }

    /// Everything they asked for in this message. A cover letter isn't a contract if they want both.
    private var topics: [String] = []

    /// `unsure` is what counts if the AI gives no answer: true for files it picked before.
    private func checked(_ topic: String, _ maybe: Set<Int>, _ lines: [String], unsure: Bool = true) async -> Set<Int> {
        let all = topics.contains { $0.lowercased() == topic.lowercased() } ? Array(topics.prefix(20)) : [topic]
        var out: Set<Int> = []
        for i in maybe.sorted() where !Task.isCancelled {
            guard let s = try? await ai.ask(Request.groupPrompt(lines[i], all), images: [], instructions: "", maxTokens: 4), let g = Rx.groups("\\b([A-Z])\\b", in: s) else { if unsure { out.insert(i) }; continue }
            ScanLog.raw("\(topic)? \(lines[i].prefix(60)): \(g[1])")
            // in a group that goes to the same place is fine too
            let n = Int(g[1].unicodeScalars.first!.value) - 65
            if n < all.count, all[n].lowercased() == topic.lowercased() || together(all[n], topic) { out.insert(i) }
        }
        return out
    }

    private var sets: [[String]] = []
    private func together(_ a: String, _ b: String) -> Bool { sets.contains { $0.contains(a) && $0.contains(b) } }

    private func which(_ r: Request, _ lines: [String]) async -> Set<Int>? {
        let names = Request.pickNames(lines)
        guard let s = try? await ai.ask(r.pickPrompt(names, lines), images: [], instructions: "", maxTokens: 60 + 16 * lines.count) else { return nil }
        ScanLog.raw("\(r.about): \(s)")
        return Request.parsePick(s, names: names)
    }

    /// The AI picks every file when it can't find the ones that were meant. So it's asked again with two empty pages in between,
    /// which nobody can mean. If it picks one of those too, only files with the words in them count.
    private func doubted(_ r: Request, _ lines: [String]) async -> Set<Int> {
        let half = lines.count / 2, blank = ["Blank Page | Documents | page one.txt | ", "Empty Page | Documents | page two.txt | "]
        let mixed = [blank[0]] + lines[..<half] + [blank[1]] + lines[half...]
        if let hits = await which(r, mixed), !hits.contains(0) && !hits.contains(half + 1) { return Set(hits.map { $0 <= half ? $0 - 1 : $0 - 2 }) }
        let words = Rx.all("[\\p{L}\\p{N}]{4,}", in: r.about.lowercased()).map { $0.count > 4 && $0.hasSuffix("s") ? String($0.dropLast()) : $0 }
        return Set(lines.indices.filter { i in !words.isEmpty && words.contains { lines[i].lowercased().contains($0) } })
    }

    func cancelScan() { scanTask?.cancel() }

    nonisolated static func folderDate(_ u: URL) -> Date {
        let v = try? u.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return [v?.creationDate, v?.contentModificationDate].compactMap { $0 }.min() ?? Date()
    }

    nonisolated static func date(of u: OrgUnit) -> Date { u.isFolder ? folderDate(u.url) : Rules.fileDate(u.url) }

    /// Everything the AI needs to know about one item, read ahead of time.
    struct Prepared {
        let members: [OrgUnit]
        var unit: OrgUnit { members[0] }
        let date: Date
        let text: String
        let image: CGImage?
        let imageText: String
        var hint = ""            // the few words that are remembered
    }

    /// A new file with a good name.
    struct Named {
        let unit: OrgUnit
        let title: String
        let site: String            // where it was downloaded from
        let branch: String?         // nil if the name alone doesn't settle it
        let line: String            // what the AI gets
        let pattern: String
        private let type: String
        private let hints: Set<String>

        /// nil if its name says too little, so it has to be opened.
        init?(_ u: OrgUnit) {
            let stem = Rules.baseStem(u.url)
            guard u.kind == .file, Names.isClear(stem) else { return nil }
            unit = u
            title = Names.title(stem)
            site = URL(string: Rules.downloadedFrom(u.url).components(separatedBy: ", ")[0])?.host ?? ""
            type = Taxonomy.typeName(for: u)
            let item = Sorter.Item(name: Names.plain(stem), stem: stem, text: site, type: type, pick: "")
            branch = Sorter.clear(item)?.branch
            hints = Sorter.hints(item)
            line = "\(type): \(title) (from the folder \(u.url.deletingLastPathComponent().lastPathComponent)\(site.isEmpty ? "" : ", downloaded from \(site)"))"
            pattern = Names.pattern(line)
        }

        /// Personal and Projects are what the AI says when it has to guess about a document, for example an essay named after
        /// its topic. Without anything in the name that speaks for it, the document is opened after all.
        func believes(_ a: AIAnswer) -> Bool {
            a.leaveAlone || !a.folder.isEmpty || !["PDFs", "Documents"].contains(type) || !["Personal", "Projects"].contains(a.branch) || hints.contains(a.branch)
        }
    }

    /// What the AI gets about a file with a good name when there are rules.
    nonisolated static func unopened(_ n: Named, root: URL) -> Prepared {
        let u = n.unit, date = Self.date(of: u)
        var d = "A FILE. Name: \(u.url.lastPathComponent). Now at: \(u.url.path.replacingOccurrences(of: root.path + "/", with: "")). Type: \(Rules.kind(u.url)). Date: \(Rules.dayString(date))."
        if !n.site.isEmpty { d += " Downloaded from: \(n.site)." }
        d += "\n(It wasn't opened. If the name isn't enough to tell what it is, use a confidence below 0.5.)"
        return Prepared(members: [u], date: date, text: d, image: nil, imageText: "")
    }

    /// What the AI gets about a file the app already knows. Nothing is opened.
    nonisolated static func recall(_ u: OrgUnit, _ e: Memory.Entry, root: URL) -> Prepared {
        let rel = u.url.path.replacingOccurrences(of: root.path + "/", with: "")
        let date = Self.date(of: u)
        var d = "\(u.isFolder ? "A FOLDER kept whole (\(u.kind.rawValue))" : "A FILE"). Name: \(u.url.lastPathComponent). Now at: \(rel). Type: \(u.isFolder ? "folder" : Rules.kind(u.url)). Date: \(Rules.dayString(date))."
        d += " It is already known to be: \(e.typed ?? e.answer.title)."
        if !e.answer.branch.isEmpty { d += " Last branch: \(e.answer.branch)." }
        if e.was != u.url.lastPathComponent { d += " First name: \(e.was)." }
        if !e.hint.isEmpty { d += "\nFrom inside it: \(e.hint.prefix(160))" }
        return Prepared(members: [u], date: date, text: d, image: nil, imageText: "")
    }

    nonisolated static func makeBatches(_ work: [[OrgUnit]]) -> [[[OrgUnit]]] {
        var out: [[[OrgUnit]]] = [], docs: [[OrgUnit]] = [], pics: [[OrgUnit]] = []
        for set in work {
            let u = set[0]
            let ext = u.url.pathExtension.lowercased()
            let visual = u.kind == .shoot || Rules.imageExt.contains(ext) || Rules.videoExt.contains(ext) || u.kind == .model
            if visual { pics.append(set); if pics.count == 3 { out.append(pics); pics = [] } }
            else { docs.append(set); if docs.count == 6 { out.append(docs); docs = [] } }
        }
        if !docs.isEmpty { out.append(docs) }
        if !pics.isEmpty { out.append(pics) }
        return out
    }

    /// Reads a batch of items at the same time.
    nonisolated static func prepareAll(_ sets: [[OrgUnit]], root: URL, desk: Desk) async -> [Prepared] {
        await withTaskGroup(of: (Int, Prepared).self) { g in
            for (i, s) in sets.enumerated() { g.addTask { (i, await prepare(s, root: root, desk: desk)) } }
            var out: [Int: Prepared] = [:]
            for await (i, p) in g { out[i] = p }
            return sets.indices.compactMap { out[$0] }
        }
    }

    /// Files that were read before their turn.
    actor Desk {
        private var open: [String: Task<FileContent, Never>] = [:]

        /// Reads these at the same time and comes back when all are done.
        func read(_ units: [OrgUnit]) async {
            let new = units.filter { $0.kind == .file && open[$0.url.path] == nil }.map { u in
                let t = Task.detached(priority: .utility) { await Reader.read(u.url) }
                open[u.url.path] = t
                return t
            }
            for t in new { _ = await t.value }
        }

        func content(of u: URL) async -> FileContent {
            if let t = open.removeValue(forKey: u.path) { return await t.value }
            return await Reader.read(u)
        }
    }

    nonisolated static func prepare(_ members: [OrgUnit], root: URL, desk: Desk) async -> Prepared {
        let unit = members[0]
        let url = unit.url
        let rel = url.path.replacingOccurrences(of: root.path + "/", with: "")
        let date = Self.date(of: unit)
        var desc = ""
        var hint = ""
        var image: CGImage?
        var imageText = ""
        if unit.isFolder {
            desc = "A FOLDER kept whole (\(unit.kind.rawValue)). Name: \(url.lastPathComponent). Now at: \(rel). Contents: \(Inventory.describe(url).prefix(700))"
            if let doc = Inventory.sampleDocument(in: url) {
                let c = await Reader.read(doc)
                if !c.text.isEmpty { desc += "\nText from \(doc.lastPathComponent): \(c.text.prefix(500))" }
            }
            if let pic = Inventory.samplePicture(in: url) { (image, imageText) = await Reader.picture(pic) }
            desc += "\n(Title = the folder's new name; keep its meaningful words.)"
        } else {
            let c = await desk.content(of: url)
            if members.count > 1 {
                let names = members.prefix(12).map(\.url.lastPathComponent).joined(separator: ", ")
                desc = "A SET of \(members.count) similar files that belong together (one answer covers them all; the title describes the set). Names: \(names). Now at: \(rel). Type: \(Rules.kind(url)). Date: \(Rules.dayString(date)). Details of the first one below."
            } else {
                desc = "A FILE. Name: \(url.lastPathComponent). Now at: \(rel). Type: \(Rules.kind(url)). Date: \(Rules.dayString(date))."
            }
            let meta = Spotlight.describe(url)
            if !meta.isEmpty { desc += " Mac knows: \(meta)." }
            let src = Rules.downloadedFrom(url)
            if !src.isEmpty { desc += " Downloaded from: \(src.prefix(150))." }
            let text = c.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let site = URL(string: src.components(separatedBy: ", ")[0])?.host ?? ""
            hint = String(Rx.replace("\\s+", in: site + " " + text.prefix(400), with: " ").trimmingCharacters(in: .whitespaces).prefix(300))
            if !text.isEmpty { desc += "\nContent: \(Rx.replace("\\s+", in: String(text.prefix(800)), with: " "))" }
            // a picture full of text says more in words, and words are quicker to read
            image = c.writing >= 400 ? nil : c.image
            imageText = c.visual
            if text.isEmpty && c.image == nil { desc += "\n(Content can't be read; use the name, type and folder.)" }
        }
        if !imageText.isEmpty { desc += "\nSeen in its picture: \(imageText.prefix(image == nil ? 800 : 500))" }
        if hint.isEmpty { hint = String(imageText.prefix(160)) }
        return Prepared(members: members, date: date, text: desc, image: image, imageText: imageText, hint: hint)
    }

    /// Which of these the person's rules could be about. A quick question for 40 at a time, so only those need a closer look.
    private func ruled(_ lines: [String], by rules: [String], goOn: () async -> Bool) async -> Set<Int> {
        var hits = Set<Int>()
        for start in stride(from: 0, to: lines.count, by: Request.pickSize) {
            guard await goOn() else { break }
            let part = Array(lines[start..<min(start + Request.pickSize, lines.count)]), t0 = Date()
            let s = try? await ai.ask(CustomRules.prompt(part, rules: rules), images: [], maxTokens: 250)
            hits.formUnion((s.flatMap { Request.parsePick($0, count: part.count) } ?? Set(part.indices)).map { $0 + start })
            ScanLog.batch("rules \(start / Request.pickSize + 1)", size: part.count, seconds: Date().timeIntervalSince(t0), images: 0, waited: 0, speed: ai.lastSpeed)
        }
        return hits
    }

    /// The category for each name the AI is sure about.
    private func askNames(_ lines: [String], courses: [String]) async -> [Int: String] {
        guard let s = try? await ai.ask(Names.prompt(lines), images: [],
                                        instructions: Names.fixed(courses: courses, lessons: lessons), maxTokens: 40 + 16 * lines.count, sorting: true) else { return [:] }
        ScanLog.raw(s)
        return Names.parse(s, count: lines.count, courses: courses)
    }

    /// One AI request for the whole batch; falls back to one item at a time if the answer can't be read.
    private func askBatch(_ items: [Prepared], courses: [String], rules: [String]) async -> [Int: AIAnswer] {
        guard !items.isEmpty else { return [:] }
        var descs: [String] = []
        var images: [CGImage] = []
        for (i, p) in items.enumerated() {
            var d = "### Item \(i + 1)\n\(p.text)"
            if let img = p.image { images.append(img); d += "\n(Picture \(images.count) shows this item.)" }
            descs.append(d)
        }
        let fixed = Prompt.fixed(courses: courses, rules: rules, lessons: lessons)
        var res: [Int: AIAnswer] = [:]
        do {
            let out = try await ai.ask(Prompt.batch(descs), images: images, instructions: fixed, sorting: rules.isEmpty)
            ScanLog.raw(out)
            res = Prompt.parseBatch(out, count: items.count)
        } catch { ScanLog.raw("error: \(error.localizedDescription)") }
        // whatever is missing is asked on its own
        for (i, p) in items.enumerated() where res[i] == nil && !Task.isCancelled {
            let one = Prompt.batch(["### Item 1\n\(p.text)" + (p.image != nil ? "\n(Picture 1 shows this item.)" : "")])
            guard let out = try? await ai.ask(one, images: p.image.map { [$0] } ?? [], instructions: fixed, sorting: rules.isEmpty) else { continue }
            ScanLog.raw("again: " + out)
            res[i] = Prompt.parseBatch(out, count: 1)[0]
        }
        return res
    }

    /// Installers, zips and music with a real name don't need the AI: the type says where they go.
    static func quickAnswer(_ u: OrgUnit, rules: [String]) -> AIAnswer? {
        guard rules.isEmpty, u.kind == .file else { return nil }
        let ext = u.url.pathExtension.lowercased(), stem = Rules.baseStem(u.url)
        guard Rules.installerExt.contains(ext) || Rules.archiveExt.contains(ext) || Rules.audioExt.contains(ext),
              !Rules.isJunk(stem) else { return nil }
        var a = AIAnswer()
        a.title = stem
        a.confidence = 1
        return a
    }

    // MARK: - Apply (the only step that changes files)

    /// The files move in the background, so the window keeps working.
    func apply() async {
        phase = .applying
        progress = 0
        await stopPreparing()
        ready.removeAll { $0.place.url.path == root.path || $0.place.url.path == target.path }
        for p in plan where p.include && (p.given || p.newName != p.suggested) && !p.newStem.isEmpty { memory.rename(p.source, p.newStem) }
        for p in plan { if let c = p.chosen { memory.choose(p.source, c) } }
        let (list, folder, to, dir) = (plan.filter(\.include), root, target, Self.dataDir)
        // the Trash first: a copy that goes isn't moved or renamed
        var binned = ""
        if !trashTicked.isEmpty {
            let (ticked, report, move) = (trashTicked, trash, toTrash)
            binned = await Task.detached { StorageScan.trash(ticked, in: report, move: move) }.value.words
            (trash, trashTicked) = (StorageReport(), [])
            if list.isEmpty { plan = []; lastRun = nil; didMove = false; phase = .done(binned); return }
        }
        let step = max(list.count / 100, 1)
        let moved = await Task.detached {
            try? Applier.run(plan: list, from: folder, root: to, openLog: { try MoveLog(file: $0, in: dir) }, tell: { n in
                if n % step == 0 { Task { @MainActor in self.progress = Double(n) / Double(list.count) } }
            })
        }.value
        guard let (result, log) = moved else {
            phase = .done((binned.isEmpty ? "" : binned + " ") + "Nothing was moved, because the undo record couldn't be saved. Check that your disk isn't full.")
            return
        }
        for m in result.record.moves { memory.moved(from: m.from, to: m.to) }
        memory.save()
        if keep(result.record) { log.finish() }
        lastRun = result.record
        didMove = !result.record.moves.isEmpty
        loadHistory()
        plan = []
        let n = "\(result.moved) item\(result.moved == 1 ? "" : "s")"
        let named = didMove && result.record.moves.allSatisfy { ($0.from as NSString).deletingLastPathComponent == ($0.to as NSString).deletingLastPathComponent }
        var msg = named ? "Gave \(n) \(result.moved == 1 ? "a better name" : "better names")." : list.contains { $0.root != nil } ? "Organized \(n)." : to.path == folder.path ? "Organized \(n) into simple folders." : "Moved \(n) to \(to.lastPathComponent)."
        if result.failed > 0 {
            let some = result.failed == 1 ? "1 item stayed where it was, because \(result.reason)." : "\(result.failed) items stayed where they were, because \(result.reason)."
            msg = (result.moved == 0 ? "" : msg + " ") + some.replacingOccurrences(of: "because they're", with: result.failed == 1 ? "because it's" : "because they're")
                .replacingOccurrences(of: "because they aren't", with: result.failed == 1 ? "because it isn't" : "because they aren't")
        }
        phase = .done(binned.isEmpty ? msg : msg + " " + binned)
    }

    // MARK: - Undo / history

    func undo(_ rec: RunRecord) -> String {
        preparing?.cancel()
        let fm = FileManager.default
        var back = 0, gone = 0, stuck: [String] = [], done = rec.restored ?? []
        for m in rec.moves.reversed() where !rec.isRestored(m) {
            guard fm.fileExists(atPath: m.to) else {
                if !fm.fileExists(atPath: m.from) { gone += 1 }
                continue
            }
            guard Disk.isFree(m.from, for: m.to) else { stuck.append("something else has their old name now"); continue }
            do {
                try fm.createDirectory(at: URL(fileURLWithPath: m.from).deletingLastPathComponent(), withIntermediateDirectories: true)
                try Disk.move(m.to, to: m.from)
                back += 1
                done.append(m.to)
                memory.moved(from: m.to, to: m.from)
                FinderLook.removeOurTags(URL(fileURLWithPath: m.from))
            } catch { stuck.append(Disk.reason(error)) }
        }
        Applier.removeEmpty(rec.createdFolders)
        for f in rec.marked ?? [] { FinderLook.unmark(URL(fileURLWithPath: f)) }
        var r = rec
        // what couldn't go back can be tried again
        if stuck.isEmpty { r.undone = true } else { r.restored = done }
        memory.save()
        keep(r)
        loadHistory()
        if lastRun?.file == rec.file { lastRun = r }
        var msg = "Put back \(back) item\(back == 1 ? "" : "s") exactly where they were."
        if gone > 0 { msg += " \(gone) had been moved since and were left alone." }
        if let why = stuck.first { msg += " \(stuck.count) couldn't go back, because \(why). You can try again." }
        return msg
    }

    func undoOne(_ rec: RunRecord, _ m: Move) -> String {
        let fm = FileManager.default
        guard fm.fileExists(atPath: m.to) else { return "That item isn't there anymore." }
        guard Disk.isFree(m.from, for: m.to) else { return "Something with the old name is already back in that spot." }
        do {
            try fm.createDirectory(at: URL(fileURLWithPath: m.from).deletingLastPathComponent(), withIntermediateDirectories: true)
            try Disk.move(m.to, to: m.from)
            memory.moved(from: m.to, to: m.from)
            memory.save()
            FinderLook.removeOurTags(URL(fileURLWithPath: m.from))
        } catch { return "Couldn't move it back: \(error.localizedDescription)" }
        var r = rec
        r.restored = (r.restored ?? []) + [m.to]
        if r.moves.allSatisfy({ r.isRestored($0) }) { r.undone = true }
        keep(r)
        loadHistory()
        return "Put back: \((m.from as NSString).lastPathComponent)"
    }

    func record(_ file: String) -> RunRecord? { history.first { $0.file == file } }
    func showDetails(of rec: RunRecord) { openRun = rec.file; section = .history }

    /// Undo works even when the record can't be saved, for example because the disk is full. It's tried again later.
    private var unsaved: [RunRecord] = []

    @discardableResult
    private func keep(_ r: RunRecord) -> Bool {
        unsaved.removeAll { $0.file == r.file }
        if Self.saveRecord(r) { return true }
        unsaved.append(r)
        return false
    }

    @discardableResult
    private static func saveRecord(_ r: RunRecord) -> Bool {
        let enc = JSONEncoder()
        enc.outputFormatting = .prettyPrinted
        enc.dateEncodingStrategy = .iso8601
        do { try enc.encode(r).write(to: dataDir.appendingPathComponent(r.file), options: .atomic); return true } catch { return false }
    }

    func loadHistory() {
        unsaved.removeAll { Self.saveRecord($0) }
        history = (unsaved.filter { !$0.moves.isEmpty } + Self.readHistory().filter { r in !unsaved.contains { $0.file == r.file } }).sorted { $0.date > $1.date }
    }

    private static func readHistory() -> [RunRecord] {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: dataDir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? dec.decode(RunRecord.self, from: Data(contentsOf: $0)) }
            .filter { !$0.moves.isEmpty }
            .sorted { $0.date > $1.date }
    }

    func reset() { phase = .idle; plan = []; trash = StorageReport(); trashTicked = []; problems = [] }
}

// MARK: - Scan log (Applications/File Organizer/Data/scan-log.txt), so speed and AI answers can be checked

enum ScanLog {
    static let url = Rules.home.appendingPathComponent("Applications/File Organizer/Data/scan-log.txt")
    nonisolated(unsafe) private static var started = Date()
    nonisolated(unsafe) static var on = true            // off while new files are prepared, so the log of the last cleanup stays

    private static func write(_ s: String, reset: Bool = false) {
        guard on else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if reset || !FileManager.default.fileExists(atPath: url.path) { try? "".write(to: url, atomically: true, encoding: .utf8) }
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data((s + "\n").utf8)); try? h.close() }
    }

    static func start(folder: URL, items: Int, model: String) {
        started = Date()
        write("=== \(Date()) \(folder.path): \(items) items, \(model)", reset: true)
    }
    /// `waited` is how long the AI had nothing to do because the files were still being read.
    static func batch(_ name: String, size: Int, seconds: Double, images: Int, waited: Double, speed: String) {
        write(String(format: "%@: %d items (%d pictures) in %.1fs = %.2fs/item, waited %.1fs for reading, total %.0fs. %@", name, size, images, seconds,
                     seconds / Double(max(size, 1)), waited, Date().timeIntervalSince(started), speed))
    }
    static func note(_ s: String) { write("   " + s) }
    static func raw(_ s: String) { write("   AI: " + String(s.prefix(600)).replacingOccurrences(of: "\n", with: " ")) }
    static func finish() { write(String(format: "=== done in %.0fs", Date().timeIntervalSince(started))) }
}
