import Foundation
import MyCoderCore

/// Model-bound slash instructions are still handled only by explicit Send.
/// This decides the existing no-target hint without resolving a model or tool.
package enum ComposerInstructionPreparation {
    package enum Decision: Equatable {
        case needsTarget(BuiltInSlashCommand)
        case ready(String)
    }

    /// - Input: the already resolved instruction, parsed invocation and captured attachments.
    /// - Output: an unchanged instruction or the existing built-in target hint.
    /// - What: a custom template can be meaningful without an argument; the five
    ///   built-in instruction commands need an argument or an attachment.
    /// - Dependencies: SlashCommandExecutor and the current composer attachment values.
    package static func decide(instruction: String, builtIn: BuiltInSlashCommand?,
                               parsed: SlashCommandRegistry.ParsedCommand?, files: [FileInfo],
                               images: [ClipboardImage]) -> Decision {
        if let builtIn, parsed?.argument.isEmpty == true, files.isEmpty, images.isEmpty {
            return .needsTarget(builtIn)
        }
        return .ready(instruction)
    }
}

/// The existing explicit, ready and reserved composer-to-turn handoff.
/// Constructing it does not send; no provider, storage, route or tool is resolved here.
package struct ComposerTurnHandoff: Sendable {
    package let text: String
    package let files: [FileInfo]
    package let images: [ClipboardImage]
    package let sessionID: String?
    package let includeGuide: Bool?
    package let taskGuidance: ComposerTaskGuidanceCapture?

    package init(text: String, files: [FileInfo], images: [ClipboardImage],
                 sessionID: String?, includeGuide: Bool?,
                 taskGuidance: ComposerTaskGuidanceCapture? = nil) {
        self.text = text
        self.files = files
        self.images = images
        self.sessionID = sessionID
        self.includeGuide = includeGuide
        self.taskGuidance = taskGuidance?.matchesPayload(text: text, sessionID: sessionID,
            hasAttachments: !files.isEmpty || !images.isEmpty) == true ? taskGuidance : nil
    }

    /// - Input: the captured composer payload and the caller's existing turn delivery.
    /// - Output: whether delivery was reached, never a provider-success assertion.
    /// - What: pass unchanged arguments, attachments and the originating session;
    ///   a later visible chat is not a substitute for that session.
    /// - Dependencies: existing caller readiness, reservation and turn admission.
    @discardableResult
    package func deliver(using submit: (ComposerTurnHandoff) async -> Void) async -> Bool {
        guard !Task.isCancelled else { return false }
        await submit(self)
        return true
    }
}
