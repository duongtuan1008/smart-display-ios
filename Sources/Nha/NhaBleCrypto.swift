import CryptoKit
import Foundation

/// Mã hóa cho phiên ghép qua Bluetooth, phía điện thoại (docs/esp-protocol.md).
struct NhaBleSession {
    private let priv: P256.KeyAgreement.PrivateKey
    private(set) var key = Data()
    private var inKey = SymmetricKey(size: .bits256)
    private var outKey = SymmetricKey(size: .bits256)
    private var inCount: UInt64 = 0
    private var outCount: UInt64 = 0

    var publicKey: Data { priv.publicKey.x963Representation }

    init(_ fixed: P256.KeyAgreement.PrivateKey = .init()) { priv = fixed }

    mutating func agree(_ espPublic: Data) throws {
        let shared = try priv.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(x963Representation: espPublic))
        let raw = shared.withUnsafeBytes { Data($0) }
        key = Data(SHA256.hash(data: Data("nha-ble-v1".utf8) + raw + publicKey + espPublic))
        outKey = SymmetricKey(data: Self.hmac(key, Data("phone".utf8)))
        inKey = SymmetricKey(data: Self.hmac(key, Data("esp".utf8)))
    }

    static func hmac(_ key: Data, _ data: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }

    /// who: "p" là điện thoại, "e" là mạch.
    func commit(_ who: String, pin: String, nonce: Data) -> Data {
        Self.hmac(key, Data((who + pin).utf8) + nonce)
    }

    func verify(_ commit: Data, _ who: String, pin: String, nonce: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(commit, authenticating: Data((who + pin).utf8) + nonce, using: SymmetricKey(data: key))
    }

    private static func nonce(_ n: UInt64) throws -> AES.GCM.Nonce {
        try AES.GCM.Nonce(data: Data(count: 4) + withUnsafeBytes(of: n.bigEndian) { Data($0) })
    }

    mutating func seal(_ d: Data) throws -> Data {
        let box = try AES.GCM.seal(d, using: outKey, nonce: Self.nonce(outCount))
        outCount += 1
        return box.ciphertext + box.tag
    }

    mutating func open(_ d: Data) throws -> Data {
        let data = Data(d)
        guard data.count >= 16 else { throw CryptoKitError.incorrectParameterSize }
        let box = try AES.GCM.SealedBox(nonce: Self.nonce(inCount), ciphertext: data.prefix(data.count - 16), tag: data.suffix(16))
        inCount += 1
        return try AES.GCM.open(box, using: inKey)
    }
}
