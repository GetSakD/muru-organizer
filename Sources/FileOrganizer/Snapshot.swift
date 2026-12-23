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
        await screens(talk, org, folder)
        talk.demo(.thinking, [])
        await take("2 started", folder)
        talk.demo(.speaking, ["Hi! What should I organize?"])
        await take("3 talking", folder)
        talk.demo(.listening, ["Hi! What should I organize?", "Organize the PDFs in my downloads from last week, but leave the ones about the robot lab alone.",
                               "52 files go to School, 17 to Personal and 5 to Work. I wasn't sure about 3 of them. Should I go ahead?"])
        await take("4 longer", folder)
        exit(0)
    }

    private static func screens(_ talk: Talk, _ org: Organizer, _ folder: URL) async {
        let sample = folder.appendingPathComponent("Sample")
        try? FileManager.default.createDirectory(at: sample, withIntermediateDirectories: true)
        for n in ["bracket v2.stl", "hinge_final.stl", "phone stand.stl", "Water Bill.pdf", "IMG_2041.jpg", "IMG_2042.jpg", "notes.txt", "old song.mp3"] {
            let f = sample.appendingPathComponent(n)
            try? Data(n.utf8).write(to: f)
            try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3 * 86_400)], ofItemAtPath: f.path)
        }
        org.place = Place(sample)
        talk.demo(.off, ["i need all the bambulab studio files and all the 3d print files into a 3d print folder",
                         "Bambu Studio files and 3D print files in Sample, into a folder called 3d print. I'm looking for them now, and nothing moves yet."])
        await take("5 message", folder)
        talk.demo(.off, ["put those things over there", "Which files do you mean?", "whats the weather", Understood.onlyFiles])
        await take("5 question", folder)
        await org.scan(folder: sample, request: Request("put all the 3d print files in a folder called 3d print and keep the names"))
        talk.demo(.off, ["put all the 3d print files in a folder called 3d print", "3 files go to 3D Print. Should I go ahead?"])
        await take("6 plan with messages", folder)
        org.reset()
        talk.demo(.off, [])
        await org.scan([(sample, Request("put the 3d print files in a folder called Prints and keep the names")), (sample, Request("delete the mp3 files")), (sample, Request("put everything else in a folder called Misc and keep the names"))], in: sample)
        talk.demo(.off, ["put the 3d print files in Prints, delete the mp3 files and put everything else in Misc", "4 files go to Misc and 3 to Prints. 1 file goes to the Trash: old song.mp3. Should I go ahead?"])
        await take("6 several steps", folder)
        org.reset()
        talk.demo(.off, [])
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
        org.closeLookup()
        await org.scan(folder: sample, request: Request("group the wav files in one folder"))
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
