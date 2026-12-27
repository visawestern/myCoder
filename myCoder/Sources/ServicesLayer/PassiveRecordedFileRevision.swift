import Foundation
import MyCoderCore
import MyCoderStorage

/// A historical comparison with an immutable local commit. Matching content
/// does not identify whoever made the commit or establish publication.
package struct PassiveRecordedFileRevision: Equatable, Sendable {
    package let commit: String
    package let committedUTC: String
    package let paths: [String]

    private struct Candidate {
        let path: String
        let change: PassiveRecordedFileChange
        let latest: Date
    }

    /// - Input: at most 50 already authorized rows for a single chat.
    /// - Output: whether the local comparison button can be offered.
    /// - What: require complete recorded coverage and an unambiguous transition for at least one path.
    /// - Dependencies: existing recorded journal metadata only.
    package static func canCompare(_ journal: PassiveRecordedFileJournal) -> Bool {
        !candidates(in: journal).isEmpty
    }

    /// - Input: snapshot explicitly selected for a local comparison.
    /// - Output: exact Git matches, including a possible empty result, or nil if uncertain.
    /// - What: compare only eligible recorded paths. A changing HEAD invalidates the read.
    /// - Dependencies: local Git metadata, without network or worktree mutations.
    package static func compare(_ journal: PassiveRecordedFileJournal) async -> Self? {
        let eligible = candidates(in: journal)
        guard !eligible.isEmpty, !Task.isCancelled else { return nil }
        let root = journal.scope.projectRoot
        let directory = URL(fileURLWithPath: root, isDirectory: true).resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(".git").path),
              let location = git(["rev-parse", "--show-toplevel", "--is-shallow-repository"], in: root),
              sameRepository(location, as: directory),
              let head = git(["rev-list", "-1", "--parents", "--timestamp", "HEAD"], in: root),
              let revision = Revision(line: head) else { return nil }
        let paths = eligible.map(\.path)
        let arguments = ["diff-tree", "--root", "--no-commit-id", "-r", "-z", "--no-renames",
                         "--no-ext-diff", "--no-textconv", "--raw", "--abbrev=40", revision.id, "--"]
        guard let raw = git(arguments + paths, in: root), let transitions = parse(raw),
              git(["rev-parse", "--verify", "HEAD"], in: root) == revision.id + "\n" else { return nil }
        let matches = eligible.filter { candidate in
            candidate.latest <= revision.date && transitions[Data(candidate.path.utf8)] == candidate.change
        }
        return Self(commit: revision.id, committedUTC: Date.ISO8601FormatStyle(timeZone: .gmt).format(revision.date),
                    paths: matches.map(\.path))
    }

    /// - Input: Git's physical worktree path, shallow status and selected directory.
    /// - Output: true only for the same resolved repository and a complete history.
    /// - What: normalize both paths since macOS exposes /private/var as /var to Foundation.
    /// - Dependencies: Git rev-parse and Foundation URL resolution.
    private static func sameRepository(_ location: String, as directory: URL) -> Bool {
        let fields = location.split(separator: "\n", omittingEmptySubsequences: false)
        guard fields.count == 3, fields[1] == "false", fields[2].isEmpty, fields[0].hasPrefix("/"),
              !fields[0].contains("\u{fffd}") else { return false }
        let actual = URL(fileURLWithPath: String(fields[0]), isDirectory: true).resolvingSymlinksInPath()
        return actual.path.utf8.elementsEqual(directory.path.utf8)
    }

    /// - Input: a journal in descending insertion order.
    /// - Output: bounded set of unique relative paths and their recorded byte transitions.
    /// - What: a chain must be uninterrupted, non-circular and owned by this chat.
    /// - Dependencies: raw byte path keys, validated storage rows.
    private static func candidates(in journal: PassiveRecordedFileJournal) -> [Candidate] {
        // Missing records could belong to an otherwise continuous visible path.
        // Do not present a complete local revision comparison for a partial receipt.
        guard !journal.hasEarlierRecords, !journal.hasOmittedPaths, journal.rows.count <= 50 else { return [] }
        let byPath = Dictionary(grouping: journal.rows) { Data($0.displayPath.utf8) }
        return journal.rows.compactMap { row in
            let path = row.displayPath
            guard path.utf8.count <= 4_096, !path.contains("\u{fffd}"), !path.utf8.contains(0),
                  path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
                      !$0.isEmpty && $0 != "." && $0 != ".." && $0.lowercased() != ".git"
                  }),
                  let rows = byPath[Data(path.utf8)], rows.first?.id == row.id else { return nil }
            return candidate(path: path, rows: rows)
        }
    }

    /// - Input: rows for one exact path, newest first.
    /// - Output: complete before/after pair and last observed write date, or nil.
    /// - What: reject gaps, repeated states, missing source messages, and already undone edits.
    /// - Dependencies: source association and ISO timestamp supplied by the journal.
    private static func candidate(path: String, rows: [PassiveRecordedFileJournal.Row]) -> Candidate? {
        var seen = Set<String>()
        var transition: PassiveRecordedFileChange?
        var latest: Date?
        for row in rows.reversed() {
            guard let change = row.change, row.messageID != nil, row.storedUndoFlag == true,
                  !change.isCreation || row.operation != .edit,
                  let raw = row.recordedUTC, let date = try? Date(raw, strategy: .iso8601), // best-effort: invalid time cannot support comparison.
                  latest.map({ $0 <= date }) ?? true else { return nil }
            if let previous = transition {
                guard previous.after == change.before else { return nil }
            } else {
                seen.insert(change.before)
            }
            guard seen.insert(change.after).inserted else { return nil }
            transition = PassiveRecordedFileChange(before: transition?.before ?? change.before, after: change.after)
            latest = date
        }
        guard let transition, let latest else { return nil }
        return Candidate(path: path, change: transition, latest: latest)
    }

    private struct Revision {
        let id: String
        let date: Date

        init?(line: String) {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
            guard (2...3).contains(parts.count), let seconds = Int64(parts[0]),
                  (0...253_402_300_799).contains(seconds),
                  parts.dropFirst().allSatisfy(PassiveRecordedFileChange.isObjectID) else { return nil }
            id = parts[1]
            date = Date(timeIntervalSince1970: TimeInterval(seconds))
        }
    }

    /// - Input: raw NUL-delimited Git changes with renames disabled.
    /// - Output: exact path bytes mapped to regular-file additions and modifications.
    /// - What: reject malformed output, duplicate keys and uncertain decoding. Ignore links and submodules.
    /// - Dependencies: git diff-tree --raw -z --abbrev=40.
    private static func parse(_ raw: String) -> [Data: PassiveRecordedFileChange]? {
        guard !raw.contains("\u{fffd}") else { return nil }
        if raw.isEmpty { return [:] }
        let fields = raw.split(separator: "\0", omittingEmptySubsequences: false)
        guard fields.last?.isEmpty == true, fields.count % 2 == 1 else { return nil }
        var records: [Data: PassiveRecordedFileChange] = [:]
        var seen = Set<Data>()
        for i in stride(from: 0, to: fields.count - 1, by: 2) {
            let item = fields[i].split(separator: " ").map(String.init)
            let key = Data(fields[i + 1].utf8)
            guard !key.isEmpty, seen.insert(key).inserted, item.count == 5 else { return nil }
            guard ["100644", "100755"].contains(item[1]),
                  let change = PassiveRecordedFileChange(before: item[2], after: item[3]) else { continue }
            if change.isCreation {
                guard item[0] == ":000000", item[4] == "A" else { continue }
            } else {
                guard [":100644", ":100755"].contains(item[0]), item[4] == "M" else { continue }
            }
            records[key] = change
        }
        return records
    }

    /// - Input: fixed read-only Git plumbing command and selected project root.
    /// - Output: bounded standard output only after a successful, complete read.
    /// - What: isolate repository selection, reject fetches and prevent pathspec expansion.
    /// - Dependencies: BoundedProcessRunner and system Git, without a shell.
    private static func git(_ arguments: [String], in root: String) -> String? {
        guard !Task.isCancelled else { return nil }
        let base = ["-i", "PATH=/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null",
                    "GIT_OPTIONAL_LOCKS=0", "GIT_ALLOW_PROTOCOL=", "GIT_NO_LAZY_FETCH=1", "GIT_TERMINAL_PROMPT=0",
                    "GIT_NO_REPLACE_OBJECTS=1", "/usr/bin/git", "--no-pager", "--literal-pathspecs",
                    "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null"]
        let result = BoundedProcessRunner.run(executable: "/usr/bin/env", arguments: base + arguments,
                                              workingDirectory: root, timeout: 4)
        guard !Task.isCancelled, result.exitCode == 0, result.launchError == nil,
              !result.timedOut, !result.truncated else { return nil }
        return result.stdout
    }
}
