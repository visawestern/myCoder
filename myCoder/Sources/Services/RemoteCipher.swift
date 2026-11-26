import Foundation
import CryptoKit
import Compression

/// Compact, authenticated envelope for remote-myCoder traffic.
///
/// Payload is compressed with zlib first (state snapshots are highly
/// repetitive JSON), then sealed with AES-128-GCM using the per-session key
/// negotiated over HTTPS. The key never travels inside the envelope.
enum RemoteCipher {
    static let version = "v1"
    private static let nonceLength = 12

    enum CipherError: LocalizedError {
        case invalidKey
        case invalidEnvelope
        case decompressionFailed

        var errorDescription: String? {
            switch self {
            case .invalidKey: return "Remote session key must be 16 bytes"
            case .invalidEnvelope: return "Remote payload envelope is malformed or tampered"
            case .decompressionFailed: return "Remote payload could not be decompressed"
            }
        }
    }

    /// Creates a fresh 128-bit session key.
    ///
    /// - Input: none.
    /// - Output: 16 random bytes suitable for AES-128-GCM.
    /// - What: uses the system secure random source.
    /// - Dependencies: `SystemRandomNumberGenerator`.
    static func makeSessionKey() -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }
        return Data(bytes)
    }

    /// Compresses and encrypts one payload into a portable text envelope.
    ///
    /// - Input: raw JSON bytes and the 16-byte session key.
    /// - Output: `"v1.<base64 nonce>.<base64 ciphertext+tag>"`.
    /// - What: zlib-compress, then AES-128-GCM seal with a fresh nonce.
    /// - Dependencies: CryptoKit, Foundation `Data.compressed`.
    static func seal(_ payload: Data, key: Data) throws -> String {
        guard key.count == 16 else { throw CipherError.invalidKey }
        let compressed = try Self.compress(payload)
        var framed = Data()
        var originalLength = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &originalLength) { framed.append(Data($0)) }
        framed.append(compressed)
        var nonceBytes = [UInt8](repeating: 0, count: nonceLength)
        for index in nonceBytes.indices { nonceBytes[index] = UInt8.random(in: 0...255) }
        let nonce = try AES.GCM.Nonce(data: Data(nonceBytes))
        let box = try AES.GCM.seal(framed, using: SymmetricKey(data: key), nonce: nonce)
        let ciphertext = box.ciphertext + box.tag
        return "\(version).\(Data(nonceBytes).base64EncodedString()).\(ciphertext.base64EncodedString())"
    }

    /// Restores the original payload from a text envelope.
    ///
    /// - Input: envelope from `seal` and the same 16-byte key.
    /// - Output: original uncompressed JSON bytes.
    /// - What: authenticates the GCM tag before decompressing, so tampered
    ///   traffic is rejected instead of being decoded.
    /// - Dependencies: CryptoKit, Foundation `Data.decompressed`.
    static func open(_ envelope: String, key: Data) throws -> Data {
        guard key.count == 16 else { throw CipherError.invalidKey }
        let parts = envelope.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == version,
              let nonce = Data(base64Encoded: String(parts[1])),
              nonce.count == nonceLength,
              let combined = Data(base64Encoded: String(parts[2])),
              combined.count >= 16 else {
            throw CipherError.invalidEnvelope
        }
        let ciphertext = combined.dropLast(16)
        let tag = combined.suffix(16)
        let box = try AES.GCM.SealedBox(
            nonce: try AES.GCM.Nonce(data: nonce),
            ciphertext: ciphertext,
            tag: tag
        )
        let framed = try AES.GCM.open(box, using: SymmetricKey(data: key))
        guard framed.count >= 4 else { throw CipherError.decompressionFailed }
        let expected = framed.prefix(4).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
        let compressed = framed.dropFirst(4)
        var output = [UInt8](repeating: 0, count: Int(expected))
        let written = compressed.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { target in
                compression_decode_buffer(target.baseAddress!, target.count,
                                          source.baseAddress!, source.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard written == Int(expected) else { throw CipherError.decompressionFailed }
        return Data(output)
    }

    /// Deflates bytes with the system zlib implementation.
    ///
    /// - Input: original payload bytes.
    /// - Output: compressed bytes (plus a small bound for incompressible data).
    /// - What: `compression_encode_buffer` with `COMPRESSION_ZLIB`.
    /// - Dependencies: Compression framework.
    private static func compress(_ payload: Data) throws -> Data {
        var output = [UInt8](repeating: 0, count: payload.count + 65_536)
        let written = payload.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { target in
                compression_encode_buffer(target.baseAddress!, target.count,
                                          source.baseAddress!, source.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { throw CipherError.decompressionFailed }
        return Data(output.prefix(written))
    }
}
