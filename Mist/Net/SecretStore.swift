import Foundation
import KeychainAccess

/// Where Mist keeps the device key and gateway tokens.
///
/// Normally that's the Keychain. A Mac build signed without a team (an ad-hoc release build)
/// can't use the Keychain: every write fails with a missing-entitlement error, so the device
/// key would change on each launch. In that case secrets go to a file only this user can read,
/// in Application Support.
struct SecretStore {
    static let mist = SecretStore()

    private let keychain = Keychain(service: Bundle.main.bundleIdentifier ?? "mist")
        .accessibility(.afterFirstUnlockThisDeviceOnly)
    private let file: SecretFile?

    private init() {
        #if targetEnvironment(macCatalyst)
        file = Self.keychainWorks(keychain) ? nil : SecretFile()
        #else
        file = nil
        #endif
    }

    func getData(_ key: String) -> Data? {
        if let file { return file.get(key) }
        return try? keychain.getData(key)
    }

    func get(_ key: String) -> String? {
        getData(key).flatMap { String(data: $0, encoding: .utf8) }
    }

    func set(_ data: Data, key: String) {
        if let file { file.set(data, key: key) } else { try? keychain.set(data, key: key) }
    }

    func set(_ string: String, key: String) {
        set(Data(string.utf8), key: key)
    }

    func remove(_ key: String) {
        if let file { file.set(nil, key: key) } else { try? keychain.remove(key) }
    }

    private static func keychainWorks(_ keychain: Keychain) -> Bool {
        let probe = "keychain.probe"
        do {
            try keychain.set("ok", key: probe)
            try keychain.remove(probe)
            return true
        } catch {
            return false
        }
    }
}

/// A property list of secrets with 0600 permissions. Only used when the Keychain isn't available.
private final class SecretFile: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var values: [String: Data]

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "mist", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        url = base.appendingPathComponent("secrets.plist")
        values = (try? Data(contentsOf: url))
            .flatMap { try? PropertyListDecoder().decode([String: Data].self, from: $0) } ?? [:]
    }

    func get(_ key: String) -> Data? {
        lock.withLock { values[key] }
    }

    func set(_ data: Data?, key: String) {
        lock.withLock {
            values[key] = data
            guard let encoded = try? PropertyListEncoder().encode(values) else { return }
            try? encoded.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }
}
