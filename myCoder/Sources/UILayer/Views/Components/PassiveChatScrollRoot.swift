import SwiftUI
import MyCoderServices

/// The ordinary chat's passive native scroll root. A static builder retains
/// the same ScrollView/document/modifier hierarchy without a new view identity
/// or an alternative reader. The callers own the feed and all existing callbacks.
package enum PassiveChatScrollRoot {
    /// - Input: current feed's exact native scene/geometry and the caller's existing signals.
    /// - Output: the original scroll document, marker, extent and one-shot native scroll signals.
    /// - What: share the ordinary passive surface without constructing AppState or dispatching actions.
    /// - Dependencies: ChatScrollProbe, PassiveChatRemountMarker, ChatScrollSystemSignals.
    @MainActor
    package static func make<Feed: View>(
        presentation: ChatScrollPresentationCallbacks?,
        ledger: PassiveChatRemountLedger,
        scope: PassiveChatRemountLedger.Scope?,
        geometryStamp: PassiveEagerRevealAnchorController.Stamp?,
        revealController: PassiveEagerRevealAnchorController?,
        viewportHeight: Binding<CGFloat>,
        allowsInitialTailPlacement: Bool,
        viewportTransition: () -> (() -> Void)?,
        onUserScroll: (() -> Void)?,
        onUserScrollSettled: (() -> Void)?,
        @ViewBuilder feed: () -> Feed
    ) -> some View {
        ScrollView {
            feed()
                // The owned probe is inside the actual scroll document and
                // outside all lazy rows, not tied to the bottom sentinel.
                .background {
                    if let presentation { ChatScrollProbe(presentation: presentation).frame(width: 0, height: 0) }
                }
                .background(PassiveChatRemountMarker(ledger: ledger, scope: scope,
                    revealController: revealController, revealOwner: geometryStamp?.owner,
                    onViewportTransition: viewportTransition())
                    .allowsHitTesting(false).accessibilityHidden(true))
                .passiveEagerAnchorContentExtent(stamp: geometryStamp)
        }
        .chatScrollSpaceReporter()
        // Original one-shot initial offset, actual viewport height, and
        // user-driven/settled phase signals; no additional scrolling policy.
        .modifier(ChatScrollSystemSignals(
            viewportHeight: viewportHeight,
            allowsInitialTailPlacement: allowsInitialTailPlacement,
            presentation: presentation,
            priorNativeTailEligible: ledger.allowsInitialTail(for: scope),
            onUserScroll: onUserScroll,
            onUserScrollSettled: onUserScrollSettled))
        .background {
            // Preserve the original unowned diagnostic fallback for direct
            // fixtures only. The ordinary feed has its owned document probe.
            if presentation == nil { ChatScrollProbe().frame(width: 0, height: 0) }
        }
    }
}
