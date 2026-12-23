import Foundation
import CoreServices

// MARK: - Rules shared by everything

enum Rules {
    static let home = FileManager.default.homeDirectoryForCurrentUser

    static let textExt: Set<String> = ["txt", "md", "csv", "tsv", "json", "xml", "html", "htm", "log", "yaml", "yml", "tex", "ini"]
    static let codeExt: Set<String> = ["py", "java", "cpp", "cc", "c", "h", "hpp", "js", "ts", "tsx", "jsx", "swift", "kt", "dart",
                                       "rb", "go", "rs", "sh", "sql", "ipynb", "m", "css", "php", "cs", "r"]
    static let richTextExt: Set<String> = ["doc", "docx", "rtf", "odt", "wordml", "webarchive"]
    static let officeZipExt: Set<String> = ["pptx", "xlsx"]
    static let rawExt: Set<String> = ["cr2", "cr3", "nef", "arw", "dng", "raf", "orf", "rw2", "srw", "pef"]
    static let imageExt: Set<String> = Set(["png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "tif", "tiff", "bmp"]).union(rawExt)
    static let videoExt: Set<String> = ["mov", "mp4", "m4v", "avi", "mkv", "webm"]
    static let audioExt: Set<String> = ["mp3", "m4a", "wav", "aac", "flac", "aiff", "ogg", "caf"]
    static let installerExt: Set<String> = ["dmg", "pkg", "mpkg", "iso", "ipa", "apk", "exe", "msi"]
    static let archiveExt: Set<String> = ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz"]
    static let designExt: Set<String> = ["blend", "stl", "obj", "fbx", "3mf", "step", "stp", "dwg", "dxf", "psd", "ai", "fig",
                                         "sketch", "xd", "svg", "indd", "aep", "prproj", "f3d", "usdz", "gcode"]
    static let documentExt: Set<String> = ["doc", "docx", "rtf", "odt", "wordml", "webarchive", "pages", "txt", "md", "tex", "epub",
                                           "xls", "xlsx", "csv", "tsv", "numbers", "ppt", "pptx", "key"]
    static let sidecarExt: Set<String> = ["xmp", "aae"]
    static let partialExt: Set<String> = ["crdownload", "download", "part", "partial", "tmp", "icloud", "opdownload",
                                          "webloc", "inetloc", "alias", "lnk", "localized", "plist"]
    static let compoundExt = ["gcode.3mf", "tar.gz", "tar.bz2", "tar.xz"]

    static let skipFolderNames: Set<String> = [
        "Library", "Applications", "Music", "Creative Cloud Files", "Autodesk", "android-sdk", "venv", "Zoom", "Adobe",
        "Arduino", "GitHub", "Unity", "Blender", "Microsoft User Data", "My Games", "Processing", "Parallels",
        "node_modules", "File Organizer", "Photo Booth Library", "TV", "Final Cut Backups", "Motion Templates",
        "CapCut", "Lightroom", "Steam", "Roblox", "Minecraft", "Xcode", "AndroidStudioProjects", "IdeaProjects", "Developer"]
    static let skipFolderPatterns = ["zoom meeting", "backup"]

    static let projectMarkers: Set<String> = [
        ".git", ".hg", ".svn", "package.json", "pyproject.toml", "setup.py", "requirements.txt", "Cargo.toml", "go.mod",
        "pom.xml", "build.gradle", "build.gradle.kts", "settings.gradle", "Gemfile", "Podfile", "Package.swift",
        "pubspec.yaml", "CMakeLists.txt", "Makefile", "makefile", "composer.json", ".vscode", ".idea", "venv", ".venv",
        "node_modules", "index.html", "manifest.json", "Dockerfile", "docker-compose.yml", ".project", "ProjectSettings",
        "wrangler.toml", "vite.config.js", "tsconfig.json", "angular.json", "next.config.js"]
    static let projectMarkerExt: Set<String> = ["xcodeproj", "xcworkspace", "sln", "csproj", "ino", "blend", "uproject",
                                                "unity", "logicx", "aep", "prproj", "lrcat", "tex", "rproj", "pde", "fcpbundle", "drp"]

    static let junkWords: Set<String> = [
        "img", "imgp", "image", "images", "dsc", "dscn", "dscf", "pxl", "mvimg", "photo", "photos", "pic", "pics", "picture",
        "vid", "video", "mov", "movie", "clip", "screenshot", "screenshots", "screen", "shot", "recording", "capture", "snap",
        "scan", "scanned", "document", "doc", "docs", "file", "files", "download", "downloads", "attachment", "export",
        "untitled", "unnamed", "new", "copy", "temp", "tmp", "output", "final", "draft", "audio", "voice", "memo",
        "whatsapp", "cleanshot", "signal", "telegram", "camera", "cam", "edited", "edit", "version", "page", "at", "am",
        "pm", "pdf", "jpg", "jpeg", "png", "heic", "mp4", "the", "and", "of", "jan", "feb", "mar", "apr", "may", "jun",
        "jul", "aug", "sep", "sept", "oct", "nov", "dec", "full", "size", "resized", "original", "scaled", "wa",
        "fullsizerender", "fullsizeoutput", "unknown", "rpreplay", "replay", "trim", "trimmed", "exported", "share",
        "shared", "received", "sent", "yes", "test", "fixed", "full", "misc", "stuff", "front", "back", "folder", "folders"]

    // MARK: names

    static func fullExt(_ url: URL) -> String {
        let low = url.lastPathComponent.lowercased()
        for c in compoundExt where low.hasSuffix("." + c) && low.count > c.count + 1 { return c }
        return url.pathExtension.lowercased()
    }

    static func baseStem(_ url: URL) -> String {
        let name = url.lastPathComponent
        let ext = fullExt(url)
        guard !ext.isEmpty else { return name }
        return String(name.dropLast(ext.count + 1))
    }

    static func letterWords(_ s: String) -> [String] { Rx.all("[A-Za-z]+", in: s).map { $0.lowercased() } }

    /// True when a name says nothing: IMG_4821, Screenshot 2026-12-14 at 3.15 PM, document (3), untitled, 8f3a9c21d0b4.
    static func isJunk(_ stem: String) -> Bool {
        // an id such as 3f2b9c1a-77d0-4e1b-9f00-aa12bb34cc56 has letters in it, but no words
        let s = Rx.replace("(?i)\\b(?:[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}|(?=[a-f]*[0-9])[0-9a-f]{16,})\\b", in: stem, with: "").trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return true }
        if Rx.fullMatch("[A-Za-z0-9_-]{8,}", s), Rx.all("\\d", in: s).count >= 3, !Rx.has("[A-Za-z]{4,}", s) {
            return true
        }
        return !letterWords(s).contains { $0.count >= 3 && !junkWords.contains($0) }
    }

    /// Words and small numbers from a good name that a new name must keep: "Riverside-3" -> [riverside], [3]
    static func mustKeep(_ stem: String) -> (words: [String], numbers: [String]) {
        var s = Rx.replace("\\s*\\(\\d+\\)\\s*$", in: stem, with: "")
        s = Rx.replace("(19|20)\\d{2}[-_. ]?\\d{2}[-_. ]?\\d{2}", in: s, with: " ")
        s = Rx.replace("\\b\\d{1,2}[.:]\\d{2}([.:]\\d{2})?\\b", in: s, with: " ")
        let words = letterWords(s).filter { $0.count >= 3 && !junkWords.contains($0) }
        let nums = Rx.all("(?<!\\d)\\d{1,3}(?!\\d)", in: s)
        return (words, nums)
    }

    static func keepsIdentity(original: String, title: String) -> Bool {
        let (words, nums) = mustKeep(original)
        let flat = title.lowercased().filter { $0.isLetter || $0.isNumber }
        let titleNums = Set(Rx.all("\\d+", in: title))
        return words.allSatisfy { flat.contains($0) } && nums.allSatisfy { n in
            titleNums.contains(n) || titleNums.contains(String(n.drop(while: { $0 == "0" })))
        }
    }

    /// Only letters (any language), digits, spaces and . - survive.
    static func cleanName(_ text: String, maxLength: Int = 90) -> String {
        var t = text.replacingOccurrences(of: "&", with: " and ")
        t = t.replacingOccurrences(of: "/", with: " ").replacingOccurrences(of: ":", with: " ").replacingOccurrences(of: "_", with: " ")
        t = String(t.unicodeScalars.map { sc -> Character in
            if CharacterSet.letters.contains(sc) || CharacterSet.decimalDigits.contains(sc) || sc == "." || sc == "-" { return Character(sc) }
            return " "
        })
        t = Rx.replace("\\s+", in: t, with: " ").trimmingCharacters(in: CharacterSet(charactersIn: " .-"))
        if t.count > maxLength {
            let cut = String(t.prefix(maxLength))
            t = (cut.range(of: " ", options: .backwards).map { String(cut[..<$0.lowerBound]) } ?? cut)
                .trimmingCharacters(in: CharacterSet(charactersIn: " .-"))
        }
        return t
    }

    /// "Final Study Guide.docx.pdf" -> "Final Study Guide"
    static func withoutExt(_ title: String) -> String {
        let ext = (title as NSString).pathExtension.lowercased()
        return ext == "pdf" || documentExt.contains(ext) || imageExt.contains(ext) ? withoutExt((title as NSString).deletingPathExtension) : title
    }

    static func titleCase(_ s: String) -> String {
        let small: Set<String> = ["a", "an", "and", "as", "at", "but", "by", "for", "in", "of", "on", "or", "the", "to", "vs", "with"]
        return s.split(separator: " ").enumerated().map { i, sub -> String in
            let w = String(sub)
            if w == "3d" || w == "2d" { return w.uppercased() }
            if w.dropFirst().contains(where: { $0.isUppercase }) || w.contains(where: { $0.isNumber }) || w == w.uppercased() { return w }
            if i > 0 && small.contains(w.lowercased()) { return w.lowercased() }
            return w.prefix(1).uppercased() + w.dropFirst()
        }.joined(separator: " ")
    }

    static func simpleTitle(for url: URL) -> String {
        let stem = baseStem(url)
        var t = cleanName(stem)
        let noDate = Rx.replace("\\b(19|20)\\d{2}[-. ]?\\d{2}[-. ]?\\d{2}\\b.*$", in: t, with: "").trimmingCharacters(in: CharacterSet(charactersIn: " -"))
        if !noDate.isEmpty { t = noDate }
        if isJunk(stem) {
            let n = url.lastPathComponent.lowercased()
            switch kind(url) {
            case _ where n.hasPrefix("screen"): t = n.hasPrefix("screen rec") ? "Screen Recording" : "Screenshot"
            case "image", "RAW camera photo": t = "Photo"
            case "video": t = "Video"
            case "audio": t = "Audio Recording"
            default: t = "File"
            }
        }
        return titleCase(t)
    }

    static func finalFilename(title: String, date: Date, ext: String) -> String {
        var t = Rx.replace("\\s*\\b(19|20)\\d{2}-\\d{2}-\\d{2}\\b\\s*", in: title, with: " ").trimmingCharacters(in: .whitespaces)
        t = withoutExt(t)
        if t.isEmpty { t = "File" }
        return "\(t) \(dayString(date))" + (ext.isEmpty ? "" : ".\(ext)")
    }

    private static let day: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
    static func dayString(_ d: Date) -> String { day.string(from: d) }

    // MARK: kinds

    static func kind(_ url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        if rawExt.contains(ext) { return "RAW camera photo" }
        if imageExt.contains(ext) { return "image" }
        if videoExt.contains(ext) { return "video" }
        if audioExt.contains(ext) { return "audio" }
        if ext == "pdf" { return "PDF" }
        if codeExt.contains(ext) { return "code" }
        if designExt.contains(ext) { return "design / 3D file" }
        if archiveExt.contains(ext) { return "archive" }
        if installerExt.contains(ext) { return "installer" }
        return "document"
    }

    // MARK: dates & metadata

    static func fileDate(_ url: URL) -> Date {
        let stem = baseStem(url)
        if let m = Rx.groups("(?<!\\d)(20\\d{2})[-_.]?(0[1-9]|1[0-2])[-_.]?(0[1-9]|[12]\\d|3[01])(?!\\d)", in: stem),
           let y = Int(m[1]), let mo = Int(m[2]), let d = Int(m[3]),
           let date = Calendar.current.date(from: DateComponents(year: y, month: mo, day: d)), date <= Date() {
            return date
        }
        if let item = MDItemCreateWithURL(nil, url as CFURL),
           let d = MDItemCopyAttribute(item, kMDItemContentCreationDate) as? Date { return d }
        let v = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return [v?.creationDate, v?.contentModificationDate].compactMap { $0 }.min() ?? Date()
    }

    static func downloadedFrom(_ url: URL) -> String {
        guard let item = MDItemCreateWithURL(nil, url as CFURL),
              let list = MDItemCopyAttribute(item, kMDItemWhereFroms) as? [String] else { return "" }
        return list.filter { !$0.hasPrefix("x-") }.joined(separator: ", ").prefix(300).description
    }

    // MARK: what to skip

    static let inCloud = "only in iCloud (not downloaded)"

    /// `quiet` is how long nothing may have written to it. Someone who asks for certain files can mean the ones they just saved.
    static func skipReason(_ url: URL, quiet: TimeInterval = 5 * 60) -> String? {
        let name = url.lastPathComponent
        if name.hasPrefix(".") || name.hasPrefix("~$") || name == "Icon\r" { return "hidden" }
        let ext = url.pathExtension.lowercased()
        if partialExt.contains(ext) { return "still downloading / system file" }
        guard let v = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey, .isAliasFileKey]) else {
            return "can't read"
        }
        if v.isSymbolicLink == true || v.isAliasFile == true { return "shortcut" }
        if (v.fileSize ?? 0) == 0 { return "empty" }
        if let m = v.contentModificationDate, Date().timeIntervalSince(m) < quiet { return "changed in the last \(quiet < 60 ? "few seconds" : "5 minutes")" }
        var st = stat()
        if lstat(url.path, &st) == 0, (UInt32(st.st_flags) & 0x40000000) != 0 { return inCloud }
        return nil
    }

    static func skipFolder(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        if name.hasPrefix(".") || skipFolderNames.contains(name) { return true }
        let low = name.lowercased()
        if skipFolderPatterns.contains(where: { low.contains($0) }) { return true }
        let v = try? url.resourceValues(forKeys: [.isPackageKey, .isSymbolicLinkKey])
        if v?.isPackage == true || v?.isSymbolicLink == true { return true }   // apps, photo libraries, bundles
        if ["app", "photoslibrary", "musiclibrary", "imovielibrary", "fcpbundle", "lrdata"].contains(url.pathExtension.lowercased()) { return true }
        return isProject(url)
    }

    static func isProject(_ url: URL) -> Bool {
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return true }
        return items.contains { projectMarkers.contains($0) || projectMarkerExt.contains(($0 as NSString).pathExtension.lowercased()) }
    }

    /// `after` is the last number that was given to this name, so thousands of files with one name don't all start counting at 2.
    static func uniqueURL(folder: URL, filename: String, current: URL? = nil, after: Int = 1) -> (url: URL, number: Int) {
        var target = folder.appendingPathComponent(filename)
        if let current, target.standardizedFileURL.path == current.standardizedFileURL.path { return (target, 1) }
        let ns = filename as NSString
        let ext = ns.pathExtension, stem = ns.deletingPathExtension
        var n = max(after, 1)
        while FileManager.default.fileExists(atPath: target.path) {
            if let current, Disk.same(target.path, current.path) { return (target, n) }
            n += 1
            target = folder.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
        }
        return (target, n)
    }
}

