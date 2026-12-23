import SwiftUI
import AppKit
import Quartz

/// Quitting waits for files that are being moved, and doesn't wait for the AI.
final class Quit: NSObject, NSApplicationDelegate {
    @MainActor static weak var org: Organizer?

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard let org = Self.org, org.phase == .applying else { return .terminateNow }
        Task { @MainActor in
            while org.phase == .applying { try? await Task.sleep(for: .milliseconds(100)) }
            app.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ n: Notification) { Self.now() }

    @MainActor static func now() -> Never {
        org?.saveMemory()
        UserDefaults.standard.synchronize()
        // a normal exit takes the graphics chip away from an AI that is still answering, which crashes
        _exit(0)
    }
}

struct FileOrganizerApp: App {
    @NSApplicationDelegateAdaptor(Quit.self) private var quit
    @StateObject private var organizer = Organizer()
    @StateObject private var updater = Updater()
    @StateObject private var storage = StorageCleaner()
    @StateObject private var talk = Talk()

    var body: some Scene {
        WindowGroup("File Organizer") {
            ContentView()
                .environmentObject(organizer)
                .environmentObject(organizer.ai)
                .environmentObject(updater)
                .environmentObject(storage)
                .environmentObject(talk)
                .frame(minWidth: 1000, minHeight: 640)
        }
        .windowToolbarStyle(.unified)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

enum SidebarItem: String, CaseIterable, Identifiable {
    case cleanUp = "Clean Up", browse = "Browse", storage = "Storage", history = "History", settings = "Settings"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .cleanUp: return "sparkles"
        case .browse: return "folder.badge.gearshape"
        case .storage: return "internaldrive"
        case .history: return "clock.arrow.circlepath"
        case .settings: return "gearshape"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var org: Organizer
    @EnvironmentObject var updater: Updater
    @EnvironmentObject var talk: Talk

    var body: some View {
        NavigationSplitView {
            List(SidebarItem.allCases, selection: $org.section) { s in
                Label(s.rawValue, systemImage: s.icon).tag(s)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
        } detail: {
            VStack(spacing: 0) {
                UpdateBanner()
                switch org.section ?? .cleanUp {
                case .cleanUp: CleanUpView()
                case .browse: BrowseView()
                case .storage: StorageView()
                case .history: HistoryView()
                case .settings: SettingsView()
                }
                if talk.state != .off { TalkBar(voice: talk.voice, speech: talk.speech) }
            }
        }
        .task {
            if Snapshot.folder != nil { return }
            org.reveal = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
            Task { await talk.warmUp() }
            while !Task.isCancelled {
                await updater.tick(busy: org.isBusy)
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
    }
}

struct UpdateBanner: View {
    @EnvironmentObject var updater: Updater
    @EnvironmentObject var org: Organizer
    var body: some View {
        switch updater.state {
        case .idle, .checking, .upToDate: EmptyView()
        case .available(let v):
            HStack {
                bar("arrow.down.circle", "File Organizer \(v) is ready.", .blue)
                Button("Install and Reopen") { Task { await updater.install() } }
                    .disabled(org.isBusy).padding(.trailing)
            }
        case .installing: bar("", "Installing the new version. File Organizer reopens by itself.", .blue, spinning: true)
        case .failed(let why): bar("exclamationmark.triangle", why, .orange)
        }
    }
    private func bar(_ icon: String, _ text: String, _ color: Color, spinning: Bool = false) -> some View {
        HStack(spacing: 8) {
            if spinning { ProgressView().controlSize(.small) } else { Image(systemName: icon) }
            Text(text).font(.callout)
            Spacer()
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(color.opacity(0.15))
    }
}

// MARK: - Places

struct PlacePicker: View {
    @Binding var place: Place
    let first: [Place]
    @State private var custom: [Place] = []

    /// `first` are places to list above the usual ones.
    init(place: Binding<Place>, first: [Place] = []) {
        _place = place
        self.first = first
    }

    var body: some View {
        HStack(spacing: 8) {
            Picker("Folder", selection: $place) {
                let all = first + Place.standard + custom
                ForEach(all.contains(place) ? all : all + [place]) { Text($0.name).tag($0) }
            }
            .labelsHidden().fixedSize()
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.prompt = "Choose"
                if panel.runModal() == .OK, let url = panel.url {
                    let p = Place(name: url.lastPathComponent, url: url)
                    if !(first + Place.standard + custom).contains(p) { custom.append(p) }
                    place = p
                }
            }
        }
    }
}

// MARK: - Clean Up

struct CleanUpView: View {
    @EnvironmentObject var org: Organizer

    var body: some View {
        VStack(spacing: 0) {
            switch org.phase {
            case .idle: start
            case .scanning: scanning
            case .review: ReviewView(rootName: org.place.name)
            case .applying: ProgressView("Moving files and coloring folders…", value: org.progress).frame(maxWidth: 360).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .done(let msg): done(msg)
            }
        }
        .navigationTitle("Clean Up")
    }

    private var start: some View {
        ScrollView {
          VStack(spacing: 20) {
            Text("What can I do for you?").font(.largeTitle.weight(.semibold))
            AskBox().frame(maxWidth: 640)
            if let r = org.toCheck { CheckCard(hasTopic: !r.about.isEmpty).id(r.text).frame(maxWidth: 640) }
            if let l = org.lookup { FoundCard(lookup: l).frame(maxWidth: 640) }
            if org.toCheck == nil && org.lookup == nil {
                NewsCard().frame(maxWidth: 640)
                wholeFolder
            }
            AIBadge()
          }
          .padding(40).frame(maxWidth: .infinity)
        }
    }

    /// Hidden while a request is checked, which has its own folder menu.
    @ViewBuilder private var wholeFolder: some View {
        HStack {
            VStack { Divider() }
            Text("or a whole folder").foregroundStyle(.secondary)
            VStack { Divider() }
        }
        .frame(maxWidth: 640)
        HStack(spacing: 8) {
            PlacePicker(place: $org.place)
            Button { org.startScan(folder: org.place.url) } label: { Label("Organize \(org.place.name)", systemImage: "wand.and.stars") }
                .buttonStyle(.borderedProminent)
        }
        ForEach(org.ready) { r in
            Button { org.place = r.place; org.startScan(folder: r.place.url) } label: {
                Label("\(r.count) item\(r.count == 1 ? " is" : "s are") ready to sort in \(r.place.name)", systemImage: "tray.full")
            }
            .buttonStyle(.link)
        }
        VStack(alignment: .leading) {
            Toggle("Open my folders and re-sort what's inside (projects, shoots, models and apps always stay whole)", isOn: $org.openFolders)
            Toggle("Also redo files that earlier cleanups already sorted", isOn: $org.redo)
        }
        .toggleStyle(.checkbox).foregroundStyle(.secondary)
        Text("You review everything before it moves.").foregroundStyle(.secondary)
    }

    private var scanning: some View {
        VStack(spacing: 16) {
            Spacer()
            AIBadge()
            if !org.asked.isEmpty { Text(org.asked).font(.title3.weight(.medium)).multilineTextAlignment(.center) }
            ProgressView(value: org.progress) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(org.found == 0 ? "Looking through \(org.place.name)…" : "Sorting… \(Int(org.progress * Double(org.found))) of \(org.found) items").font(.headline)
                    let parts = [org.known > 0 ? "\(org.known) it already knew" : nil, org.byName > 0 ? "\(org.byName) sorted by their names" : nil,
                                 org.minutesLeft.map { $0 < 1 ? "almost done" : "about \($0) minute\($0 == 1 ? "" : "s") left" }].compactMap { $0 }
                    if !parts.isEmpty { Text(parts.joined(separator: ", ")).foregroundStyle(.secondary) }
                }
            } currentValueLabel: {
                Text(org.current).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: 560)
            Text("Nothing moves until you press Apply.").foregroundStyle(.secondary)
            Button("Cancel", role: .cancel) { org.cancelScan() }
            Spacer()
        }
        .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func done(_ msg: String) -> some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: org.didMove ? "checkmark.circle.fill" : "info.circle").font(.system(size: 54)).foregroundStyle(org.didMove ? Color.green : .secondary)
            Text(msg).font(.title2.weight(.semibold)).multilineTextAlignment(.center).frame(maxWidth: 560)
            HStack {
                if org.didMove, let last = org.lastRun, !last.undone, !last.moves.isEmpty {
                    Button("Undo") { org.phase = .done(org.undo(last)) }
                    Button("See Exactly What Changed") { org.showDetails(of: last); org.reset() }
                }
                if org.didMove, org.lastRun?.undone != true { Button("Browse the New Folders") { org.reset(); org.section = .browse }.buttonStyle(.borderedProminent) }
                Button(org.didMove ? "Done" : "OK") { org.reset() }
            }
            if let next = org.nextAsk, org.lastRun?.undone != true || !org.didMove {
                Button { org.reset(); org.check(org.understood(next)) } label: { Label("Next: \(next)", systemImage: "arrow.right.circle.fill").lineLimit(1) }
                    .controlSize(.large).frame(maxWidth: 560)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Three new things to try after an update. Gone for good once it's closed or one of them is used.
struct NewsCard: View {
    @EnvironmentObject var org: Organizer
    @AppStorage("newsSeen") private var seen = ""
    private static let version = "8"
    private static let examples = ["photos to Pictures and PDFs to Documents", "everything in Downloads but the zip files", "where's my resume?"]

    var body: some View {
        if seen != Self.version {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("New: try one of these").font(.callout.weight(.medium))
                    Spacer()
                    Button { seen = Self.version } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Hide this").accessibilityLabel("Hide this")
                }
                ForEach(Self.examples, id: \.self) { e in
                    Button {
                        seen = Self.version
                        let r = org.understood(e)
                        if r.action == .find { org.find(r) } else { org.check(r) }
                    } label: { Label(e, systemImage: "arrow.right").font(.callout) }
                    .buttonStyle(.link)
                }
            }
            .padding(12).background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

/// Ask for something once: "organize the PDFs in Downloads from last week".
struct AskBox: View {
    @EnvironmentObject var org: Organizer
    @EnvironmentObject var storage: StorageCleaner
    @EnvironmentObject var talk: Talk
    @State private var text = ""
    @State private var added = ""

    private func go() {
        added = ""
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        if let rule = CustomRules.fromWords(text) {
            org.addRule(rule)
            org.askProblem = ""
            (added, text) = (rule, "")
            return
        }
        let r = org.understood(text)
        switch r.action {
        case .undo:
            if let last = org.history.first(where: { !$0.undone }) { org.showDetails(of: last) } else { org.askProblem = "There is nothing to undo." }
        case .storage:
            storage.scan(r.place.flatMap { p in Place.standard.first { $0.name == p } }?.url ?? Place.everything.url)
            org.section = .storage
        case .organize: org.check(r)
        case .find: org.find(r)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if talk.state == .off { TalkButton(size: 30) }
                TextField("What to organize", text: $text, prompt: Text(""))
                    .textFieldStyle(.plain).font(.title3).onSubmit(go)
                    .background(alignment: .leading) {      // a plain field shows its own example as dark as typed text
                        if text.isEmpty {
                            Text(talk.state == .off ? "organize the PDFs in Downloads from last week" : "or type it here")
                                .font(.title3).foregroundStyle(Color(nsColor: .placeholderTextColor)).lineLimit(1).accessibilityHidden(true)
                        }
                    }
                Button("Go", action: go).buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .frame(minHeight: 36)           // the same without the microphone, which moves to the bottom while talking
            .padding(12).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            if !added.isEmpty {
                Text("From now on: \(added). You can remove it in Settings.").font(.callout).foregroundStyle(.green)
            } else if org.askProblem.isEmpty {
                Text("Say what to organize and where. Or ask for a file: where's my passport?")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(org.askProblem).font(.callout).foregroundStyle(.orange)
            }
        }
    }
}

/// What the app understood, with everything that can be meant in two ways as a question. Nothing starts before "Yes".
struct CheckCard: View {
    @EnvironmentObject var org: Organizer
    @State var hasTopic: Bool               // from the start, so the field stays while someone empties it to type something else
    @State private var found: [URL]?
    @State private var waiting: String?     // files that fit but can't be sorted right now

    /// Only shown while there is a request to check.
    private var r: Request { org.toCheck ?? Request("") }
    private func bind<T>(_ path: WritableKeyPath<Request, T>) -> Binding<T> {
        Binding(get: { r[keyPath: path] }, set: { org.toCheck?[keyPath: path] = $0 })
    }
    private enum Goal { case loose, together, byTopic, byMonth, byYear, stay }
    private var goal: Binding<Goal> {
        Binding(get: { r.stay ? .stay : r.to != nil && r.loose == true ? .loose : r.into != nil ? .together : r.byDate == .month ? .byMonth : r.byDate == .year ? .byYear : .byTopic }, set: {
            org.toCheck?.into = $0 == .together ? r.groupName ?? "All Files" : nil
            org.toCheck?.stay = $0 == .stay
            if r.to != nil { org.toCheck?.loose = $0 == .loose }
            org.toCheck?.byDate = $0 == .byMonth ? .month : $0 == .byYear ? .year : nil
            if $0 == .stay { org.toCheck?.keepNames = false }       // or there would be nothing to do
        })
    }
    private var what: String {
        r.files(in: org.place.name, topic: false)
    }
    private var count: String {
        guard let found else { return "Counting the files…" }
        if found.isEmpty { return waiting == nil ? "I can't find any. Is it another folder?" : "Nothing I can sort right now." }
        let names = found.prefix(3).map(\.lastPathComponent).joined(separator: ", ")
        return !r.needsPick ? "\(found.count) found: \(names)\(found.count > 3 ? "…" : "")" : "I'll look through \(found.count) and pick the ones you mean."
    }
    /// Counts again when the folder or the kind of files changes, not while a name is typed.
    private var counted: String { org.place.id + what + (r.to ?? "") }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Did I get this right?").font(.headline)
            VStack(alignment: .leading, spacing: 2) {
                Text(what).font(.title3.weight(.medium))
                if let cant = r.cant { Text(cant).font(.callout).foregroundStyle(.orange) }
                Text(count).font(.callout).foregroundStyle(found?.isEmpty == true ? .orange : .secondary).lineLimit(2)
                if let waiting { Text(waiting).font(.callout).foregroundStyle(.orange) }
                if let next = r.next { Text("After that: \(next)").font(.callout).foregroundStyle(.secondary).lineLimit(2) }
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                if r.whole == nil { GridRow { Text(r.to == nil ? "Which folder?" : "From"); PlacePicker(place: $org.place) } }
                if let to = r.to {
                    GridRow {
                        Text("To")
                        PlacePicker(place: Binding(get: { Place(URL(fileURLWithPath: to)) }, set: { org.toCheck?.to = $0.url.path }))
                    }
                    // two folders can share a name
                    if !Place.standard.contains(where: { $0.url.path == to }) {
                        GridRow { Color.clear.frame(width: 1, height: 1); Text(prettyPath(to)).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            if hasTopic {
                HStack { Text("Only files about"); TextField("anything", text: bind(\.about)).textFieldStyle(.roundedBorder) }
            }
            if r.whole == nil {
                Picker("Where should they go?", selection: goal) {
                    if let to = r.to { Text("Right in \(Request.placeName(to))").tag(Goal.loose) }
                    Text("Together in one folder").tag(Goal.together)
                    Text("Sorted by topic").tag(Goal.byTopic)
                    Text("Sorted by month").tag(Goal.byMonth)
                    Text("Sorted by year").tag(Goal.byYear)
                    if r.to == nil { Text("Nowhere, only give them better names").tag(Goal.stay) }
                }
                .pickerStyle(.radioGroup)
            }
            if r.into != nil {
                HStack {
                    Text("Folder name")
                    TextField("Folder name", text: Binding(get: { r.into ?? "" }, set: { org.toCheck?.into = $0 })).textFieldStyle(.roundedBorder).labelsHidden()
                }
            }
            if !r.stay && r.whole == nil { Toggle("Give them clearer names", isOn: Binding(get: { !r.keepNames }, set: { org.toCheck?.keepNames = !$0 })).toggleStyle(.checkbox) }
            HStack {
                Text("Everything else stays where it is.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { org.toCheck = nil }
                Button("Yes, Show Me the Plan") {
                    var ok = r
                    if let name = ok.into { ok.into = Rules.cleanName(name, maxLength: 60) }
                    org.toCheck = nil
                    org.ask(ok)
                }
                .buttonStyle(.borderedProminent)
                .disabled(found?.isEmpty != false || r.to == org.place.url.path || r.into.map { Rules.cleanName($0, maxLength: 60).isEmpty } == true)
            }
        }
        .padding(16).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .task(id: counted) {
            found = nil; waiting = nil
            let (urls, later) = await Organizer.fitting(r, in: org.place.url, openFolders: org.openFolders)
            if !Task.isCancelled { found = urls; waiting = later }
        }
    }
}

/// The files someone was looking for.
struct FoundCard: View {
    @EnvironmentObject var org: Organizer
    let lookup: Lookup

    private var title: String {
        if lookup.hits.isEmpty { return lookup.guessing ? "Looking…" : "I couldn't find that" }
        return lookup.total == 1 ? "I found 1 file" : "I found \(lookup.total) files\(lookup.total > lookup.hits.count ? ". Here are the first \(lookup.hits.count)" : "")"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(title).font(.headline)
                if lookup.guessing { ProgressView().controlSize(.small) }
                Spacer()
                // "find all the STL files" is one step away from putting them together
                if !lookup.hits.isEmpty, lookup.request.kinds != nil, lookup.request.about.isEmpty {
                    Button("Organize These") { var r = lookup.request; r.action = .organize; org.check(r) }
                }
                Button("Close") { org.closeLookup() }.keyboardShortcut(.cancelAction)
            }
            if lookup.hits.isEmpty && !lookup.guessing {
                Text("I looked for \(lookup.request.about.isEmpty ? "" : "“\(lookup.request.about)” in ")\(lookup.request.place ?? "all your folders"). Try another word, or something that's written in it.").font(.callout).foregroundStyle(.secondary)
            } else if lookup.guessing {
                Text("Nothing has exactly that name, so I'm thinking about what else it could be called.").font(.callout).foregroundStyle(.secondary)
            } else if !lookup.guessed.isEmpty {
                Text("I also looked for: \(lookup.guessed.joined(separator: ", ")).").font(.caption).foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                ForEach(lookup.hits.prefix(shown)) { h in
                    row(h)
                    if h.id != lookup.hits.prefix(shown).last?.id { Divider() }
                }
            }
            if lookup.hits.count > shown { Button("Show \(min(lookup.hits.count - shown, 20)) More") { shown += 20 }.buttonStyle(.link) }
        }
        .padding(16).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .onChange(of: lookup.request.text) { _, _ in shown = 8 }
    }
    @State private var shown = 8

    private func row(_ h: Lookup.Hit) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: h.url.path)).resizable().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(h.url.lastPathComponent).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(prettyPath(h.url.deletingLastPathComponent().path) + (h.why.isEmpty ? "" : ", \(h.why)")).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            Button("Open") { NSWorkspace.shared.open(h.url) }
            Button { org.reveal(h.url) } label: { Image(systemName: "magnifyingglass") }.help("Show in Finder").accessibilityLabel("Show in Finder")
        }
        .buttonStyle(.borderless).padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { NSWorkspace.shared.open(h.url) }
        .onDrag { NSItemProvider(object: h.url as NSURL) }          // into a mail, for example
    }
}

/// The rules someone made, each with a button to remove it.
struct RulesList: View {
    @EnvironmentObject var org: Organizer
    var body: some View {
        ForEach(org.rules, id: \.self) { r in
            HStack(spacing: 8) {
                Text(r).lineLimit(2)
                Spacer()
                Button { org.removeRule(r) } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.borderless).help("Remove this rule").accessibilityLabel("Remove rule: \(r)")
            }
        }
    }
}

struct AIBadge: View {
    @EnvironmentObject var ai: AIEngine
    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: ai.kind == .qwen ? "cpu.fill" : ai.kind == .none ? "hourglass" : "exclamationmark.triangle.fill")
                    .foregroundStyle(ai.kind == .qwen ? .green : .orange)
                Text(ai.status).font(.callout).foregroundStyle(.secondary)
            }
            if let p = ai.downloadProgress { ProgressView(value: p).frame(width: 320) }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.quaternary.opacity(0.5), in: Capsule())
        .frame(maxWidth: 700)
    }
}

