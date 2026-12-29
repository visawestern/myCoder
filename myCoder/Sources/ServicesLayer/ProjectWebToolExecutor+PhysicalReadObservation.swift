import Foundation
import MyCoderCore

extension ProjectWebToolExecutor {
    /// - Input: Typed outcome of the actual local text read, its call and URL.
    /// - Output: Exact unchanged tool result text.
    /// - What: Observe successful requested windows only. A range beyond EOF
    ///   is a failed request even after the underlying file was physically read.
    /// - Dependencies: TextReadOutcome, recordPhysicalLocalRead.
    func recordPhysicalTextRead(_ outcome: TextReadOutcome, call: WebToolCall, actualURL: URL) -> String {
        switch outcome {
        case .success(let text):
            return recordPhysicalLocalRead(text, tool: .readFile, call: call, actualURL: actualURL)
        case .offsetBeyondEnd(let text):
            return text
        }
    }

    /// Called only directly after the actual local filesystem success branch.
    /// This observation is of the read and returned bytes, not proof that
    /// the resource is still unchanged. Do not use it as current freshness.
    /// - Input: Exact completed local tool result, call and actual filesystem URL.
    /// - Output: Original unchanged result, with an optional host observation.
    /// - What: Emit only an admitted project-contained successful physical read, not resource freshness.
    /// - Dependencies: workerBoundaryDenial, WebToolProtocolEmulator.resolvedPath, OrdinaryPhysicalLocalReadObservation.
    func recordPhysicalLocalRead(_ result: String, tool: WebEmulatedTool,
                                 call: WebToolCall, actualURL: URL) -> String {
        guard let observer = physicalLocalReadObservation,
              !isProjectless, !planWorkspaceRedirect, !projectRoot.isEmpty,
              call.nativeMCPArguments == nil, untrustedSource(for: call) == nil,
              workerBoundaryDenial(tool: tool, call: call) == nil else { return result }
        // Recheck actual local path boundary byte-exactly. This does not claim
        // inode immutability against external symlink replacement races.
        let root = Data(WebToolProtocolEmulator.resolvedPath(projectRoot).utf8)
        let target = Data(WebToolProtocolEmulator.resolvedPath(actualURL.path).utf8)
        guard !root.isEmpty, target == root || target.starts(with: root + Data([47])),
              let observation = OrdinaryPhysicalLocalReadObservation(successfulPhysicalTool: tool,
                normalizedArguments: call.arguments, returnedText: result) else { return result }
        observer(observation)
        return result
    }
}
