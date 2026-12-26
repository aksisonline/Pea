import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Helpers that run off the main actor: finding tools, probing links, fetching metadata.
public enum Tools {
    static let userAgent = "Mozilla/5.0"

    /// Looks for `tool` in the extra locations, then PATH. On Windows `.exe` is appended and a plain file
    /// check is used (`isExecutableFile` is unreliable there, e.g. for winget's app-execution-alias reparse points).
    public static func find(_ tool: String) -> String? {
        resolve(tool, dirs: Platform.extraSearchPaths + pathEntries(ProcessInfo.processInfo.environment),
                windows: Platform.isWindows, exists: defaultExists(windows: Platform.isWindows))
    }

    static func defaultExists(windows: Bool) -> (String) -> Bool {
        { path in
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else { return false }
            return windows || FileManager.default.isExecutableFile(atPath: path)
        }
    }

    static func resolve(_ tool: String, dirs: [String], windows: Bool, exists: (String) -> Bool) -> String? {
        let name = windows && !tool.lowercased().hasSuffix(".exe") ? tool + ".exe" : tool
        for dir in dirs where !dir.isEmpty {
            let path = windows ? joinWindows(dir, name) : (dir.hasSuffix("/") ? dir + name : dir + "/" + name)
            if exists(path) { return path }
        }
        return nil
    }

    private static func joinWindows(_ dir: String, _ name: String) -> String {
        dir.hasSuffix("\\") || dir.hasSuffix("/") ? dir + name : dir + "\\" + name
    }

    /// PATH split into folders. The variable is `Path` on Windows (and env lookups there are case-insensitive);
    /// entries may be quoted or empty.
    static func pathEntries(_ env: [String: String], windows: Bool = Platform.isWindows) -> [String] {
        let value = windows ? env.first { $0.key.uppercased() == "PATH" }?.value : env["PATH"]
        let sep: Character = windows ? ";" : ":"
        return (value ?? "").split(separator: sep).map {
            var d = String($0).trimmingCharacters(in: .whitespaces)
            if windows, d.count >= 2, d.hasPrefix("\""), d.hasSuffix("\"") { d = String(d.dropFirst().dropLast()) }
            return d
        }.filter { !$0.isEmpty }
    }

    /// Keeps a user-writable copy of the bundled yt-dlp and updates it in place at most once a day (or on demand
    /// with `force`, subject to a 10-minute cooldown). Returns `true` iff the installed yt-dlp version advanced.
    @discardableResult
    public static func refreshYtDlp(force: Bool = false) async -> Bool {
        await ytDlpRefresher.refresh(force: force)
    }

    private static let ytDlpRefresher = YtDlpRefresher()

    static let ytDlpDirExeName: String = {
        #if os(macOS)
        return "yt-dlp_macos"
        #elseif os(Windows)
        return "yt-dlp.exe"
        #else
        return "yt-dlp_linux"
        #endif
    }()

    static let ytDlpDirZipName: String = {
        #if os(macOS)
        return "yt-dlp_macos.zip"
        #elseif os(Windows)
        return "yt-dlp_win.zip"
        #else
        return "yt-dlp_linux.zip"
        #endif
    }()

