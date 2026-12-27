import SwiftUI
import MyCoderServices

extension ChatPanelView {
    /// - Input: actual panel owner/current chat. - Output: exact ordinary base scope or nil.
    /// - What: never substitutes a global window or remembered chat ID.
    /// - Dependencies: existing structural display scope and hydration visit.
    private var ordinaryPrependBaseScope: PassiveOrdinaryPrependRuntime.Geometry.Scope? {
        guard let scope = passiveStructuralRuntime.scope,
              messageStore.currentSessionID?.utf8.elementsEqual(scope.owner.chatID.utf8) == true,
              scope.projectRoot.utf8.elementsEqual(appState.toolWorkingDirectory.utf8),
              scope.hydrationVisitID == messageStore.partsHydrationVisitID else { return nil }
        return .init(owner: scope.owner, projectRoot: scope.projectRoot, hydrationVisitID: scope.hydrationVisitID)
    }

    /// - Input: actual already projected canonical feed and possible structural stamp.
    /// - Output: ordinary bounded eager geometry publication only, never a row subset.
    /// - What: one controller/document marker; lazy/active/structural paths stay original.
    /// - Dependencies: current feed scope and passive ordinary runtime.
    package func ordinaryPrependPresentation(canonical: ChatFeedSnapshot,
                                             structuralStamp: StructuralStamp?) -> PassiveOrdinaryPrependRuntime.Publication? {
        guard structuralStamp == nil, let base = ordinaryPrependBaseScope,
              messageStore.visibleWindowStart != nil, messageStore.visibleUsesEagerFeedStack,
              !visibleSessionIsStreaming,
              !messageStore.messages.isEmpty, messageStore.messages.count <= PassiveOrdinaryPrependGeometryLedger.maximumRows,
              canonical.count <= PassiveOrdinaryPrependGeometryLedger.maximumRows,
              messageStore.hasMoreMessages || passiveOrdinaryPrepend.hasPendingPage || passiveOrdinaryPrepend.hasOwnedLegacyRowLease else {
            passiveOrdinaryPrepend.suspend()
            return nil
        }
        return passiveOrdinaryPrepend.stageBody(baseScope: base, sourceRevision: passiveStructuralRuntime.sourceRevision,
            rawIDs: messageStore.messages.map(\.id), displayedIDs: canonical.messages.map(\.id))
    }

    /// - Input: actual existing publisher's previous/new UI revision. - Output: bounded local source fence.
    /// - What: ordinary publisher changes remeasure or cancel, no data operations or new read.
    /// - Dependencies: current panel identity and ordinary runtime.
    package func ordinaryPrependSourceChanged(previousRevision: UUID, revision: UUID) {
        guard let base = ordinaryPrependBaseScope else {
            passiveOrdinaryPrepend.suspend()
            passiveLazyPrepend.suspend()
            return
        }
        passiveOrdinaryPrepend.sourceChanged(baseScope: base, previousRevision: previousRevision, revision: revision)
        passiveLazyPrepend.sourceChanged(baseScope: base, previousRevision: previousRevision, revision: revision)
    }

    /// - Input: the actual canonical lazy feed and its current owner.
    /// - Output: local materialized-row scope only; never changes displayed IDs.
    /// - What: admit ordinary local lazy history, not active generation or structural filtering.
    /// - Dependencies: existing exact panel scope and native remount ledger.
    package func lazyPrependPresentation(canonical: ChatFeedSnapshot, presented: ChatFeedSnapshot,
                                         structuralStamp: StructuralStamp?) -> PassiveLazyPrependRuntime.Publication? {
        guard structuralStamp == nil, let base = ordinaryPrependBaseScope,
              messageStore.visibleWindowStart != nil, !messageStore.visibleUsesEagerFeedStack,
              !visibleSessionIsStreaming, !messageStore.messages.isEmpty,
              messageStore.hasMoreMessages || passiveLazyPrepend.hasPendingPage || passiveLazyStructural.hasState else {
            passiveLazyPrepend.suspend()
            passiveLazyStructural.discard(native: passiveLazyPrepend)
            return nil
        }
        let publication = passiveLazyPrepend.stageBody(scope: base, sourceRevision: passiveStructuralRuntime.sourceRevision,
            rawIDs: messageStore.messages.map(\.id), displayedIDs: presented.messages.map(\.id),
            ledger: passiveScrollRemountLedger, structuralWindow: passiveLazyStructural.window,
            scrollHandle: inlineHistory.handle(scene: base.owner.windowID, bridge: chatScrollBridge))
        recordLazyStructuralPublication(publication)
        return publication
    }
}
