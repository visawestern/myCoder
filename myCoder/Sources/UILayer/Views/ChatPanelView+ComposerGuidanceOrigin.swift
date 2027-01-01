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

/// Actual human composer gesture entry. API and generated send paths keep
/// their existing explicit origin and cannot use this branch accidentally.
@MainActor
enum ComposerHumanSendAdmission {
    /// - Input: actual composer send/queue callback.
    /// - Output: the existing host result using the genuine composer origin.
    /// - What: keep one production entry for native click/submit and never infer origin from text.
    /// - Dependencies: ComposerSendProvenance.
    static func submit<Result>(_ send: (ComposerSendProvenance) -> Result) -> Result {
        send(.composerHuman)
    }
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
