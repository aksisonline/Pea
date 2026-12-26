import XCTest
@testable import PeaCore

final class SHA256Tests: XCTestCase {
    func testNISTVectors() {
        XCTAssertEqual(
            SHA256.hash(Data()),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
        XCTAssertEqual(
            SHA256.hash(Data("abc".utf8)),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        XCTAssertEqual(
            SHA256.hash(Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)),
            "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
        )
    }

    func testStreamingFileHashMatchesMemory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pea-sha-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let payload = Data(repeating: 0x5A, count: 140_000) + Data("tail".utf8)
        let url = dir.appendingPathComponent("blob.bin")
        try payload.write(to: url)
        XCTAssertEqual(try SHA256.fileHex(url), SHA256.hash(payload))
        XCTAssertTrue(SHA256.isValidHex(SHA256.hash(payload)))
        XCTAssertFalse(SHA256.isValidHex("deadbeef"))
        XCTAssertFalse(SHA256.isValidHex(String(repeating: "g", count: 64)))
    }
}

final class AppVersionTests: XCTestCase {
    func testComparisons() {
        XCTAssertTrue(AppVersion.isNewer("1.0.2", than: "v1.0.1"))
        XCTAssertEqual(AppVersion.compare("1.2", "1.2.0"), .orderedSame)
        XCTAssertTrue(AppVersion.isNewer("1.1.0", than: "1.1.0-beta.1"))
        XCTAssertTrue(AppVersion.isNewer("2026.12.12", than: "2026.12.9"))
        XCTAssertFalse(AppVersion.isNewer("1.0.1", than: "1.0.1"))
        XCTAssertFalse(AppVersion.isNewer("1.0.0", than: "1.0.1"))
        XCTAssertFalse(AppVersion.isNewer("z", than: "1.0.1"))
        XCTAssertFalse(AppVersion.isNewer("../../evil", than: "1.0.1"))
        XCTAssertFalse(AppVersion.isNewer("1.1.0", than: "bad"))
    }

    func testReleaseVersionFiltering() {
        XCTAssertFalse(AppVersion.isReleaseVersion("0.0.0"))
        XCTAssertFalse(AppVersion.isReleaseVersion("0.0.42"))
        XCTAssertFalse(AppVersion.isReleaseVersion(""))
        XCTAssertFalse(AppVersion.isReleaseVersion("dev"))
        XCTAssertTrue(AppVersion.isReleaseVersion("0.1.0"))
        XCTAssertTrue(AppVersion.isReleaseVersion("1.0.1"))
        XCTAssertTrue(AppVersion.isReleaseVersion("v1.1.0"))
    }
}

final class UpdaterManifestTests: XCTestCase {
    func testDecodesManifestAndChecksHelperScripts() throws {
        let json = """
        {
          "version": "1.1.0",
          "tag": "v1.1.0",
          "assets": {
            "Pea-macOS.zip": {
              "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
            },
            "Pea-windows-x64-setup.exe": {
              "sha256": "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
              "url": "https://example.test/setup.exe"
            }
          }
        }
        """
        let m = try JSONDecoder().decode(ReleaseManifest.self, from: Data(json.utf8))
        XCTAssertEqual(m.version, "1.1.0")
        XCTAssertEqual(m.tag, "v1.1.0")
        XCTAssertEqual(m.assets["Pea-macOS.zip"]?.url, nil)
        XCTAssertEqual(m.assets["Pea-windows-x64-setup.exe"]?.url, "https://example.test/setup.exe")

        XCTAssertTrue(AppUpdater.isSafeTag("v1.1.0"))
        XCTAssertTrue(AppUpdater.isSafeTag("v1.1.0-beta.1+build.2"))
        XCTAssertFalse(AppUpdater.isSafeTag(""))
        XCTAssertFalse(AppUpdater.isSafeTag("../x"))
        XCTAssertFalse(AppUpdater.isSafeTag("v1/x"))
        XCTAssertFalse(AppUpdater.isSafeTag("v1?a=1"))

        XCTAssertTrue(AppUpdater.macUpdateScript.contains("trap '' HUP"))
        XCTAssertTrue(AppUpdater.macUpdateScript.contains("if kill -0 \"$pid\" 2>/dev/null; then exit 1; fi"))
        XCTAssertTrue(AppUpdater.macUpdateScript.contains("rm -rf \"$target\""))
        XCTAssertTrue(AppUpdater.macUpdateScript.contains("/usr/bin/open -n \"$target\""))
        XCTAssertTrue(AppUpdater.windowsInstallerBatch.contains("cd /d \"%TEMP%\""))
        XCTAssertTrue(AppUpdater.windowsInstallerBatch.contains("PEA_UPD_PID"))
        XCTAssertTrue(AppUpdater.windowsInstallerBatch.contains("/VERYSILENT /SUPPRESSMSGBOXES /NORESTART"))
        XCTAssertTrue(AppUpdater.windowsInstallerBatch.contains("start \"\" /D \"%PEA_UPD_INSTALLDIR%\""))
        XCTAssertTrue(AppUpdater.windowsPortableBatch.contains("cd /d \"%TEMP%\""))
        XCTAssertTrue(AppUpdater.windowsPortableBatch.contains("/R:10 /W:1"))
        XCTAssertTrue(AppUpdater.windowsPortableBatch.contains("robocopy"))
        XCTAssertEqual(AppUpdater.trimTrailingBackslashes("C:\\Pea\\"), "C:\\Pea")
        XCTAssertEqual(AppUpdater.trimTrailingBackslashes("C:\\"), "C:\\")
    }
}