/// "/Users/x/Desktop/PDFs/Money" -> "Desktop › PDFs › Money"
func prettyPath(_ path: String) -> String {
    let home = Rules.home.path
    let p = path.hasPrefix(home) ? String(path.dropFirst(home.count)) : path
    return p.split(separator: "/").joined(separator: " › ")
}

func typeColor(_ path: String) -> NSColor {
    for comp in path.split(separator: "/").reversed() { if let t = Taxonomy.type(String(comp)) { return t.color } }
    return .secondaryLabelColor
}

// MARK: - Review (grouped by where things go)

struct ReviewView: View {
    @EnvironmentObject var org: Organizer
    let rootName: String
    private var count: Int { org.plan.filter(\.include).count }
    /// The app couldn't tell what it is, so it asks.
    private func asks(_ p: PlanItem) -> Bool { p.unsure && p.canChoose }
    private var groups: [DestGroup] {
        Dictionary(grouping: org.plan.indices.filter { !asks(org.plan[$0]) }, by: { org.plan[$0].destDir.path })
            .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            .map { DestGroup(path: $0.key, idx: $0.value) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Review: \(org.plan.count) item\(org.plan.count == 1 ? "" : "s")" + (groups.isEmpty ? "" : " into \(groups.count) folder\(groups.count == 1 ? "" : "s")")).font(.title2.weight(.semibold))
                    if !org.asked.isEmpty { Text(org.asked).foregroundStyle(.secondary) }
                    Text("Click a name to change it\(org.plan.contains(where: \.canChoose) ? ", or pick another category on the right and it learns from that" : ""). Untick anything you want left where it is.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("All") { for i in org.plan.indices { org.plan[i].include = true } }
                Button("None") { for i in org.plan.indices { org.plan[i].include = false } }
            }
            .padding()
            List {
                let unsure = org.plan.indices.filter { asks(org.plan[$0]) }
                if !unsure.isEmpty {
                    Section {
                        ForEach(unsure, id: \.self) { i in ReviewRow(item: $org.plan[i]) }
                    } header: {
                        HStack(spacing: 8) {
                            Image(systemName: "questionmark.circle.fill").foregroundStyle(.orange)
                            Text("I'm not sure about \(unsure.count == 1 ? "this one" : "these \(unsure.count)"). Where should \(unsure.count == 1 ? "it" : "they") go?").font(.headline)
                        }
                        .padding(.vertical, 3)
                    }
                }
                ForEach(groups) { g in
                    let path = g.path, idx = g.idx
                    Section {
                        ForEach(idx, id: \.self) { i in ReviewRow(item: $org.plan[i]) }
                    } header: {
                        HStack(spacing: 8) {
                            Image(systemName: "folder.fill").foregroundStyle(Color(nsColor: typeColor(path)))
                            Text(prettyPath(org.target.path == org.root.path ? path.replacingOccurrences(of: org.root.path, with: "/" + rootName) : path)).font(.headline)
                            Text("\(idx.count)").foregroundStyle(.secondary)
                            if !FileManager.default.fileExists(atPath: path) {
                                Text("new folder").font(.caption).padding(.horizontal, 6).background(.green.opacity(0.18), in: Capsule())
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            .listStyle(.inset)
            Divider()
            HStack {
                Button("Cancel", role: .cancel) { org.reset() }
                Spacer()
                Text("Nothing is deleted. Undo anytime in History.").foregroundStyle(.secondary).font(.callout)
                Button { Task { await org.apply() } } label: { Text("Apply \(count) Change\(count == 1 ? "" : "s")").padding(.horizontal, 10) }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(count == 0).keyboardShortcut(.defaultAction)
            }
            .padding()
        }
    }
}

struct DestGroup: Identifiable {
    let path: String
    let idx: [Int]
    var id: String { path }
}

struct ReviewRow: View {
    @EnvironmentObject var org: Organizer
    @Binding var item: PlanItem
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Toggle("", isOn: $item.include).labelsHidden().toggleStyle(.checkbox).padding(.top, 3)
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.source.path)).resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text("was: " + prettyPath(item.source.path))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                TextField("New name", text: $item.newName).textFieldStyle(.plain).font(.body.weight(.medium))
                if !item.note.isEmpty {
                    Text(item.note).font(.caption).foregroundStyle(item.unsure ? .orange : .secondary)
                }
                if !item.why.isEmpty { Text("\(item.branch) because \(item.why)").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            if item.canChoose {
                Menu(item.unsure ? "Pick a category" : item.branch.isEmpty ? "No category" : item.branch) {
                    ForEach(Taxonomy.branches.map(\.name) + org.courses.map { Rules.cleanName($0, maxLength: 60) }, id: \.self) { b in
                        Button(b) { org.choose(b, for: item.id) }
                    }
                    Divider()
                    Button("No category") { org.choose("", for: item.id) }
                }
                .fixedSize().help("Change the category. It remembers this for similar files.")
            }
            if item.unit.isFolder {
                Text("whole folder").font(.caption.weight(.medium)).padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.blue.opacity(0.15), in: Capsule())
            }
            Button { NSWorkspace.shared.activateFileViewerSelecting([item.source]) } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.borderless).help("Show in Finder")
        }
        .padding(.vertical, 3)
        .opacity(item.include ? 1 : 0.5)
    }
}

