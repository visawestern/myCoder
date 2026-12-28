import Foundation
import SQLite
import MyCoderCore

extension DatabaseManager {
    /// - Input: an absolute macOS project root.
    /// - Output: only its system alias, preserving the exact suffix.
    /// - What: never collapse arbitrary symlinks, case, traversal or Unicode variants.
    /// - Dependencies: lexical path components only.
    static func systemAlias(of path: String) -> String? {
        guard !path.utf8.contains(0), path.utf8.count <= 4096,
              path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        if path.hasPrefix("/private/tmp/") || path.hasPrefix("/private/var/") {
            return String(path.dropFirst(8))
        }
        if path.hasPrefix("/tmp/") || path.hasPrefix("/var/") { return "/private" + path }
        return nil
    }

    /// - Input: workspace path or persisted project key.
    /// - Output: registry spelling shared by the tree, session and request.
    /// - What: exact owner wins even when both aliases have separate projects.
    /// - Dependencies: project primary key and canonical fallback for new roots.
    func registeredChatRoot(_ path: String) throws -> String {
        if let alternate = Self.systemAlias(of: path), let db,
           let stored = try db.scalar("""
               SELECT id FROM projects WHERE id IN (?, ?) AND path = id
               ORDER BY id = ? DESC LIMIT 1
               """, path, alternate, path) as? String { return stored }
        return ChatSession.normalizedPath(path)
    }

    /// - Input: the exact registered workspace and a known table suffix.
    /// - Output: a namespace candidate for the owner check.
    /// - What: the project writer may have used the other macOS system spelling.
    ///   Never cross into a second registered project or resolve user symlinks here.
    /// - Dependencies: current read transaction, registry and SQLite schema only.
    static func pointTable(_ db: Connection, root: String, base: String) throws -> String {
        let exact = ProjectTableNamespace.tableName(projectID: root, base: base)
        guard let alternate = systemAlias(of: root),
              try db.scalar("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", exact) == nil,
              try db.scalar("""
                SELECT 1 FROM projects WHERE id=? AND path=id
                  AND NOT EXISTS (SELECT 1 FROM projects WHERE id=? OR path=?)
                """, root, alternate, alternate) as? Int64 == 1 else { return exact }
        return ProjectTableNamespace.tableName(projectID: alternate, base: base)
    }

    /// - Input: prepared program database.
    /// - Output: previously split sessions linked to the sole exact registered root.
    /// - What: leave conflicting projects and all non-system aliases untouched.
    /// - Dependencies: indexed project IDs, exact session directory and project ID.
    func repairSystemChatRoots(on db: Connection) throws {
        try db.run("""
            UPDATE sessions SET project_id = directory
            WHERE (((directory GLOB '/private/tmp/*' OR directory GLOB '/private/var/*')
                     AND project_id = substr(directory, 9))
                OR ((directory GLOB '/tmp/*' OR directory GLOB '/var/*')
                     AND project_id = '/private' || directory))
              AND length(CAST(directory AS BLOB)) <= 4096 AND instr(directory, char(0)) = 0
              AND directory NOT GLOB '*/'
              AND directory NOT GLOB '*/../*' AND directory NOT GLOB '*/./*'
              AND directory NOT GLOB '*//*' AND directory NOT GLOB '*/..' AND directory NOT GLOB '*/.'
              AND EXISTS (SELECT 1 FROM projects WHERE id = sessions.directory AND path = id)
              AND NOT EXISTS (SELECT 1 FROM projects WHERE id = sessions.project_id OR path = sessions.project_id)
            """)
    }
}
