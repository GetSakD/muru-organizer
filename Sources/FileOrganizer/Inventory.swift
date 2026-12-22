import Foundation

/// Something that moves as one piece: a single file (plus its companion files), or a whole folder
/// that must never be split up (a code project, a photo shoot, frame sequence, 3D model, app, backup…).
struct OrgUnit: Identifiable {
    enum Kind: String {
        case file
        case project = "code project"
        case shoot = "photo or video set"
        case model = "3D model with its files"
        case app = "app or installer bundle"
        case recording = "meeting recording"
        case backup = "backup"
        case plainFolder = "folder"
    }
    let id = UUID()
    let url: URL
    let kind: Kind
    var companions: [URL] = []     // .xmp / .aae / .lrf / .srt that travel with a file
    var mostlyVideo = false

    var isFolder: Bool { kind != .file }
    /// Folders the AI should keep the name of / never rename inside
    var keepsInside: Bool { isFolder }
}

/// Walks a folder and splits it into units. Never descends into folders that must stay whole,
/// and leaves the folders it already made alone (so re-runs only handle new stuff).
/// Numbered folders from older versions are opened up, so their files move into the simple folders.
enum Inventory {
    static let companionExt: Set<String> = ["xmp", "aae", "lrf", "srt", "thm", "lrv", "dop", "pp3"]
    static let mediaExt: Set<String> = Rules.imageExt.union(Rules.videoExt)
    static let modelMainExt: Set<String> = ["gltf", "glb", "obj", "fbx", "blend", "usdz", "dae", "3ds"]

    struct Result {
        var units: [OrgUnit] = []
        var skipped: [(URL, String)] = []
    }

    static func scan(_ root: URL, openFolders: Bool, redo: Bool = false, quiet: TimeInterval = 5 * 60) -> Result {
        var r = Result()
        walk(root, depth: 0, openFolders: openFolders, redo: redo, quiet: quiet, into: &r)
        return r
    }

