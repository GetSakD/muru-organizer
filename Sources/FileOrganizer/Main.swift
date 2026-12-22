import Foundation

/// Opens the window, or runs one cleanup in Terminal:
///   FileOrganizer --preview ~/Downloads
///   FileOrganizer --clean ~/Downloads [--rule "leave zip files alone"] [--redo] [--ollama MODEL]
///   FileOrganizer --undo
///   FileOrganizer --update
@main
enum Main {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let first = args.first, ["--preview", "--clean", "--undo", "--update"].contains(first) else { FileOrganizerApp.main(); return }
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
        let org = Organizer(prepareAI: false)
        if args[0] == "--undo" {
            print(org.history.first { !$0.undone }.map(org.undo) ?? "Nothing to undo.")
            return
        }
        guard args.count >= 2, !args[1].hasPrefix("--") else { print("Which folder?"); exit(2) }
        var extra: [String] = []
        var i = 2
        while i < args.count {
            switch args[i] {
            case "--rule" where i + 1 < args.count: extra.append(args[i + 1]); i += 1
            case "--ollama" where i + 1 < args.count: org.ai.ollamaOnly = args[i + 1]; i += 1
            case "--redo": org.redo = true
            default: print("I don't know \(args[i])"); exit(2)
            }
            i += 1
        }
        let folder = URL(fileURLWithPath: (args[1] as NSString).expandingTildeInPath).standardizedFileURL
        await org.scan(folder: folder, extraRules: extra)
        for p in org.plan {
            print("\(p.source.path.dropFirst(folder.path.count + 1))  ->  \(p.destDir.path.dropFirst(folder.path.count + 1))/\(p.newName)\(p.unsure ? "  (not sure)" : "")")
        }
        if args[0] == "--clean", !org.plan.isEmpty { org.apply() }
        if case .done(let msg) = org.phase { print(msg) }
    }
}
