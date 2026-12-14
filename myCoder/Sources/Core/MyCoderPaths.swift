import Foundation

/// Canonical myCoder filesystem identity.
/// App dir: `~/.mycoder`. В папках проектов служебных файлов нет
/// (директива владельца 2026-12-13: всё хранится в основной базе).
package enum MyCoderPaths {
    package static let appDirName = ".mycoder"
    package static let bundlePrefix = "com.mycoder"

    package static func appDir(homeDirectory: URL) -> URL {
        homeDirectory.appendingPathComponent(appDirName, isDirectory: true)
    }

    /// Legacy project registry file. Projects are stored in the global
    /// database now; this path is kept only so the one-time importer can read
    /// an older file and the full-storage reset can clean it up.
    package static func registryURL(homeDirectory: URL) -> URL {
        appDir(homeDirectory: homeDirectory).appendingPathComponent("projects.json")
    }

    package static func deletedBackupsDir(homeDirectory: URL) -> URL {
        appDir(homeDirectory: homeDirectory).appendingPathComponent("deleted-backups", isDirectory: true)
    }

    package static func logsDir(homeDirectory: URL) -> URL {
        appDir(homeDirectory: homeDirectory).appendingPathComponent("logs", isDirectory: true)
    }

    package static let globalDatabaseFilename = "mycoder.db"

    package static func globalDatabaseURL(homeDirectory: URL) -> URL {
        appDir(homeDirectory: homeDirectory).appendingPathComponent(globalDatabaseFilename)
    }

    // MARK: - Agent resources (skills / MCP / commands / plugins / sessions)

    package static func skillsDir(homeDirectory: URL) -> URL {
        appDir(homeDirectory: homeDirectory).appendingPathComponent("skills", isDirectory: true)
    }

    package static func skillDir(id: String, homeDirectory: URL) -> URL {
        skillsDir(homeDirectory: homeDirectory).appendingPathComponent(id, isDirectory: true)
    }

    package static func skillFile(id: String, homeDirectory: URL) -> URL {
        skillDir(id: id, homeDirectory: homeDirectory).appendingPathComponent("SKILL.md")
    }

    package static func mcpConfigURL(homeDirectory: URL) -> URL {
        appDir(homeDirectory: homeDirectory).appendingPathComponent("mcp.json")
    }

    package static let skillsRegistryRelativePath = ".mycoder/skills/registry.json"
    package static let mcpRegistryRelativePath = ".mycoder/mcp/registry.json"
    package static let lspRegistryRelativePath = ".mycoder/lsp/registry.json"

    /// JSON config of installed/enabled language servers (LSP). Mirrors how
    /// `mcp.json` stores MCP servers: id → {command, args, languages, disabled}.
    package static func lspConfigURL(homeDirectory: URL) -> URL {
        appDir(homeDirectory: homeDirectory).appendingPathComponent("lsp.json")
    }

    /// Persisted goals (ЦЕЛЬ) list: `~/.mycoder/goals.json`.
    package static func goalsURL(homeDirectory: URL) -> URL {
        appDir(homeDirectory: homeDirectory).appendingPathComponent("goals.json")
    }

    package static func commandsDir(homeDirectory: URL) -> URL {
        appDir(homeDirectory: homeDirectory).appendingPathComponent("commands", isDirectory: true)
    }

    package static func pluginsDir(homeDirectory: URL) -> URL {
        appDir(homeDirectory: homeDirectory).appendingPathComponent("plugins", isDirectory: true)
    }

    package static func logFile(name: String, homeDirectory: URL) -> URL {
        logsDir(homeDirectory: homeDirectory).appendingPathComponent(name)
    }

    /// True for the canonical app-data directory, so watchers, indexers and
    /// gitignore logic ignore it.
    package static func isAppDataPathComponent(_ component: String) -> Bool {
        component == appDirName
    }

    /// Indexer excludes: canonical app-data directory + generated/artifact
    /// directories. `defaultExcludes` must stay conservative (source dirs
    /// are never excluded), but media/voice runtimes and backup folders can
    /// be hundreds of GB and would make any baseline scan unbounded
    /// (observed: personalfairytales with 141 GB `.voice-runtime`).
    package static let defaultExcludes: [String] = [
        ".git", "node_modules", ".build", "DerivedData", ".mycoder",
        "dist", "build", ".next", ".venv", "venv", "__pycache__", ".idea", ".swiftpm",
        ".voice-runtime", ".voice-data", ".backups", ".codegraph",
        ".pytest_cache", ".mypy_cache", ".ruff_cache", ".repowise", ".DS_Store"
    ]

    package static func bundleKey(_ suffix: String) -> String {
        "\(bundlePrefix).\(suffix)"
    }

}
