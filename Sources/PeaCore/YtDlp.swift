import Foundation

public struct Job: Sendable {
    public var target: String
    public var output: String
    public var kind: Kind
    public var quality: Quality
    public var format: AudioFormat
    /// Index into `YtDlp.clients`; bumped when YouTube answers 403.
    public var attempt = 0
    /// Download whatever the page holds, untouched (image, GIF or video): no format selection or conversion.
    public var original = false
    /// Cached `yt-dlp -j` info JSON path to avoid repeating extraction on attempt 0.
    public var infoJSON: String? = nil

    public init(target: String, output: String, kind: Kind, quality: Quality, format: AudioFormat,
                attempt: Int = 0, original: Bool = false, infoJSON: String? = nil) {
        self.target = target; self.output = output; self.kind = kind
        self.quality = quality; self.format = format; self.attempt = attempt
        self.original = original; self.infoJSON = infoJSON
    }
}

public struct YtDlpOutcome: Sendable {
    public var status: Int32
    public var path: String?
    public var error: String?
    public var isCertificateFailure: Bool
    public init(status: Int32, path: String? = nil, error: String? = nil, isCertificateFailure: Bool = false) {
        self.status = status; self.path = path; self.error = error; self.isCertificateFailure = isCertificateFailure
    }
}

public enum YtDlp {
    /// YouTube clients tried in order; some formats 403 on one but not another.
    public static let clients: [String?] = [nil, "web_embedded"]

    static func isYouTubeTarget(_ target: String) -> Bool {
        if target.hasPrefix("ytsearch") { return true }
        guard let url = URL(string: target) else { return false }
        return Source.of(url).isYouTube
    }

    /// The argument vector, verbatim (never a shell string). `windows` / `ffmpegLocation` default to the running OS;
    /// tests pass them explicitly. Quoting for CreateProcess happens later, in `WindowsCommandLine`.
    public static func arguments(_ job: Job, temp: String,
                                 downloads: String = Platform.nativePath(Platform.downloadsDirectory),
                                 windows: Bool = Platform.isWindows, ffmpegLocation: String? = nil) -> [String] {
        var a = [
            "--no-playlist", "--no-warnings", "--quiet", "--progress", "--newline", "--no-simulate",
            "--embed-metadata",
            "--progress-template",
            "download:PROG %(progress.downloaded_bytes)s %(progress.total_bytes)s %(progress.total_bytes_estimate)s",
            "--print", "after_move:filepath",
            "-P", downloads, "-P", "temp:" + temp, "-o", job.output,
        ]
        if !job.original && isYouTubeTarget(job.target) {
            a += ["--concurrent-fragments", "8", "--http-chunk-size", "10M"]
        }
        if windows {
            // yt-dlp's stdout/stderr go through a pipe, where Python would use the ANSI code page and mangle non-ASCII
            // titles in the printed path and error lines. `--encoding` is what yt-dlp itself uses to encode what it writes.
            // (PYTHONUTF8/PYTHONIOENCODING are also set in Tools.environment as a second line of defence.)
            a += ["--encoding", "utf-8"]
            if let ffmpegLocation { a += ["--ffmpeg-location", ffmpegLocation] }   // winget's ffmpeg is not on this process's PATH
        }
        if let c = clients[min(job.attempt, clients.count - 1)] {
            a += ["--extractor-args", "youtube:player_client=\(c)"]
        }
        if job.original {
            if let info = job.infoJSON, job.attempt == 0 { a += ["--load-info-json", info] }
            else { a.append(job.target) }
            return a
        }
        switch job.kind {
        case .video:
            let res = ["res", "res:1080", "res:480"][Quality.allCases.firstIndex(of: job.quality) ?? 0]
            a += ["--merge-output-format", "mp4", "-S", res, "--embed-thumbnail", "--convert-thumbnails", "jpg"]
        case .audio:
            a += ["-f", "ba/b", "-x", "--audio-format", job.format.rawValue.lowercased()]
            guard job.format != .wav else { break }   // lossless, and WAV can't hold cover art
            switch (job.format, job.quality) {
            case (.mp3, .original): a += ["--audio-quality", "320K"]
            case (_, .high): a += ["--audio-quality", "192K"]
            case (_, .small): a += ["--audio-quality", "96K"]
            default: break                              // Opus original keeps the source stream
            }
            // Square-cropped cover art embedded in the file.
            a += ["--embed-thumbnail", "--convert-thumbnails", "png",
                  "--ppa", "ThumbnailsConvertor+ffmpeg_o:-vf crop=\"'min(iw,ih)':'min(iw,ih)'\""]
        }
        if let info = job.infoJSON, job.attempt == 0 { a += ["--load-info-json", info] }
        else { a.append(job.target) }
        return a
    }
}

/// One yt-dlp invocation. Streams stdout/stderr to the end before reporting, so the final
/// `after_move:filepath` line and any trailing ERROR can't be lost to a termination race.
public final class YtDlpRun: @unchecked Sendable {
    private let lock = NSLock()
    private var child: ChildProcess?
    private var cancelled = false

    public init() {}

    /// Stops yt-dlp and everything it started (ffmpeg).
    public func cancel() {
        let c: ChildProcess? = lock.withLock { cancelled = true; return child }
        c?.terminate()
    }