// MARK: - moving

enum Disk {
    /// One file under two spellings: a Mac doesn't tell "bill.pdf" from "Bill.pdf".
    static func same(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard a.compare(b, options: [.caseInsensitive]) == .orderedSame else { return false }
        var x = stat(), y = stat()
        return lstat(a, &x) == 0 && lstat(b, &y) == 0 && x.st_ino == y.st_ino && x.st_dev == y.st_dev
    }

    /// True when `from` can go to `to` without touching something else.
    static func isFree(_ to: String, for from: String) -> Bool { !FileManager.default.fileExists(atPath: to) || same(from, to) }

    /// Never overwrites.
    static func move(_ from: String, to: String) throws {
        guard from != to, same(from, to) else { return try FileManager.default.moveItem(atPath: from, toPath: to) }
        if rename(from, to) != 0 { throw CocoaError(errno == EACCES || errno == EPERM ? .fileWriteNoPermission : .fileWriteUnknown) }
    }

    /// Why something couldn't be moved, to finish "they stayed where they were, because …".
    static func reason(_ error: Error) -> String {
        var e = error as NSError
        while let under = e.userInfo[NSUnderlyingErrorKey] as? NSError { e = under }
        let code = e.domain == NSPOSIXErrorDomain ? Int32(e.code) : 0
        switch (error as? CocoaError)?.code {
        case _ where code == ENOSPC: return full
        case .fileWriteOutOfSpace?: return full
        case .fileWriteNoPermission?, .fileReadNoPermission?: return "they're locked or the app isn't allowed to change that folder"
        case _ where code == EACCES || code == EPERM: return "they're locked or the app isn't allowed to change that folder"
        case .fileWriteVolumeReadOnly?: return "that disk can't be changed"
        case .fileNoSuchFile?, .fileReadNoSuchFile?: return gone
        default: return "macOS refused"
        }
    }
    static let full = "your disk is full", gone = "they aren't there anymore"
}

