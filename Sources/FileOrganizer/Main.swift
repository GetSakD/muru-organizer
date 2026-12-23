import Foundation

/// Opens the window, or runs one cleanup in Terminal:
///   FileOrganizer --preview ~/Downloads
///   FileOrganizer --clean ~/Downloads [--rule "leave zip files alone"] [--redo] [--ollama MODEL] [--trained FOLDER]
///   FileOrganizer --clean ~/Desktop --ask "put bank statements in a folder called Taxes"
///   FileOrganizer --storage ~/Downloads
///   FileOrganizer --prepare [--ollama MODEL]   gets new files ready in folders that were organized before; moves nothing
///   FileOrganizer --talk [--ollama MODEL]      a conversation, typed instead of spoken
///   FileOrganizer --type [--ollama MODEL] [--in FOLDER] [--trash FOLDER]      the same as typing in the window
///   FileOrganizer --voice-check                it listens to its own voice and prints what it heard
///   FileOrganizer --explain                    how it reads each request typed in; does nothing
///   FileOrganizer --find "where's my passport?"
///   FileOrganizer --undo
///   FileOrganizer --update
///   FileOrganizer --snapshot FOLDER            pictures of every screen, without opening a window
@main
enum Main {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.first == "--snapshot" { MainActor.assumeIsolated { Snapshot.start() }; return }
        guard let first = args.first, ["--preview", "--clean", "--undo", "--update", "--storage", "--prepare", "--talk", "--type", "--voice-check", "--explain", "--find"].contains(first) else { FileOrganizerApp.main(); return }
        Task { @MainActor in
            await terminal(args)
            exit(0)
        }
        RunLoop.main.run()
    }

    @MainActor
    private static func terminal(_ args: [String]) async {
        if args[0] == "--update" {
            let updater = Updater()
            await updater.check()
            print(updater.message)
            if case .available = updater.state { await updater.install(); print(updater.message) }
            return
        }
        if args[0] == "--explain" {
            while let line = readLine() { print(line, CustomRules.fromWords(line).map { "a rule: " + $0 } ?? Request(line).reading, separator: "  =>  ") }
            return
        }
        if args[0] == "--voice-check" { await Speech().check(); return }
        if args[0] == "--storage" {         // only lists, never removes
            guard args.count == 2 else { print("Which folder?"); exit(2) }
            let folder = URL(fileURLWithPath: (args[1] as NSString).expandingTildeInPath).standardizedFileURL
            guard let r = StorageScan.run(folder) else { return }
            func show(_ what: String, _ f: StoredFile) { print("\(what)\t\(f.size)\t\(f.id.dropFirst(folder.path.count + 1))\(f.inside.map { "  (part of a \($0))" } ?? "")") }
            for set in r.duplicates { show("keep", set[0]); set.dropFirst().forEach { show("copy", $0) } }
            r.installers.forEach { show("installer", $0) }
            r.large.forEach { show("large", $0) }
            return
        }
        let org = Organizer(prepareAI: false)
        if args[0] == "--undo" {
            print(org.history.first { !$0.undone }.map(org.undo) ?? "Nothing to undo.")
            return
        }
        if args[0] == "--find" {
            if args.count == 4, args[2] == "--ollama" { org.ai.ollamaOnly = args[3] }
            guard args.count >= 2 else { print("What are you looking for?"); exit(2) }
            var r = Request(args[1])
            r.action = .find
            if org.ai.ollamaOnly != nil || args.contains("--ai") { await org.ai.ready() }
            org.find(r)
            await org.lookupDone()
            for h in org.lookup?.hits ?? [] { print(h.url.path + (h.why.isEmpty ? "" : "  (\(h.why))")) }
            return
        }
        if args[0] == "--prepare" {
            if args.count == 3, args[1] == "--ollama" { org.ai.ollamaOnly = args[2] }
            await org.prepareNewFiles()
            org.ready.forEach { print("\($0.count) ready in \($0.place.name)") }
            return
        }
        if args[0] == "--talk" || args[0] == "--type" {
            func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
            org.ai.ollamaOnly = value("--ollama")
            if let t = value("--trained") { org.ai.use(trained: URL(fileURLWithPath: t)) }
            if let f = value("--in") { org.place = Place(URL(fileURLWithPath: (f as NSString).expandingTildeInPath).standardizedFileURL) }
            await org.ai.ready()
            if let bin = value("--trash") { org.toTrash = { try FileManager.default.moveItem(at: $0, to: URL(fileURLWithPath: bin).appendingPathComponent($0.lastPathComponent)) } }
            // for the tests: files go to the folder after --trash instead of the real Trash
            var found = StorageReport(), ticked: Set<String> = []
            let bin = value("--trash").map { URL(fileURLWithPath: $0) }
            let dialog = Dialog(org: org, findSpace: { folder, asked in
                guard bin != nil, let r = StorageScan.run(folder, asked: asked) else { return Dialog.Found(say: "Storage only works in the app's window.") }
                (found, ticked) = (r, asked.toTrash ? r.spare : [])
                return Dialog.Found(say: r.words(asked, in: Place(folder).name, ticked: ticked), ticked: ticked.count)
            }, trash: {
                guard let bin else { return "Storage only works in the app's window." }
                return StorageScan.trash(ticked, in: found) { try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent)) }.words
            }, tell: { print($0) })
            dialog.typing = args[0] == "--type"
            if !dialog.typing { print(dialog.greeting()) }
            while let words = readLine() {
                print("> \(words)")
                let a = await dialog.answer(words)
                print(a.say)
                if a.over { return }
            }
            return
        }
        guard args.count >= 2, !args[1].hasPrefix("--") else { print("Which folder?"); exit(2) }
        var extra: [String] = [], request: Request?, aimed: Request?
        var i = 2
        while i < args.count {
            switch args[i] {
            case "--rule" where i + 1 < args.count: extra.append(args[i + 1]); i += 1
            case "--ollama" where i + 1 < args.count: org.ai.ollamaOnly = args[i + 1]; i += 1
            case "--trained" where i + 1 < args.count: org.ai.use(trained: URL(fileURLWithPath: (args[i + 1] as NSString).expandingTildeInPath, isDirectory: true)); i += 1
            case "--ask" where i + 1 < args.count: request = Request(args[i + 1]); i += 1
            case "--redo": org.redo = true
            default: print("I don't know \(args[i])"); exit(2)
            }
            i += 1
        }
        var folder = URL(fileURLWithPath: (args[1] as NSString).expandingTildeInPath).standardizedFileURL
        if let request {
            guard request.action == .organize, let named = request.folder(current: folder) else { print("I can't do that here."); exit(2) }
            folder = named
            if let cant = request.cant, request.isEmpty { print(cant); return }
            do { aimed = try request.aimed(from: folder) } catch Request.Trouble.text(let why) { print(why); exit(2) } catch {}
        }
        await org.scan(folder: folder, extraRules: extra, request: aimed)
        if !org.asked.isEmpty { print("Looking for: \(org.asked)") }
        for p in org.plan {
            print("\(p.source.path.dropFirst(folder.path.count + 1))  ->  \(p.destDir.path.dropFirst(org.target.path.count + 1))/\(p.newName)\(p.unsure ? "  (not sure)" : "")")
        }
        if args[0] == "--clean", !org.plan.isEmpty { await org.apply() }
        if case .done(let msg) = org.phase { print(msg) }
    }
}
