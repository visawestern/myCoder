import Foundation

import MyCoderCore
import MyCoderStorage
/// Owns the live language-server processes for the app.
///
/// One client per server id is reused across turns: starting SourceKit-LSP
/// costs seconds, so edits in the same project must not spawn a new server
/// every time. A failed start is remembered so a broken binary does not cost
/// a launch attempt on every keystroke; `resetFailures()` lets the settings
/// screen retry after the user fixes the command.
/// Один менеджер на `AppEnvironment` (книга, п. 3.4).
package actor LSPManager {

    private struct ClientKey: Hashable {
        let serverID: String
        let projectRoot: String
    }

    private struct Startup {
        let client: LSPClient
        let task: Task<Void, Error>
    }

    private let homeDirectory: URL
    private let fileManager: FileManager
    private var clients: [ClientKey: LSPClient] = [:]
    private var starting: [ClientKey: Startup] = [:]
    private var shutdownGeneration: UInt64 = 0
    private var failures: [String: String] = [:]

    package init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
         fileManager: FileManager = .default) {
        self.homeDirectory = homeDirectory
        self.fileManager = fileManager
    }

    /// The enabled server for this file, started on first use.
    /// Input: file path + project root. Output: a ready client, or nil when
    /// no enabled server covers the language. Dependencies: the LSP registry,
    /// executable resolution, `LSPClient.start`.
    /// - Input: `path` — String, `projectRoot` — String
    /// - Output: LSPClient?
    /// - What: The enabled server for this file, started on first use. no enabled server covers the language. Dependencies: the LSP registry, executable resolution, `LSPClient.start`.
    /// - Dependencies: `LSPClient`, `LSPRegistryManager.load`, `LSPServerSelection.select`, `ProcessInfo.processInfo`, `PATH`, `LSPDiscovery.resolveExecutable`
    package func client(forPath path: String, projectRoot: String) async -> LSPClient? {
        let records = LSPRegistryManager.load(homeDirectory: homeDirectory, fileManager: fileManager)
        guard let record = LSPServerSelection.select(records: records, path: path) else {
            return nil
        }
        // One server per (server, project): a server started with project A's
        // rootUri answers wrongly for project B (audit 2026-12-11, F26). A
        // client whose server died is replaced, not reused (F12).
        let clientKey = ClientKey(serverID: record.id, projectRoot: projectRoot)
        let generation = shutdownGeneration
        while let client = clients[clientKey] {
            let running = await client.isRunning
            // Do not remove a replacement installed while reading the old
            // client's actor, or restart a lookup that was active at shutdown.
            guard generation == shutdownGeneration else { return nil }
            guard clients[clientKey] === client else { continue }
            if running { return client }
            clients.removeValue(forKey: clientKey)
        }
        if let startup = starting[clientKey] {
            return await finishStartup(startup, key: clientKey)
        }
        if failures[record.id] != nil { return nil }
        let searchPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
        guard let executable = LSPDiscovery.resolveExecutable(
            record.command, searchPath: searchPath, fileManager: fileManager
        ) else {
            failures[record.id] = "executable not found: \(record.command)"
            return nil
        }
        let client = LSPClient(configuration: .init(
            serverID: record.id,
            executable: executable,
            arguments: record.args,
            projectRoot: projectRoot
        ))
        // Reserve ownership before suspending for the handshake. All same-key
        // callers await this exact startup; other projects can start normally.
        let startup = Startup(client: client, task: Task { try await client.start() })
        starting[clientKey] = startup
        return await finishStartup(startup, key: clientKey)
    }

    /// - Input: the exact client/task receipt and its server/project key.
    /// - Output: the initialized client only while it still owns the key.
    /// - What: publish or record a failure once; discard completion after shutdown.
    /// - Dependencies: startup result, starting, clients, failures.
    private func finishStartup(_ startup: Startup, key: ClientKey) async -> LSPClient? {
        let result = await startup.task.result
        if starting[key]?.client === startup.client {
            starting[key] = nil
            switch result {
            case .success: clients[key] = startup.client
            case .failure(let error): failures[key.serverID] = error.localizedDescription
            }
        }
        return clients[key] === startup.client ? startup.client : nil
    }

    /// Diagnostics for one file as a formatted report, or nil when no server
    /// is configured for its language. Input: path + project root.
    /// Output: text for the model (clean files still get a one-line report).
    /// - Input: `path` — String, `projectRoot` — String, `timeout` — TimeInterval?
    /// - Output: String?
    /// - What: Diagnostics for one file as a formatted report, or nil when no server is configured for its language. Input: path + project root.
    /// - Dependencies: `TimeInterval`, `LSPDiagnosticsFormatter.summary`
    package func diagnosticsSummary(path: String, projectRoot: String,
                            timeout: TimeInterval? = nil) async -> String? {
        guard let client = await client(forPath: path, projectRoot: projectRoot) else {
            return nil
        }
        let report = await client.diagnostics(forPath: path, timeout: timeout)
        let body = LSPDiagnosticsFormatter.summary(
            path: displayPath(path, projectRoot: projectRoot),
            diagnostics: report.diagnostics
        )
        if report.timedOut {
            return body + "\n(note: the language server did not publish diagnostics in time)"
        }
        return body
    }

    /// Run one explicit LSP operation for the agent's `lsp` tool.
    /// Input: operation + file position. Output: formatted text; errors are
    /// returned as `error: …` so the tool call never throws into the turn.
    /// Dependencies: the selected client, `LSPResultFormatting`.
    /// - Input: `operation` — String, `path` — String, `projectRoot` — String, `line` — Int, `column` — Int, `limit` — Int
    /// - Output: String
    /// - What: Run one explicit LSP operation for the agent's `lsp` tool. returned as `error: …` so the tool call never throws into the turn.
    /// - Dependencies: `Enable`, `Settings`, `Language`, `Servers`, `LSP`, `LSPDiagnosticsFormatter.summary`
    package func perform(operation: String,
                 path: String,
                 projectRoot: String,
                 line: Int,
                 column: Int,
                 limit: Int = 30) async -> String {
        guard let client = await client(forPath: path, projectRoot: projectRoot) else {
            return "error: no enabled language server covers \(path). Enable one in Settings → Language Servers (LSP)."
        }
        do {
            switch operation {
            case "diagnostics":
                let report = await client.diagnostics(forPath: path)
                let text = LSPDiagnosticsFormatter.summary(
                    path: displayPath(path, projectRoot: projectRoot),
                    diagnostics: report.diagnostics
                )
                return report.timedOut
                    ? text + "\n(note: the language server did not publish diagnostics in time)"
                    : text
            case "definition":
                return try await client.definition(path: path, line: line, column: column)
            case "references":
                return try await client.references(path: path, line: line, column: column)
            case "hover":
                return try await client.hover(path: path, line: line, column: column)
            case "completion":
                return try await client.completion(path: path, line: line, column: column, limit: limit)
            default:
                return "error: unknown LSP operation '\(operation)' (use diagnostics, definition, references, hover, completion)"
            }
        } catch {
            return "error: \(error.localizedDescription)"
        }
    }

    /// Stop every live server (app termination, settings reset).
    /// - Input: нет
    /// - Output: нет
    /// - What: Detach all current servers and pending handshakes before stopping them.
    /// - Dependencies: clients, starting, LSPClient.shutdown.
    package func shutdownAll() async {
        shutdownGeneration &+= 1
        let live = Array(clients.values)
        let pending = Array(starting.values)
        clients.removeAll()
        starting.removeAll()
        for startup in pending { startup.task.cancel() }
        for startup in pending { await startup.client.shutdown() }
        for client in live { await client.shutdown() }
    }

    /// Allow a failed server to be launched again after the user edits its
    /// configuration. Input: optional id (nil clears all). Output: none.
    /// - Input: `serverID` — String?
    /// - Output: нет
    /// - What: Allow a failed server to be launched again after the user edits its configuration. Input: optional id (nil clears all). Output: none.
    /// - Dependencies: нет
    package func resetFailures(serverID: String? = nil) {
        if let serverID {
            failures.removeValue(forKey: serverID)
        } else {
            failures.removeAll()
        }
    }

    /// - Input: `path`; `projectRoot`.
    /// - Output: путь относительно корня или исходный путь.
    /// - What: срезает префикс корня для компактного показа.
    /// - Dependencies: нет.
    private func displayPath(_ path: String, projectRoot: String) -> String {
        let root = projectRoot.hasSuffix("/") ? projectRoot : projectRoot + "/"
        guard path.hasPrefix(root) else { return path }
        return String(path.dropFirst(root.count))
    }
}
