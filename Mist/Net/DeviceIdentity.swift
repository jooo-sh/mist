import CryptoKit
import Foundation

/// Stable Ed25519 identity the gateway uses for device pairing.
/// deviceId = hex(sha256(raw public key)), matching OpenClaw's fingerprint.
struct DeviceIdentity {
    let privateKey: Curve25519.Signing.PrivateKey

    var publicKeyRaw: Data { privateKey.publicKey.rawRepresentation }
    var publicKeyBase64URL: String { publicKeyRaw.base64URLEncoded }
    var deviceId: String { SHA256.hash(data: publicKeyRaw).map { String(format: "%02x", $0) }.joined() }

    func sign(_ payload: String) throws -> String {
        try privateKey.signature(for: Data(payload.utf8)).base64URLEncoded
    }

    static func loadOrCreate() -> DeviceIdentity {
        if let data = SecretStore.mist.getData("device.ed25519"),
           let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data) {
            return DeviceIdentity(privateKey: key)
        }
        let key = Curve25519.Signing.PrivateKey()
        SecretStore.mist.set(key.rawRepresentation, key: "device.ed25519")
        return DeviceIdentity(privateKey: key)
    }

    /// v3 device-auth payload, signed during `connect`.
    static func authPayload(deviceId: String, clientId: String, clientMode: String, role: String,
                            scopes: [String], signedAtMs: Int, token: String?, nonce: String,
                            platform: String, deviceFamily: String) -> String {
        ["v3", deviceId, clientId, clientMode, role, scopes.joined(separator: ","), String(signedAtMs),
         token ?? "", nonce, platform.trimmingCharacters(in: .whitespaces).lowercased(),
         deviceFamily.trimmingCharacters(in: .whitespaces).lowercased()].joined(separator: "|")
    }
}

extension Data {
    var base64URLEncoded: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
