import Foundation
import AppKit
import PDFKit
import Vision
import AVFoundation
import QuickLookThumbnailing
import ImageIO

/// What the app could find out about a file, in words the AI can read.
struct FileContent {
    var text = ""          // words inside the file
    var visual = ""        // text visible in the picture + what Apple's Vision thinks it shows
    var image: CGImage?    // a small picture of the file, shown to Qwen directly
    /// How many letters of text the picture has.
    var writing: Int { visual.components(separatedBy: Reader.textMark).dropFirst().first?.count ?? 0 }
}

/// Reads files with Apple's built-in frameworks: PDFKit, Vision (text + photo recognition),
/// AVFoundation (video frames) and Quick Look (previews of everything else).
enum Reader {
    static let textLimit = 2500
    static let textMark = "\nText visible in it: "

    static func read(_ url: URL) async -> FileContent {
        let ext = url.pathExtension.lowercased()
        var c = FileContent()
        if Rules.textExt.contains(ext) || Rules.codeExt.contains(ext) {
            c.text = readPlain(url)
        } else if ext == "pdf" {
            c.text = readPDF(url)
            if c.text.trimmingCharacters(in: .whitespacesAndNewlines).count < 80, let img = pdfImage(url) {
                c.visual = describe(img); c.image = img  // scanned PDF: read it like a picture
            }
        } else if Rules.richTextExt.contains(ext) {
            c.text = (try? NSAttributedString(url: url, options: [:], documentAttributes: nil).string) ?? ""
        } else if Rules.officeZipExt.contains(ext) {
            c.text = readOfficeZip(url, ext: ext)
        } else if ext == "zip" {
            c.text = "Archive contains: " + unzipList(url)
        } else if Rules.imageExt.contains(ext) {
            if let img = imageThumbnail(url) { c.visual = describe(img); c.image = img }
        } else if Rules.videoExt.contains(ext) {
            if let img = await videoFrame(url) { c.visual = describe(img); c.image = img }
        } else if !Rules.audioExt.contains(ext) && !Rules.installerExt.contains(ext) && !Rules.archiveExt.contains(ext) {
            if let img = await quickLook(url) { c.visual = describe(img); c.image = img }  // Pages, Keynote, 3D files, etc.
        }
        c.text = String(c.text.prefix(textLimit))
        return c
    }

    /// A picture of an image or video file plus what Vision sees in it.
    static func picture(_ url: URL) async -> (CGImage?, String) {
        let ext = url.pathExtension.lowercased()
        let img = Rules.videoExt.contains(ext) ? await videoFrame(url) : imageThumbnail(url)
        return (img, img.map(describe) ?? "")
    }

    // MARK: text

    static func readPlain(_ url: URL) -> String {
        guard let h = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? h.close() }
        let data = (try? h.read(upToCount: textLimit * 2)) ?? Data()
        var s = String(decoding: data, as: UTF8.self)
        if url.pathExtension.lowercased() == "ipynb",
           let full = try? Data(contentsOf: url),
           let json = try? JSONSerialization.jsonObject(with: full) as? [String: Any],
           let cells = json["cells"] as? [[String: Any]] {
            s = cells.compactMap { ($0["source"] as? [String])?.joined() }.joined(separator: "\n")
        }
        return s
    }

    static func readPDF(_ url: URL) -> String {
        guard let doc = PDFDocument(url: url) else { return "" }
        var out = ""
        for i in 0..<min(doc.pageCount, 4) {
            out += (doc.page(at: i)?.string ?? "") + "\n"
            if out.count > textLimit { break }
        }
        return out
    }

    static func pdfImage(_ url: URL) -> CGImage? {
        guard let page = PDFDocument(url: url)?.page(at: 0) else { return nil }
        let img = page.thumbnail(of: NSSize(width: 1000, height: 1300), for: .mediaBox)
        return img.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    static func run(_ tool: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    static func readOfficeZip(_ url: URL, ext: String) -> String {
        let pattern = ext == "pptx" ? "ppt/slides/slide*.xml" : "xl/sharedStrings.xml"
        let xml = run("/usr/bin/unzip", ["-p", url.path, pattern])
        let noTags = Rx.replace("<[^>]+>", in: String(xml.prefix(200_000)), with: " ")
        return Rx.replace("\\s+", in: noTags, with: " ")
    }

    static func unzipList(_ url: URL) -> String {
        run("/usr/bin/unzip", ["-Z1", url.path]).split(separator: "\n").prefix(60).joined(separator: ", ")
    }

    // MARK: pictures

    static func imageThumbnail(_ url: URL, maxPixels: Int = 1024) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    static func videoFrame(_ url: URL) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 1024, height: 1024)
        var seconds = 1.0
        if let d = try? await asset.load(.duration), d.seconds.isFinite, d.seconds > 4 { seconds = d.seconds * 0.2 }
        return try? await gen.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }

    static func quickLook(_ url: URL) async -> CGImage? {
        let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 1200, height: 1200), scale: 1, representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req).cgImage
    }

    /// The first picture takes Vision many seconds, so it gets a blank one while the AI is still busy with the names.
    static func warmUp() {
        let c = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        if let blank = c?.makeImage() { _ = describe(blank) }
    }

    /// Text that appears in the picture (Vision OCR) + what it looks like (Vision image classifier).
    static func describe(_ image: CGImage) -> String {
        let ocr = VNRecognizeTextRequest()
        ocr.recognitionLevel = .accurate
        ocr.usesLanguageCorrection = true
        let classify = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([ocr, classify])

        let lines = (ocr.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        let labels = (classify.results ?? [])
            .filter { $0.confidence > 0.25 }
            .prefix(8)
            .map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
        var out = "Picture size: \(image.width)x\(image.height)."
        if !labels.isEmpty { out += "\nLooks like: " + labels.joined(separator: ", ") }
        if !lines.isEmpty { out += textMark + String(lines.joined(separator: " | ").prefix(1500)) }
        return out
    }
}
