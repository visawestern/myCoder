import Foundation

/// Usage counters of one ACP streaming chunk (модулизация, раунд 1:
/// тип живёт в Core, клиент ACP остаётся в приложении).
public struct ACPUsage: Codable {
    public let promptTokens: Int?
    public let completionTokens: Int?
    public let totalTokens: Int?

    public init(promptTokens: Int? = nil,
                completionTokens: Int? = nil,
                totalTokens: Int? = nil) {
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.totalTokens = totalTokens
    }

    enum CodingKeys: String, CodingKey {
        case promptTokens = "prompt_tokens"
        case completionTokens = "completion_tokens"
        case totalTokens = "total_tokens"
    }
}
