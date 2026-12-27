import Foundation
import SwiftUI
import MyCoderServices

/// A stable SwiftUI identity for each mounted scroll reader, distinct from
/// its panel's reusable tracking object. No layout or scroll policy changes.
@MainActor
struct ChatScrollPresentationMount<Content: View>: View {
    @State private var mountID = UUID()
    let content: (UUID) -> Content

    init(content: @escaping (UUID) -> Content) {
        self.content = content
    }

    var body: some View { content(mountID) }
}

extension ChatPanelView {
    var chatScrollBridge: ChatScrollBridge { appState.environment.chatScrollBridge }

    /// - Input: the existing ordinary scroll reader and its local owner.
    /// - Output: the same passive callback functions for the actual native probe.
    /// - What: no new scroll policy; only callback ownership follows native attachment.
    /// - Dependencies: existing tail follow, structural navigation and local scroll snapshot handling.
    package func ordinaryScrollPresentation(proxy: ScrollViewProxy, mountID: UUID) -> ChatScrollPresentationCallbacks {
        .init(sceneID: passiveScrollSceneID, owner: scrollTracking, mountID: mountID,
              workspaceBridge: chatScrollBridge, anchorJumper: { id, anchor in
            // Переход по якорю — уход от низа (C9).
            releaseTailFollow()
            notePassiveStructuralInteraction(lazyNavigationTargetID: id)
            if requestStructuralNavigation(targetID: id, intent: .bridge(anchor), proxy: proxy) { return }
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(id, anchor: anchor)
            }
        }, onScroll: { snapshot in
            // Один AppKit-наблюдатель вместо трёх GeometryReader-preferences на каждый кадр.
            applyScrollSnapshot(snapshot, proxy: proxy)
            if snapshot.viewportHeight > 0,
               let document = chatScrollBridge.readingDocument(owner: scrollTracking, mountID: mountID),
               scrollTracking.observeReadingDocument(document, mount: mountID) {
                applyPendingMessageFocus(proxy: proxy)
            }
        }, onGeometryChange: {
            // Рост документа / сжатие вьюпорта: пока follow включён, низ остаётся на месте (C2).
            followTailOnContentGrowth()
        })
    }
}
