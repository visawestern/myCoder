import Foundation

/// A model's context/output windows, read from the user's `opencode.json`
/// reference dictionary (`provider.<id>.models.<model>.limit.context|output`)
/// — the same source opencode itself uses. The loader is cheap and deterministic:
/// it only maps exact model ids to their declared windows, and a model without a
/// `limit` is simply absent (so the catalog falls through to suffix/family/
/// default rules).
package struct ModelWindow: Equatable {
    package let context: Int?
    package let output: Int?

    package init(context: Int? = nil, output: Int? = nil) {
        self.context = context
        self.output = output
    }
}

/// Loads the opencode reference dictionary. `load(from:)` is pure and testable;
/// the catalog keeps a cached parse of the default path so hot paths (every
/// send) do not re-read the file.
package enum OpenCodeModelWindows {
    /// Standard location of the user's opencode config.
    package static let defaultPath = NSHomeDirectory() + "/.config/opencode/opencode.json"

    /// Parse `provider.*.models.*` into `modelID -> ModelWindow`.
    /// Returns an empty dictionary for a missing or malformed file — a missing
    /// reference dictionary is a normal state, never a failure.
    /// - Input: `path` — String
    /// - Output: [String: ModelWindow]
    /// - What: Parse `provider.*.models.*` into `modelID -> ModelWindow`. Returns an empty dictionary for a missing or malformed file — a missing reference dictionary is a normal state, never a failure.
    /// - Dependencies: `ModelWindow`, `JSONValue.parsedIfJSON`
    package static func load(from path: String) -> [String: ModelWindow] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), // best-effort: нет файла — нормальное состояние
              let providers = JSONValue.parsedIfJSON(data)?["provider"]?.objectValue else {
            return [:]
        }
        var result: [String: ModelWindow] = [:]
        for provider in providers.values {
            guard let models = provider["models"]?.objectValue else { continue }
            for (modelID, model) in models {
                guard let limit = model["limit"]?.objectValue else { continue }
                let context = limit["context"].flatMap(Self.number)
                let output = limit["output"].flatMap(Self.number)
                if context != nil || output != nil {
                    result[modelID] = ModelWindow(context: context, output: output)
                }
            }
        }
        return result
    }

    /// - Input: значение лимита.
    /// - Output: целое, если это число JSON.
    /// - What: строка с числом лимитом не считается (как и раньше).
    /// - Dependencies: нет.
    private static func number(_ value: JSONValue) -> Int? {
        guard case .number = value else { return nil }
        return value.intValue
    }
}
