import Foundation
import CryptoKit
import Compression

import MyCoderCore
import MyCoderStorage
/// Compact, authenticated envelope for remote-myCoder traffic.
///
/// Payload is compressed with zlib first (state snapshots are highly
/// repetitive JSON), then sealed with AES-128-GCM using the per-session key.
/// The key is handed over out of band (the user copies it from the local REST
/// into the other window's panel) and never travels inside the envelope;
/// the transport itself is plain HTTP.
package enum RemoteCipher {
    package static let version = "v1"
    private static let nonceLength = 12
    /// Upper bound for the declared plaintext length. The wire body is capped
    /// at 4 MB; repetitive JSON may inflate well beyond that, but a declared
    /// size above this bound is treated as hostile instead of being allocated.
    package static let maxPlaintextLength = 64 * 1024 * 1024

    package enum CipherError: LocalizedError {
        case invalidKey
        case invalidEnvelope
        case decompressionFailed
        case payloadTooLarge

        package var errorDescription: String? {
            switch self {
            case .invalidKey: return "Remote session key must be 16 bytes"
            case .invalidEnvelope: return "Remote payload envelope is malformed or tampered"
            case .decompressionFailed: return "Remote payload could not be decompressed"
            case .payloadTooLarge: return "Remote payload declares more than 64 MB"
            }
        }
    }

    /// Creates a fresh 128-bit session key.
    ///
    /// - Input: none.
    /// - Output: 16 random bytes suitable for AES-128-GCM.
    /// - What: uses the system secure random source.
    /// - Dependencies: `SystemRandomNumberGenerator`.
    package static func makeSessionKey() -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }
        return Data(bytes)
    }

    /// Compresses and encrypts one payload into a portable text envelope.
    ///
    /// - Input: raw JSON bytes (may be empty) and the 16-byte session key.
    /// - Output: `"v1.<base64 nonce>.<base64 ciphertext+tag>"`.
    /// - What: zlib-compress, then AES-128-GCM seal with a fresh nonce.
    /// - Dependencies: CryptoKit, Compression.
    package static func seal(_ payload: Data, key: Data) throws -> String {
        guard key.count == 16 else { throw CipherError.invalidKey }
        guard payload.count <= maxPlaintextLength else { throw CipherError.payloadTooLarge }
        let compressed = try Self.compress(payload)
        let length = UInt32(payload.count)
        var framed = Data([UInt8(truncatingIfNeeded: length >> 24),
                           UInt8(truncatingIfNeeded: length >> 16),
                           UInt8(truncatingIfNeeded: length >> 8),
                           UInt8(truncatingIfNeeded: length)])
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
    /// - Dependencies: CryptoKit, Compression.
    package static func open(_ envelope: String, key: Data) throws -> Data {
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
        guard let declared = frameLength(framed) else { throw CipherError.decompressionFailed }
        let expected = Int(declared)
        guard expected <= maxPlaintextLength else { throw CipherError.payloadTooLarge }
        let compressed = Data(framed.dropFirst(4))
        guard expected > 0 else {
            guard compressed.isEmpty else { throw CipherError.decompressionFailed }
            return Data()
        }
        guard !compressed.isEmpty else { throw CipherError.decompressionFailed }
        var output = [UInt8](repeating: 0, count: expected)
        let written = compressed.withUnsafeBytes { source -> Int in
            output.withUnsafeMutableBytes { target -> Int in
                guard let sourceBase = source.bindMemory(to: UInt8.self).baseAddress,
                      let targetBase = target.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(targetBase, target.count,
                                                 sourceBase, source.count,
                                                 nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expected else { throw CipherError.decompressionFailed }
        return Data(output)
    }

    /// Reads the big-endian plaintext length that prefixes a frame.
    ///
    /// - Input: decrypted frame (any `Data`, including a misaligned slice).
    /// - Output: declared length, or nil when fewer than 4 bytes are present.
    /// - What: assembles the value byte by byte — no aligned raw load, so a
    ///   slice that starts at an odd address cannot trap.
    /// - Dependencies: none.
    package static func frameLength(_ framed: Data) -> UInt32? {
        guard framed.count >= 4 else { return nil }
        return framed.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    /// Deflates bytes with the system zlib implementation.
    ///
    /// - Input: original payload bytes (empty payload → empty output).
    /// - Output: compressed bytes (plus a small bound for incompressible data).
    /// - What: `compression_encode_buffer` with `COMPRESSION_ZLIB`.
    /// - Dependencies: Compression framework.
    private static func compress(_ payload: Data) throws -> Data {
        guard !payload.isEmpty else { return Data() }
        var output = [UInt8](repeating: 0, count: payload.count + 65_536)
        let written = payload.withUnsafeBytes { source -> Int in
            output.withUnsafeMutableBytes { target -> Int in
                guard let sourceBase = source.bindMemory(to: UInt8.self).baseAddress,
                      let targetBase = target.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(targetBase, target.count,
                                                 sourceBase, source.count,
                                                 nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { throw CipherError.decompressionFailed }
        return Data(output.prefix(written))
    }
}
