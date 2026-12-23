import Foundation
import CoreServices
import Vision
import ImageIO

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

    /// Files on this Mac with these words in their name or in the text inside, for example ["lease"] or ["bank", "statement"].
    /// Spotlight has read most files already, so this takes less than a second.
    static func search(_ ways: [[String]], in folder: URL) -> [URL] {
        let one = ways.filter { !$0.isEmpty }.map { way in
            "(" + way.map { w in "(kMDItemFSName == \"*\(w)*\"cd || kMDItemTextContent == \"\(w)*\"cd)" }.joined(separator: " && ") + ")"
        }
        guard !one.isEmpty, let q = MDQueryCreate(nil, one.joined(separator: " || ") as CFString, nil, nil) else { return [] }
        MDQuerySetSearchScope(q, [folder.path] as CFArray, 0)
        MDQuerySetMaxCount(q, 1500)
        guard MDQueryExecute(q, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        let hidden = [Rules.home.appendingPathComponent("Library").path + "/", "/node_modules/", "/.", "/site-packages/", "/DerivedData/", ".app/", ".photoslibrary/", "/Applications/File Organizer/"]
        return (0..<MDQueryGetResultCount(q)).compactMap { i in
            guard let raw = MDQueryGetResultAtIndex(q, i) else { return nil }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String, !hidden.contains(where: path.contains) else { return nil }
            return URL(fileURLWithPath: path)
        }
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
            // looking at the pictures takes the time, so that happens on every core
            let timed = list.parallel { ($0, Spotlight.captureTime($0.url), featurePrint($0.url)) }.sorted { $0.1 < $1.1 }
            var current: [OrgUnit] = []
            var lastTime = Date.distantPast
            var prints: [VNFeaturePrintObservation] = []         // of the last few, because people switch between two views
            for (u, t, fp) in timed {
                var same = !current.isEmpty && t.timeIntervalSince(lastTime) < 20 * 60 && current.count < 60
                if same, let fp, !prints.isEmpty {
                    same = prints.contains { p in
                        var d: Float = 0
                        return (try? fp.computeDistance(&d, to: p)) != nil && d < 0.65
                    }
                }
                if same { current.append(u) } else {
                    prints = []
                    if !current.isEmpty { out.append(current) }
                    current = [u]
                }
                lastTime = t
                if let fp { prints = (prints + [fp]).suffix(4) }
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
        let changed = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
        let key = "\(changed) \(url.path)" as NSString
        if let known = prints.object(forKey: key) { return known }
        guard let img = Reader.imageThumbnail(url, maxPixels: 360) else { return nil }
        let req = VNGenerateImageFeaturePrintRequest()
        Eyes.look { try? VNImageRequestHandler(cgImage: img, options: [:]).perform([req]) }
        if let new = req.results?.first { prints.setObject(new, forKey: key) }
        return req.results?.first
    }

    /// The files are grouped once ahead of time and again when it's known which ones have to be opened.
    private nonisolated(unsafe) static let prints: NSCache<NSString, VNFeaturePrintObservation> = {
        let c = NSCache<NSString, VNFeaturePrintObservation>()
        c.countLimit = 5000
        return c
    }()
}
