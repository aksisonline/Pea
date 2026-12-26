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
}
