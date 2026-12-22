import Foundation
import CoreServices
import Vision
import ImageIO

// MARK: - The app's own index: remembers what it learned about every file

/// Saved at Applications/File Organizer/Data/index-v3.json. A file that hasn't changed (same size and date)
/// is never read or sent to the AI again, so re-runs are instant and a cancelled scan resumes where it stopped.
final class IndexStore {
    struct Entry: Codable {
        var size: Int64
        var modified: Double
        var model: String
        var answer: AIAnswer
    }

    static let url = Rules.home.appendingPathComponent("Applications/File Organizer/Data/index-v3.json")
    private(set) var entries: [String: Entry] = [:]
    private var dirty = 0

    init() {
        if let d = try? Data(contentsOf: Self.url), let e = try? JSONDecoder().decode([String: Entry].self, from: d) { entries = e }
    }

    static func stamp(_ u: URL) -> (Int64, Double) {
        let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .totalFileAllocatedSizeKey])
        return (Int64(v?.fileSize ?? v?.totalFileAllocatedSize ?? 0), v?.contentModificationDate?.timeIntervalSince1970 ?? 0)
    }

    func lookup(_ u: URL, model: String) -> AIAnswer? {
        guard let e = entries[u.path], e.model == model else { return nil }
        let (s, m) = Self.stamp(u)
        guard s == e.size, abs(m - e.modified) < 1 else { return nil }
        return e.answer
    }

    func store(_ u: URL, _ a: AIAnswer, model: String) {
        let (s, m) = Self.stamp(u)
        entries[u.path] = Entry(size: s, modified: m, model: model, answer: a)
        dirty += 1
    }

    /// After files move, their index entries follow them.
    func moved(from: String, to: String) {
        if let e = entries.removeValue(forKey: from) { entries[to] = e; dirty += 1 }
    }

    func save() {
        guard dirty > 0 else { return }
        try? FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(entries) { try? d.write(to: Self.url, options: .atomic) }
        dirty = 0
    }
}

// MARK: - Spotlight: what macOS already knows about a file, without opening it

enum Spotlight {
    static func describe(_ u: URL) -> String {
        guard let item = MDItemCreateWithURL(nil, u as CFURL) else { return "" }
        func str(_ k: CFString) -> String? { MDItemCopyAttribute(item, k) as? String }
        func num(_ k: CFString) -> Double? { (MDItemCopyAttribute(item, k) as? NSNumber)?.doubleValue }
        var parts: [String] = []
        if num("kMDItemIsScreenCapture" as CFString) == 1 { parts.append("this is a SCREENSHOT") }
        if let k = str(kMDItemKind) { parts.append("kind: \(k)") }
        let make = str(kMDItemAcquisitionMake), model = str(kMDItemAcquisitionModel)
        if make != nil || model != nil { parts.append("taken with camera: \([make, model].compactMap { $0 }.joined(separator: " "))") }
        if let w = num(kMDItemPixelWidth), let h = num(kMDItemPixelHeight) { parts.append("\(Int(w))x\(Int(h)) px") }
        if let d = num(kMDItemDurationSeconds), d > 0 { parts.append(String(format: "%.0f seconds long", d)) }
        if let p = num(kMDItemNumberOfPages), p > 0 { parts.append("\(Int(p)) pages") }
        if let t = str(kMDItemTitle), !t.isEmpty { parts.append("document title: \(t.prefix(120))") }
        if let a = MDItemCopyAttribute(item, kMDItemAuthors) as? [String], !a.isEmpty { parts.append("author: \(a.prefix(2).joined(separator: ", "))") }
        if let c = str(kMDItemCreator) { parts.append("made with: \(c)") }
        if num(kMDItemLatitude) != nil { parts.append("has GPS location") }
        return parts.joined(separator: "; ")
    }

    static func isScreenshot(_ u: URL) -> Bool {
        guard let item = MDItemCreateWithURL(nil, u as CFURL) else { return false }
        return (MDItemCopyAttribute(item, "kMDItemIsScreenCapture" as CFString) as? NSNumber)?.intValue == 1
    }