// MARK: - every core at once

extension Array {
    /// Like `map`, but spread over all processor cores. For work that takes long enough per item to be worth it.
    func parallel<T>(_ work: (Element) -> T) -> [T] {
        var out = [T?](repeating: nil, count: count)
        out.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let to = buffer, work = work
            DispatchQueue.concurrentPerform(iterations: count) { to[$0] = work(self[$0]) }
        }
        return out.map { $0! }
    }
}

// MARK: - tiny regex helper

enum Rx {
    private static var cache = [String: NSRegularExpression]()
    private static let lock = NSLock()

    static func re(_ p: String) -> NSRegularExpression {
        lock.lock(); defer { lock.unlock() }
        if let r = cache[p] { return r }
        let r = try! NSRegularExpression(pattern: p)
        cache[p] = r
        return r
    }

    static func all(_ p: String, in s: String) -> [String] {
        let ns = s as NSString
        return re(p).matches(in: s, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    static func first(_ p: String, in s: String) -> String? {
        let ns = s as NSString
        return re(p).firstMatch(in: s, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    static func has(_ p: String, _ s: String) -> Bool {
        re(p).firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
    }

    static func fullMatch(_ p: String, _ s: String) -> Bool { has("^(?:" + p + ")$", s) }

    static func replace(_ p: String, in s: String, with t: String) -> String {
        re(p).stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: t)
    }

    static func groups(_ p: String, in s: String) -> [String]? {
        let ns = s as NSString
        guard let m = re(p).firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
    }
}
