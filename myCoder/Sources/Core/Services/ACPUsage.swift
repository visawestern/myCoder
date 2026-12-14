import Foundation

/// Usage counters of one ACP streaming chunk (модулизация, раунд 1:
/// тип живёт в Core, клиент ACP остаётся в приложении).
package struct ACPUsage: Codable {
    package let promptTokens: Int?
    package let completionTokens: Int?
    package let totalTokens: Int?

    package init(promptTokens: Int? = nil,
                completionTokens: Int? = nil,
                totalTokens: Int? = nil) {
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.totalTokens = totalTokens
    }

    package enum CodingKeys: String, CodingKey {
        case promptTokens = "prompt_tokens"
        case completionTokens = "completion_tokens"
        case totalTokens = "total_tokens"
    }
}
