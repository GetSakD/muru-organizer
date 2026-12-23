import SwiftUI
import AppKit

/// A check for layout mistakes: goes through the screens with made-up files and saves a picture of each, light and dark.
/// It uses no AI, and its window is never shown.
///   FileOrganizer --snapshot FOLDER
@MainActor
enum Snapshot {
    static let folder: URL? = {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--snapshot"), i + 1 < a.count else { return nil }
        return URL(fileURLWithPath: a[i + 1], isDirectory: true)
    }()

    private static var window: NSWindow?

    static func start() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)            // no Dock icon, and it can't come to the front
        let org = Organizer(prepareAI: false), talk = Talk()
        let view = ContentView()
            .environmentObject(org).environmentObject(org.ai).environmentObject(Updater()).environmentObject(StorageCleaner()).environmentObject(talk)
            .frame(minWidth: 1000, minHeight: 640)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        w.contentView = NSHostingView(rootView: view)
        window = w
        Task { await run(talk, org) }
        app.run()
    }

    private static func run(_ talk: Talk, _ org: Organizer) async {
        guard let folder else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await take("1 before", folder)
        await screens(org, folder)
        talk.demo(.thinking, [])
        await take("2 started", folder)
        talk.demo(.speaking, ["Hi! What should I organize?"])
        await take("3 talking", folder)
        talk.demo(.listening, ["Hi! What should I organize?", "Organize the PDFs in my downloads from last week, but leave the ones about the robot lab alone.",
                               "52 files go to School, 17 to Personal and 5 to Work. I wasn't sure about 3 of them. Should I go ahead?"])
        await take("4 longer", folder)
        exit(0)
    }

    private static func screens(_ org: Organizer, _ folder: URL) async {
        let sample = folder.appendingPathComponent("Sample")
        try? FileManager.default.createDirectory(at: sample, withIntermediateDirectories: true)
        for n in ["bracket v2.stl", "hinge_final.stl", "phone stand.stl", "Water Bill.pdf", "IMG_2041.jpg", "IMG_2042.jpg", "notes.txt"] {
            let f = sample.appendingPathComponent(n)
            try? Data(n.utf8).write(to: f)
            try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3 * 86_400)], ofItemAtPath: f.path)
        }
        org.place = Place(sample)
        org.check(Request("stl files and group them all together nothing else leave everything else untouched"))
        await take("5 check", folder)
        org.toCheck = nil
        org.check(Request("sort the photos about the beach by person"))
        await take("6 check with more", folder)
        org.toCheck = nil
        let goal = folder.appendingPathComponent("Documents")
        try? FileManager.default.createDirectory(at: goal, withIntermediateDirectories: true)
        org.check(Request("move the stl files to \(goal.path)"))
        await take("6 move", folder)
        org.toCheck = nil
        org.check(Request("put the stl files in a folder called Prints and the photos in a folder called Trip"))
        await take("6 two things", folder)
        org.toCheck = nil
        await org.scan(folder: sample, request: Request("put the mp3 files in a folder called Songs"))
        org.nextAsk = "put the photos in a folder called Trip"
        await take("6 the next thing", folder)
        org.reset()
        org.askProblem = "Tell me which files and which folder, for example: group the STL files in Downloads together."
        await take("7 problem", folder)
        org.askProblem = ""
        org.find(Request("find the stl files in \(sample.path)"))
        await org.lookupDone()
        await take("7 found", folder)
        org.find(Request("where's my purple elephant contract in \(sample.path)"))
        await org.lookupDone()
        await take("7 not found", folder)
        await org.scan(folder: sample, request: Request("sort everything by month and keep the names"))
        for i in org.plan.indices.prefix(2) { org.plan[i].unsure = true; org.plan[i].canChoose = true; org.plan[i].note = "AI wasn't sure what this is. Rename it here or untick it." }
        await take("8 review", folder)
        org.reset()
        await org.scan(folder: sample, request: Request("group the mp3 files in one folder"))
        await take("8 nothing found", folder)
        org.reset()
        for s in SidebarItem.allCases.dropFirst() { org.section = s; await take("9 " + s.rawValue, folder) }
        org.section = .cleanUp
    }

    private static func take(_ name: String, _ folder: URL) async {
        for look in [NSAppearance.Name.aqua, .darkAqua] {
            guard let w = window, let v = w.contentView else { return }
            w.appearance = NSAppearance(named: look)
            try? await Task.sleep(for: .seconds(look == .aqua ? 1 : 0.4))
            v.layoutSubtreeIfNeeded()
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { print("\(name): no picture"); continue }
            if let g = NSGraphicsContext(bitmapImageRep: rep) {         // or white text ends up on nothing in dark mode
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = g
                w.effectiveAppearance.performAsCurrentDrawingAppearance { NSColor.windowBackgroundColor.setFill(); v.bounds.fill() }
                NSGraphicsContext.restoreGraphicsState()
            }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + (look == .aqua ? "" : " dark") + ".png"))
        }
        print("\(name): \(window?.contentView?.fittingSize ?? .zero) needed")
    }
}
