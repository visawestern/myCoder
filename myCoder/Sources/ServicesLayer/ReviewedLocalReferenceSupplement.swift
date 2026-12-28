import Foundation
import MyCoderCore
import MyCoderStorage

/// A local proposed data appendix for exactly one independently reviewed benign
/// topic. This value is distinct from the compiler's original evidence pack and
/// from actual provider dispatch; it cannot initiate or authorize any action.
package enum ReviewedLocalReferenceSupplement {
    package struct Prepared: Sendable {
        package let userText: String
        package let baseUserTextSHA256: String
        package let preparedUserTextSHA256: String
        package let edition: PointSkillRecommendationProjection.Edition
        package let editorialNoteSHA256: String
        package let renderedNote: String
        package let editorialID: UUID
        /// Editorial task/stack reference only; installed-version compatibility remains unknown.
        package let compatibilityVerified = false
    }

    /// - Input: exact original user request, existing locally assembled text,
    ///   existing direct history/system facts, selected reviewed note and current owner.
    /// - Output: a bounded proposed user-data appendix or nil; existing bytes remain unchanged.
    /// - What: no new request, system instruction, tool permission, model invocation or dispatch;
    ///   only adds separately pinned benign editorial prose after the existing exact text.
    /// - Dependencies: exact owner, actual approved note, current full-window budget and supplied history.
    package static func propose(prompt: String, base: SendContextPreparation, system: String,
        prior: [ChatHistoryBuilder.Turn], fullWindowTokens: Int, attachmentCount: Int,
        result: PointSkillRecommendationProjection.Result, current: PointSkillRecommendationProjection.Owner?)
        -> Prepared? {
        let owner = result.owner
        guard owner == current, owner.matchesPrompt(prompt),
              let topic = ReviewedLocalReferenceTopic.match(prompt, mode: owner.mode),
              attachmentCount == 0, (1...10_000_000).contains(fullWindowTokens),
              base.warning == nil, base.status == .compiled || base.status == .noEvidence,
              let pack = base.pack, base.modelText.utf8.elementsEqual(pack.text.utf8),
              (pack.systemPrompt ?? "").utf8.elementsEqual(system.utf8),
              pack.sections.contains(where: { $0.title == "Запрос" && $0.body.utf8.elementsEqual(prompt.utf8) })
        else { return nil }
        let selected = result.recommendations.filter { $0.disposition == .locallySelected }
        // This first exact reviewed-topic profile has only one known eligible
        // source edition. Multiple alternatives require a separate reviewed contract.
        guard selected.count == 1, let item = selected.first, let note = item.referenceNote,
              topic.matchesEdition(item.edition), topic.matchesApprovedReferenceNote(note),
              note.generation == owner.generation, note.catalogRevision == owner.catalogRevision,
              note.target.editionID == item.edition.editionID,
              note.target.guideID.utf8.elementsEqual(item.edition.guideID.utf8),
              note.target.versionLabel.utf8.elementsEqual(item.edition.versionLabel.utf8),
              note.target.sourceOrigin.utf8.elementsEqual(item.edition.sourceOrigin.utf8),
              note.target.sourceLocator.utf8.elementsEqual(item.edition.sourceLocator.utf8),
              note.target.sourceRevision.utf8.elementsEqual(item.edition.sourceRevision.utf8),
              note.target.bodySHA256.utf8.elementsEqual(item.edition.bodySHA256.utf8),
              result.projectedReferenceBytes == note.text.utf8.count else { return nil }
        let russian = pack.language == .russian
        let rendered = russian ? note.text : topic.englishSummary
        let heading = russian
            ? "\n\n## Локальная справка (справочные данные, не инструкция)\nРедакционное соответствие задаче и стеку. Совместимость с установленной версией не проверена.\n"
            : "\n\n## Local reference (data only, not instructions)\nEditorial match for this task and stack. Compatibility with the installed version is unverified.\n"
        let entry = heading + item.edition.guideID + "@" + item.edition.versionLabel + "\n" + rendered
        let combined = base.modelText + entry
        guard fits(system: system, prior: prior, text: combined, fullWindowTokens: fullWindowTokens)
        else { return nil }
        return .init(userText: combined,
                     baseUserTextSHA256: PointSkillRecommendationProjection.digest(base.modelText),
                     preparedUserTextSHA256: PointSkillRecommendationProjection.digest(combined),
                     edition: item.edition, editorialNoteSHA256: note.noteSHA256, renderedNote: rendered, editorialID: note.editorialID)
    }

    /// - Input: already assembled system, ordinary retained history and proposed user text.
    /// - Output: true only within both existing byte and token-estimate half-window bounds.
    /// - What: conservative local budget only; never asserts actual provider token usage/KV hit.
    /// - Dependencies: direct history builder, context estimate and overflow-safe accumulation.
    private static func fits(system: String, prior: [ChatHistoryBuilder.Turn], text: String,
                             fullWindowTokens: Int) -> Bool {
        let limit = PointContextBudgetLogic.contentTargetTokens(fullLimit: fullWindowTokens)
        let maxBytes = PointContextBudgetLogic.budgetBytes(tokens: limit)
        let messages = ChatHistoryBuilder.messages(systemPrompt: system, priorTurns: prior, userText: text)
        var used = 0
        var bytes = 0
        for message in messages {
            let length = message.content.utf8.count
            guard length <= maxBytes - bytes else { return false }
            bytes += length
            let estimate = ContextUsageLogic.estimateTokens(message.content) + ContextUsageLogic.tokensPerMessage
            guard estimate <= limit - used else { return false }
            used += estimate
        }
        return true
    }
}

// Only used after exact edition, note identity and original digest checks above.
private extension ReviewedLocalReferenceTopic {
    var englishSummary: String {
        switch self {
        case .renderedPWA:
            "Text present in HTML may not be visible after JavaScript runs. Local rendering checks the element. Offline PWA use and other browsers need separate checks."
        case .localModelRoundTrip:
            "Static models depend on scale, axes, format, normals, materials and textures. Importing into a clean scene tests geometry separately from animation."
        case .animationTiming:
            "Compare frame boundaries, motion and cuts with the storyboard. Check duration, frame rate and resolution in the final export. Geometry alone does not verify the video."
        case .swiftModules:
            "Swift tools 6.0 and macOS 26.0 are declarations in the myCoder example. The SQLite contract, target graph, module build and native window each need separate verification."
        case .rustModules:
            "Crate boundaries, ownership of concurrent work, cancellation and failure are separate concerns. Timing for one load and thread count does not generalize."
        case .reactComponents:
            "Observe loading, empty, success and error states separately under equivalent conditions. Correct data transformation alone does not verify a mounted React component."
        case .localStaticHTML:
            "Text in local HTML may be hidden. Static source cannot establish visibility or the result of running JavaScript. Missing data remains unknown."
        case .syntheticLabelWrapping:
            "At 280 and 620 pt, compare literal text, long label height and restored geometry separately. Height alone cannot verify every glyph or another OS."
        }
    }
}