    private static func children(_ dir: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey],
                                                       options: [.skipsHiddenFiles])) ?? [])
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func isDir(_ u: URL) -> Bool { (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false }

    private static func walk(_ dir: URL, depth: Int, openFolders: Bool, redo: Bool, quiet: TimeInterval, into r: inout Result) {
        let items = children(dir)
        let files = items.filter { !isDir($0) }
        let folders = items.filter { isDir($0) }

        // files: group companions with their main file
        var byStem: [String: [URL]] = [:]
        for f in files { byStem[Rules.baseStem(f).lowercased(), default: []].append(f) }
        for f in files {
            if depth == 0 && f.lastPathComponent == Taxonomy.oldMap { continue }
            let ext = f.pathExtension.lowercased()
            if let why = Rules.skipReason(f, quiet: quiet) { r.skipped.append((f, why)); continue }
            let siblings = byStem[Rules.baseStem(f).lowercased()] ?? []
            if companionExt.contains(ext) {
                // a companion moves with its main file; only stands alone if there is none
                if siblings.contains(where: { !companionExt.contains($0.pathExtension.lowercased()) }) { continue }
            }
            var u = OrgUnit(url: f, kind: .file)
            u.companions = siblings.filter { $0 != f && companionExt.contains($0.pathExtension.lowercased()) }
            r.units.append(u)
        }

        for d in folders {
            let name = d.lastPathComponent
            // a "PDF" folder next to PDFs is opened up, so its files end up in PDFs
            let doubled = Taxonomy.type(name).map { $0.name.lowercased() != name.lowercased() } ?? false
            let ours = depth == 0 && !doubled && FinderLook.isOurs(d)
            if ours && !redo { continue }
            if (try? d.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { continue }
            if ours || Taxonomy.isOldNumbered(name) {
                walk(d, depth: depth + 1, openFolders: openFolders, redo: redo, quiet: quiet, into: &r)
            } else if let kind = wholeKind(d) {
                var u = OrgUnit(url: d, kind: kind)
                u.mostlyVideo = kind == .shoot && isMostlyVideo(d)
                r.units.append(u)
            } else if openFolders || Taxonomy.withoutNumber(name) != name {
                walk(d, depth: depth + 1, openFolders: openFolders, redo: redo, quiet: quiet, into: &r)
            } else {
                r.units.append(OrgUnit(url: d, kind: .plainFolder))   // closed mode: every folder moves whole
            }
        }
    }

    /// A folder that Finder shows as one file: an app, a photo library.
    static func isBundle(_ d: URL) -> Bool {
        (try? d.resourceValues(forKeys: [.isPackageKey]).isPackage) == true
            || ["app", "framework", "bundle", "plugin", "photoslibrary", "fcpbundle", "imovielibrary", "lrdata", "xcodeproj"].contains(d.pathExtension.lowercased())
            || FileManager.default.fileExists(atPath: d.appendingPathComponent("Contents/Info.plist").path)
    }

    /// If a folder must stay in one piece, says what kind it is.
    static func wholeKind(_ d: URL) -> OrgUnit.Kind? {
        if isBundle(d) { return .app }
        let low = d.lastPathComponent.lowercased(), fm = FileManager.default
        if low.contains("zoom meeting") { return .recording }
        if low.contains("backup") || low.contains("takeout") { return .backup }
        let items = (try? fm.contentsOfDirectory(atPath: d.path))?.filter { !$0.hasPrefix(".") } ?? []
        let exts = items.map { ($0 as NSString).pathExtension.lowercased() }
        if items.contains(where: { Rules.projectMarkers.contains($0) }) || exts.contains(where: { Rules.projectMarkerExt.contains($0) && $0 != "blend" && $0 != "tex" }) {
            return .project
        }
        if items.contains(where: { $0.hasSuffix(".app") || $0.hasSuffix(".framework") || $0 == "Frameworks" }) { return .app }
        if exts.contains(where: { modelMainExt.contains($0) }) && exts.count > 1 { return .model }
        // a set of photos/videos (shoot, frame sequence, camera dump): keep the set and its order
        let media = exts.filter { mediaExt.contains($0) || companionExt.contains($0) }.count
        if media >= 12 && Double(media) / Double(max(exts.count, 1)) >= 0.6 { return .shoot }
        // camera folders like DJI_0001.MP4 + .LRF pairs
        if exts.contains("lrf") || items.contains(where: { $0.hasPrefix("DJI_") || $0.hasPrefix("GOPR") || $0.hasPrefix("GX0") }) { return .shoot }
        return nil
    }

    static func isMostlyVideo(_ d: URL) -> Bool {
        let exts = ((try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? []).map { ($0 as NSString).pathExtension.lowercased() }
        return exts.filter(Rules.videoExt.contains).count > exts.filter(Rules.imageExt.contains).count
    }

    /// Short description of a folder's contents for the AI.
    static func describe(_ d: URL) -> String {
        let fm = FileManager.default
        var counts: [String: Int] = [:], samples: [String] = [], total = 0, bytes: Int64 = 0
        if let e = fm.enumerator(at: d, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            for case let u as URL in e {
                if isDir(u) { continue }
                total += 1
                bytes += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                counts[Rules.kind(u), default: 0] += 1
                if samples.count < 25 { samples.append(u.path.replacingOccurrences(of: d.path + "/", with: "")) }
                if total > 5000 { break }
            }
        }
        let kinds = counts.sorted { $0.value > $1.value }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return "\(total) files (\(kinds)), \(size). Some names: " + samples.joined(separator: "; ")
    }

    /// First picture inside a folder, to show the AI what the set looks like.
    static func samplePicture(in d: URL) -> URL? {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: d, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return nil }
        var n = 0
        for case let u as URL in e {
            n += 1; if n > 400 { break }
            let ext = u.pathExtension.lowercased()
            if Rules.imageExt.contains(ext) || Rules.videoExt.contains(ext) { return u }
        }
        return nil
    }

    /// First readable document inside a folder.
    static func sampleDocument(in d: URL) -> URL? {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: d, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return nil }
        var n = 0
        for case let u as URL in e {
            n += 1; if n > 400 { break }
            let ext = u.pathExtension.lowercased()
            if ext == "pdf" || Rules.richTextExt.contains(ext) || ["txt", "md"].contains(ext) { return u }
        }
        return nil
    }
}