private final class CounterBox: @unchecked Sendable {
    private let lock = NSLock()
    var version = "2026.10.26"
    var updateCalls = 0
    var updateResult: String?
    var nextVersion = "2026.12.12"
    var clock = Date(timeIntervalSince1970: 1_800_000_000)

    func readVersion() -> String { lock.withLock { version } }
    func readNow() -> Date { lock.withLock { clock } }
    func advance(_ seconds: TimeInterval) { lock.withLock { clock = clock.addingTimeInterval(seconds) } }
    func setUpdate(result: String?, next: String? = nil) {
        lock.withLock {
            updateResult = result
            if let next { nextVersion = next }
        }
    }
    func performUpdate() -> String? {
        lock.withLock {
            updateCalls += 1
            guard let r = updateResult else { return nil }
            version = nextVersion
            return r
        }
    }
    func calls() -> Int { lock.withLock { updateCalls } }
}

final class YtDlpRefresherTests: XCTestCase {
    func testFailedUpdateDoesNotStampAndForcedRetryRespectsCooldown() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pea-ref-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let stamp = dir.appendingPathComponent(".last-update")
        let copy = dir.appendingPathComponent("yt-dlp")
        try Data("bin".utf8).write(to: copy)

        let state = CounterBox()
        let refresher = YtDlpRefresher(
            bundledPath: { "/bundled/yt-dlp" },
            bundledDir: { nil },
            dirURL: { dir },
            copyName: "yt-dlp",
            runVersion: { _ in state.readVersion() },
            runUpdate: { _ in state.performUpdate() },
            copyFile: { _, _ in true },
            fileExists: { FileManager.default.fileExists(atPath: $0) },
            now: { state.readNow() }
        )

