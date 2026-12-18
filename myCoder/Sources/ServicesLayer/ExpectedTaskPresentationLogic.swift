import Foundation

import MyCoderCore
import MyCoderStorage
/// How an expected task is shown: status label, icon, tint and a readable
/// reason. Pure, so the card's states are testable without SwiftUI.
package enum ExpectedTaskPresentationLogic {

    /// - Input: status
    /// - Output: localization key
    /// - What: maps each status to its label
    /// - Dependencies: AppLocalizationKey
    package static func labelKey(for status: ExpectedTask.Status) -> AppLocalizationKey {
        switch status {
        case .pending: return .locExpectedTaskPending
        case .assessing: return .locExpectedTaskAssessing
        case .runningParallel: return .locExpectedTaskParallel
        case .verifying: return .locExpectedTaskVerifying
        case .deferred: return .locExpectedTaskDeferred
        case .queuedInline: return .locExpectedTaskInline
        case .done: return .locExpectedTaskDone
        case .failed: return .locExpectedTaskFailed
        case .cancelled: return .locExpectedTaskCancelled
        case .interrupted: return .locExpectedTaskInterrupted
        }
    }

    /// - Input: status
    /// - Output: SF Symbol name
    /// - What: picture for the card
    /// - Dependencies: none
    package static func icon(for status: ExpectedTask.Status) -> String {
        switch status {
        case .pending: return "clock"
        case .assessing: return "brain.head.profile"
        case .runningParallel: return "person.2.fill"
        case .verifying: return "checkmark.shield"
        case .deferred: return "pause.circle"
        case .queuedInline: return "list.bullet"
        case .done: return "checkmark.circle.fill"
        case .failed: return "xmark.octagon.fill"
        case .cancelled: return "slash.circle"
        case .interrupted: return "bolt.slash"
        }
    }

    /// Semantic tone name; the view maps it to a palette colour.
    /// - Input: status
    /// - Output: semantic tone name
    /// - What: palette meaning resolved by the view
    /// - Dependencies: none
    package static func tone(for status: ExpectedTask.Status) -> String {
        switch status {
        case .pending, .assessing, .deferred: return "muted"
        case .runningParallel, .verifying: return "warning"
        case .queuedInline: return "brand"
        case .done: return "success"
        case .failed: return "error"
        case .cancelled, .interrupted: return "muted"
        }
    }

    /// One-line title: first line, capped, never empty.
    /// - Input: task
    /// - Output: one-line title
    /// - What: first non-empty line, capped at 80
    /// - Dependencies: none
    package static func title(for task: ExpectedTask) -> String {
        let firstLine = task.text
            .components(separatedBy: .newlines)
            .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
            ?? task.text
        let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 80 else { return trimmed.isEmpty ? "(empty)" : trimmed }
        return String(trimmed.prefix(79)) + "…"
    }

    /// Reason shown under the title, if any.
    /// - Input: task
    /// - Output: trimmed reason or nil
    /// - What: hides empty reasons
    /// - Dependencies: none
    package static func reasonText(for task: ExpectedTask) -> String? {
        guard let reason = task.reason?.trimmingCharacters(in: .whitespacesAndNewlines),
              !reason.isEmpty else { return nil }
        return reason
    }

    /// Files worth showing on the card: conflicts first, then targets.
    /// - Input: task
    /// - Output: compact file list or nil
    /// - What: conflicts first, then targets, +N suffix
    /// - Dependencies: none
    package static func filesText(for task: ExpectedTask) -> String? {
        let files = task.conflictFiles.isEmpty
            ? task.targetFiles.sorted()
            : task.conflictFiles.sorted()
        guard !files.isEmpty else { return nil }
        let head = files.prefix(3).joined(separator: ", ")
        return files.count > 3 ? "\(head) +\(files.count - 3)" : head
    }

    /// A task is actionable (cancel / open) until it is terminal.
    /// - Input: task
    /// - Output: Bool
    /// - What: non-terminal tasks can still be cancelled
    /// - Dependencies: ExpectedTask.isTerminal
    package static func isActionable(_ task: ExpectedTask) -> Bool {
        !task.isTerminal
    }
}
