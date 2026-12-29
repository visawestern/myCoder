import SwiftUI

/// The default nil admission leaves the old compaction path intact. The
/// installed ordinary full-history sender must pass an exact runtime capture
/// and check stale results before sending. These methods do not invent that
/// capability from a picker, model name, or visible feed.
extension ChatPanelView {
    /// - Input: captured actual direct route/session and optional installed admission.
    /// - Output: legacy behavior, bounded ordinary recovery, or stale refusal.
    /// - What: compare exact session, endpoint and model; no credential lookup.
    /// - Dependencies: OrdinaryCompactionLegacyGate and captured SendRoute.
    @MainActor
    package func ordinarySendCompactionDisposition(_ admission: OrdinaryCompactionLegacyGate.Admission?,
                                                    route: SendRoute?,
                                                    sessionID: String?) -> OrdinaryCompactionLegacyGate.Disposition {
        let value = OrdinaryCompactionLegacyGate.disposition(admission)
        guard value == .boundedOrdinaryRecovery else { return value }
        guard let capture = admission?.captured, let sessionID,
              Data(sessionID.utf8) == capture.sessionID,
              case .openAICompatible(let url, _, let model)? = route,
              Data(url.utf8) == capture.endpoint, Data(model.utf8) == capture.modelID
        else { return .staleOrdinaryAdmission }
        return .boundedOrdinaryRecovery
    }

    /// - Input: live model-picker event and explicitly installed current route receipt.
    /// - Output: legacy, new automatic path, or stale refusal.
    /// - What: model switch alone does not synthesize a full-history capability;
    ///   check the actual current visible session and selection without resolving keys.
    /// - Dependencies: OrdinaryCompactionLegacyGate and appState.
    @MainActor
    package func ordinaryModelSwitchCompactionDisposition(_ admission: OrdinaryCompactionLegacyGate.Admission?,
                                                           sessionID: String?,
                                                           newModel: String) -> OrdinaryCompactionLegacyGate.Disposition {
        let value = OrdinaryCompactionLegacyGate.disposition(admission)
        guard value == .boundedOrdinaryRecovery else { return value }
        guard let capture = admission?.captured, let sessionID,
              Data(sessionID.utf8) == capture.sessionID,
              appState.effectiveContextMode == .normal, appState.modelRoutingConfiguration.mode != .perRole,
              Data(newModel.utf8) == capture.modelID,
              Data(appState.effectiveSelectedModel().utf8) == capture.modelID,
              Data(appState.selectedProviderID.utf8) == capture.providerID else { return .staleOrdinaryAdmission }
        return .boundedOrdinaryRecovery
    }

    /// - Input: exact chat whose newly installed direct route owns compaction.
    /// - Output: cancels only a matching pending legacy compaction.
    /// - What: leave completed rollback evidence and unrelated chats alone.
    /// - Dependencies: stopRunningModelSwitchCompaction and exact session bytes.
    @MainActor
    package func stopSupersededLegacyCompaction(sessionID: String?) {
        guard let sessionID, let notice = appState.modelSwitchCompactionNotice,
              let owner = notice.sessionID, Data(owner.utf8) == Data(sessionID.utf8),
              notice.phase != .compacted else { return }
        stopRunningModelSwitchCompaction(clearNotice: true)
    }

    /// - Input: captured route/session plus optional installed actual complete-history/recovery admission.
    /// - Output: disposition the caller must check before allowing the send.
    /// - What: preserve legacy auto-compaction until actual ordinary recovery owns
    ///   this exact route. A stale installed admission must stop the send.
    /// - Dependencies: existing legacy history and usage policy.
    @MainActor
    @discardableResult
    package func autoCompactIfNeeded(route: SendRoute, sessionID: String?,
                                     ordinaryAdmission: OrdinaryCompactionLegacyGate.Admission? = nil)
        async -> OrdinaryCompactionLegacyGate.Disposition {
        let ordinary = ordinarySendCompactionDisposition(ordinaryAdmission, route: route, sessionID: sessionID)
        if ordinary != .legacyHandling {
            if ordinary == .boundedOrdinaryRecovery { stopSupersededLegacyCompaction(sessionID: sessionID) }
            return ordinary
        }
        guard supportsLocalHistoryCompaction(route) else { return .legacyHandling }
        let history = ConversationCompactionLogic.historyForModel(messageStore.messages(in: sessionID))
        guard !history.isEmpty else { return .legacyHandling }
        let usage = ContextBudgetLogic.usage(messages: history, limitTokens: selectedContextLimit)
        guard ConversationCompactionLogic.shouldAutoCompact(
            isPointContextEnabled: appState.isPointContextEnabled, usage: usage
        ) else { return .legacyHandling }
        await compactConversation(reason: "auto at \(usage.percent)%", sessionID: sessionID)
        return .legacyHandling
    }

    /// - Input: optional exact installed route admission, captured actual route and chat.
    /// - Output: disposition; a stale installed admission must stop the send.
    /// - What: the old model-switch wait remains for legacy. The matching new
    ///   ordinary path cancels only its own superseded automatic task instead.
    /// - Dependencies: ModelSwitchCompactionLogic.blocksSend and route gate.
    @MainActor
    @discardableResult
    package func awaitModelSwitchCompactionIfNeeded(
        ordinaryAdmission: OrdinaryCompactionLegacyGate.Admission? = nil,
        route: SendRoute? = nil, sessionID: String? = nil
    ) async -> OrdinaryCompactionLegacyGate.Disposition {
        let ordinary = ordinarySendCompactionDisposition(ordinaryAdmission, route: route, sessionID: sessionID)
        if ordinary != .legacyHandling {
            if ordinary == .boundedOrdinaryRecovery { stopSupersededLegacyCompaction(sessionID: sessionID) }
            return ordinary
        }
        guard let notice = appState.modelSwitchCompactionNotice,
              ModelSwitchCompactionLogic.blocksSend(phase: notice.phase) else { return .legacyHandling }
        await modelSwitchCompactionTask?.value
        return .legacyHandling
    }
}
