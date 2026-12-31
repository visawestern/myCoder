import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Only an actual human gesture or explicitly attributed HTTP user request
/// may establish new advisory task ownership. A host can send generated text
/// via existing routes without impersonating a genuine task for guidance.
enum ComposerSendProvenance: Equatable, Sendable {
    case composerHuman, apiHuman, hostAutomatic

    var isHumanAuthored: Bool { self != .hostAutomatic }
}

extension ChatPanelView {
    /// - Input: exact host send origin, captured loading/plain flags and already selected predecessor.
    /// - Output: optional single-route or routed genuine-human advisory capture.
    /// - What: reject automatic text before capturing task owner, UUID or generated profile; keep existing queue and slash exclusions.
    /// - Dependencies: exact existing composer and routed capture methods.
    @MainActor func captureGuidanceForSend(origin: ComposerSendProvenance, wasLoading: Bool, isPlainRequest: Bool,
        predecessor: OrdinaryStoredHistoryScope?, prompt: String, files: [FileInfo], images: [ClipboardImage],
        sessionID: String?) -> (ordinary: ComposerTaskGuidanceCapture?, routed: RoutedComposerGuidanceCapture?) {
        guard origin.isHumanAuthored, !wasLoading, isPlainRequest else { return (nil, nil) }
        return (captureComposerTaskGuidance(predecessor: predecessor, prompt: prompt, files: files, images: images),
            captureRoutedComposerGuidance(predecessor: predecessor, prompt: prompt, files: files, images: images,
                sessionID: sessionID))
    }
}
