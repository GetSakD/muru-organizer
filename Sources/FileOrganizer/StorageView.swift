import SwiftUI
import AppKit

@MainActor
final class StorageCleaner: ObservableObject {
    enum Phase { case idle, scanning, results, trashing }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var status = ""
    @Published private(set) var report = StorageReport()
    @Published private(set) var message = ""
    @Published var ticked = Set<String>()
    private var job: Task<StorageReport?, Never>?

    var tickedSize: Int64 { report.all.filter { ticked.contains($0.id) }.reduce(0) { $0 + $1.size } }

    /// `asked`: only what someone asked for.
    func scan(_ root: URL, asked: Request? = nil) {
        phase = .scanning
        status = ""; message = ""; ticked = []; report = StorageReport()
        let job = Task.detached {
            StorageScan.run(root, asked: asked) { s in Task { @MainActor in self.status = s } }
        }
        self.job = job
        Task {
            if let r = await job.value { report = r; phase = .results } else { phase = .idle }
        }
    }

    func cancel() { job?.cancel() }

    /// Scans, waits, and says what it found. If they want it gone, the spare ones are ticked, and a yes moves those.
    func report(for root: URL, _ asked: Request) async -> Dialog.Found {
        guard phase != .trashing else { return Dialog.Found(say: "I'm still moving files to the Trash. Ask me again in a moment.") }
        job?.cancel()
        scan(root, asked: asked)
        while phase == .scanning && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
        guard phase == .results else { return Dialog.Found(say: "Okay, I stopped looking.") }
        if asked.toTrash { ticked = report.spare }
        return Dialog.Found(say: report.words(asked, in: Place(root).url == Place.everything.url ? "your home folder" : Place(root).name, ticked: ticked), ticked: ticked.count)
    }

    /// After a yes: what is ticked on the screen right now.
    func trashTicked() async -> String {
        guard phase == .results, !ticked.isEmpty else { return "Nothing is ticked, so nothing went to the Trash." }
        trash()
        while phase == .trashing { try? await Task.sleep(for: .milliseconds(100)) }
        return message
    }

    func set(_ f: StoredFile, _ on: Bool) { if on { ticked.insert(f.id) } else { ticked.remove(f.id) } }

    /// The last copy that isn't ticked can't be ticked.
    func isLastCopy(_ f: StoredFile, in set: [StoredFile]) -> Bool {
        !ticked.contains(f.id) && set.allSatisfy { $0.id == f.id || ticked.contains($0.id) }
    }

    func tickExtraCopies() {
        for set in report.duplicates {
            ticked.remove(set[0].id)
            set.dropFirst().forEach { ticked.insert($0.id) }
        }
    }

    func trash() {
        let chosen = ticked, now = report
        phase = .trashing
        Task {
            let r = await Task.detached {
                StorageScan.trash(chosen, in: now) { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
            }.value
            report.remove(r.gone)
            ticked = []
            message = r.words
            phase = .results
        }
    }
}

private func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

struct StorageView: View {
    @EnvironmentObject var storage: StorageCleaner
    @State private var place = Place.everything
    @State private var asking = false

    var body: some View {
        VStack(spacing: 0) {
            switch storage.phase {
            case .idle: start
            case .scanning: scanning
            case .trashing: ProgressView("Moving to the Trash…").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .results: results
            }
        }
        .navigationTitle("Storage")
    }

