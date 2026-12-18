import Foundation

package enum LSPClientError: LocalizedError, Equatable {
    case executableNotFound(String)
    case launchFailed(String)
    case notRunning
    case encodingFailed(String)
    case writeFailed
    case timeout(String)
    case serverError(String)
    case unsupportedLanguage(String)
    case documentReadFailed(String)

    package var errorDescription: String? {
        switch self {
        case .executableNotFound(let path): return "language server executable not found: \(path)"
        case .launchFailed(let reason): return "language server failed to launch: \(reason)"
        case .notRunning: return "language server is not running"
        case .encodingFailed(let method): return "could not encode \(method) params"
        case .writeFailed: return "could not write to the language server"
        case .timeout(let method): return "language server timed out on \(method)"
        case .serverError(let message): return "language server error: \(message)"
        case .unsupportedLanguage(let path): return "no LSP language for \(path)"
        case .documentReadFailed(let path): return "cannot read \(path)"
        }
    }
}