        // Failed update must NOT create .last-update and returns false.
        state.setUpdate(result: nil)
        let r1 = await refresher.refresh(force: false)
        XCTAssertFalse(r1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stamp.path))
        XCTAssertEqual(state.calls(), 1)

        // Succeeding update stamps .last-update and returns true when version advances.
        state.setUpdate(result: "ok", next: "2026.12.12")
        let r2 = await refresher.refresh(force: false)
        XCTAssertTrue(r2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stamp.path))
        XCTAssertEqual(state.calls(), 2)

        // Non-forced call within 24h skips -U.
        state.advance(60)
        let r3 = await refresher.refresh(force: false)
        XCTAssertFalse(r3)
        XCTAssertEqual(state.calls(), 2)

        // Forced call bypasses 24h stamp once; same version returns false.
        state.setUpdate(result: "up to date", next: "2026.12.12")
        let r4 = await refresher.refresh(force: true)
        XCTAssertFalse(r4)
        XCTAssertEqual(state.calls(), 3)

        // Second forced call within 10 minutes hits cooldown.
        state.advance(120)
        let r5 = await refresher.refresh(force: true)
        XCTAssertFalse(r5)
        XCTAssertEqual(state.calls(), 3)

        // After 10 minutes, forced call runs again.
        state.advance(600)
        let r6 = await refresher.refresh(force: true)
        XCTAssertFalse(r6)
        XCTAssertEqual(state.calls(), 4)
    }

    func testForcedRefreshStillRunsWhenCoalescedWithSkippedNonForcedRefresh() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pea-ref-coal-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let copy = dir.appendingPathComponent("yt-dlp")
        let stamp = dir.appendingPathComponent(".last-update")
        try Data("bin".utf8).write(to: copy)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        FileManager.default.createFile(atPath: stamp.path, contents: Data())
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: stamp.path)

        let state = CounterBox()
        state.clock = now
        state.setUpdate(result: "ok", next: "2026.12.12")
        let refresher = YtDlpRefresher(
            bundledPath: { "/bundled/yt-dlp" },
            bundledDir: { nil },
            dirURL: { dir },
            copyName: "yt-dlp",
            runVersion: { _ in
                try? await Task.sleep(nanoseconds: 50_000_000)
                return state.readVersion()
            },
            runUpdate: { _ in state.performUpdate() },
            copyFile: { _, _ in true },
            fileExists: { FileManager.default.fileExists(atPath: $0) },
            now: { state.readNow() }
        )

        async let nonForced = refresher.refresh(force: false)
        try? await Task.sleep(nanoseconds: 10_000_000)
        async let forced = refresher.refresh(force: true)
        let (r1, r2) = await (nonForced, forced)
        XCTAssertFalse(r1)
        XCTAssertTrue(r2)
        XCTAssertEqual(state.calls(), 1)
    }

    func testOnedirRefreshUsesVersionFileWarmsAndRemovesLegacySingleFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pea-onedir-ref-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let bundled = root.appendingPathComponent("bundled/yt-dlp", isDirectory: true)
        try FileManager.default.createDirectory(at: bundled, withIntermediateDirectories: true)
        try Data("exe".utf8).write(to: bundled.appendingPathComponent("yt-dlp_macos"))
        let verFile = root.appendingPathComponent("bundled/yt-dlp.version")
        try Data("2026.12.12\n".utf8).write(to: verFile)
        let shaFile = root.appendingPathComponent("bundled/yt-dlp.sha256")
        let validSHA = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        try Data((validSHA + "\n").utf8).write(to: shaFile)

        let updatedDir = root.appendingPathComponent("updated", isDirectory: true)
        try FileManager.default.createDirectory(at: updatedDir, withIntermediateDirectories: true)
        let legacyFile = updatedDir.appendingPathComponent("yt-dlp")
        try Data("old-single".utf8).write(to: legacyFile)
        let staleTmp = updatedDir.appendingPathComponent("yt-dlp-dir.tmp-stale", isDirectory: true)
        try FileManager.default.createDirectory(at: staleTmp, withIntermediateDirectories: true)

        final class Calls: @unchecked Sendable {
            private let lock = NSLock()
            var versionArgs: [String] = []
            var dirUpdates = 0
            var nextDirOutcome: (Bool, Bool) = (false, false)
            func recordVersion(_ p: String) { lock.withLock { versionArgs.append(p) } }
            func recordDirUpdate() -> (Bool, Bool) { lock.withLock { dirUpdates += 1; return nextDirOutcome } }
            func setDirOutcome(_ o: (Bool, Bool)) { lock.withLock { nextDirOutcome = o } }
            func snapshot() -> ([String], Int) { lock.withLock { (versionArgs, dirUpdates) } }
        }
        let calls = Calls()
        let stamp = updatedDir.appendingPathComponent(".last-update")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        FileManager.default.createFile(atPath: stamp.path, contents: Data())
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: stamp.path)

        let refresher = YtDlpRefresher(
            bundledPath: { nil },
            bundledDir: {
                YtDlpRefresher.BundledDir(
                    dir: bundled.path,
                    exe: bundled.appendingPathComponent("yt-dlp_macos").path,
                    versionFile: verFile.path,
                    sha256File: shaFile.path
                )
            },
            dirURL: { updatedDir },
            dirExeName: "yt-dlp_macos",
            runVersion: { p in calls.recordVersion(p); return "2026.12.12" },
            runDirUpdate: { _, _, _ in calls.recordDirUpdate() },
            fileExists: { FileManager.default.fileExists(atPath: $0) },
            now: { now }
        )

        let upgraded = await refresher.refresh(force: false)
        XCTAssertTrue(upgraded)
        let targetExe = updatedDir.appendingPathComponent("yt-dlp-dir/yt-dlp_macos").path
        XCTAssertTrue(FileManager.default.fileExists(atPath: targetExe))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleTmp.path))
        let installedHash = try String(contentsOf: updatedDir.appendingPathComponent("yt-dlp-dir.sha256"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(installedHash, validSHA)
        let (ver1, upd1) = calls.snapshot()
        XCTAssertEqual(ver1, [targetExe])   // read bundled version from file, warmed target copy once
        XCTAssertEqual(upd1, 0)

        // Forced update failure does not advance or touch stamp; succeeding check stamps cleanly.
        calls.setDirOutcome((false, false))
        let failedForced = await refresher.refresh(force: true)
        XCTAssertFalse(failedForced)
        let (_, upd2) = calls.snapshot()
        XCTAssertEqual(upd2, 1)
    }

    func testOnedirRefreshFallsBackWhenVersionFileIsInvalid() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pea-onedir-badver-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let bundled = root.appendingPathComponent("bundled/yt-dlp", isDirectory: true)
        try FileManager.default.createDirectory(at: bundled, withIntermediateDirectories: true)
        let bundledExe = bundled.appendingPathComponent("yt-dlp_macos")
        try Data("exe".utf8).write(to: bundledExe)
        let verFile = root.appendingPathComponent("bundled/yt-dlp.version")
        try Data("latest\n".utf8).write(to: verFile)

        let updatedDir = root.appendingPathComponent("updated", isDirectory: true)
        try FileManager.default.createDirectory(at: updatedDir, withIntermediateDirectories: true)
        let stamp = updatedDir.appendingPathComponent(".last-update")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        FileManager.default.createFile(atPath: stamp.path, contents: Data())
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: stamp.path)

        final class Seen: @unchecked Sendable {
            private let lock = NSLock()
            var paths: [String] = []
            func add(_ p: String) { lock.withLock { paths.append(p) } }
            func all() -> [String] { lock.withLock { paths } }
        }
        let seen = Seen()
        let refresher = YtDlpRefresher(
            bundledPath: { nil },
            bundledDir: { YtDlpRefresher.BundledDir(dir: bundled.path, exe: bundledExe.path, versionFile: verFile.path) },
            dirURL: { updatedDir },
            dirExeName: "yt-dlp_macos",
            runVersion: { p in seen.add(p); return p == bundledExe.path ? "2026.12.12" : nil },
            runDirUpdate: { _, _, _ in (false, true) },
            fileExists: { FileManager.default.fileExists(atPath: $0) },
            now: { now }
        )

        // When the copied binary fails to execute (runVersion returns nil), upgradedFromBundle must be false.
        let upgraded = await refresher.refresh(force: false)
        XCTAssertFalse(upgraded)
        XCTAssertTrue(seen.all().contains(bundledExe.path))
    }
}

