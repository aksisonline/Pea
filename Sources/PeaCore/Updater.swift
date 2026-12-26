import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Pure-Swift FIPS 180-4 SHA-256 streaming hasher (no CryptoKit / OpenSSL dependency across platforms).
struct SHA256: Sendable {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]
    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    private var h0: UInt32 = 0x6a09e667
    private var h1: UInt32 = 0xbb67ae85
    private var h2: UInt32 = 0x3c6ef372
    private var h3: UInt32 = 0xa54ff53a
    private var h4: UInt32 = 0x510e527f
    private var h5: UInt32 = 0x9b05688c
    private var h6: UInt32 = 0x1f83d9ab
    private var h7: UInt32 = 0x5be0cd19
    private var buffer = [UInt8](repeating: 0, count: 64)
    private var bufferCount = 0
    private var totalBytes: UInt64 = 0

    init() {}

    mutating func update(_ bytes: UnsafeRawBufferPointer) {
        totalBytes &+= UInt64(bytes.count)
        var offset = 0
        let count = bytes.count
        while offset < count {
            let take = min(64 - bufferCount, count - offset)
            for i in 0..<take { buffer[bufferCount + i] = bytes[offset + i] }
            bufferCount += take
            offset += take
            if bufferCount == 64 {
                compressBlock()
                bufferCount = 0
            }
        }
    }

    mutating func update(_ data: Data) {
        data.withUnsafeBytes { update($0) }
    }

    mutating func finalize() -> String {
        let bitLen = totalBytes &* 8
        buffer[bufferCount] = 0x80
        bufferCount += 1
        if bufferCount > 56 {
            while bufferCount < 64 { buffer[bufferCount] = 0; bufferCount += 1 }
            compressBlock()
            bufferCount = 0
        }
        while bufferCount < 56 { buffer[bufferCount] = 0; bufferCount += 1 }
        for i in 0..<8 {
            buffer[56 + i] = UInt8(truncatingIfNeeded: bitLen >> UInt64((7 - i) * 8))
        }
        compressBlock()
        bufferCount = 0

        var out = [UInt8]()
        out.reserveCapacity(64)
        for word in [h0, h1, h2, h3, h4, h5, h6, h7] {
            for shift in stride(from: 28, through: 0, by: -4) {
                out.append(Self.hexDigits[Int((word >> shift) & 0x0f)])
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private mutating func compressBlock() {
        var w = [UInt32](repeating: 0, count: 64)
        for i in 0..<16 {
            let j = i * 4
            w[i] = (UInt32(buffer[j]) << 24)
                | (UInt32(buffer[j + 1]) << 16)
                | (UInt32(buffer[j + 2]) << 8)
                | UInt32(buffer[j + 3])
        }
        for i in 16..<64 {
            let x = w[i - 15]
            let s0 = ((x >> 7) | (x << 25)) ^ ((x >> 18) | (x << 14)) ^ (x >> 3)
            let y = w[i - 2]
            let s1 = ((y >> 17) | (y << 15)) ^ ((y >> 19) | (y << 13)) ^ (y >> 10)
            w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
        }
        var a = h0, b = h1, c = h2, d = h3, e = h4, f = h5, g = h6, h = h7
        for i in 0..<64 {
            let S1 = ((e >> 6) | (e << 26)) ^ ((e >> 11) | (e << 21)) ^ ((e >> 25) | (e << 7))
            let ch = (e & f) ^ ((~e) & g)
            let temp1 = h &+ S1 &+ ch &+ Self.k[i] &+ w[i]
            let S0 = ((a >> 2) | (a << 30)) ^ ((a >> 13) | (a << 19)) ^ ((a >> 22) | (a << 10))
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let temp2 = S0 &+ maj
            h = g; g = f; f = e; e = d &+ temp1
            d = c; c = b; b = a; a = temp1 &+ temp2
        }
        h0 &+= a; h1 &+= b; h2 &+= c; h3 &+= d
        h4 &+= e; h5 &+= f; h6 &+= g; h7 &+= h
    }

    static func hash(_ data: Data) -> String {
        var hasher = SHA256()
        hasher.update(data)
        return hasher.finalize()
    }

    static func fileHex(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty {
            hasher.update(chunk)
        }
        return hasher.finalize()
    }

    static func isValidHex(_ s: String) -> Bool {
        s.count == 64 && s.utf8.allSatisfy {
            ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) || ($0 >= 0x41 && $0 <= 0x46)
        }
    }
}

/// Numeric dot-version comparison (handles Pea semver like `v1.0.1` / `1.1.0-beta.1` and yt-dlp dates like `2026.12.12`).
public enum AppVersion {
    static func parse(_ raw: String) -> (numbers: [Int], prerelease: String?)? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
        let parts = s.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let numPart = String(parts[0])
        let pre = parts.count > 1 ? String(parts[1]) : nil
        if let pre, pre.isEmpty { return nil }
        let rawNums = numPart.split(separator: ".", omittingEmptySubsequences: false)
        guard !rawNums.isEmpty else { return nil }
        var nums: [Int] = []
        nums.reserveCapacity(rawNums.count)
        for p in rawNums {
            guard !p.isEmpty, p.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }), let n = Int(p) else { return nil }
            nums.append(n)
        }
        return (nums, pre)
    }

    public static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        guard let a = parse(lhs), let b = parse(rhs) else { return lhs.compare(rhs) }
        let len = max(a.numbers.count, b.numbers.count)
        for i in 0..<len {
            let av = i < a.numbers.count ? a.numbers[i] : 0
            let bv = i < b.numbers.count ? b.numbers[i] : 0
            if av != bv { return av < bv ? .orderedAscending : .orderedDescending }
        }
        switch (a.prerelease, b.prerelease) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedDescending
        case (_, nil): return .orderedAscending
        case (let p1?, let p2?): return p1.compare(p2)
        }
    }

    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard parse(candidate) != nil, parse(current) != nil else { return false }
        return compare(candidate, current) == .orderedDescending
    }

    public static func isReleaseVersion(_ raw: String) -> Bool {
        guard let p = parse(raw) else { return false }
        return p.numbers[0] > 0 || (p.numbers.count > 1 && p.numbers[1] > 0)
    }

    /// Running app version, or nil for dev builds (`0.0.*` or missing version metadata).
    public static var current: String? {
        if let override = ProcessInfo.processInfo.environment["PEA_APP_VERSION"] {
            return isReleaseVersion(override) ? override.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        }
        #if os(macOS)
        if let plistVer = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            return isReleaseVersion(plistVer) ? plistVer.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        }
        #endif
        guard let exeDir = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent(),
              let raw = try? String(contentsOf: exeDir.appendingPathComponent("VERSION"), encoding: .utf8)
        else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return isReleaseVersion(trimmed) ? trimmed : nil
    }
}

