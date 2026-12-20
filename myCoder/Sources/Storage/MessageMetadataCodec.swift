import Foundation
import MyCoderCore

/// Serializes the message `metadata` column.
///
/// New rows carry a small envelope with the send info and the honest reason
/// for a missing context pack. Old rows contain a bare `MessageSendInfo` JSON;
/// they keep decoding exactly as before. Without this, `contextSummary` lived
/// only in memory and disappeared on reload — a message with no compiled pack
/// then showed no context button at all.
package enum MessageMetadataCodec {

    package struct Decoded: Equatable {
        package let sendInfo: MessageSendInfo?
        package let contextSummary: String?
        package let wasInterrupted: Bool

        package init(sendInfo: MessageSendInfo? = nil, contextSummary: String? = nil, wasInterrupted: Bool = false) {
            self.sendInfo = sendInfo
            self.contextSummary = contextSummary
            self.wasInterrupted = wasInterrupted
        }
    }

    private struct Envelope: Codable {
        package var sendInfo: MessageSendInfo?
        package var contextSummary: String?
        package var wasInterrupted: Bool?
        /// Raw pre-recovery metadata is kept verbatim, including unknown fields
        /// and damaged legacy values. Only the recovery writer uses this key.
        package var metadataBeforeInterruption: String?
    }

    /// - Input: sendInfo, summary и флаг остановленного хода.
    /// - Output: JSON-строка конверта или nil.
    /// - What: тримит summary, пустое делает nil и кодирует Envelope.
    /// - Dependencies: `Envelope`, `JSONEncoder`.
    package static func encode(sendInfo: MessageSendInfo?, contextSummary: String?, wasInterrupted: Bool = false) -> String? {
        let summary = contextSummary?.trimmingCharacters(in: .whitespacesAndNewlines)
        let envelope = Envelope(
            sendInfo: sendInfo,
            contextSummary: (summary?.isEmpty ?? true) ? nil : summary,
            wasInterrupted: wasInterrupted ? true : nil
        )
        guard envelope.sendInfo != nil || envelope.contextSummary != nil || wasInterrupted else { return nil }
        guard let data = AppLog.attempt("Encode message metadata", { try JSONEncoder().encode(envelope) }) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// - Input: the exact metadata read in the recovery transaction.
    /// - Output: an interruption envelope retaining the original bytes.
    /// - What: leaves an existing true marker alone, so repeated use never nests wrappers.
    /// - Dependencies: Envelope, JSONDecoder, JSONEncoder.
    package static func encodeInterruptedRecovery(_ raw: String?) throws -> String {
        if let raw, let data = raw.data(using: .utf8) {
            do {
                if try JSONDecoder().decode(Envelope.self, from: data).wasInterrupted == true {
                    return raw
                }
            } catch {
                // Recovery must still retain bytes from an unknown or damaged row.
            }
        }
        let envelope = Envelope(wasInterrupted: true, metadataBeforeInterruption: raw)
        return String(decoding: try JSONEncoder().encode(envelope), as: UTF8.self)
    }

    /// - Input: `info`.
    /// - Output: JSON-строка старого формата или nil.
    /// - What: кодирует только sendInfo для совместимости.
    /// - Dependencies: `JSONEncoder`, `MessageSendInfo`.
    package static func encodeLegacySendInfoOnly(_ info: MessageSendInfo) -> String? {
        guard let data = AppLog.attempt("Encode legacy send info", { try JSONEncoder().encode(info) }) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// - Input: JSON-строка или nil.
    /// - Output: sendInfo, contextSummary и флаг остановки (false у старых строк).
    /// - What: сначала пробует новый конверт, затем legacy-формат.
    /// - Dependencies: `Envelope`, `JSONDecoder`, `Decoded`.
    package static func decode(_ json: String?) -> Decoded {
        decode(json, unwrapRecovery: true)
    }

    /// - Input: stored JSON and permission to unwrap one recovery payload.
    /// - Output: the usable metadata and marker; malformed nested payloads do not hide the marker.
    /// - What: reads at most one layer, preserving the legacy send-info fallback.
    /// - Dependencies: Envelope, JSONDecoder, AppLog.
    private static func decode(_ json: String?, unwrapRecovery: Bool) -> Decoded {
        guard let json, !json.isEmpty, let data = json.data(using: .utf8) else {
            return Decoded(sendInfo: nil, contextSummary: nil)
        }
        // A bare MessageSendInfo never has keys from this optional envelope.
        let envelope: Envelope?
        do {
            envelope = try JSONDecoder().decode(Envelope.self, from: data)
        } catch {
            // Not an envelope: the legacy decode below reports a damaged row.
            envelope = nil
        }
        if unwrapRecovery, let envelope, envelope.wasInterrupted == true,
           let previous = envelope.metadataBeforeInterruption {
            let prior = decode(previous, unwrapRecovery: false)
            return Decoded(sendInfo: prior.sendInfo, contextSummary: prior.contextSummary, wasInterrupted: true)
        }
        if let envelope, envelope.sendInfo != nil || envelope.contextSummary != nil || envelope.wasInterrupted != nil {
            return Decoded(sendInfo: envelope.sendInfo, contextSummary: envelope.contextSummary,
                           wasInterrupted: envelope.wasInterrupted == true)
        }
        // Legacy row: the whole JSON is MessageSendInfo.
        let info = AppLog.attempt("Decode message metadata") {
            try JSONDecoder().decode(MessageSendInfo.self, from: data)
        }
        return Decoded(sendInfo: info, contextSummary: nil)
    }
}