    static func parseYtDlpSHA256Sums(_ text: String, asset: String) -> String? {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let parts = rawLine.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2 else { continue }
            var name = String(parts[1])
            if name.hasPrefix("*") { name.removeFirst() }
            guard name == asset else { continue }
            let hash = String(parts[0]).lowercased()
            return SHA256.isValidHex(hash) ? hash : nil
        }
        return nil
    }

    static func extractZip(_ zip: URL, to destination: URL) async -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: destination, withIntermediateDirectories: true)
        #if os(macOS)
        if fm.isExecutableFile(atPath: "/usr/bin/ditto") {
            return await captureData("/usr/bin/ditto", ["-x", "-k", zip.path, destination.path], timeout: 120) != nil
        }
        if let unzip = find("unzip") {
            return await captureData(unzip, ["-q", "-o", zip.path, "-d", destination.path], timeout: 120) != nil
        }
        return false
        #elseif os(Windows)
        let env = ProcessInfo.processInfo.environment
        let root = env.first { $0.key.caseInsensitiveCompare("SystemRoot") == .orderedSame }?.value
            ?? env.first { $0.key.caseInsensitiveCompare("windir") == .orderedSame }?.value
            ?? "C:\\Windows"
        let tar = root + "\\System32\\tar.exe"
        let zipNative = Platform.nativePath(zip)
        let dstNative = Platform.nativePath(destination)
        if fm.fileExists(atPath: tar),
           await captureData(tar, ["-xf", zipNative, "-C", dstNative], timeout: 120) != nil {
            return true
        }
        if let ps = find("powershell") ?? find("pwsh") {
            let qZip = zipNative.replacingOccurrences(of: "'", with: "''")
            let qDst = dstNative.replacingOccurrences(of: "'", with: "''")
            let cmd = "Expand-Archive -LiteralPath '\(qZip)' -DestinationPath '\(qDst)' -Force"
            return await captureData(ps, ["-NoProfile", "-NonInteractive", "-Command", cmd], timeout: 120) != nil
        }
        return false
        #else
        guard let unzip = find("unzip") else { return false }
        return await captureData(unzip, ["-q", "-o", zip.path, "-d", destination.path], timeout: 120) != nil
        #endif
    }

    /// Updates a `--onedir` yt-dlp installation by checking `SHA2-256SUMS` over GitHub's CDN redirect
    /// (`yt-dlp -U` explicitly refuses to update unpackaged onedir builds).
    static func updateYtDlpOnedir(targetDir: URL, exeName: String, hashFile: URL) async -> (updated: Bool, checkSucceeded: Bool) {
        let base = "https://github.com/yt-dlp/yt-dlp/releases/latest/download"
        let asset = ytDlpDirZipName
        guard let sumsURL = URL(string: "\(base)/SHA2-256SUMS"),
              let zipURL = URL(string: "\(base)/\(asset)")
        else { return (false, false) }

        var req = URLRequest(url: sumsURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (sumsData, resp) = try? await HTTP.fetch(req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let expectedHash = parseYtDlpSHA256Sums(String(decoding: sumsData, as: UTF8.self), asset: asset)
        else { return (false, false) }

        let currentHash = (try? String(contentsOf: hashFile, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if currentHash == expectedHash && FileManager.default.fileExists(atPath: Platform.nativePath(targetDir.appendingPathComponent(exeName))) {
            return (false, true)
        }

        let fm = FileManager.default
        let tmpZip: URL
        do {
            (tmpZip, _) = try await HTTPDownload.run(zipURL) { _ in }
        } catch {
            return (false, false)
        }
        let zipFile = targetDir.deletingLastPathComponent().appendingPathComponent("yt-dlp-dl-\(UUID().uuidString.prefix(8)).zip")
        defer { try? fm.removeItem(at: tmpZip); try? fm.removeItem(at: zipFile) }

        guard (try? FileNames.move(tmpZip, to: zipFile)) != nil,
              let actualHash = try? SHA256.fileHex(zipFile),
              actualHash.lowercased() == expectedHash
        else { return (false, false) }

        let parent = targetDir.deletingLastPathComponent()
        let suffix = UUID().uuidString.prefix(8)
        let extracted = parent.appendingPathComponent("yt-dlp-dir.tmp-\(suffix)", isDirectory: true)
        defer { try? fm.removeItem(at: extracted) }

        guard await extractZip(zipFile, to: extracted) else { return (false, false) }
        let newExe = extracted.appendingPathComponent(exeName)
        guard fm.fileExists(atPath: newExe.path) else { return (false, false) }
        #if !os(Windows)
        _ = try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: newExe.path)
        #endif

        guard YtDlpRefresher.swapDirectory(from: extracted, to: targetDir) else { return (false, false) }
        try? (expectedHash + "\n").write(to: hashFile, atomically: true, encoding: .utf8)
        return (true, true)
    }

    static func resolveYtDlp(
        updatedDir: URL,
        bundledDirs: [String],
        extraAndPathDirs: [String],
        exeName: String,
        windows: Bool,
        exists: (String) -> Bool
    ) -> String? {
        let updatedExe = Platform.nativePath(
            updatedDir.appendingPathComponent("yt-dlp-dir", isDirectory: true).appendingPathComponent(exeName),
            windows: windows
        )
        if exists(updatedExe) { return updatedExe }
        for dir in bundledDirs where !dir.isEmpty {
            let sub = windows ? joinWindows(dir, "yt-dlp") : (dir.hasSuffix("/") ? dir + "yt-dlp" : dir + "/yt-dlp")
            let path = windows ? joinWindows(sub, exeName) : sub + "/" + exeName
            if exists(path) { return path }
        }
        return resolve("yt-dlp", dirs: extraAndPathDirs, windows: windows, exists: exists)
    }

    public static var ytdlp: String? {
        let windows = Platform.isWindows
        return resolveYtDlp(
            updatedDir: Platform.updatedToolsDirectory,
            bundledDirs: Platform.bundledToolDirs,
            extraAndPathDirs: Platform.extraSearchPaths + pathEntries(ProcessInfo.processInfo.environment),
            exeName: ytDlpDirExeName,
            windows: windows,
            exists: defaultExists(windows: windows)
        )
    }
    public static var ffmpeg: String? { find("ffmpeg") }
    public static var toolsInstalled: Bool { ytdlp != nil && ffmpeg != nil }

    static func cachedInfoJSON(for url: URL) async -> String? {
        await infoCache.existingOrInFlight(url)
    }

    static func invalidateInfo(for url: URL) async {
        await infoCache.invalidate(url)
    }

    static func cleanupStaleInfoCache() async {
        await infoCache.cleanupStaleFiles()
    }

    private static let infoCache = InfoCache()

    /// GUI apps get a bare PATH; add the usual tool locations so yt-dlp can find ffmpeg and deno.
    /// On Windows also force UTF-8 for Python's piped stdout/stderr (otherwise the ANSI code page mangles titles).
    public static var environment: [String: String] {
        environment(from: ProcessInfo.processInfo.environment, extra: Platform.extraSearchPaths, windows: Platform.isWindows)
    }

    static func environment(from base: [String: String], extra: [String], windows: Bool) -> [String: String] {
        var e = base
        let key = windows ? (e.keys.first { $0.uppercased() == "PATH" } ?? "Path") : "PATH"
        e[key] = (extra + [e[key] ?? ""]).joined(separator: windows ? ";" : ":")
        if windows {
            e["PYTHONUTF8"] = "1"
            e["PYTHONIOENCODING"] = "utf-8"
        }
        return e
    }

    /// Runs a tool to completion and returns trimmed stdout, or nil on failure / timeout.
    /// Blocks a GCD thread rather than the cooperative pool.
    public static func capture(_ bin: String, _ args: [String], stdin: Data? = nil, timeout: TimeInterval = 25) async -> String? {
        guard let data = await captureData(bin, args, stdin: stdin, timeout: timeout) else { return nil }
        let s = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    /// `capture` for yt-dlp runs that go online: retries with the other certificates on a certificate failure.
    static func captureYtDlp(_ bin: String, _ args: [String], timeout: TimeInterval = 25) async -> String? {
        func attempt(system: Bool) async -> (output: String?, certificateFailure: Bool) {
            let trust = Certificates.ytdlp(system: system, environment: environment)
            let errors = ErrorText()
            let data = await captureData(bin, trust.arguments + args, timeout: timeout,
                                         environment: trust.environment, errors: errors)
            let s = data.map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
            return (s?.isEmpty == false ? s : nil, Certificates.isFailure(errors.text))
        }
        let system = Certificates.useSystem
        let first = await attempt(system: system)
        guard first.certificateFailure else { return first.output }
        let second = await attempt(system: !system)
        if !second.certificateFailure && second.output != nil { Certificates.useSystem = !system }
        return second.output
    }

    /// A child's stderr, filled by the time `captureData` returns.
    final class ErrorText: @unchecked Sendable { var text = "" }

    static func captureData(_ bin: String, _ args: [String], stdin: Data? = nil, timeout: TimeInterval = 25,
                            environment env: [String: String]? = nil, errors: ErrorText? = nil) async -> Data? {
        await withCheckedContinuation { c in
            DispatchQueue.global().async {
                guard let child = try? ChildProcessFactory.spawn(SpawnOptions(executable: bin, arguments: args,
                                                                               environment: env ?? environment, stdin: stdin,
                                                                               captureStderr: errors != nil)) else {
                    c.resume(returning: nil); return
                }
                let killer = DispatchWorkItem { child.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                // Drain stderr on its own thread so a full pipe can't stall the child.
                let stderrDone = DispatchGroup()
                if let errors {
                    stderrDone.enter()
                    Thread {
                        var bytes = Data()
                        while true {
                            let chunk = child.readStderr()
                            if chunk.isEmpty { break }
                            bytes.append(chunk)
                        }
                        errors.text = String(decoding: bytes, as: UTF8.self)
                        stderrDone.leave()
                    }.start()
                }
                var data = Data()
                while true {
                    let chunk = child.readStdout()
                    if chunk.isEmpty { break }
                    data.append(chunk)
                }
                stderrDone.wait()
                let status = child.wait()
                killer.cancel()
                c.resume(returning: status == 0 ? data : nil)
            }
        }
    }

    /// 16×16 RGB24 sample of an encoded image, via ffmpeg.
    static func sampleImage(_ data: Data) async -> [UInt8]? {
        guard let ffmpeg else { return nil }
        guard let raw = await captureData(ffmpeg, ["-v", "error", "-i", "pipe:0", "-vf", "scale=16:16",
                                                    "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgb24", "pipe:1"],
                                          stdin: data) else { return nil }
        return [UInt8](raw)
    }

    // MARK: Metadata

    /// Title + artwork for a link: Spotify via its public page, everything else via yt-dlp.
    public static func fetchMeta(_ url: URL) async -> Meta {
        if Source.of(url).isSpotify {
            guard let i = await spotifyInfo(url) else { return Meta() }
            let art = await i.image.asyncFlatMap { await image($0) }
            return Meta(title: i.artist.isEmpty ? i.title : "\(i.title) — \(i.artist)", art: art)
        }
        guard let info = await infoCache.fetch(url) else { return Meta() }
        let art = await info.thumbnail.asyncFlatMap { await image($0) }
        return Meta(title: info.title, art: art, extractor: info.extractor)
    }

    /// Spotify can't be downloaded directly; read the track's title + artist from its public page.
    /// Original-size image of a Pinterest pin, read from its public page (yt-dlp only handles video and GIF pins).
    public static func pinterestImage(_ url: URL) async -> URL? {
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await HTTP.fetch(req), let html = String(data: data, encoding: .utf8) else { return nil }
        guard let best = pinterestImage(inHTML: html) else { return nil }
        if best.path.hasPrefix("/originals/") && !html.contains(best.absoluteString) {
            // Guessed original: confirm it exists, else fall back to the size the page actually lists.
            var head = URLRequest(url: best, timeoutInterval: 10)
            head.httpMethod = "HEAD"
            head.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            if let (_, r) = try? await HTTP.fetch(head), (r as? HTTPURLResponse)?.statusCode == 200 { return best }
            let listed = best.absoluteString.replacingOccurrences(of: "/originals/", with: "/736x/")
            return URL(string: listed)
        }
        return best
    }

    static func pinterestImage(inHTML html: String) -> URL? {
        func first(_ pattern: String) -> String? {
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let m = re.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                  let r = Range(m.range(at: m.numberOfRanges - 1), in: html) else { return nil }
            return String(html[r])
        }
        let img = "https://i\\.pinimg\\.com/[^\"\\\\ ]+\\.(?:jpe?g|png|gif|webp)"
        // The pin's own JSON lists `images_orig`; CSS backgrounds elsewhere in the page also use pinimg URLs.
        if let o = first("\"images_orig\":\\{(?:[^}]*?\"url\":\")(" + img + ")\""), let u = URL(string: o) { return u }
        // Otherwise the page's social-card image, upgraded to the original size.
        let tag = "<meta content=\"(" + img + ")\"[^>]*property=\"og:image\""
        let alt = "property=\"og:image\"[^>]*content=\"(" + img + ")\""
        guard let og = first(tag) ?? first(alt) else { return nil }
        let up = og.replacingOccurrences(of: "/[0-9]+x[^/]*/", with: "/originals/", options: .regularExpression)
        return URL(string: up)
    }

    public static func spotifyInfo(_ url: URL) async -> (title: String, artist: String, image: URL?)? {
        guard url.path.contains("/track/"),
              var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        c.query = nil
        guard let clean = c.url else { return nil }
        var req = URLRequest(url: clean, timeoutInterval: 12)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await HTTP.fetch(req), let html = String(data: data, encoding: .utf8) else { return nil }

        func meta(_ key: String) -> String? {
            let pattern = "<meta (?:property|name)=\"\(key)\" content=\"([^\"]*)\""
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let m = re.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                  let r = Range(m.range(at: 1), in: html) else { return nil }
            return String(html[r])
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&#x27;", with: "'")
                .replacingOccurrences(of: "&#39;", with: "'")
        }
        guard let title = meta("og:title") else { return nil }
        let artist = meta("music:musician_description")
            ?? meta("og:description")?.components(separatedBy: " · ").first
            ?? ""
        return (title, artist, meta("og:image").flatMap { URL(string: $0) })
    }

    static func image(_ url: URL) async -> Artwork? {
        guard let (data, _) = try? await HTTP.fetch(URLRequest(url: url, timeoutInterval: 12)) else { return nil }
        return await Artwork.make(data)
    }

    // MARK: Direct files

    /// True when the URL serves a plain file (anything that isn't an HTML page).
    public static func isDirectFile(_ url: URL) async -> Bool {
        func verdict(_ resp: URLResponse) -> Bool? {
            guard let h = resp as? HTTPURLResponse, h.statusCode < 400 else { return nil }
            guard let mime = resp.mimeType?.lowercased() else { return false }
            return mime != "text/html" && mime != "application/xhtml+xml"
        }
        var head = URLRequest(url: url, timeoutInterval: 10)
        head.httpMethod = "HEAD"
        head.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let (_, resp) = try? await HTTP.fetch(head), let v = verdict(resp) { return v }

        // Some servers reject HEAD; ask for a single byte of a GET instead.
        var get = URLRequest(url: url, timeoutInterval: 10)
        get.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        get.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        guard let (_, resp) = try? await HTTP.fetch(get) else { return false }
        return verdict(resp) ?? false
    }
}

extension Optional {
    func asyncFlatMap<T>(_ f: (Wrapped) async -> T?) async -> T? {
        guard let v = self else { return nil }
        return await f(v)
    }
}

/// Caches `yt-dlp -j` extractions briefly so clicking Download right after metadata lookup skips re-extraction.
actor InfoCache {
    struct CachedInfo: Sendable {
        let title: String?
        let thumbnail: URL?
        let jsonPath: String?
        let extractor: String?
    }

    private struct Entry: Sendable {
        let info: CachedInfo
        let createdAt: Date
    }

    static let ttl: TimeInterval = 600
    static let maxEntries = 16

    private let runExtract: @Sendable (URL) async -> String?
    private let tempDir: URL
    private let now: @Sendable () -> Date

    private var entries: [URL: Entry] = [:]
    private var inFlight: [URL: Task<Entry?, Never>] = [:]
    private var invalidationGen: [URL: Int] = [:]

    init(
        runExtract: @escaping @Sendable (URL) async -> String? = { url in
            guard let bin = Tools.ytdlp else { return nil }
            return await Tools.captureYtDlp(
                bin,
                ["--no-playlist", "--no-warnings", "--skip-download", "--playlist-items", "1", "-j", url.absoluteString],
                timeout: 30
            )
        },
        tempDir: URL = FileManager.default.temporaryDirectory,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.runExtract = runExtract
        self.tempDir = tempDir
        self.now = now
    }

    func fetch(_ url: URL) async -> CachedInfo? {
        pruneExpired()
        if let entry = entries[url], entry.info.jsonPath.map({ FileManager.default.fileExists(atPath: $0) }) ?? true {
            return entry.info
        }
        if let existing = inFlight[url] {
            return await existing.value?.info
        }
        let gen = invalidationGen[url, default: 0]
        let task = Task { await self.performFetch(url, expectedGen: gen) }
        inFlight[url] = task
        return await task.value?.info
    }

    func existingOrInFlight(_ url: URL) async -> String? {
        pruneExpired()
        if let entry = entries[url], let p = entry.info.jsonPath, FileManager.default.fileExists(atPath: p) {
            return p
        }
        if let existing = inFlight[url] {
            guard let p = await existing.value?.info.jsonPath, FileManager.default.fileExists(atPath: p) else { return nil }
            return p
        }
        return nil
    }

    func invalidate(_ url: URL) {
        invalidationGen[url, default: 0] += 1
        if let removed = entries.removeValue(forKey: url), let p = removed.info.jsonPath {
            try? FileManager.default.removeItem(atPath: p)
        }
    }

    func cleanupStaleFiles() {
        let fm = FileManager.default
        let active = Set(entries.values.compactMap(\.info.jsonPath))
        guard let names = try? fm.contentsOfDirectory(atPath: tempDir.path) else { return }
        for name in names where name.hasPrefix("pea-info-") && name.hasSuffix(".json") {
            let fileURL = tempDir.appendingPathComponent(name)
            if active.contains(fileURL.path) { continue }
            try? fm.removeItem(at: fileURL)
        }
    }

    private func performFetch(_ url: URL, expectedGen: Int) async -> Entry? {
        defer { inFlight[url] = nil }
        guard let raw = await runExtract(url) else { return nil }
        guard let jsonLine = raw.split(whereSeparator: \.isNewline)
                .map({ String($0).trimmingCharacters(in: .whitespaces) })
                .first(where: { $0.hasPrefix("{") }),
              let data = jsonLine.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let rawTitle = (obj["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (rawTitle?.isEmpty == false) ? rawTitle : nil
        let thumbnail = (obj["thumbnail"] as? String).flatMap { URL(string: $0) }
        let extractor = (obj["extractor_key"] as? String) ?? (obj["extractor"] as? String)
        let type = obj["_type"] as? String
        let playable = (type == nil || type == "video")
            && (obj["formats"] != nil || obj["url"] != nil || obj["requested_formats"] != nil)

        var jsonPath: String?
        if playable && invalidationGen[url, default: 0] == expectedGen {
            let outURL = tempDir.appendingPathComponent("pea-info-\(UUID().uuidString.prefix(12)).json")
            if (try? data.write(to: outURL, options: .atomic)) != nil {
                jsonPath = outURL.path
            }
        }
        let entry = Entry(info: CachedInfo(title: title, thumbnail: thumbnail, jsonPath: jsonPath, extractor: extractor), createdAt: now())
        if jsonPath != nil && invalidationGen[url, default: 0] == expectedGen {
            if let old = entries.removeValue(forKey: url), let p = old.info.jsonPath {
                try? FileManager.default.removeItem(atPath: p)
            }
            entries[url] = entry
            evictIfNeeded()
        }
        return entry
    }

    private func pruneExpired() {
        let cutoff = now().addingTimeInterval(-Self.ttl)
        for (url, entry) in entries where entry.createdAt <= cutoff {
            entries.removeValue(forKey: url)
            if let p = entry.info.jsonPath { try? FileManager.default.removeItem(atPath: p) }
        }
    }

    private func evictIfNeeded() {
        while entries.count > Self.maxEntries {
            guard let oldest = entries.min(by: { $0.value.createdAt < $1.value.createdAt }) else { break }
            entries.removeValue(forKey: oldest.key)
            if let p = oldest.value.info.jsonPath { try? FileManager.default.removeItem(atPath: p) }
        }
    }
}

/// Serializes yt-dlp self-updates, avoids stamping `.last-update` on failure, and enforces forced-retry cooldowns.
actor YtDlpRefresher {
    struct BundledDir: Sendable {
        let dir: String
        let exe: String
        let versionFile: String?
        let sha256File: String?
        init(dir: String, exe: String, versionFile: String? = nil, sha256File: String? = nil) {
            self.dir = dir; self.exe = exe; self.versionFile = versionFile; self.sha256File = sha256File
        }
    }

    static let dailyInterval: TimeInterval = 86_400
    static let forcedCooldown: TimeInterval = 600

    private let bundledPath: @Sendable () -> String?
    private let bundledDir: @Sendable () -> BundledDir?
    private let dirURL: @Sendable () -> URL
    private let copyName: String
    private let dirExeName: String
    private let runVersion: @Sendable (String) async -> String?
    private let runUpdate: @Sendable (String) async -> String?
    private let runDirUpdate: @Sendable (URL, String, URL) async -> (updated: Bool, checkSucceeded: Bool)
    private let copyFile: @Sendable (String, String) -> Bool
    private let copyDirectory: @Sendable (String, URL) -> Bool
    private let fileExists: @Sendable (String) -> Bool
    private let now: @Sendable () -> Date

    private var inFlight: (task: Task<Bool, Never>, forced: Bool)?
    private var lastForcedAttempt: Date?

    static func swapDirectory(from src: URL, to dst: URL) -> Bool {
        let fm = FileManager.default
        let parent = dst.deletingLastPathComponent()
        let backup = parent.appendingPathComponent("yt-dlp-dir.old-\(UUID().uuidString.prefix(8))", isDirectory: true)
        var hadOld = false
        if fm.fileExists(atPath: dst.path) {
            do {
                try fm.moveItem(at: dst, to: backup)
                hadOld = true
            } catch {
                return false
            }
        }
        do {
            try fm.moveItem(at: src, to: dst)
            if hadOld { try? fm.removeItem(at: backup) }
            return true
        } catch {
            if hadOld { try? fm.moveItem(at: backup, to: dst) }
            return false
        }
    }

    init(
        bundledPath: @escaping @Sendable () -> String? = {
            let windows = Platform.isWindows
            return Tools.resolve("yt-dlp", dirs: Platform.bundledToolDirs, windows: windows,
                                 exists: Tools.defaultExists(windows: windows))
        },
        bundledDir: @escaping @Sendable () -> BundledDir? = {
            let windows = Platform.isWindows
            let exists = Tools.defaultExists(windows: windows)
            let exeName = Tools.ytDlpDirExeName
            for base in Platform.bundledToolDirs where !base.isEmpty {
                let dir = Platform.join(base, "yt-dlp")
                let exe = Platform.join(dir, exeName)
                if exists(exe) {
                    let vf = Platform.join(base, "yt-dlp.version")
                    let sf = Platform.join(base, "yt-dlp.sha256")
                    return BundledDir(
                        dir: dir,
                        exe: exe,
                        versionFile: FileManager.default.fileExists(atPath: vf) ? vf : nil,
                        sha256File: FileManager.default.fileExists(atPath: sf) ? sf : nil
                    )
                }
            }
            return nil
        },
        dirURL: @escaping @Sendable () -> URL = { Platform.updatedToolsDirectory },
        copyName: String = Platform.isWindows ? "yt-dlp.exe" : "yt-dlp",
        dirExeName: String = Tools.ytDlpDirExeName,
        runVersion: @escaping @Sendable (String) async -> String? = { await Tools.capture($0, ["--version"], timeout: 30) },
        runUpdate: @escaping @Sendable (String) async -> String? = { await Tools.captureYtDlp($0, ["-U", "--no-warnings"], timeout: 120) },
        runDirUpdate: @escaping @Sendable (URL, String, URL) async -> (updated: Bool, checkSucceeded: Bool) = {
            await Tools.updateYtDlpOnedir(targetDir: $0, exeName: $1, hashFile: $2)
        },
        copyFile: @escaping @Sendable (String, String) -> Bool = { src, dst in
            let fm = FileManager.default
            try? fm.removeItem(atPath: dst)
            return (try? fm.copyItem(atPath: src, toPath: dst)) != nil
        },
        copyDirectory: @escaping @Sendable (String, URL) -> Bool = { src, dst in
            let fm = FileManager.default
            let parent = dst.deletingLastPathComponent()
            let tmp = parent.appendingPathComponent("yt-dlp-dir.tmp-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try? fm.removeItem(at: tmp)
            do {
                try fm.copyItem(at: URL(fileURLWithPath: src, isDirectory: true), to: tmp)
            } catch {
                try? fm.removeItem(at: tmp)
                return false
            }
            let ok = YtDlpRefresher.swapDirectory(from: tmp, to: dst)
            if !ok { try? fm.removeItem(at: tmp) }
            return ok
        },
        fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.bundledPath = bundledPath
        self.bundledDir = bundledDir
        self.dirURL = dirURL
        self.copyName = copyName
        self.dirExeName = dirExeName
        self.runVersion = runVersion
        self.runUpdate = runUpdate
        self.runDirUpdate = runDirUpdate
        self.copyFile = copyFile
        self.copyDirectory = copyDirectory
        self.fileExists = fileExists
        self.now = now
    }

    func refresh(force: Bool = false) async -> Bool {
        if let existing = inFlight {
            let result = await existing.task.value
            if !force || existing.forced || result { return result }
            if let next = inFlight { return await next.task.value }
        }
        let task = Task { await self.perform(force: force) }
        inFlight = (task, force)
        return await task.value
    }

    private func perform(force: Bool) async -> Bool {
        defer { inFlight = nil }
        let fm = FileManager.default
        let dir = dirURL()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        Self.cleanupTempDirs(in: dir)

        let copy: String
        let initial: String
        var upgradedFromBundle = false
        let isOnedir: Bool
        let targetDir = dir.appendingPathComponent("yt-dlp-dir", isDirectory: true)
        let hashFile = dir.appendingPathComponent("yt-dlp-dir.sha256")

        if let bdir = bundledDir() {
            isOnedir = true
            copy = Platform.nativePath(targetDir.appendingPathComponent(dirExeName))
            let versionFromFile = bdir.versionFile.flatMap {
                try? String(contentsOfFile: $0, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let shipped: String
            if let vf = versionFromFile, AppVersion.parse(vf) != nil {
                shipped = vf
            } else {
                shipped = await runVersion(bdir.exe) ?? ""
            }
            let hadCopy = fileExists(copy)
            initial = hadCopy ? (await runVersion(copy) ?? "") : ""
            if !hadCopy || initial.isEmpty || (!shipped.isEmpty && AppVersion.isNewer(shipped, than: initial)) {
                if copyDirectory(bdir.dir, targetDir) {
                    if let sf = bdir.sha256File,
                       let h = try? String(contentsOfFile: sf, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                       SHA256.isValidHex(h) {
                        try? (h + "\n").write(to: hashFile, atomically: true, encoding: .utf8)
                    } else {
                        try? fm.removeItem(at: hashFile)
                    }
                    // Warm once after copying so macOS XProtect/dyld cache is hot before the first user download.
                    if let warmed = await runVersion(copy), !warmed.isEmpty {
                        upgradedFromBundle = initial.isEmpty || AppVersion.isNewer(warmed, than: initial)
                    }
                    Self.removeLegacySingleFile(in: dir)
                }
            } else {
                Self.removeLegacySingleFile(in: dir)
            }
            guard fileExists(copy) else { return false }
        } else {
            isOnedir = false
            guard let bundled = bundledPath() else { return false }
            copy = Platform.nativePath(dir.appendingPathComponent(copyName))
            let shipped = await runVersion(bundled) ?? ""
            initial = fileExists(copy) ? (await runVersion(copy) ?? "") : ""
            var current = initial
            if current.isEmpty || (!shipped.isEmpty && AppVersion.isNewer(shipped, than: current)) {
                if copyFile(bundled, copy) {
                    current = shipped.isEmpty ? (await runVersion(copy) ?? "") : shipped
                    upgradedFromBundle = !current.isEmpty && (initial.isEmpty || AppVersion.isNewer(current, than: initial))
                }
            }
            guard fileExists(copy) else { return false }
        }

        let stamp = dir.appendingPathComponent(".last-update").path
        let currentTime = now()
        if force {
            if let last = lastForcedAttempt, currentTime.timeIntervalSince(last) < Self.forcedCooldown {
                return upgradedFromBundle
            }
            lastForcedAttempt = currentTime
        } else if let d = try? fm.attributesOfItem(atPath: stamp)[.modificationDate] as? Date,
                  currentTime.timeIntervalSince(d) < Self.dailyInterval {
            return upgradedFromBundle
        }

        if isOnedir {
            let outcome = await runDirUpdate(targetDir, dirExeName, hashFile)
            guard outcome.checkSucceeded else { return upgradedFromBundle }
            fm.createFile(atPath: stamp, contents: Data())
            try? fm.setAttributes([.modificationDate: currentTime], ofItemAtPath: stamp)
            guard outcome.updated else { return upgradedFromBundle }
            let after = await runVersion(copy) ?? ""
            if !after.isEmpty && (initial.isEmpty || AppVersion.isNewer(after, than: initial)) {
                return true
            }
            return upgradedFromBundle
        } else {
            let updated = await runUpdate(copy)
            guard updated != nil else { return upgradedFromBundle }
            fm.createFile(atPath: stamp, contents: Data())
            try? fm.setAttributes([.modificationDate: currentTime], ofItemAtPath: stamp)
            let after = await runVersion(copy) ?? ""
            if !after.isEmpty && (initial.isEmpty || AppVersion.isNewer(after, than: initial)) {
                return true
            }
            return upgradedFromBundle
        }
    }

    private static func cleanupTempDirs(in dir: URL) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where name.hasPrefix("yt-dlp-dir.tmp-") || name.hasPrefix("yt-dlp-dir.old-") || name.hasPrefix("yt-dlp-dl-") {
            try? fm.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    private static func removeLegacySingleFile(in dir: URL) {
        let fm = FileManager.default
        for name in ["yt-dlp", "yt-dlp.exe"] {
            let p = dir.appendingPathComponent(name).path
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: p, isDirectory: &isDir), !isDir.boolValue {
                try? fm.removeItem(atPath: p)
            }
        }
    }
}

/// Small portable wrapper over the HTTP transport (see Transport.swift for which one is used where).
enum HTTP {
    static func fetch(_ request: URLRequest) async throws -> (Data, URLResponse) {
        if let curl = Transport.curl { return try await curl.fetch(request) }
        return try await fetchURLSession(request)
    }

    static func fetchURLSession(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let box = TaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                let t = URLSession.shared.dataTask(with: request) { data, resp, err in
                    if let err { c.resume(throwing: err) }
                    else if let data, let resp { c.resume(returning: (data, resp)) }
                    else { c.resume(throwing: URLError(.unknown)) }
                }
                box.set(t)
                t.resume()
            }
        } onCancel: { box.cancel() }
    }

    final class TaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionTask?
        private var cancelled = false
        func set(_ t: URLSessionTask) { lock.lock(); task = t; let c = cancelled; lock.unlock(); if c { t.cancel() } }
        func cancel() { lock.lock(); cancelled = true; let t = task; lock.unlock(); t?.cancel() }
    }
}
