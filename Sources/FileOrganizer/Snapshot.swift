import SwiftUI
import AppKit

/// A check for layout mistakes: opens the window without the AI, shows a conversation, and saves a picture of the window at each step.
///   FileOrganizer --snapshot FOLDER
@MainActor
enum Snapshot {
    static let folder: URL? = {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--snapshot"), i + 1 < a.count else { return nil }
        return URL(fileURLWithPath: a[i + 1], isDirectory: true)
    }()

    static func run(_ talk: Talk) async {
        guard let folder else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await take("1 before", folder)
        talk.demo(.thinking, [])
        await take("2 started", folder)
        talk.demo(.speaking, ["Hi! What should I organize?"])
        await take("3 talking", folder)
        talk.demo(.listening, ["Hi! What should I organize?", "Organize the PDFs in my downloads from last week, but leave the ones about the robot lab alone.",
                               "52 files go to School, 17 to Personal and 5 to Work. I wasn't sure about 3 of them. Should I go ahead?"])
        await take("4 longer", folder)
        exit(0)
    }

    private static func take(_ name: String, _ folder: URL) async {
        try? await Task.sleep(for: .seconds(1.5))
        guard let w = NSApp.windows.first(where: { $0.contentView != nil && $0.frame.width > 300 }), let v = w.contentView,
              let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { print("\(name): no window"); return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
        print("\(name): window \(w.frame.size), smallest \(w.contentMinSize), screen \(w.screen?.visibleFrame.size ?? .zero)")
    }
}
