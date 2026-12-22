import Foundation
import AppKit
import CryptoKit

/// Looks for a newer version on GitHub every 7 days (or when asked) and installs it when the person says so.
@MainActor
final class Updater: ObservableObject {
    enum State: Equatable { case idle, checking, upToDate, available(String), installing, failed(String) }

    @Published private(set) var state: State = .idle
    @Published var automatic = UserDefaults.standard.object(forKey: "autoUpdateCheck") as? Bool ?? true {
        didSet { UserDefaults.standard.set(automatic, forKey: "autoUpdateCheck") }
    }

    static let latest = URL(string: "https://api.github.com/repos/GetSakD/muru-organizer/releases/latest")!
    static let assetName = "File-Organizer.zip"
    nonisolated static let everyDays = 7.0
    static var current: String { (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0" }

    private struct Release: Decodable {
        struct Asset: Decodable { let name: String; let browser_download_url: URL; let digest: String? }
        let tag_name: String
        let assets: [Asset]
        var version: String { tag_name.hasPrefix("v") ? String(tag_name.dropFirst()) : tag_name }
    }
    private var release: Release?

    private struct Problem: LocalizedError { let errorDescription: String? }

    var message: String {
        switch state {
        case .checking: return "Looking on GitHub…"
        case .available(let v): return "Version \(v) is ready to install."
        case .installing: return "Installing…"
        case .failed(let why): return why
        case .upToDate: return "You have the newest version."
        case .idle:
            guard let d = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date else { return "Not checked yet." }
            return "Last checked \(d.formatted(date: .abbreviated, time: .shortened))."
        }
    }

    nonisolated static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }

    /// True when it's time for the automatic check. A failed try (offline) waits 6 hours, not 7 days.
    nonisolated static func isDue(now: Date, lastCheck: Date?, lastTry: Date?) -> Bool {
        if let lastCheck, now.timeIntervalSince(lastCheck) < everyDays * 86400 { return false }
        if let lastTry, now.timeIntervalSince(lastTry) < 6 * 3600 { return false }
        return true
    }

    func tick(busy: Bool) async {
        let d = UserDefaults.standard
        guard automatic, !busy, Self.isDue(now: Date(), lastCheck: d.object(forKey: "lastUpdateCheck") as? Date,
                                           lastTry: d.object(forKey: "lastUpdateTry") as? Date) else { return }
        switch state {
        case .idle, .upToDate: await check(quietly: true)
        default: break
        }
    }

    func check(quietly: Bool = false) async {
        state = .checking
        UserDefaults.standard.set(Date(), forKey: "lastUpdateTry")
        do {
            var req = URLRequest(url: Self.latest, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw Problem(errorDescription: "GitHub didn't answer") }
            let r = try JSONDecoder().decode(Release.self, from: data)
            UserDefaults.standard.set(Date(), forKey: "lastUpdateCheck")
            release = r
            state = Self.isNewer(r.version, than: Self.current) ? .available(r.version) : .upToDate
        } catch {
            state = quietly ? .idle : .failed("Couldn't check for updates: \(error.localizedDescription).")
        }
    }

    func install() async {
        guard let r = release, let asset = r.assets.first(where: { $0.name == Self.assetName }) else {
            state = .failed("That version has no download yet."); return
        }
        state = .installing
        do {
            let (zip, _) = try await URLSession.shared.download(from: asset.browser_download_url)
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("FileOrganizerUpdate-\(UUID().uuidString)")
            let app = try await Task.detached { try Self.unpack(zip, digest: asset.digest, version: r.version, into: work) }.value
            try Self.swapAndReopen(with: app)
            Quit.now()
        } catch {
            state = .failed("The update didn't install, so you're still on \(Self.current): \(error.localizedDescription).")
        }
    }

    /// Unzips the download and checks it is the app and version it says it is, and arrived whole.
    nonisolated static func unpack(_ zip: URL, digest: String?, version: String, into work: URL) throws -> URL {
        if let digest {
            let got = "sha256:" + SHA256.hash(data: try Data(contentsOf: zip)).map { String(format: "%02x", $0) }.joined()
            guard got == digest else { throw Problem(errorDescription: "the download was damaged") }
        }
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path])
        let app = work.appendingPathComponent("File Organizer.app")
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        guard let b = Bundle(url: app), b.bundleIdentifier == Bundle.main.bundleIdentifier,
              b.infoDictionary?["CFBundleShortVersionString"] as? String == version else {
            throw Problem(errorDescription: "the download isn't the version it should be")
        }
        return app
    }

    nonisolated private static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Problem(errorDescription: "\((tool as NSString).lastPathComponent) failed") }
    }

    /// A small script waits for this app to quit, puts the new one in its place (or the old one back), and opens it.
    private static func swapAndReopen(with new: URL) throws {
        let script = """
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        rm -rf "$2.old"
        mv "$2" "$2.old" && if mv "$3" "$2"; then rm -rf "$2.old"; else mv "$2.old" "$2"; fi
        open "$2"
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", script, "update", "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundleURL.path, new.path]
        try p.run()
    }
}