    /// Exact capture time (for grouping photos taken together).
    static func captureTime(_ u: URL) -> Date {
        if let item = MDItemCreateWithURL(nil, u as CFURL),
           let d = MDItemCopyAttribute(item, kMDItemContentCreationDate) as? Date { return d }
        let v = try? u.resourceValues(forKeys: [.creationDateKey])
        return v?.creationDate ?? Date.distantPast
    }
}

// MARK: - Grouping look-alike files so the AI looks at each set once

enum Clusterer {
    /// Turns units into work items. Most stay single; similar photos taken together and numbered
    /// series (Lab1…Lab9.java, Questions (1)…(10).txt) become one set.
    static func group(_ units: [OrgUnit]) -> [[OrgUnit]] {
        var out: [[OrgUnit]] = []
        var images: [OrgUnit] = []
        var others: [OrgUnit] = []
        for u in units {
            if u.kind == .file && Rules.imageExt.contains(u.url.pathExtension.lowercased()) { images.append(u) } else { others.append(u) }
        }
        out += imageSets(images)
        out += nameSeries(others)
        return out
    }

    /// Photos in the same folder, taken within 20 minutes of each other, that look alike.
    static func imageSets(_ images: [OrgUnit]) -> [[OrgUnit]] {
        let byFolder = Dictionary(grouping: images, by: { $0.url.deletingLastPathComponent().path })
        var out: [[OrgUnit]] = []
        for (_, list) in byFolder {
            let timed = list.map { ($0, Spotlight.captureTime($0.url)) }.sorted { $0.1 < $1.1 }
            var current: [OrgUnit] = []
            var lastTime = Date.distantPast
            var lastPrint: VNFeaturePrintObservation?
            for (u, t) in timed {
                let fp = featurePrint(u.url)
                var same = !current.isEmpty && t.timeIntervalSince(lastTime) < 20 * 60 && current.count < 60
                if same, let a = fp, let b = lastPrint {
                    var d: Float = 0
                    if (try? a.computeDistance(&d, to: b)) != nil { same = d < 0.65 }
                }
                if same { current.append(u) } else {
                    if !current.isEmpty { out.append(current) }
                    current = [u]
                }
                lastTime = t
                lastPrint = fp ?? lastPrint
            }
            if !current.isEmpty { out.append(current) }
        }
        // sets of 2 aren't worth it: split them back into singles
        return out.flatMap { $0.count >= 3 ? [$0] : $0.map { [$0] } }
    }

    /// Same name apart from numbers, same type, same folder: "Lab1.java", "Lab2.java" …
    static func nameSeries(_ units: [OrgUnit]) -> [[OrgUnit]] {
        var keyed: [String: [OrgUnit]] = [:]
        var singles: [[OrgUnit]] = []
        for u in units {
            guard u.kind == .file else { singles.append([u]); continue }
            var stem = Rules.baseStem(u.url).lowercased()
            stem = Rx.replace("\\s*\\(\\d+\\)$", in: stem, with: "")
            stem = Rx.replace("\\d+", in: stem, with: "#")
            let letters = stem.filter { $0.isLetter }.count
            // "download (1)", "download (2)" only share a name that says nothing, so each is read on its own
            guard letters >= 2, !Rules.isJunk(Rules.baseStem(u.url)) else { singles.append([u]); continue }
            let key = u.url.deletingLastPathComponent().path + "|" + stem + "|" + Rules.fullExt(u.url)
            keyed[key, default: []].append(u)
        }
        for (_, list) in keyed {
            if list.count >= 3 { stride(from: 0, to: list.count, by: 40).forEach { singles.append(Array(list[$0..<min($0 + 40, list.count)])) } }
            else { singles += list.map { [$0] } }
        }
        return singles
    }

    static func featurePrint(_ url: URL) -> VNFeaturePrintObservation? {
        guard let img = Reader.imageThumbnail(url, maxPixels: 360) else { return nil }
        let req = VNGenerateImageFeaturePrintRequest()
        try? VNImageRequestHandler(cgImage: img, options: [:]).perform([req])
        return req.results?.first
    }
}