final class InfoCacheTests: XCTestCase {
    func testCacheCoalescesExpiresAndInvalidates() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pea-info-test-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        final class Mock: @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            var clock = Date(timeIntervalSince1970: 1_800_000_000)
            var response = #"{"title":"Track 1","extractor_key":"Youtube","thumbnail":"https://img.test/t.jpg","formats":[{"format_id":"251"}]}"#
            func bump() -> Int { lock.withLock { count += 1; return count } }
            func getCount() -> Int { lock.withLock { count } }
            func readClock() -> Date { lock.withLock { clock } }
            func readResponse() -> String { lock.withLock { response } }
            func setResponse(_ s: String) { lock.withLock { response = s } }
            func advance(_ s: TimeInterval) { lock.withLock { clock = clock.addingTimeInterval(s) } }
        }
        let mock = Mock()
        let url = URL(string: "https://www.youtube.com/watch?v=abc123")!
        let stale = dir.appendingPathComponent("pea-info-stale.json")
        try Data("{}".utf8).write(to: stale)

        let cache = InfoCache(
            runExtract: { _ in
                try? await Task.sleep(nanoseconds: 60_000_000)
                _ = mock.bump()
                return mock.readResponse()
            },
            tempDir: dir,
            now: { mock.readClock() }
        )

        await cache.cleanupStaleFiles()
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))

        // Concurrent fetch + existingOrInFlight coalesce onto one extraction.
        async let fetched = cache.fetch(url)
        try? await Task.sleep(nanoseconds: 10_000_000)
        async let jsonWhileRunning = cache.existingOrInFlight(url)
        let (info, path) = await (fetched, jsonWhileRunning)
        XCTAssertEqual(info?.title, "Track 1")
        XCTAssertEqual(info?.extractor, "Youtube")
        XCTAssertEqual(info?.thumbnail?.absoluteString, "https://img.test/t.jpg")
        XCTAssertNotNil(path)
        XCTAssertEqual(info?.jsonPath, path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path!))
        XCTAssertEqual(mock.getCount(), 1)

        // Second call within TTL hits cache without re-running.
        let cachedPath = await cache.existingOrInFlight(url)
        XCTAssertEqual(cachedPath, path)
        XCTAssertEqual(mock.getCount(), 1)

        // Invalidate deletes the temp file.
        await cache.invalidate(url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path!))
        let afterInvalidate = await cache.existingOrInFlight(url)
        XCTAssertNil(afterInvalidate)

        // Rejects empty titles and non-playable _type: "url" redirect entries.
        mock.setResponse(#"{"title":"   ","_type":"url","url":"https://example.test/embed"}"#)
        let redirectURL = URL(string: "https://example.test/redir")!
        let redirInfo = await cache.fetch(redirectURL)
        XCTAssertNil(redirInfo?.title)
        XCTAssertNil(redirInfo?.jsonPath)

        // Fresh fetch expires after TTL.
        mock.setResponse(#"{"title":"Track 2","formats":[{"format_id":"251"}]}"#)
        let info2 = await cache.fetch(url)
        XCTAssertEqual(info2?.title, "Track 2")
        XCTAssertTrue(FileManager.default.fileExists(atPath: info2!.jsonPath!))
        mock.advance(InfoCache.ttl + 1)
        let expired = await cache.existingOrInFlight(url)
        XCTAssertNil(expired)
        XCTAssertFalse(FileManager.default.fileExists(atPath: info2!.jsonPath!))
    }
}
