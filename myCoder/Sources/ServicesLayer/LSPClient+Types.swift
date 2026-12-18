import Foundation
import MyCoderCore

extension LSPClient {

    /// Everything needed to launch one server for one project root.
    package struct Configuration: Sendable {
        package let serverID: String
        package let executable: String
        package let arguments: [String]
        package let projectRoot: String
        package var requestTimeout: TimeInterval = 15
        package var diagnosticsTimeout: TimeInterval = 30

        package init(serverID: String, executable: String, arguments: [String], projectRoot: String, requestTimeout: TimeInterval = 15, diagnosticsTimeout: TimeInterval = 30) {
            self.serverID = serverID
            self.executable = executable
            self.arguments = arguments
            self.projectRoot = projectRoot
            self.requestTimeout = requestTimeout
            self.diagnosticsTimeout = diagnosticsTimeout
        }

    }

    /// Outcome of a diagnostics request: the report plus whether the server
    /// actually answered inside the timeout.
    package struct DiagnosticsReport: Sendable {
        package let serverID: String
        package let path: String
        package let diagnostics: [LSPDiagnostic]
        package let timedOut: Bool

        package init(serverID: String, path: String, diagnostics: [LSPDiagnostic], timedOut: Bool) {
            self.serverID = serverID
            self.path = path
            self.diagnostics = diagnostics
            self.timedOut = timedOut
        }

    }
}
