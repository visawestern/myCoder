import Foundation
import CryptoKit

/// Persisted host-only proof of the observed past I/O. The enclosing
/// OrdinaryWireHistory event ordinal and result call ID bind the occurrence.
/// This metadata is never projected onto the model wire, and is never a
/// freshness token, replay instruction, or permission.
package struct OrdinaryPhysicalReadReceipt: Equatable, Codable, Sendable {
    package let callKeySHA256: Data
    package let returnedTextSHA256: Data

    private typealias Policy = OrdinaryRepeatReadPolicy<UUID, UUID>
    private struct KeyBytes: Encodable {
        let tool: String
        let path: Data
        let offset: Int?
        let limit: Int?
    }

    /// - Input: isolated host physical observation, original typed call, and
    ///   actual returned wire text from that same dispatch.
    /// - Output: digest-only receipt or nil for any mismatch.
    /// - What: consumes no path aliases/arguments outside the conservative
    ///   typed read identity; never infers success from text.
    /// - Dependencies: OrdinaryRepeatReadPolicy.readKey, SHA256.
    package static func verified(observation: OrdinaryPhysicalLocalReadObservation,
                                 call: NativeToolCall, returnedText: String) -> Self? {
        guard let key = Policy.readKey(for: call),
              let dispatched = Policy.readKey(for: .init(name: observation.tool.rawValue,
                  arguments: NativeToolCall.jsonArguments(observation.normalizedArguments))),
              key == dispatched, let digest = keyDigest(key),
              Policy.wireDigest(returnedText) == observation.returnedTextSHA256 else { return nil }
        return .init(callKeySHA256: digest, returnedTextSHA256: observation.returnedTextSHA256)
    }

    /// Validate stored receipt against immutable surrounding call/result.
    /// This is a content/identity check, not a new filesystem observation.
    /// - Input: Original typed tool call and optional saved wire result.
    /// - Output: True only for matching input/output digests.
    /// - What: Validate immutable receipt content, not current filesystem state or access.
    /// - Dependencies: OrdinaryRepeatReadPolicy, keyDigest.
    package func matches(call: NativeToolCall, returnedText: String?) -> Bool {
        guard let returnedText, let key = Policy.readKey(for: call),
              callKeySHA256.count == 32, returnedTextSHA256.count == 32,
              Self.keyDigest(key) == callKeySHA256 else { return false }
        return Policy.wireDigest(returnedText) == returnedTextSHA256
    }

    /// - Input: Conservative typed read key.
    /// - Output: Deterministic SHA-256 of encoded key bytes, or nil.
    /// - What: Use sorted private key encoding to retain byte-exact source identity.
    /// - Dependencies: JSONEncoder, CryptoKit SHA256.
    static func keyDigest(_ key: OrdinaryRepeatReadPolicy<UUID, UUID>.ReadKey) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let value = KeyBytes(tool: key.tool.rawValue, path: key.path, offset: key.offset, limit: key.limit)
        guard let data = try? encoder.encode(value) else { return nil } // best-effort: encoding failure admits no verified key or receipt.
        return Data(SHA256.hash(data: data))
    }

}
