import Foundation
import AppKit

/// A top folder. What kind of file it is decides this, never the AI.
struct TypeFolder: Identifiable, Hashable {
    let name: String
    let hint: String
    let color: NSColor
    let tagColor: Int          // Finder tag color: 1 gray, 2 green, 3 purple, 4 blue, 5 yellow, 6 red, 7 orange
    let symbol: String
    var id: String { name }
}

/// The one level of folders inside each top folder. The AI picks it.
struct Branch: Identifiable, Hashable {
    let name: String
    let hint: String           // tells the AI what belongs here
    var id: String { name }
}

/// The folder system: Type › Branch › file. For example PDFs › Money › Chase Bank Statement 2026-12-01.pdf
enum Taxonomy {
    static let types: [TypeFolder] = [
        TypeFolder(name: "Photos", hint: "pictures and photo shoots", color: .systemYellow, tagColor: 5, symbol: "photo.fill"),
        TypeFolder(name: "Screenshots", hint: "screenshots and screen recordings", color: .systemTeal, tagColor: 4, symbol: "camera.viewfinder"),
        TypeFolder(name: "Videos", hint: "videos and footage", color: .systemPurple, tagColor: 3, symbol: "film.fill"),
        TypeFolder(name: "Music", hint: "songs and recordings", color: .systemPink, tagColor: 6, symbol: "music.note"),
        TypeFolder(name: "PDFs", hint: "every PDF", color: .systemRed, tagColor: 6, symbol: "doc.richtext.fill"),
        TypeFolder(name: "Documents", hint: "Word, Pages, notes, spreadsheets and slides", color: .systemBlue, tagColor: 4, symbol: "doc.text.fill"),
        TypeFolder(name: "Design", hint: "3D models, prints, CAD and Photoshop files", color: .systemOrange, tagColor: 7, symbol: "cube.fill"),
        TypeFolder(name: "Code", hint: "code files and whole projects", color: .systemGreen, tagColor: 2, symbol: "chevron.left.forwardslash.chevron.right"),
        TypeFolder(name: "Apps", hint: "apps and installers", color: .systemIndigo, tagColor: 1, symbol: "shippingbox.fill"),
        TypeFolder(name: "Zips", hint: "zips and backups", color: .systemBrown, tagColor: 1, symbol: "archivebox.fill"),
        TypeFolder(name: other, hint: "anything else", color: .systemGray, tagColor: 1, symbol: "folder.fill"),
    ]
    static let other = "Files"

    static let branches: [Branch] = [
        Branch(name: "School", hint: "classes, homework, notes, exams, study guides, books and articles for a class, transcripts, college applications"),
        Branch(name: "Work", hint: "jobs, resumes, cover letters, interviews, offers, internships, contracts"),
        Branch(name: "Money", hint: "banks, bills, receipts, orders, taxes, pay stubs"),
        Branch(name: "Personal", hint: "IDs, passports, visas, legal papers, health, family, friends, home, car, travel, deliveries"),
        Branch(name: "Projects", hint: "things the person is making: apps, pitch decks, videos, photo shoots, 3D prints, designs"),
    ]

    /// "PDF" and "pdfs" are both PDFs, so there is never a second folder for the same type.
    static func type(_ name: String) -> TypeFolder? {
        let n = name.lowercased()
        return types.first { $0.name.lowercased() == n || $0.name.lowercased() == n + "s" }
    }

    /// The top folder something belongs in.
    static func typeName(for unit: OrgUnit) -> String {
        switch unit.kind {
        case .project: return "Code"
        case .model: return "Design"
        case .app: return "Apps"
        case .recording: return "Videos"
        case .backup: return "Zips"
        case .plainFolder: return other
        case .shoot: return unit.mostlyVideo ? "Videos" : "Photos"
        case .file: break
        }
        let ext = unit.url.pathExtension.lowercased(), name = unit.url.lastPathComponent.lowercased()
        let picture = Rules.imageExt.contains(ext), video = Rules.videoExt.contains(ext)
        if picture || video {
            if ["screenshot", "screen shot", "screen recording", "cleanshot", "rpreplay"].contains(where: name.hasPrefix)
                || Spotlight.isScreenshot(unit.url) { return "Screenshots" }
            return picture ? "Photos" : "Videos"
        }
        if Rules.audioExt.contains(ext) { return "Music" }
        if ext == "pdf" { return "PDFs" }
        if Rules.designExt.contains(ext) { return "Design" }
        if Rules.installerExt.contains(ext) { return "Apps" }
        if Rules.archiveExt.contains(ext) { return "Zips" }
        if Rules.documentExt.contains(ext) { return "Documents" }
        if Rules.codeExt.contains(ext) || Rules.textExt.contains(ext) { return "Code" }
        return other
    }

    // MARK: the numbered folders older versions made ("10-19 School", "11 Classes", "11.01 Calculus")

    private static let oldAreas = ["System", "School", "Creative", "Code and Tech", "Life Admin", "Work and Career",
                                   "Media and Reference", "Archive"]
    private static let oldCategories = [
        "Needs Review", "Classes", "Applications and Transcripts", "Study Resources", "Photo Shoots", "Video Projects",
        "3D Printing and CAD", "Graphic Design", "Music and Audio", "Coding Projects", "Practice Code", "Apps and Installers",
        "Tech Docs and Manuals", "IDs and Legal", "Money and Bills", "Receipts and Orders", "Health", "Family",
        "Travel and Transport", "Home and Car", "Resumes and Applications", "Jobs and Internships", "Screenshots",
        "Wallpapers and Images", "Reading", "Meetings and Recordings", "Everyday Photos and Videos", "Backups", "Old Stuff"]
    static let oldMap = "00.00 Folder Map.md"

    /// A numbered area or category folder. These only ever held other things, so they are always opened, never moved whole.
    static func isOldNumbered(_ name: String) -> Bool {
        if let g = Rx.groups("^\\d{2}-\\d{2} (.+)$", in: name) { return oldAreas.contains(g[1]) }
        if let g = Rx.groups("^\\d{2} (.+)$", in: name) { return oldCategories.contains(g[1]) }
        return false
    }

    /// "21.03 Cheer Stop Motion" -> "Cheer Stop Motion"
    static func withoutNumber(_ name: String) -> String { Rx.replace("^\\d{2}\\.\\d{2} (?=.)", in: name, with: "") }
}
