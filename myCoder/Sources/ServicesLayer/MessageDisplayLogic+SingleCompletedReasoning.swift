import MyCoderCore

extension MessageDisplayLogic {
    /// - Input: displayed source rows in their existing stable order.
    /// - Output: true only when every assistant is a completed visible
    ///   text/reasoning reply and no turn can consolidate multiple replies.
    /// - What: the original merge/fold/filter cannot change a visible reply;
    ///   with one assistant per turn there is no reasoning relocation either.
    ///   Any uncertain shape keeps the full original display pipeline.
    /// - Dependencies: original completed passive row guard and user boundaries.
    static func isUnchangedSingleCompletedReasoningFeed(_ messages: [Message]) -> Bool {
        var sawAssistant = false
        for message in messages {
            switch message.role {
            case .user:
                sawAssistant = false
            case .system:
                continue
            case .assistant:
                guard !sawAssistant, isUnchangedCompletedDisplayRow(message, allowReasoning: true) else { return false }
                sawAssistant = true
            }
        }
        return true
    }
}
