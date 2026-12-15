import Foundation

import MyCoderCore
import MyCoderStorage
/// Ошибки диспетчера действий (отражаются как HTTP-ошибки API).
package enum AppActionError: LocalizedError {
    case unknownAction(String)
    case missingParameter(String)
    case invalidParameter(String, String)
    case notFound(String)
    case failed(String)
    case accessDenied(String)

    package var errorDescription: String? {
        switch self {
        case .unknownAction(let name): return "Unknown action: \(name)"
        case .missingParameter(let name): return "Missing parameter: \(name)"
        case .invalidParameter(let name, let reason): return "Invalid parameter \(name): \(reason)"
        case .notFound(let what): return "Not found: \(what)"
        case .accessDenied(let reason): return reason
        case .failed(let message): return message
        }
    }
}
