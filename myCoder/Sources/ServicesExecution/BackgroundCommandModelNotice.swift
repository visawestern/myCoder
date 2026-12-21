import MyCoderCore

extension BackgroundCommandLogic {
    /// - Input: completion snapshot already selected for this conversation.
    /// - Output: the Direct model notice with explicitly marked process output.
    /// - What: keeps the wire role, task id and existing bounded result; the
    ///   terminal capture and timeline entry are not changed.
    /// - Dependencies: `renderResult`, `UntrustedToolOutput.wrap`.
    package static func modelCompletionMessage(for task: BackgroundCommandTask) -> DirectChatMessage {
        let rendered = renderResult(output: task.output, exitCode: task.exitCode ?? -1)
        return DirectChatMessage(
            role: "user",
            content: "[background result id=\(task.id)]\n"
                + UntrustedToolOutput.wrap(rendered, source: UntrustedToolOutput.backgroundSource))
    }
}
