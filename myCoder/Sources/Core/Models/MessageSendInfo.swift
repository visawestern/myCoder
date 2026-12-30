import Foundation

/// Metadata persisted with an assistant/user message so the chat can show the
/// Telegram-style sender line: send time + provider/model chips + the exact
/// call parameters (user directive 2026-10-29, §15.5). Stored as JSON in the
/// message `metadata` column.
package struct MessageSendInfo: Codable, Equatable, Hashable, Sendable {
    package var modelID: String?
    package var providerID: String?
    package var temperature: Double?
    package var topP: Double?
    package var maxTokens: Int?
    package var systemPrompt: String?
    package var variant: String?
    /// Tool names that were available/used for this send.
    package var tools: [String]
    package var sentAt: Date
    /// Observed at the existing collection decision, only for the owned user row.
    package var recordedContextCollection: RecordedContextCollectionFact? = nil

    package var pointRequest: PointRequestSnapshot? = nil
    /// Durable local lineage; never an authorization or a duplicate transcript.
    package var taskGuidanceLineage: TaskGuidanceLineageRecord? = nil

    private enum CodingKeys: String, CodingKey {
        case modelID, providerID, temperature, topP, maxTokens, systemPrompt, variant, tools, sentAt
        case recordedContextCollection, pointRequest, taskGuidanceLineage
    }

    /// - Input: independent stored send metadata, possibly with a damaged observation.
    /// - Output: original required/optional fields, and a valid collection fact or nil.
    /// - What: malformed additive evidence never erases the pre-existing send metadata.
    /// - Dependencies: Codable and independent optional observation decoding.
    package init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        modelID = try values.decodeIfPresent(String.self, forKey: .modelID)
        providerID = try values.decodeIfPresent(String.self, forKey: .providerID)
        temperature = try values.decodeIfPresent(Double.self, forKey: .temperature)
        topP = try values.decodeIfPresent(Double.self, forKey: .topP)
        maxTokens = try values.decodeIfPresent(Int.self, forKey: .maxTokens)
        systemPrompt = try values.decodeIfPresent(String.self, forKey: .systemPrompt)
        variant = try values.decodeIfPresent(String.self, forKey: .variant)
        tools = try values.decode([String].self, forKey: .tools)
        sentAt = try values.decode(Date.self, forKey: .sentAt)
        do {
            recordedContextCollection = try values.decodeIfPresent(RecordedContextCollectionFact.self,
                                                               forKey: .recordedContextCollection)
        } catch {
            // Unknown/damaged optional evidence is not a claim about execution.
            recordedContextCollection = nil
        }
        do {
            pointRequest = try values.decodeIfPresent(PointRequestSnapshot.self, forKey: .pointRequest)
        } catch {
            pointRequest = nil
        }
        do {
            let lineage = try values.decodeIfPresent(TaskGuidanceLineageRecord.self, forKey: .taskGuidanceLineage)
            taskGuidanceLineage = lineage?.current == true ? lineage : nil
        } catch {
            // Malformed or unsupported lineage must not erase other send evidence.
            taskGuidanceLineage = nil
        }
    }

    package init(
        modelID: String? = nil,
        providerID: String? = nil,
        temperature: Double? = nil,
        topP: Double? = nil,
        maxTokens: Int? = nil,
        systemPrompt: String? = nil,
        variant: String? = nil,
        tools: [String] = [],
        sentAt: Date = Date()
    ) {
        self.modelID = modelID
        self.providerID = providerID
        self.temperature = temperature
        self.topP = topP
        self.maxTokens = maxTokens
        self.systemPrompt = systemPrompt
        self.variant = variant
        self.tools = tools
        self.sentAt = sentAt
    }

    package init(parameters: ModelCallParameters, modelID: String? = nil, providerID: String? = nil, variant: String? = nil, tools: [String] = [], sentAt: Date = Date()) {
        self.init(
            modelID: modelID,
            providerID: providerID,
            temperature: parameters.temperature,
            topP: parameters.topP,
            maxTokens: parameters.maxTokens,
            systemPrompt: parameters.systemPrompt,
            variant: variant,
            tools: tools,
            sentAt: sentAt
        )
    }
}
