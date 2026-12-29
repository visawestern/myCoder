import Foundation
import MyCoderCore

/// Provider/route-bound planning only. Direct model catalogs presently do not
/// store a verified provider context field; a remote-model catalog or generic
/// default is not evidence for the actual local/custom endpoint.
package enum OrdinaryDirectCompactionBudget {
    package typealias Policy = OrdinaryEstimatedCompactionFallback

    /// - Input: exact current provider/model and explicit local settings store.
    /// - Output: explicit positive context override or unknown.
    /// - What: no fuzzy model aliases, bundled catalog/default, or unrelated remote metadata.
    /// - Dependencies: exact user metadata override key bytes.
    package static func explicitCapacity(target: RotationTarget, defaults: UserDefaults) -> Policy.Capacity {
        let key = ModelMetadataStore.key(providerID: target.providerID, modelID: target.model)
        let rows = ModelMetadataStore.loadAll(defaults: defaults).filter {
            Data($0.key.utf8) == Data(key.utf8)
        }
        guard rows.count == 1, let tokens = rows.first?.value.context, tokens > 0 else { return .unknown }
        return .explicitUserOverride(tokens: tokens)
    }

    /// - Input: actual immutable physical body, exact owner and known capacity.
    /// - Output: conservative estimate with positive margin, never measured tokens.
    /// - What: use the existing language-aware text heuristic over the actual
    ///   complete canonical JSON (roles, text, native calls, tool schemas and
    ///   framing), not raw bytes-as-tokens. Unknown nontext/media billing stays
    ///   unknown. Add a positive 20% estimate/5% capacity/512 safety margin.
    /// - Dependencies: canonical body fields and checked policy accounting.
    package static func evidence(owner: Policy.Owner, body: Data, capacity: Policy.Capacity) -> Policy.BudgetEvidence {
        let limit: Int
        switch capacity {
        case .providerAdvertised(let tokens), .explicitUserOverride(let tokens): limit = tokens
        case .unknown: return .unknown
        }
        guard limit > 0, !body.isEmpty, body.count <= 8 * 1024 * 1024,
              let json = JSONValue.parsedIfJSON(body), let model = json["model"]?.stringValue,
              Data(model.utf8) == owner.modelID, json["max_output_tokens"] == nil,
              let messages = json["messages"]?.arrayValue, messages.allSatisfy(textBillingKnown),
              let wireText = String(data: body, encoding: .utf8) else { return .unknown }
        let sent = [json["max_tokens"], json["max_completion_tokens"]].compactMap { $0 }
        guard sent.count == 1, case .number(let n) = sent[0], let reserve = Int(exactly: n), reserve > 0
        else { return .unknown }
        let estimated = ContextUsageLogic.estimateTokens(wireText)
        return .conservativeEstimate(.init(owner: owner, encodedBody: body, capacity: capacity,
            outputReserve: .encodedMaximum(tokens: reserve), estimatedPromptTokens: estimated,
            safetyMarginTokens: max(512, limit / 20, estimated / 5)))
    }

    /// - Input: one actual serialized prompt message.
    /// - Output: whether a text-only heuristic is meaningful.
    /// - What: reject provider-specific nontext billing, not guessing a tile cost.
    /// - Dependencies: JSONValue message content and part kind.
    private static func textBillingKnown(_ message: JSONValue) -> Bool {
        guard let content = message["content"] else { return false }
        if content.stringValue != nil { return true }
        guard let parts = content.arrayValue, !parts.isEmpty else { return false }
        return parts.allSatisfy { $0["type"]?.stringValue == "text" && $0["text"]?.stringValue != nil }
    }
}
