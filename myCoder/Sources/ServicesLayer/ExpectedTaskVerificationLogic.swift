import Foundation

import MyCoderCore
import MyCoderStorage
/// How a parallel sub-agent result is checked before its task counts as done.
/// The verifier is a separate read-only sub-agent; its answer must end with a
/// machine-readable verdict, and anything unparsable is a failure (the commit
/// gate must never open on a guess).
package enum VerificationVerdict: Equatable {
    case pass
    case fail(String)
}

package enum ExpectedTaskVerificationLogic {

    package static let maxReasonLength = 200

    ///   quotes), case-insensitively; `PASS` wins only in that segment.
    /// - Input: the verifier sub-agent's final text.
    /// - Output: pass, fail(reason) or fail(unparsed).
    /// - What: reads the LAST `VERDICT:` marker (earlier mentions may be
    /// - Dependencies: text
    package static func verdict(from text: String) -> VerificationVerdict {
        // Маркер читаем из ПОСЛЕДНЕЙ строки, содержащей VERDICT:, и первый
        // маркер внутри неё (F-ET-12): верификатор, процитировавший
        // «VERDICT: PASS» исполнителя в своём FAIL, раньше читался как pass.
        // Индексы не пересекают строки — каждый поиск в своей строке.
        guard let line = text.components(separatedBy: "\n")
            .last(where: { $0.range(of: "VERDICT:", options: .caseInsensitive) != nil }),
              let range = line.range(of: "VERDICT:", options: .caseInsensitive) else {
            return .fail("no verdict in the verifier answer")
        }
        let segment = String(line[range.upperBound...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let upperSegment = segment.uppercased()
        if upperSegment == "PASS" { return .pass }
        if upperSegment.hasPrefix("FAIL") {
            let reason = segment
                .dropFirst(4)
                .trimmingCharacters(in: CharacterSet(charactersIn: ": ").union(.whitespacesAndNewlines))
            return .fail(String(reason.prefix(maxReasonLength)))
        }
        return .fail("unparsed verdict: \(segment.prefix(maxReasonLength))")
    }

    /// Prompt for the verifier sub-agent: independent check of the claimed result.
    /// - Input: task, result
    /// - Output: prompt
    /// - What: independent check with a machine verdict
    /// - Dependencies: task
    package static func verificationPrompt(task: ExpectedTask, result: String, assignment: String? = nil) -> String {
        """
        Independently verify this task result. Task: \(assignment ?? task.text)
        The executor claims:
        \(result.prefix(4_000))

        Check the claims against the actual repository files (read-only). \
        Do not trust the report. Finish with exactly one line: \
        `VERDICT: PASS` or `VERDICT: FAIL: <reason>`.
        """
    }
}
