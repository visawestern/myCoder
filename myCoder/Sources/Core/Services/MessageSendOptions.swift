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
    /// - Input: `parts` — [[String: Any]], `parameters` — ModelCallParameters
    /// - Output: [String: Any]
    /// - What: Builds the serve request body. E06 (Раздел 9 п.49): call parameters temperature/max_tokens/top_p chosen in the model menu used to be dropped on the serve path — they are now merged in when customized.
    /// - Dependencies: `ModelCallParameters`, `ModelCallParametersStore.requestFragment`
    package func requestBody(parts: [[String: Any]], parameters: ModelCallParameters = ModelCallParameters()) -> [String: Any] {
        var body: [String: Any] = [
            "parts": parts,
            "agent": agent
        ]
        if let modelID, !modelID.isEmpty, let providerID, !providerID.isEmpty {
            body["model"] = [
                "providerID": providerID,
                "modelID": modelID
            ]
        }
        if let variant {
            body["variant"] = variant
        }
        if let messageID, !messageID.isEmpty {
            body["messageID"] = messageID
        }
        if let permission, !permission.isEmpty {
            body["permission"] = permission
        }
        for (key, value) in ModelCallParametersStore.requestFragment(parameters) {
            body[key] = value
        }
        return body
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