    /// True when a yt-dlp stdout line is the final file path (POSIX `/x`, drive `C:\x` / `C:/x`, or UNC `\\\\host\\x`).
    static func looksLikePath(_ line: String) -> Bool {
        if line.hasPrefix("/") || line.hasPrefix("\\\\") { return true }
        let u = Array(line.utf8)
        return u.count > 3 && u[1] == 0x3A && (u[2] == 0x5C || u[2] == 0x2F) && (u[0] | 0x20) >= 0x61 && (u[0] | 0x20) <= 0x7A
    }

    public func run(_ job: Job, onProgress: @escaping @Sendable (Double) -> Void) async -> YtDlpOutcome {
        let system = Certificates.useSystem
        let first = await attempt(job, systemCertificates: system, onProgress: onProgress)
        guard Certificates.isFailure(first.error), !lock.withLock({ cancelled }) else { return first }
        // The other set of roots: the computer's on an inspecting network, the built-in ones if that went wrong.
        var second = await attempt(job, systemCertificates: !system, onProgress: onProgress)
        if Certificates.isFailure(second.error) {
            second.isCertificateFailure = true
            second.error = "This computer doesn’t trust the network’s certificate"
        } else if !lock.withLock({ cancelled }) && second.error != "Couldn’t start yt-dlp" {
            Certificates.useSystem = !system
        }
        return second
    }

    private func attempt(_ job: Job, systemCertificates: Bool,
                         onProgress: @escaping @Sendable (Double) -> Void) async -> YtDlpOutcome {
        guard let bin = Tools.ytdlp else {
            return YtDlpOutcome(status: -1, error: "yt-dlp isn’t installed")
        }
        // Short name: Windows paths are capped at 260 chars and yt-dlp adds long file names inside it.
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("pea-" + UUID().uuidString.prefix(12)).path
        try? FileManager.default.createDirectory(atPath: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: temp) }

        let ffmpegDir = Platform.isWindows ? Tools.ffmpeg.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path } : nil
        let args = YtDlp.arguments(job, temp: Platform.nativePath(URL(fileURLWithPath: temp)),
                                   ffmpegLocation: ffmpegDir.map { Platform.windowsPath(fromURLPath: $0) })
        let trust = Certificates.ytdlp(system: systemCertificates, environment: Tools.environment)
        guard !lock.withLock({ cancelled }),
              let proc = try? ChildProcessFactory.spawn(SpawnOptions(executable: bin, arguments: trust.arguments + args,
                                                                      environment: trust.environment, captureStderr: true))
        else { return YtDlpOutcome(status: -1, error: "Couldn’t start yt-dlp") }
        let raced = lock.withLock { () -> Bool in child = proc; return cancelled }
        if raced { proc.terminate() }

        // Both pipes are read to EOF on their own threads: nothing is lost, and neither can fill and stall yt-dlp.
        let errLines = LineStream { proc.readStderr() }
        let outLines = LineStream { proc.readStdout() }
        var path: String?
        var tracker = ProgressTracker(weightedVideo: job.kind == .video)
        for await line in outLines.lines {
            if line.hasPrefix("PROG "), let p = tracker.feed(line) { onProgress(p) }
            else if Self.looksLikePath(line) { path = line }
        }
        var error: String?
        for await line in errLines.lines where line.hasPrefix("ERROR") { error = line }
        let status = proc.wait()
        return YtDlpOutcome(status: status, path: path, error: error)
    }
}

/// A pipe as an async sequence of lines. `read` blocks until bytes arrive and returns empty at EOF.
final class LineStream: @unchecked Sendable {
    let lines: AsyncStream<String>

    init(read: @escaping @Sendable () -> Data) {
        lines = AsyncStream { continuation in
            let thread = Thread {
                var buffer = Data()
                while true {
                    let chunk = read()
                    if chunk.isEmpty { break }
                    buffer.append(chunk)
                    while let nl = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                        let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                            .trimmingCharacters(in: .whitespaces)
                        buffer.removeSubrange(buffer.startIndex...nl)
                        if !line.isEmpty { continuation.yield(line) }
                    }
                }
                let rest = String(decoding: buffer, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if !rest.isEmpty { continuation.yield(rest) }
                continuation.finish()
            }
            thread.start()
        }
    }
}

/// Turns yt-dlp's per-stream progress into one overall fraction. A video job downloads
/// video then audio, restarting at 0% for the second stream; weight them 90/10.
struct ProgressTracker {
    let weightedVideo: Bool
    private var last = 0.0
    private var stream = 0

    init(weightedVideo: Bool) { self.weightedVideo = weightedVideo }

    mutating func feed(_ line: String) -> Double? {
        let f = line.dropFirst(5).split(separator: " ").map { Double($0) }
        guard f.count >= 3, let done = f[0], let total = f[1] ?? f[2], total > 0 else { return nil }
        let frac = min(done / total, 1)
        if frac < last - 0.3 { stream += 1 }
        last = frac
        guard weightedVideo else { return frac }
        return stream == 0 ? frac * 0.9 : 0.9 + frac * 0.1
    }
}
