import Foundation
#if canImport(Security)
import Security
#endif

/// Networks that inspect HTTPS (Cloudflare Zero Trust, Zscaler, corporate proxies, some antivirus) re-sign every
/// site with their own root certificate, installed in the operating system's trust store. The standalone yt-dlp
/// only trusts the list of public roots built into it, so there every download fails with
/// CERTIFICATE_VERIFY_FAILED. When that happens, run it again trusting what the computer trusts.
///
/// Certificate checking is never turned off.
enum Certificates {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var preferSystem = false

    /// Whether the last certificate failure left us on the system's certificates. Remembered until quit.
    static var useSystem: Bool {
        get { lock.withLock { preferSystem } }
        set { lock.withLock { preferSystem = newValue } }
    }

    static func isFailure(_ message: String?) -> Bool { message?.contains("CERTIFICATE_VERIFY_FAILED") ?? false }

    /// What to add to a yt-dlp invocation so it trusts either its built-in roots (`system: false`) or the computer's.
    /// Windows needs only the option: Python reads the Windows certificate store itself. Elsewhere the standalone
    /// build's default certificate path is one from the machine that built it, so it must be told where to look.
    static func ytdlp(system: Bool, environment: [String: String], windows: Bool = Platform.isWindows,
                      bundle: () -> String? = { systemBundle }) -> (arguments: [String], environment: [String: String]) {
        guard system else { return ([], environment) }
        var env = environment
        if !windows, (env["SSL_CERT_FILE"] ?? "").isEmpty {
            guard let path = bundle() else { return ([], environment) }
            env["SSL_CERT_FILE"] = path
        }
        return (["--compat-options", "no-certifi"], env)
    }

    /// A PEM file holding every root this computer trusts (macOS, Linux).
    static let systemBundle: String? = {
        let files = ["/etc/ssl/certs/ca-certificates.crt",       // Debian, Ubuntu, Arch
                     "/etc/pki/tls/certs/ca-bundle.crt",         // Fedora, RHEL
                     "/etc/ssl/ca-bundle.pem",                   // openSUSE
                     "/etc/ssl/cert.pem"]                        // macOS (public roots only), Alpine
        let file = files.first { FileManager.default.fileExists(atPath: $0) }
        #if canImport(Security)
        return keychainBundle(adding: file) ?? file
        #else
        return file
        #endif
    }()

    #if canImport(Security)
    /// macOS keeps added roots (a VPN's, an MDM profile's) in the Keychain, which OpenSSL can't read:
    /// write them, after the public roots, to a file of our own.
    private static func keychainBundle(adding file: String?) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassCertificate,
                                    kSecMatchLimit as String: kSecMatchLimitAll,
                                    kSecReturnRef as String: true]
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess,
              let certificates = found as? [SecCertificate] else { return nil }

        var pem = file.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? ""
        for certificate in certificates where isTrusted(certificate) {
            let body = (SecCertificateCopyData(certificate) as Data)
                .base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
            pem += "\n-----BEGIN CERTIFICATE-----\n\(body)\n-----END CERTIFICATE-----\n"
        }
        guard !pem.isEmpty else { return nil }
        let out = Platform.supportDirectory.appendingPathComponent("system-certs.pem")
        do {
            try FileManager.default.createDirectory(at: Platform.supportDirectory, withIntermediateDirectories: true)
            try pem.write(to: out, atomically: true, encoding: .utf8)
        } catch { return nil }
        return out.path
    }

    /// The Keychain also holds certificates nobody trusts; keep only those macOS itself accepts for SSL.
    private static func isTrusted(_ certificate: SecCertificate) -> Bool {
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(certificate, SecPolicyCreateSSL(true, nil), &trust) == errSecSuccess,
              let trust else { return false }
        SecTrustSetNetworkFetchAllowed(trust, false)
        return SecTrustEvaluateWithError(trust, nil)
    }
    #endif
}