// MARK: - Browse (the tree)

final class Node: Identifiable, Hashable {
    let id: String
    let url: URL
    let name: String
    let isDir: Bool
    let color: NSColor
    let symbol: String
    var count = 0
    lazy var children: [Node]? = loadChildren()

    init(url: URL, name: String? = nil, isDir: Bool, color: NSColor = .secondaryLabelColor, symbol: String = "folder.fill") {
        self.id = url.path
        self.url = url; self.name = name ?? url.lastPathComponent; self.isDir = isDir
        self.color = color; self.symbol = symbol
        if isDir {
            count = ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).filter { !$0.hasPrefix(".") && $0 != "Icon\r" }.count
        }
    }
    static func == (a: Node, b: Node) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    private func loadChildren() -> [Node]? {
        guard isDir else { return nil }
        let fm = FileManager.default
        let items = ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { $0.lastPathComponent != "Icon\r" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var out: [Node] = []
        for i in items.prefix(500) { out.append(Node.make(i, color: color)) }
        return out
    }

    static func make(_ u: URL, color: NSColor) -> Node {
        let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        let dir = (v?.isDirectory ?? false) && !(v?.isPackage ?? false)
        let sym = dir ? "folder.fill" : "doc"
        return Node(url: u, isDir: dir, color: color, symbol: sym)
    }

}

