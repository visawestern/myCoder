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
        package let recordedLocalPreparationAttempts: RecordedLocalPreparationAttempts?
        package let directWaitingProviderText: String?

        package init(sendInfo: MessageSendInfo? = nil, contextSummary: String? = nil, wasInterrupted: Bool = false,
                     recordedLocalPreparationAttempts: RecordedLocalPreparationAttempts? = nil,
                     directWaitingProviderText: String? = nil) {
            self.sendInfo = sendInfo
            self.contextSummary = contextSummary
            self.wasInterrupted = wasInterrupted
            self.recordedLocalPreparationAttempts = recordedLocalPreparationAttempts
            self.directWaitingProviderText = directWaitingProviderText
        }
    }

    private struct Envelope: Codable {
        package var sendInfo: MessageSendInfo?
        package var contextSummary: String?
        package var wasInterrupted: Bool?
        /// Raw pre-recovery metadata is kept verbatim, including unknown fields
        /// and damaged legacy values. Only the recovery writer uses this key.
        package var metadataBeforeInterruption: String?
        package var recordedLocalPreparationAttempts: RecordedLocalPreparationAttempts?
        package var directWaitingProviderText: String?
        private(set) var hadPreparationField = false

        private enum CodingKeys: String, CodingKey {
            case sendInfo, contextSummary, wasInterrupted, metadataBeforeInterruption, recordedLocalPreparationAttempts
            case directWaitingProviderText
        }

        init(sendInfo: MessageSendInfo? = nil, contextSummary: String? = nil,
             wasInterrupted: Bool? = nil, metadataBeforeInterruption: String? = nil,
             recordedLocalPreparationAttempts: RecordedLocalPreparationAttempts? = nil,
             directWaitingProviderText: String? = nil) {
            self.sendInfo = sendInfo
            self.contextSummary = contextSummary
            self.wasInterrupted = wasInterrupted
            self.metadataBeforeInterruption = metadataBeforeInterruption
            self.recordedLocalPreparationAttempts = recordedLocalPreparationAttempts
            self.directWaitingProviderText = directWaitingProviderText
        }

        /// - Input: the existing envelope and optional additive local observations.
        /// - Output: old fields intact; malformed observational history is unknown.
        /// - What: an invalid optional list must not erase the existing metadata.
        /// - Dependencies: Codable typed decode.
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            sendInfo = try values.decodeIfPresent(MessageSendInfo.self, forKey: .sendInfo)
            contextSummary = try values.decodeIfPresent(String.self, forKey: .contextSummary)
            wasInterrupted = try values.decodeIfPresent(Bool.self, forKey: .wasInterrupted)
            metadataBeforeInterruption = try values.decodeIfPresent(String.self, forKey: .metadataBeforeInterruption)
            // A malformed optional receipt must not erase the existing Stop marker.
            directWaitingProviderText = try? values.decodeIfPresent(String.self, forKey: .directWaitingProviderText)
            hadPreparationField = values.contains(.recordedLocalPreparationAttempts)
            do {
                recordedLocalPreparationAttempts = try values.decodeIfPresent(RecordedLocalPreparationAttempts.self,
                    forKey: .recordedLocalPreparationAttempts)
            } catch {
                // A damaged optional observation is not a failure of the old metadata.
                recordedLocalPreparationAttempts = nil
            }
        }
    }

    /// - Input: sendInfo, summary и флаг остановленного хода.
    /// - Output: JSON-строка конверта или nil.
    /// - What: тримит summary, пустое делает nil и кодирует Envelope.
    /// - Dependencies: `Envelope`, `JSONEncoder`.
    package static func encode(sendInfo: MessageSendInfo?, contextSummary: String?, wasInterrupted: Bool = false,
                               recordedLocalPreparationAttempts: RecordedLocalPreparationAttempts? = nil,
                               directWaitingProviderText: String? = nil) -> String? {
        let summary = contextSummary?.trimmingCharacters(in: .whitespacesAndNewlines)
        let envelope = Envelope(
            sendInfo: sendInfo,
            contextSummary: (summary?.isEmpty ?? true) ? nil : summary,
            wasInterrupted: wasInterrupted ? true : nil,
            recordedLocalPreparationAttempts: recordedLocalPreparationAttempts,
            directWaitingProviderText: wasInterrupted ? directWaitingProviderText : nil
        )
        guard envelope.sendInfo != nil || envelope.contextSummary != nil || wasInterrupted
                || recordedLocalPreparationAttempts != nil else { return nil }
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
            return Decoded(sendInfo: prior.sendInfo, contextSummary: prior.contextSummary, wasInterrupted: true,
                           recordedLocalPreparationAttempts: prior.recordedLocalPreparationAttempts)
        }
        if let envelope, envelope.sendInfo != nil || envelope.contextSummary != nil || envelope.wasInterrupted != nil {
            return Decoded(sendInfo: envelope.sendInfo, contextSummary: envelope.contextSummary,
                           wasInterrupted: envelope.wasInterrupted == true,
                           recordedLocalPreparationAttempts: envelope.recordedLocalPreparationAttempts,
                           directWaitingProviderText: envelope.wasInterrupted == true ? envelope.directWaitingProviderText : nil)
        }
        if let envelope, envelope.hadPreparationField {
            // A valid bare sendInfo from an older row may carry an unknown
            // extra key with this spelling. It remains bare metadata, not an
            // assistant preparation envelope. The extra key proves nothing.
            do {
                let bare = try JSONDecoder().decode(MessageSendInfo.self, from: data)
                return Decoded(sendInfo: bare)
            } catch {
                return Decoded(recordedLocalPreparationAttempts: envelope.recordedLocalPreparationAttempts)
            }
        }
        // Legacy row: the whole JSON is MessageSendInfo.
        let info = AppLog.attempt("Decode message metadata") {
            try JSONDecoder().decode(MessageSendInfo.self, from: data)
        }
        return Decoded(sendInfo: info, contextSummary: nil)
    }
}
