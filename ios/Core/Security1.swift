import CommonCrypto
import CryptoKit
import Foundation
import SwiftProtobuf

/// ESP-IDF Security 1: X25519 key exchange mixed with the PoP, then AES-256-CTR.
///
/// Fine for learning and prototypes. Someone who records the Bluetooth traffic can try
/// PoP codes offline, so use Security 2 (SRP6a) for products you ship.
struct Security1Handshake {
    private let privateKey = Curve25519.KeyAgreement.PrivateKey()
    private let pop: Data
    private var stream: AESCTRStream?

    init(pop: String) {
        self.pop = Data(pop.utf8)
    }

    /// Step 1: send our public key.
    func command0() throws -> Data {
        var payload = Sec1Payload()
        payload.msg = .sessionCommand0
        payload.sc0.clientPubkey = privateKey.publicKey.rawRepresentation
        return try Self.serialize(payload)
    }

    /// Step 2: make the key from the device's answer and prove we have it.
    mutating func command1(response0: Data) throws -> Data {
        let payload = try Self.parse(response0)
        guard payload.msg == .sessionResponse0, case .sr0(let sr0) = payload.payload,
              sr0.status == .success, sr0.deviceRandom.count == 16,
              let devicePublicKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: sr0.devicePubkey),
              let shared = try? privateKey.sharedSecretFromKeyAgreement(with: devicePublicKey)
        else { throw LiteError.invalidResponse }

        // key = X25519 shared secret XOR SHA-256(PoP). With a wrong PoP the two sides get different keys.
        let popHash = Data(SHA256.hash(data: pop))
        let key = shared.withUnsafeBytes { Data(zip($0, popHash).map { $0 ^ $1 }) }
        let stream = try AESCTRStream(key: key, iv: sr0.deviceRandom)
        self.stream = stream

        // We prove we have the key by encrypting the device's public key.
        var command = Sec1Payload()
        command.msg = .sessionCommand1
        command.sc1.clientVerifyData = try stream.apply(sr0.devicePubkey)
        return try Self.serialize(command)
    }

    /// Step 3: check that the device has the same key. Returns the cipher for all later messages.
    func finish(response1: Data) throws -> AESCTRStream {
        guard let stream,
              let payload = try? Self.parse(response1),
              payload.msg == .sessionResponse1, case .sr1(let sr1) = payload.payload,
              sr1.status == .success,
              try stream.apply(sr1.deviceVerifyData) == privateKey.publicKey.rawRepresentation
        else { throw LiteError.wrongPoP }
        return stream
    }

    private static func serialize(_ payload: Sec1Payload) throws -> Data {
        var session = SessionData()
        session.secVer = .secScheme1
        session.sec1 = payload
        return try session.serializedBytes()
    }

    private static func parse(_ data: Data) throws -> Sec1Payload {
        guard let session = try? SessionData(serializedBytes: data),
              session.secVer == .secScheme1, case .sec1(let payload) = session.proto
        else { throw LiteError.invalidResponse }
        return payload
    }
}

/// AES-256-CTR from CommonCrypto (CryptoKit has no CTR mode).
/// Security 1 uses one key stream for both directions, so encrypt and decrypt are the same call,
/// and every message must pass through it once, in the order the messages travel.
final class AESCTRStream {
    private var cryptor: CCCryptorRef?

    init(key: Data, iv: Data) throws {
        guard key.count == kCCKeySizeAES256, iv.count == kCCBlockSizeAES128 else { throw LiteError.invalidResponse }
        let status = key.withUnsafeBytes { keyBytes in
            iv.withUnsafeBytes { ivBytes in
                CCCryptorCreateWithMode(
                    CCOperation(kCCEncrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES),
                    CCPadding(ccNoPadding), ivBytes.baseAddress, keyBytes.baseAddress, key.count,
                    nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &cryptor)
            }
        }
        guard status == kCCSuccess else { throw LiteError.invalidResponse }
    }

    deinit {
        CCCryptorRelease(cryptor)
    }

    func apply(_ input: Data) throws -> Data {
        var output = Data(count: input.count)
        var written = 0
        let status = output.withUnsafeMutableBytes { outBytes in
            input.withUnsafeBytes { inBytes in
                CCCryptorUpdate(cryptor, inBytes.baseAddress, input.count, outBytes.baseAddress, input.count, &written)
            }
        }
        guard status == kCCSuccess, written == input.count else { throw LiteError.invalidResponse }
        return output
    }
}