struct BrowseView: View {
    @EnvironmentObject var org: Organizer
    @State private var place = Place.standard[0]
    @State private var roots: [Node] = []
    @State private var selection: Node?
    @State private var search = ""
    @State private var results: [URL]?          // nil while it's still looking

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack {
                    PlacePicker(place: $place)
                    Spacer()
                    Button { reload() } label: { Image(systemName: "arrow.clockwise") }.help("Refresh")
                }
                .padding(10)
                TextField("Search everything in \(place.name)", text: $search)
                    .textFieldStyle(.roundedBorder).padding(.horizontal, 10).padding(.bottom, 8)
                if search.count >= 2, results?.isEmpty == true {
                    ContentUnavailableView.search(text: search).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if search.count >= 2 {
                    List(results ?? [], id: \.path) { u in
                        Button { selection = Node.make(u, color: .secondaryLabelColor) } label: {
                            VStack(alignment: .leading) {
                                Text(u.lastPathComponent)
                                Text(prettyPath(u.deletingLastPathComponent().path)).font(.caption).foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.plain)
                    }
                } else if roots.isEmpty {
                    ContentUnavailableView("Not organized yet", systemImage: "folder",
                                           description: Text("Use Clean Up on \(place.name) and its folders show up here."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(roots, children: \.children, selection: $selection) { n in
                        HStack(spacing: 8) {
                            Image(systemName: n.symbol).foregroundStyle(Color(nsColor: n.color)).frame(width: 18)
                            Text(n.name)
                            Spacer()
                            if n.isDir { Text("\(n.count)").font(.caption).foregroundStyle(.secondary) }
                        }
                        .tag(n)
                    }
                }
            }
            .frame(minWidth: 380, idealWidth: 440, maxHeight: .infinity, alignment: .top)

            DetailPane(node: selection, nothing: search.count < 2 && roots.isEmpty)
                .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Browse")
        .onAppear { if org.root.path != place.url.path, let p = Place.standard.first(where: { $0.url == org.root }) { place = p }; reload() }
        .onChange(of: place) { _, _ in reload() }
        .task(id: search + "|" + place.id) { await runSearch() }
    }

    private func reload() {
        selection = nil
        let fm = FileManager.default
        var out: [Node] = []
        let folders = ((try? fm.contentsOfDirectory(at: place.url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .filter { Inventory.isDir($0) && FinderLook.isOurs($0) }
        for u in folders.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            let t = Taxonomy.type(u.lastPathComponent)
            out.append(Node(url: u, isDir: true, color: t?.color ?? .secondaryLabelColor, symbol: t?.symbol ?? "folder.fill"))
        }
        roots = out
    }

    /// Waits until the typing stops and looks in the background, because a home folder can hold a million files.
    private func runSearch() async {
        let words = search.lowercased().split(separator: " ").map(String.init), folder = place.url
        guard search.count >= 2, !words.isEmpty else { results = nil; return }
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }
        let looking = Task.detached { () -> [URL] in
            var found: [URL] = []
            guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
            while !Task.isCancelled, found.count < 300, let u = e.nextObject() as? URL {
                let name = u.lastPathComponent.lowercased()
                if words.allSatisfy(name.contains) { found.append(u) }
            }
            return found
        }
        let found = await withTaskCancellationHandler { await looking.value } onCancel: { looking.cancel() }
        if !Task.isCancelled { results = found }
    }
}

struct DetailPane: View {
    let node: Node?
    var nothing = false         // nothing on the left to pick

    var body: some View {
        if let n = node {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: n.symbol).font(.title).foregroundStyle(Color(nsColor: n.color))
                    VStack(alignment: .leading) {
                        Text(n.name).font(.title3.weight(.semibold)).lineLimit(2)
                        Text(prettyPath(n.url.deletingLastPathComponent().path)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if n.isDir {
                    Text("\(n.count) item\(n.count == 1 ? "" : "s") inside").foregroundStyle(.secondary)
                    HStack {
                        Button("Open in Finder") { NSWorkspace.shared.open(n.url) }
                    }
                } else {
                    QuickLookPreview(url: n.url).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    HStack {
                        Button("Open") { NSWorkspace.shared.open(n.url) }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([n.url]) }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding()
        } else if nothing {
            Color.clear
        } else {
            ContentUnavailableView("Pick something on the left", systemImage: "sidebar.left",
                                   description: Text("Open a folder to see its branches and files."))
        }
    }

}

struct QuickLookPreview: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> QLPreviewView {
        let v = QLPreviewView(frame: .zero, style: .normal)!
        v.autostarts = true
        return v
    }
    func updateNSView(_ v: QLPreviewView, context: Context) { v.previewItem = url as NSURL }
}

// MARK: - History

struct HistoryView: View {
    @EnvironmentObject var org: Organizer
    var body: some View {
        Group {
            if let file = org.openRun, let rec = org.record(file) {
                RunDetailView(rec: rec)
            } else if org.history.isEmpty {
                ContentUnavailableView("No cleanups yet", systemImage: "clock",
                                       description: Text("Every cleanup shows up here: what moved, where it went, and an undo button."))
            } else {
                List(org.history) { rec in
                    Button { org.openRun = rec.file } label: {
                        HStack {
                            Image(systemName: rec.undone ? "arrow.uturn.backward.circle" : "checkmark.circle.fill")
                                .foregroundStyle(rec.undone ? Color.secondary : Color.green).font(.title2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rec.date.formatted(date: .abbreviated, time: .shortened)).font(.headline)
                                Text("\(rec.moves.count) items in \(URL(fileURLWithPath: rec.folder).lastPathComponent) → \(rec.byFolder.count) folders" + (rec.undone ? " · undone" : ""))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle()).padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .navigationTitle("History")
        .onAppear { org.loadHistory() }
    }
}

struct RunDetailView: View {
    @EnvironmentObject var org: Organizer
    let rec: RunRecord
    @State private var search = ""
    @State private var message = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { org.openRun = nil } label: { Label("All Cleanups", systemImage: "chevron.left") }.buttonStyle(.borderless)
                Spacer()
                TextField("Search", text: $search).textFieldStyle(.roundedBorder).frame(width: 220)
                if !rec.undone { Button("Undo All") { message = org.undo(rec) } }
            }
            .padding([.horizontal, .top])
            VStack(alignment: .leading, spacing: 2) {
                Text(rec.date.formatted(date: .complete, time: .shortened)).font(.title2.weight(.semibold))
                Text("\(rec.moves.count) items from \(prettyPath(rec.folder)) went into \(rec.byFolder.count) folders. Nothing was deleted.")
                    .foregroundStyle(.secondary)
                if !message.isEmpty { Text(message).foregroundStyle(.blue).padding(.top, 4) }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding()
            List {
                ForEach(rec.byFolder) { group in
                    let moves = group.moves.filter { search.isEmpty || $0.to.localizedCaseInsensitiveContains(search) || $0.from.localizedCaseInsensitiveContains(search) }
                    if !moves.isEmpty {
                        Section {
                            ForEach(moves, id: \.to) { m in row(m) }
                        } header: {
                            HStack {
                                Image(systemName: "folder.fill").foregroundStyle(Color(nsColor: typeColor(group.folder)))
                                Text(prettyPath(group.folder)).font(.headline)
                                Text("\(group.moves.count)").foregroundStyle(.secondary)
                                Spacer()
                                Button("Open Folder") { NSWorkspace.shared.open(URL(fileURLWithPath: group.folder)) }.buttonStyle(.borderless)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
        }
    }

    private func row(_ m: Move) -> some View {
        let restored = rec.isRestored(m)
        let current = restored ? m.from : m.to
        let exists = FileManager.default.fileExists(atPath: current)
        return HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: current)).resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text((m.to as NSString).lastPathComponent).font(.body.weight(.medium)).strikethrough(restored)
                Text("was \((m.from as NSString).lastPathComponent) in \(prettyPath((m.from as NSString).deletingLastPathComponent))")
                    .font(.caption).foregroundStyle(.secondary)
                if restored { Text("Put back").font(.caption).foregroundStyle(.orange) }
                else if !exists { Text("Moved or renamed since").font(.caption).foregroundStyle(.orange) }
            }
            Spacer()
            if exists {
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: current)) } label: { Image(systemName: "eye") }.help("Open")
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: current)]) } label: { Image(systemName: "magnifyingglass") }.help("Show in Finder")
            }
            if !restored && exists { Button("Undo") { message = org.undoOne(rec, m) } }
        }
        .buttonStyle(.borderless).padding(.vertical, 3)
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var org: Organizer
    /// Only people who listed classes in an older version still see them. Read once, so emptying the box doesn't hide it mid-edit.
    @State private var hadClasses = !(UserDefaults.standard.string(forKey: "courses") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    @EnvironmentObject var ai: AIEngine
    @EnvironmentObject var updater: Updater

    var body: some View {
        Form {
            Section("Updates") {
                HStack {
                    VStack(alignment: .leading) {
                        Text("Version \(Updater.current)")
                        Text(updater.message).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Check for Updates") { Task { await updater.check() } }.disabled(updater.state == .checking || updater.state == .installing)
                }
                Toggle("Look for a new version every 7 days", isOn: $updater.automatic)
            }
            if !org.rules.isEmpty { Section("Your rules") { RulesList() } }
            Section {
                AIBadge()
                let models = QwenChoice.options
                if models.count > 1 {
                    Picker("Model", selection: Binding(get: { ai.choice.id }, set: { id in
                        if let c = models.first(where: { $0.id == id }) { Task { await ai.switchModel(c) } }
                    })) {
                        ForEach(models, id: \.id) { Text($0.label).tag($0.id) }
                    }
                    Text("The trained one names and sorts files by their names and text. The normal one still does pictures, your rules, requests and talking. The trained one sounds sure even when it's wrong, so look at the plan before you apply it. To let it look at files it already knows, press Forget All below.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("AI (runs on this Mac)") }
            TalkSettings()
            Section("Memory") {
                HStack {
                    VStack(alignment: .leading) {
                        Text("It remembers \(org.remembered) item\(org.remembered == 1 ? "" : "s")")
                        Text("Each one keeps its name and category, even after an undo, so organizing again doesn't read it again. Files you edit are read again. Categories and names you corrected are kept even if you press Forget All.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Forget All") { org.forgetFiles() }.disabled(org.remembered == 0 || org.isBusy)
                        .help("The next cleanup reads every file again, for example after picking a better model")
                }
            }
            Section("Cleaning") {
                Toggle("Show the review before moving anything", isOn: $org.reviewFirst)
                Toggle("Open my folders and re-sort what's inside", isOn: $org.openFolders)
                Toggle("Get new files ready in the background", isOn: $org.prepareAhead)
                Text("While the app is open and your Mac is plugged in with the lid open, it looks for new files in folders you organized before and works out their names and categories. Nothing moves until you say so.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if hadClasses {
                Section {
                    TextEditor(text: $org.coursesText).font(.body.monospaced()).frame(minHeight: 110)
                } header: { Text("Your classes (one per line)") } footer: {
                    Text("Each class gets its own folder.")
                }
            }
            Section("The folders") {
                ForEach(Taxonomy.types) { t in
                    HStack {
                        Image(systemName: t.symbol).foregroundStyle(Color(nsColor: t.color)).frame(width: 20)
                        Text(t.name)
                        Text(t.hint).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("Inside each one: " + Taxonomy.branches.map(\.name).joined(separator: ", ") + ". A folder is only made when something goes in it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
    }
}
