import Foundation
import MyCoderCore

extension ProjectWebToolExecutor {
    /// - Input: Typed outcome of the actual local text read, its call and URL.
    /// - Output: Exact unchanged tool result text.
    /// - What: Observe exactly one typed requested-read outcome. A range beyond
    ///   EOF is a failed request even after the underlying file was physically read.
    /// - Dependencies: TextReadOutcome, recordPhysicalLocalRead, recordPhysicalWindowFailure.
    func recordPhysicalTextRead(_ outcome: TextReadOutcome, call: WebToolCall, actualURL: URL) -> String {
        switch outcome {
        case .success(let text):
            return recordPhysicalLocalRead(text, tool: .readFile, call: call, actualURL: actualURL)
        case .offsetBeyondEnd(let text, let offset, let actualLineCount):
            return recordPhysicalWindowFailure(text, call: call, actualURL: actualURL,
                                               offset: offset, actualLineCount: actualLineCount)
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
              canObservePhysicalLocalRead(tool: tool, call: call, actualURL: actualURL),
              let observation = OrdinaryPhysicalLocalReadObservation(successfulPhysicalTool: tool,
                normalizedArguments: call.arguments, returnedText: result) else { return result }
        observer(observation)
        return result
    }

    /// - Input: Exact existing local error text, admitted read and actually caught I/O error.
    /// - Output: Original unchanged text, with an optional bounded host failure fact.
    /// - What: Do not classify provider text, approval refusal, image/virtual read, or cancellation.
    /// - Dependencies: canObservePhysicalLocalRead, OrdinaryPhysicalLocalReadFailureObservation.failedIO.
    func recordPhysicalLocalReadFailure(_ result: String, tool: WebEmulatedTool, call: WebToolCall,
                                        actualURL: URL, error: any Error) -> String {
        guard let observer = physicalLocalReadFailureObservation, !Task.isCancelled,
              canObservePhysicalLocalRead(tool: tool, call: call, actualURL: actualURL),
              let observation = OrdinaryPhysicalLocalReadFailureObservation.failedIO(tool: tool,
                normalizedArguments: call.arguments, error: error, returnedText: result) else { return result }
        observer(observation)
        return result
    }

    /// - Input: Exact returned failed-window text, admitted file and actual typed line bounds.
    /// - Output: Unchanged text and optional deterministic window-failure observation.
    /// - What: Preserve the explicit requested offset and read line count; never parse error prose.
    /// - Dependencies: canObservePhysicalLocalRead, OrdinaryPhysicalLocalReadFailureObservation.failedWindow.
    private func recordPhysicalWindowFailure(_ result: String, call: WebToolCall, actualURL: URL,
                                             offset: Int, actualLineCount: Int) -> String {
        guard let observer = physicalLocalReadFailureObservation, !Task.isCancelled,
              canObservePhysicalLocalRead(tool: .readFile, call: call, actualURL: actualURL),
              let observation = OrdinaryPhysicalLocalReadFailureObservation.failedWindow(
                normalizedArguments: call.arguments, offset: offset,
                actualLineCount: actualLineCount, returnedText: result) else { return result }
        observer(observation)
        return result
    }

    /// - Input: Actual dispatch call, canonical tool and filesystem URL.
    /// - Output: Whether this already-admitted local read is eligible for host observations.
    /// - What: Share the unchanged project/worker/source gate for positive and negative observations;
    ///   no access grant or inode-freshness proof against external symlink replacement.
    /// - Dependencies: workerBoundaryDenial, untrustedSource, resolvedPath.
    private func canObservePhysicalLocalRead(tool: WebEmulatedTool, call: WebToolCall, actualURL: URL) -> Bool {
        guard !isProjectless, !planWorkspaceRedirect, !projectRoot.isEmpty,
              call.nativeMCPArguments == nil, untrustedSource(for: call) == nil,
              workerBoundaryDenial(tool: tool, call: call) == nil else { return false }
        let root = Data(WebToolProtocolEmulator.resolvedPath(projectRoot).utf8)
        let target = Data(WebToolProtocolEmulator.resolvedPath(actualURL.path).utf8)
        return !root.isEmpty && (target == root || target.starts(with: root + Data([47])))
    }
}
