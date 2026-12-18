import Foundation

import MyCoderCore
import MyCoderStorage
/// Decides whether a plan step may be marked done after the orchestrator's
/// read-only analysis. Two independent signals are required: the worker's own
/// `STATUS:` line and the verifier's `VERDICT:` line. Anything unparsed keeps
/// the step open.
package enum GoalStepVerificationLogic {

    package enum WorkerStatus: Equatable {
        case complete
        case incomplete(String)
        case unparsed
    }

    package enum Decision: Equatable {
        case stepDone(note: String)
        case keepOpen(note: String)
    }

    package static let maxNoteLength = 200

    ///   quotes), case-insensitively.
    /// - Input: the worker sub-agent's final text.
    /// - Output: its last self-reported status.
    /// - What: reads the LAST `STATUS:` marker (earlier mentions may be
    /// - Dependencies: text
    package static func workerStatus(from text: String) -> WorkerStatus {
        // Та же дисциплина строк, что у вердикта (F-GO-9): последняя строка
        // с STATUS:, первый маркер внутри неё, индексы только в своей строке.
        guard let line = text.components(separatedBy: "\n")
            .last(where: { $0.range(of: "STATUS:", options: .caseInsensitive) != nil }),
              let range = line.range(of: "STATUS:", options: .caseInsensitive) else {
            return .unparsed
        }
        let segment = String(line[range.upperBound...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let upperSegment = segment.uppercased()
        if upperSegment.hasPrefix("COMPLETE") { return .complete }
        if upperSegment.hasPrefix("INCOMPLETE") {
            let reason = segment
                .dropFirst("INCOMPLETE".count)
                .trimmingCharacters(in: CharacterSet(charactersIn: ": ").union(.whitespacesAndNewlines))
            return .incomplete(String(reason.prefix(maxNoteLength)))
        }
        return .unparsed
    }

    ///   passes; every other combination keeps the step open with a reason.
    /// - Input: worker and verifier final texts.
    /// - Output: whether the step is done, with a short note.
    /// - What: done only when the worker claims complete AND the verifier
    /// - Dependencies: workerStatus, ExpectedTaskVerificationLogic.verdict
    package static func decision(workerText: String, verifierText: String) -> Decision {
        switch workerStatus(from: workerText) {
        case .incomplete(let reason):
            return .keepOpen(note: reason.isEmpty ? "the step is not complete" : reason)
        case .unparsed:
            return .keepOpen(note: "the worker did not report a status")
        case .complete:
            switch ExpectedTaskVerificationLogic.verdict(from: verifierText) {
            case .pass:
                return .stepDone(note: "verified complete")
            case .fail(let reason):
                return .keepOpen(note: reason)
            }
        }
    }

    /// Prompt for the read-only worker that analyses one plan step.
    /// - Input: goal title, step title
    /// - Output: prompt
    /// - What: read-only completion check with a STATUS marker
    /// - Dependencies: none
    package static func workerPrompt(goalTitle: String, stepTitle: String) -> String {
        """
        You are analysing one step of a goal in a coding repository.
        Goal: \(goalTitle)
        Step: \(stepTitle)

        Work read-only: inspect the files, do not modify anything. Determine \
        whether this step is already fully done in the repository as it is. \
        If it is not, say exactly what remains, with file names.
        Finish with exactly one line:
        `STATUS: COMPLETE` or `STATUS: INCOMPLETE: <what remains>`
        """
    }

    /// Prompt for the independent verifier of the worker's claim.
    /// - Input: goal title, step title, worker report
    /// - Output: prompt
    /// - What: independent check with a VERDICT marker
    /// - Dependencies: none
    package static func verifierPrompt(goalTitle: String,
                               stepTitle: String,
                               workerReport: String) -> String {
        """
        Independently verify the claim below against the repository files \
        (read-only). Do not trust the report.
        Goal: \(goalTitle)
        Step: \(stepTitle)

        Claim:
        \(workerReport.prefix(4_000))

        Finish with exactly one line:
        `VERDICT: PASS` or `VERDICT: FAIL: <reason>`
        """
    }
}
