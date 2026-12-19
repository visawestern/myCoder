import Foundation

package struct MessageSendOptions: Equatable {
    package let agent: String
    package let modelID: String?
    package let providerID: String?
    package let variant: String?
    package let messageID: String?
    package let permission: [String: String]?

    /// Builds the serve request body. E06 (Раздел 9 п.49): call parameters
    /// temperature/max_tokens/top_p chosen in the model menu used to be dropped
    /// on the serve path — they are now merged in when customized.
    /// - Input: `parts` — [MessageContentPart], `parameters` — ModelCallParameters
    /// - Output: тело запроса (объект JSON)
    /// - What: Builds the serve request body. E06 (Раздел 9 п.49): call parameters temperature/max_tokens/top_p chosen in the model menu used to be dropped on the serve path — they are now merged in when customized.
    /// - Dependencies: `MessageContentPart`, `ModelCallParameters`, `ModelCallParametersStore.requestFragment`
    package func requestBody(parts: [MessageContentPart], parameters: ModelCallParameters = ModelCallParameters()) -> JSONValue {
        var body: [String: JSONValue] = [
            "parts": .array(parts.map(\.json)),
            "agent": .string(agent),
        ]
        if let modelID, !modelID.isEmpty, let providerID, !providerID.isEmpty {
            body["model"] = ["providerID": .string(providerID), "modelID": .string(modelID)]
        }
        if let variant {
            body["variant"] = .string(variant)
        }
        if let messageID, !messageID.isEmpty {
            body["messageID"] = .string(messageID)
        }
        if let permission, !permission.isEmpty {
            body["permission"] = .object(permission.mapValues(JSONValue.string))
        }
        body.merge(ModelCallParametersStore.requestFragment(parameters)) { _, fragment in fragment }
        return .object(body)
    }
    package init(agent: String, modelID: String? = nil, providerID: String? = nil, variant: String? = nil, messageID: String? = nil, permission: [String: String]? = nil) {
        self.agent = agent
        self.modelID = modelID
        self.providerID = providerID
        self.variant = variant
        self.messageID = messageID
        self.permission = permission
    }

}