    private var start: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "internaldrive").font(.system(size: 54, weight: .light)).foregroundStyle(.tint)
            Text("Free up space").font(.largeTitle.weight(.semibold))
            Text("Finds duplicates, huge files and old installers.\nYou tick what goes, and it moves to the Trash, so you can still get it back.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            DiskSpace()
            PlacePicker(place: $place, first: [.everything])
            Button { storage.scan(place.url) } label: {
                Label("Scan \(place.name)", systemImage: "magnifyingglass")
                    .font(.title3.weight(.semibold)).padding(.horizontal, 22).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
            Spacer()
        }
        .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var scanning: some View {
        VStack(spacing: 16) {
            Spacer()
            ProgressView()
            Text(storage.status).font(.headline)
            Text("Nothing is removed until you choose it.").foregroundStyle(.secondary)
            Button("Cancel", role: .cancel) { storage.cancel() }
            Spacer()
        }
        .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var results: some View {
        VStack(spacing: 0) {
            HStack {
                DiskSpace()
                Spacer()
                PlacePicker(place: $place, first: [.everything])
                Button("Scan Again") { storage.scan(place.url) }
            }
            .padding()
            if !storage.message.isEmpty {
                HStack {
                    Text(storage.message).foregroundStyle(.blue)
                    Button("Open Trash") { NSWorkspace.shared.open(Rules.home.appendingPathComponent(".Trash")) }.buttonStyle(.borderless)
                    Spacer()
                }
                .padding([.horizontal, .bottom])
            }
            if storage.report.isEmpty {
                ContentUnavailableView("Nothing to clean up", systemImage: "checkmark.circle",
                                       description: Text("I didn't find anything like that here."))
            } else {
                list
            }
            Divider()
            HStack {
                Text("\(storage.ticked.count) selected, \(bytes(storage.tickedSize))").foregroundStyle(.secondary)
                Spacer()
                Button { asking = true } label: { Text("Move to Trash…").padding(.horizontal, 10) }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(storage.ticked.isEmpty)
            }
            .padding()
        }
        .confirmationDialog("Move \(storage.ticked.count) file\(storage.ticked.count == 1 ? "" : "s") (\(bytes(storage.tickedSize))) to the Trash?", isPresented: $asking) {
            Button("Move to Trash", role: .destructive) { storage.trash() }
        } message: {
            Text("To get a file back, right-click it in the Trash and choose Put Back.")
        }
    }

    private var list: some View {
        List {
            if !storage.report.asked.isEmpty {
                Section {
                    ForEach(storage.report.asked) { StorageRow(file: $0) }
                } header: {
                    header("What you asked for", total(storage.report.asked)) {
                        Button("Tick All") { storage.report.asked.forEach { storage.set($0, true) } }
                    }
                }
            }
            if !storage.report.duplicates.isEmpty {
                Section {
                    ForEach(storage.report.duplicates, id: \.[0].id) { set in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(set.count) copies of the same file, \(bytes(set[0].size)) each").font(.caption).foregroundStyle(.secondary)
                            ForEach(set) { f in StorageRow(file: f, set: set) }
                        }
                        .padding(.vertical, 4)
                    }
                } header: {
                    header("Duplicates", storage.report.duplicates.reduce(0) { $0 + StorageScan.extra($1) }) {
                        Button("Tick Extra Copies") { storage.tickExtraCopies() }.help("Keeps one copy of each file")
                    }
                }
            }
            if !storage.report.installers.isEmpty {
                Section {
                    ForEach(storage.report.installers) { StorageRow(file: $0) }
                } header: {
                    header("Installers older than 30 days", total(storage.report.installers)) {
                        Button("Tick All") { storage.report.installers.forEach { storage.set($0, true) } }
                    }
                }
            }
            if !storage.report.large.isEmpty {
                Section {
                    ForEach(storage.report.large) { StorageRow(file: $0) }
                } header: {
                    header(storage.report.large.allSatisfy { $0.size >= StorageScan.largeSize } ? "Files over \(bytes(StorageScan.largeSize))" : "The biggest files", total(storage.report.large)) { EmptyView() }
                }
            }
        }
        .listStyle(.inset)
    }

    private func total(_ files: [StoredFile]) -> Int64 { files.reduce(0) { $0 + $1.size } }

    private func header<B: View>(_ title: String, _ size: Int64, @ViewBuilder button: () -> B) -> some View {
        HStack {
            Text(title).font(.headline)
            Text("up to \(bytes(size))").foregroundStyle(.secondary)
            Spacer()
            button().buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }
}

struct StorageRow: View {
    @EnvironmentObject var storage: StorageCleaner
    let file: StoredFile
    var set: [StoredFile] = []

    var body: some View {
        let last = !set.isEmpty && storage.isLastCopy(file, in: set)
        HStack(spacing: 12) {
            Toggle("", isOn: Binding(get: { storage.ticked.contains(file.id) }, set: { storage.set(file, $0) }))
                .labelsHidden().toggleStyle(.checkbox).disabled(last)
                .accessibilityLabel("Move \(file.url.lastPathComponent) to the Trash")
                .help(last ? "One copy always stays" : "Move to the Trash")
            Image(nsImage: NSWorkspace.shared.icon(forFile: file.id)).resizable().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(prettyPath(file.url.deletingLastPathComponent().path) + (file.inside.map { " (part of a \($0))" } ?? ""))
                    .font(.caption).foregroundStyle(file.inside == nil ? Color.secondary : Color.orange).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if last { Text("stays").font(.caption).foregroundStyle(.green) }
            Text(file.modified.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
            Text(bytes(file.size)).monospacedDigit().frame(width: 80, alignment: .trailing)
            Button { NSWorkspace.shared.activateFileViewerSelecting([file.url]) } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.borderless).help("Show in Finder")
        }
    }
}

struct DiskSpace: View {
    var body: some View {
        let v = try? URL(fileURLWithPath: Rules.home.path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        if let free = v?.volumeAvailableCapacityForImportantUsage, let total = v?.volumeTotalCapacity {
            Label("\(bytes(free)) free of \(bytes(Int64(total)))", systemImage: "internaldrive").foregroundStyle(.secondary)
        }
    }
}
