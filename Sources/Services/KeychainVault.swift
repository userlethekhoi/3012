import Foundation
import Security
import Crypto
import Citadel

public enum KeychainVault {
    private static let serviceName = "com.dev.app3012.vault"
    private static let lock = NSLock()
    private static let encryptedMagic = Data("3012V2".utf8)

    private static func ensureFallbackDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var dir = base.appendingPathComponent(".3012vault", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? dir.setResourceValues(rv)
        return dir
    }

    private static func fallbackFileURL(forKey key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return ensureFallbackDirectory().appendingPathComponent("k2_\(hex)")
    }

    private static func legacyFallbackFileURL(forKey key: String) -> URL? {
        let safe = Data(key.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        guard !safe.isEmpty, safe.utf8.count <= 255 else { return nil }
        return ensureFallbackDirectory().appendingPathComponent(safe)
    }

    @discardableResult
    private static func writeProtectedData(_ data: Data, to url: URL) -> Bool {
        var targetURL = url
        let wrote: Bool
        do {
            try data.write(to: targetURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            wrote = true
        } catch {
            // TrollStore / custom entitlement builds may fail completeFileProtectionUntilFirstUserAuthentication
            do {
                try data.write(to: targetURL, options: [.atomic])
                wrote = true
            } catch {
                wrote = false
            }
        }
        guard wrote else { return false }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetURL.path)
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? targetURL.setResourceValues(rv)
        return true
    }

    private static func fallbackSymmetricKey(createIfMissing: Bool) -> SymmetricKey? {
        let keyURL = ensureFallbackDirectory().appendingPathComponent(".vault_key")
        if let existing = try? Data(contentsOf: keyURL), existing.count == 32 {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
            return SymmetricKey(data: existing)
        }
        guard createIfMissing else { return nil }
        let generated = SymmetricKey(size: .bits256)
        let raw = generated.withUnsafeBytes { Data($0) }
        guard writeProtectedData(raw, to: keyURL) else {
            return nil
        }
        return generated
    }

    private static func decodeFallbackPayload(_ raw: Data) -> Data? {
        if raw.starts(with: encryptedMagic) {
            let cipherData = Data(raw.dropFirst(encryptedMagic.count))
            guard let keyObj = fallbackSymmetricKey(createIfMissing: false),
                  let box = try? AES.GCM.SealedBox(combined: cipherData),
                  let opened = try? AES.GCM.open(box, using: keyObj) else {
                return nil
            }
            return opened
        }
        return raw
    }

    private static func saveDataUnlocked(_ data: Data, forKey key: String) {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: key
        ]
        let updateAttrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(baseQuery as CFDictionary, updateAttrs as CFDictionary)
        if status == errSecParam {
            status = SecItemUpdate(baseQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        if status == errSecItemNotFound {
            var insert = baseQuery
            insert[kSecValueData as String] = data
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(insert as CFDictionary, nil)
        }

        let fallbackURL = fallbackFileURL(forKey: key)
        let legacyURL = legacyFallbackFileURL(forKey: key)
        if status == errSecSuccess {
            try? FileManager.default.removeItem(at: fallbackURL)
            if let legacyURL, legacyURL != fallbackURL {
                try? FileManager.default.removeItem(at: legacyURL)
            }
        } else {
            // Never seal with an unsaved ephemeral key, never fall back to plaintext on disk,
            // and never delete an existing Keychain item before a replacement write succeeds.
            if let keyObj = fallbackSymmetricKey(createIfMissing: true),
               let sealed = try? AES.GCM.seal(data, using: keyObj).combined {
                var payload = encryptedMagic
                payload.append(sealed)
                if writeProtectedData(payload, to: fallbackURL) {
                    if let legacyURL, legacyURL != fallbackURL {
                        try? FileManager.default.removeItem(at: legacyURL)
                    }
                    SecItemDelete(baseQuery as CFDictionary)
                }
            }
        }
    }

    private static func loadDataWithStatusUnlocked(forKey key: String) -> (Data?, OSStatus) {
        let fallbackURL = fallbackFileURL(forKey: key)
        let legacyURL = legacyFallbackFileURL(forKey: key)
        let baseDeleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: key
        ]

        // A fallback file only exists when the most recent save could not persist to Keychain.
        // Give fallback authority over any stale Keychain item so transient Keychain failures
        // never shadow a newer write.
        if FileManager.default.fileExists(atPath: fallbackURL.path) {
            guard let raw = try? Data(contentsOf: fallbackURL) else {
                return (nil, errSecInteractionNotAllowed)
            }
            guard let decoded = decodeFallbackPayload(raw) else {
                return (nil, errSecDecode)
            }
            SecItemDelete(baseDeleteQuery as CFDictionary)
            return (decoded, errSecSuccess)
        }

        if let legacyURL, legacyURL != fallbackURL,
           FileManager.default.fileExists(atPath: legacyURL.path) {
            guard let raw = try? Data(contentsOf: legacyURL) else {
                return (nil, errSecInteractionNotAllowed)
            }
            guard let decoded = decodeFallbackPayload(raw) else {
                return (nil, errSecDecode)
            }
            SecItemDelete(baseDeleteQuery as CFDictionary)
            return (decoded, errSecSuccess)
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data {
            return (data, errSecSuccess)
        }
        return (nil, status)
    }

    private static func loadDataUnlocked(forKey key: String) -> Data? {
        loadDataWithStatusUnlocked(forKey: key).0
    }

    private static func deleteUnlocked(forKey key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
        let fallbackURL = fallbackFileURL(forKey: key)
        try? FileManager.default.removeItem(at: fallbackURL)
        if let legacyURL = legacyFallbackFileURL(forKey: key), legacyURL != fallbackURL {
            try? FileManager.default.removeItem(at: legacyURL)
        }
    }

    public static func saveData(_ data: Data, forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        saveDataUnlocked(data, forKey: key)
    }

    public static func loadData(forKey key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return loadDataUnlocked(forKey: key)
    }

    public static func saveString(_ value: String, forKey key: String) {
        saveData(Data(value.utf8), forKey: key)
    }

    public static func loadString(forKey key: String) -> String? {
        guard let data = loadData(forKey: key) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func delete(forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        deleteUnlocked(forKey: key)
    }

    // MARK: - Ed25519 SSH Key Pair Generation & Storage
    public enum KeychainVaultError: LocalizedError {
        case keychainUnavailable(OSStatus)

        public var errorDescription: String? {
            switch self {
            case .keychainUnavailable(let status):
                return "Keychain unavailable (OSStatus \(status)); existing SSH key was preserved."
            }
        }
    }

    public struct GeneratedSSHKeyPair {
        public let publicKeyAuthorizedLine: String
        public let privateKeyOpenSSHPEM: String
        public let rawPrivateKey: Data
    }

    public static func loadOrGenerateDeviceEd25519Key(
        keyID: String = "default-ed25519",
        regenerate: Bool = false
    ) throws -> GeneratedSSHKeyPair {
        let storageKey = "ssh.ed25519.\(keyID)"
        let privateKey: Curve25519.Signing.PrivateKey = try {
            lock.lock()
            defer { lock.unlock() }
            if !regenerate {
                let (existingRaw, status) = loadDataWithStatusUnlocked(forKey: storageKey)
                if status == errSecSuccess {
                    if let existingRaw, existingRaw.count == 32,
                       let restored = try? Curve25519.Signing.PrivateKey(rawRepresentation: existingRaw) {
                        return restored
                    }
                } else if status != errSecItemNotFound {
                    // Transient Keychain error (e.g. errSecInteractionNotAllowed): never overwrite existing SSH key.
                    throw KeychainVaultError.keychainUnavailable(status)
                }
            }
            let fresh = Curve25519.Signing.PrivateKey()
            saveDataUnlocked(fresh.rawRepresentation, forKey: storageKey)
            return fresh
        }()

        let pubLine = formatOpenSSHEd25519PublicKey(privateKey.publicKey.rawRepresentation, comment: "3012-mobile-ide")
        let privPEM = privateKey.makeSSHRepresentation(comment: "3012-mobile-ide")
        return GeneratedSSHKeyPair(
            publicKeyAuthorizedLine: pubLine,
            privateKeyOpenSSHPEM: privPEM,
            rawPrivateKey: privateKey.rawRepresentation
        )
    }

    public static func generateOrLoadDeviceEd25519Key(keyID: String = "default-ed25519", regenerate: Bool = false) -> GeneratedSSHKeyPair {
        if let keyPair = try? loadOrGenerateDeviceEd25519Key(keyID: keyID, regenerate: regenerate) {
            return keyPair
        }
        // Keychain temporarily inaccessible: return an empty sentinel without overwriting stored key.
        return GeneratedSSHKeyPair(
            publicKeyAuthorizedLine: "",
            privateKeyOpenSSHPEM: "",
            rawPrivateKey: Data()
        )
    }

    private static func formatOpenSSHEd25519PublicKey(_ rawPub32Bytes: Data, comment: String) -> String {
        var wire = Data()
        let keyTypeBytes = Array("ssh-ed25519".utf8)
        var typeLen = UInt32(keyTypeBytes.count).bigEndian
        wire.append(Data(bytes: &typeLen, count: 4))
        wire.append(contentsOf: keyTypeBytes)

        var pubLen = UInt32(rawPub32Bytes.count).bigEndian
        wire.append(Data(bytes: &pubLen, count: 4))
        wire.append(rawPub32Bytes)

        return "ssh-ed25519 \(wire.base64EncodedString()) \(comment)"
    }
}
