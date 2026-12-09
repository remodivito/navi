import Foundation
import WinSDK
import NaviCore

/// The Anthropic API key and Navi's own Claude Code token, kept only in
/// Windows Credential Manager: never in settings, a file, a log or a trace.
/// The Windows twin of the Mac's `Keychain`.
///
/// `WinSecrets` hands them to the core (Shell.Secrets).
///
/// Generic credentials with local-machine persistence: per user, kept on this
/// machine and never roamed with the profile. Each is read at most once per
/// launch and cached.
enum Secrets {
    private static let prefix = "Navi/"
    static let apiKeyAccount = "anthropic-api-key"
    static let tokenAccount = "claude-code-oauth-token"

    static var apiKey: String? { read(apiKeyAccount) }
    static var claudeToken: String? { read(tokenAccount) }

    @discardableResult
    static func setClaudeToken(_ token: String) -> Bool { write(token, account: tokenAccount) }
    static func removeClaudeToken() { forget(tokenAccount) }

    /// What's been read this launch (nil inside: looked, nothing there).
    private static var cache: [String: String?] = [:]
    private static let lock = NSLock()

    static func read(_ account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if let known = cache[account] { return known }
        let found = lookUp(account)
        cache[account] = .some(found)
        return found
    }

    private static func target(_ account: String) -> [WCHAR] { Array((prefix + account).utf16) + [0] }

    private static func lookUp(_ account: String) -> String? {
        var cred: PCREDENTIALW?
        guard CredReadW(target(account), DWORD(CRED_TYPE_GENERIC), 0, &cred), let c = cred else { return nil }
        defer { CredFree(c) }
        guard let blob = c.pointee.CredentialBlob, c.pointee.CredentialBlobSize > 0 else { return nil }
        return String(decoding: UnsafeBufferPointer(start: blob, count: Int(c.pointee.CredentialBlobSize)), as: UTF8.self)
    }

    @discardableResult
    static func write(_ secret: String, account: String) -> Bool {
        var bytes = Array(secret.utf8)
        var name = target(account)
        var user = Array("Navi".utf16) + [0]
        let ok = bytes.withUnsafeMutableBufferPointer { blob in
            name.withUnsafeMutableBufferPointer { name in
                user.withUnsafeMutableBufferPointer { user in
                    var c = CREDENTIALW()
                    c.Type = DWORD(CRED_TYPE_GENERIC)
                    c.TargetName = name.baseAddress
                    c.UserName = user.baseAddress
                    c.CredentialBlobSize = DWORD(blob.count)
                    c.CredentialBlob = blob.baseAddress
                    c.Persist = DWORD(CRED_PERSIST_LOCAL_MACHINE)
                    return CredWriteW(&c, 0)
                }
            }
        }
        // Wipe the plain copy rather than leave it for the allocator.
        for i in bytes.indices { bytes[i] = 0 }
        lock.lock()
        cache[account] = ok ? .some(secret) : nil
        lock.unlock()
        return ok
    }

    static func forget(_ account: String) {
        _ = CredDeleteW(target(account), DWORD(CRED_TYPE_GENERIC), 0)
        lock.lock()
        cache[account] = .some(nil)
        lock.unlock()
    }

    /// Forgets what this launch has read, so the next read goes to Credential Manager.
    static func clearCache() {
        lock.lock()
        cache = [:]
        lock.unlock()
    }
}

/// The secrets for the core's Claude backends.
final class WinSecrets: Shell.Secrets {
    var claudeToken: String? { Secrets.claudeToken }
    var apiKey: String? { Secrets.apiKey }
}
