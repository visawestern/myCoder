import Foundation

/// One local model that can act as the context compiler: the user's own
/// machine, their own model list, free to run.
package struct LocalModelCandidate: Equatable {
    package let providerID: String
    package let providerName: String
    /// OpenAI-compatible base URL (Ollama/STRATA expose `/v1`).
    package let baseURL: String
    package let apiKey: String?
    package let model: String
    package init(providerID: String, providerName: String, baseURL: String, apiKey: String? = nil, model: String) {
        self.providerID = providerID
        self.providerName = providerName
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
    }
}

/// The ordered list of local models the user configured. The order is exactly
/// the order in the settings ("как есть") — the runner walks it and takes the
/// next model when one fails (user directive D3).
package struct LocalModelDirectory: Equatable {
    package let candidates: [LocalModelCandidate]

    package var isEmpty: Bool { candidates.isEmpty }
    package init(candidates: [LocalModelCandidate]) {
        self.candidates = candidates
    }
}