struct ReleaseManifest: Decodable, Sendable {
    struct Asset: Decodable, Sendable {
        let sha256: String
        let url: String?
    }

    let version: String
    let tag: String
    let assets: [String: Asset]
}

public enum UpdateTarget: Sendable, Equatable {
    case macApp(bundleURL: URL)
    case windowsInstaller(exeURL: URL, installDir: URL)
    case windowsPortable(exeURL: URL, installDir: URL)

    public var assetName: String {
        switch self {
        case .macApp: return "Pea-macOS.zip"
        case .windowsInstaller: return "Pea-windows-x64-setup.exe"
        case .windowsPortable: return "Pea-windows-x64.zip"
        }
    }
}

public struct StagedUpdate: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case macApp(target: URL, stagedApp: URL, stageDir: URL)
        case windowsInstaller(installer: URL, exe: URL, installDir: URL, stageDir: URL)
        case windowsPortable(installDir: URL, extractedDir: URL, exe: URL, stageDir: URL)
    }

    public let version: String
    public let kind: Kind
}

/// Checks GitHub Releases (`latest.json` via CDN redirect, avoiding `api.github.com` rate limits),
/// verifies SHA-256 checksums, stages the new bundle, and launches a detached helper to swap and restart.
public actor AppUpdater {
    public static let shared = AppUpdater()

    static let defaultManifestURL = "https://github.com/aksisonline/Pea/releases/latest/download/latest.json"
    static let defaultReleaseBaseURL = "https://github.com/aksisonline/Pea/releases/download"
    static let bundleIdentifier = "com.aksisonline.pea"

    private var inFlight = false
    private var staged: StagedUpdate?
    private var failedVersions: [String: Date] = [:]

    private static var updatesRoot: URL {
        Platform.supportDirectory.appendingPathComponent("updates", isDirectory: true)
    }

    static func isSafeTag(_ tag: String) -> Bool {
        guard !tag.isEmpty, !tag.contains("..") else { return false }
        return tag.utf8.allSatisfy { b in
            (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
                || b == 0x2E || b == 0x5F || b == 0x2B || b == 0x2D
        }
    }

    private static func envValue(_ env: [String: String], _ key: String) -> String? {
        env.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value
    }

    static func trimTrailingBackslashes(_ path: String) -> String {
        var s = path
        while s.count > 1 && s.hasSuffix("\\") {
            if s.count == 3 && s[s.index(s.startIndex, offsetBy: 1)] == ":" { break }   // keep "C:\"
            s.removeLast()
        }
        return s
    }

    public static func detectTarget() -> UpdateTarget? {
        guard ProcessInfo.processInfo.environment["PEA_DISABLE_AUTO_UPDATE"] == nil else { return nil }
        #if os(macOS)
        let fm = FileManager.default
        let bundle = Bundle.main.bundleURL.standardizedFileURL
        guard bundle.pathExtension == "app" else { return nil }
        let path = bundle.path
        if path.contains("/AppTranslocation/") || path.hasPrefix("/Volumes/") { return nil }
        let parent = bundle.deletingLastPathComponent().path
        guard fm.isWritableFile(atPath: path), fm.isWritableFile(atPath: parent) else { return nil }
        return .macApp(bundleURL: bundle)
        #elseif os(Windows)
        let fm = FileManager.default
        guard let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
        let installDir = exe.deletingLastPathComponent()
        let probe = installDir.appendingPathComponent(".pea-write-probe-\(UUID().uuidString.prefix(8))")
        guard fm.createFile(atPath: probe.path, contents: Data()) else { return nil }
        try? fm.removeItem(at: probe)
        let entries = (try? fm.contentsOfDirectory(atPath: installDir.path)) ?? []
        let hasUninstaller = entries.contains { name in
            let lower = name.lowercased()
            return lower.hasPrefix("unins") && lower.hasSuffix(".exe")
        }
        if hasUninstaller {
            return .windowsInstaller(exeURL: exe, installDir: installDir)
        }
        return .windowsPortable(exeURL: exe, installDir: installDir)
        #else
        return nil
        #endif
    }

    public func cleanupStaleUpdates() {
        guard !inFlight, staged == nil else { return }
        let fm = FileManager.default
        let root = Self.updatesRoot
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for item in items { try? fm.removeItem(at: item) }
    }

    public func checkAndStage() async -> StagedUpdate? {
        guard !inFlight else { return nil }
        inFlight = true
        defer { inFlight = false }

        guard let current = AppVersion.current, let target = Self.detectTarget() else { return nil }
        let env = ProcessInfo.processInfo.environment
        guard let manifestURL = URL(string: env["PEA_UPDATE_MANIFEST_URL"] ?? Self.defaultManifestURL) else { return nil }

        var req = URLRequest(url: manifestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue(Tools.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await HTTP.fetch(req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let manifest = try? JSONDecoder().decode(ReleaseManifest.self, from: data)
        else { return nil }

        guard AppVersion.isReleaseVersion(manifest.version),
              Self.isSafeTag(manifest.tag),
              AppVersion.isNewer(manifest.version, than: current)
        else { return nil }
        if let s = staged, s.version == manifest.version { return s }
        if let when = failedVersions[manifest.version], Date().timeIntervalSince(when) < 3600 { return nil }

        guard let asset = manifest.assets[target.assetName], SHA256.isValidHex(asset.sha256) else { return nil }
        let allowHTTP = env["PEA_UPDATE_MANIFEST_URL"] != nil
        let downloadURL: URL? = {
            if let explicit = asset.url, let u = URL(string: explicit),
               let scheme = u.scheme?.lowercased(),
               scheme == "https" || (allowHTTP && scheme == "http") {
                return u
            }
            let base = (env["PEA_UPDATE_BASE_URL"] ?? Self.defaultReleaseBaseURL).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return URL(string: "\(base)/\(manifest.tag)/\(target.assetName)")
        }()
        guard let url = downloadURL else { return nil }

        let tmp: URL
        do {
            (tmp, _) = try await HTTPDownload.run(url) { _ in }
        } catch {
            failedVersions[manifest.version] = Date()
            return nil
        }

        let fm = FileManager.default
        guard let digest = try? SHA256.fileHex(tmp), digest.lowercased() == asset.sha256.lowercased() else {
            try? fm.removeItem(at: tmp)
            failedVersions[manifest.version] = Date()
            return nil
        }

        let stageDir = Self.updatesRoot.appendingPathComponent("\(manifest.version)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        do {
            try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
            let result = try await Self.stage(tmp: tmp, version: manifest.version, target: target, stageDir: stageDir)
            try? fm.removeItem(at: tmp)
            staged = result
            return result
        } catch {
            try? fm.removeItem(at: tmp)
            try? fm.removeItem(at: stageDir)
            failedVersions[manifest.version] = Date()
            return nil
        }
    }

    private enum StageError: Error { case failed }

    private static func stage(tmp: URL, version: String, target: UpdateTarget, stageDir: URL) async throws -> StagedUpdate {
        let fm = FileManager.default
        switch target {
        case .macApp(let bundleURL):
            #if os(macOS)
            guard await Tools.captureData("/usr/bin/ditto", ["-x", "-k", tmp.path, stageDir.path], timeout: 120) != nil else {
                throw StageError.failed
            }
            let stagedApp = stageDir.appendingPathComponent("Pea.app", isDirectory: true)
            let exe = stagedApp.appendingPathComponent("Contents/MacOS/Pea").path
            let plistURL = stagedApp.appendingPathComponent("Contents/Info.plist")
            guard fm.isExecutableFile(atPath: exe),
                  let plistData = try? Data(contentsOf: plistURL),
                  let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
                  plist["CFBundleIdentifier"] as? String == bundleIdentifier,
                  let plistVer = plist["CFBundleShortVersionString"] as? String,
                  AppVersion.compare(plistVer, version) == .orderedSame
            else { throw StageError.failed }
            _ = await Tools.captureData("/usr/bin/xattr", ["-dr", "com.apple.quarantine", stagedApp.path], timeout: 30)
            return StagedUpdate(version: version, kind: .macApp(target: bundleURL, stagedApp: stagedApp, stageDir: stageDir))
            #else
            _ = bundleURL
            throw StageError.failed
            #endif

        case .windowsInstaller(let exeURL, let installDir):
            let installer = stageDir.appendingPathComponent("Pea-setup.exe")
            try FileNames.move(tmp, to: installer)
            return StagedUpdate(version: version, kind: .windowsInstaller(installer: installer, exe: exeURL, installDir: installDir, stageDir: stageDir))

        case .windowsPortable(let exeURL, let installDir):
            let zipFile = stageDir.appendingPathComponent("update.zip")
            try FileNames.move(tmp, to: zipFile)
            defer { try? fm.removeItem(at: zipFile) }
            let extracted = stageDir.appendingPathComponent("extracted", isDirectory: true)
            try fm.createDirectory(at: extracted, withIntermediateDirectories: true)
            let env = ProcessInfo.processInfo.environment
            let root = Self.envValue(env, "SystemRoot") ?? Self.envValue(env, "windir") ?? "C:\\Windows"
            let tar = root + "\\System32\\tar.exe"
            let zipNative = Platform.nativePath(zipFile)
            let dstNative = Platform.nativePath(extracted)
            var ok = false
            if fm.fileExists(atPath: tar) {
                ok = await Tools.captureData(tar, ["-xf", zipNative, "-C", dstNative], timeout: 120) != nil
            }
            if !ok, let ps = Tools.find("powershell") ?? Tools.find("pwsh") {
                let qZip = zipNative.replacingOccurrences(of: "'", with: "''")
                let qDst = dstNative.replacingOccurrences(of: "'", with: "''")
                let cmd = "Expand-Archive -LiteralPath '\(qZip)' -DestinationPath '\(qDst)' -Force"
                ok = await Tools.captureData(ps, ["-NoProfile", "-NonInteractive", "-Command", cmd], timeout: 120) != nil
            }
            let newExe = extracted.appendingPathComponent("PeaWindows.exe")
            let versionFile = extracted.appendingPathComponent("VERSION")
            let extractedVer = (try? String(contentsOf: versionFile, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard ok,
                  fm.fileExists(atPath: newExe.path),
                  AppVersion.compare(extractedVer, version) == .orderedSame
            else { throw StageError.failed }
            return StagedUpdate(version: version, kind: .windowsPortable(installDir: installDir, extractedDir: extracted, exe: exeURL, stageDir: stageDir))
        }
    }

    static let macUpdateScript = """
    trap '' HUP
    pid="$1"; target="$2"; staged="$3"; stage_dir="$4"
    backup="${target}.pea-old.$$"
    i=0
    while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 150 ]; do
      sleep 0.1
      i=$((i + 1))
    done
    if kill -0 "$pid" 2>/dev/null; then exit 1; fi
    rm -rf "$backup"
    if mv "$target" "$backup"; then
      if mv "$staged" "$target"; then
        rm -rf "$backup"
        /usr/bin/xattr -dr com.apple.quarantine "$target" 2>/dev/null || true
      else
        rm -rf "$target"
        mv "$backup" "$target" 2>/dev/null || true
      fi
    fi
    rm -rf "$stage_dir"
    /usr/bin/open -n "$target"
    """

    static let windowsInstallerBatch = """
    @echo off
    setlocal
    cd /d "%TEMP%"
    for /L %%i in (1,1,15) do (
      tasklist /NH /FO CSV /FI "PID eq %PEA_UPD_PID%" 2>NUL | findstr /L /C:"\\"%PEA_UPD_PID%\\"" >NUL || goto :ready
      ping -n 2 127.0.0.1 >NUL
    )
    :ready
    tasklist /NH /FO CSV /FI "PID eq %PEA_UPD_PID%" 2>NUL | findstr /L /C:"\\"%PEA_UPD_PID%\\"" >NUL && exit /b 1
    "%PEA_UPD_INSTALLER%" /VERYSILENT /SUPPRESSMSGBOXES /NORESTART
    start "" /D "%PEA_UPD_INSTALLDIR%" "%PEA_UPD_EXE%"
    """

    static let windowsPortableBatch = """
    @echo off
    setlocal
    cd /d "%TEMP%"
    for /L %%i in (1,1,15) do (
      tasklist /NH /FO CSV /FI "PID eq %PEA_UPD_PID%" 2>NUL | findstr /L /C:"\\"%PEA_UPD_PID%\\"" >NUL || goto :ready
      ping -n 2 127.0.0.1 >NUL
    )
    :ready
    tasklist /NH /FO CSV /FI "PID eq %PEA_UPD_PID%" 2>NUL | findstr /L /C:"\\"%PEA_UPD_PID%\\"" >NUL && exit /b 1
    robocopy "%PEA_UPD_EXTRACTED%" "%PEA_UPD_INSTALLDIR%" /E /IS /IT /R:10 /W:1 /NFL /NDL /NJH /NJS /NC /NS /NP
    start "" /D "%PEA_UPD_INSTALLDIR%" "%PEA_UPD_EXE%"
    """

    public nonisolated func applyAndLaunchHelper(_ update: StagedUpdate) -> Bool {
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        switch update.kind {
        case .macApp(let target, let stagedApp, let stageDir):
            return ChildProcessFactory.spawnDetached(
                executable: "/bin/sh",
                arguments: ["-c", Self.macUpdateScript, "pea-updater", pid, target.path, stagedApp.path, stageDir.path]
            )

        case .windowsInstaller(let installer, let exe, let installDir, let stageDir):
            let script = stageDir.appendingPathComponent("apply-update.cmd")
            guard (try? Self.windowsInstallerBatch.replacingOccurrences(of: "\n", with: "\r\n")
                .write(to: script, atomically: true, encoding: .utf8)) != nil else { return false }
            var childEnv = ProcessInfo.processInfo.environment
            childEnv["PEA_UPD_PID"] = pid
            childEnv["PEA_UPD_INSTALLER"] = Platform.nativePath(installer)
            childEnv["PEA_UPD_INSTALLDIR"] = Self.trimTrailingBackslashes(Platform.nativePath(installDir))
            childEnv["PEA_UPD_EXE"] = Platform.nativePath(exe)
            let cmd = Self.envValue(childEnv, "ComSpec")
                ?? (Self.envValue(childEnv, "SystemRoot") ?? Self.envValue(childEnv, "windir") ?? "C:\\Windows") + "\\System32\\cmd.exe"
            return ChildProcessFactory.spawnDetached(
                executable: cmd,
                arguments: ["/d", "/c", "apply-update.cmd"],
                environment: childEnv,
                currentDirectory: Platform.nativePath(stageDir)
            )

        case .windowsPortable(let installDir, let extractedDir, let exe, let stageDir):
            let script = stageDir.appendingPathComponent("apply-update.cmd")
            guard (try? Self.windowsPortableBatch.replacingOccurrences(of: "\n", with: "\r\n")
                .write(to: script, atomically: true, encoding: .utf8)) != nil else { return false }
            var childEnv = ProcessInfo.processInfo.environment
            childEnv["PEA_UPD_PID"] = pid
            childEnv["PEA_UPD_EXTRACTED"] = Self.trimTrailingBackslashes(Platform.nativePath(extractedDir))
            childEnv["PEA_UPD_INSTALLDIR"] = Self.trimTrailingBackslashes(Platform.nativePath(installDir))
            childEnv["PEA_UPD_EXE"] = Platform.nativePath(exe)
            let cmd = Self.envValue(childEnv, "ComSpec")
                ?? (Self.envValue(childEnv, "SystemRoot") ?? Self.envValue(childEnv, "windir") ?? "C:\\Windows") + "\\System32\\cmd.exe"
            return ChildProcessFactory.spawnDetached(
                executable: cmd,
                arguments: ["/d", "/c", "apply-update.cmd"],
                environment: childEnv,
                currentDirectory: Platform.nativePath(stageDir)
            )
        }
    }
}
