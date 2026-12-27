import SwiftUI
import MyCoderCore
import MyCoderServices

/// Shared production passive feed composition. Static builders preserve the
/// original Group/ForEach hierarchy without adding an identity wrapper.
/// Rows, separators and loading controls remain owned by the caller.
package enum PassiveChatFeedSurface {
    /// - Input: stable feed choice, viewport height, captured display, owner stamps and builders.
    /// - Output: exactly the former production padded stack and passive display scope.
    /// - What: compose layout and scope without constructing AppState or a store.
    /// - Dependencies: ChatFeedStackLayout, PassiveChatDisplayScope.
    @MainActor
    package static func makeStack<Loading: View, Rows: View>(
        usesEagerStack: Bool, viewportHeight: CGFloat,
        capture: PassiveChatDisplayCapture,
        boundOwner: PassiveChatDisplayScope.BoundOwner?,
        lazyOwnerStamp: PassiveLazyPrependStamp? = nil,
        @ViewBuilder loadingIndicator: () -> Loading,
        @ViewBuilder rows: () -> Rows
    ) -> some View {
        ChatFeedStackLayout.make(
            usesEagerStack: usesEagerStack, viewportHeight: viewportHeight,
            loadingIndicator: loadingIndicator, rows: rows
        )
        .modifier(PassiveChatDisplayScope(
            chatID: capture.chatID, projectRoot: capture.projectRoot,
            boundOwner: boundOwner ?? lazyOwnerStamp.map {
                PassiveChatDisplayScope.BoundOwner(owner: $0.owner, projectRoot: $0.projectRoot)
            }))
    }

    /// - Input: immutable displayed feed, current lazy ownership check, existing row builders and frame stamp.
    /// - Output: the original indexed ForEach with exact row identity and geometry.
    /// - What: keep the Equatable leaf INSIDE the provenance scope and preserve all
    ///   frame-reporting flags. Resolve ownership per lazy row, not at stack creation.
    /// - Dependencies: ChatFeedSnapshot, PassiveTextPoolRowScope, ChatRowFrameReporter.
    @MainActor
    package static func makeRows<Row: View & Equatable, Separator: View>(
        feed: ChatFeedSnapshot,
        frameStamp: PassiveEagerRevealAnchorController.Stamp?,
        proseOpeningTicket: PassiveVisibleProseOpeningTiming.Ticket? = nil,
        lazyPrepend: (registry: PassiveLazyRowRegistry, stamp: PassiveLazyPrependStamp)? = nil,
        inline: OrdinaryInlineRows? = nil,
        focusTarget: ChatFocusGeometryTarget? = nil,
        confirmedChatID: @escaping () -> String?,
        separator: @escaping (String) -> Separator,
        row: @escaping (Message, Int?) -> Row
    ) -> some View {
        ForEach(feed.indexedMessages, id: \.element.id) { index, message in
            if let label = feed.separators[index] {
                separator(label)
            }

            row(message, feed.pairKeys[message.id])
                .equatable()
                .modifier(PassiveTextPoolRowScope(
                    chatID: confirmedChatID(), messageID: message.id, proseOpeningTicket: proseOpeningTicket))
                // Inline display-only rows have their own marker registry and are
                // not members of the canonical lazy publication. Keep their
                // existing direct native renderer rather than issue a denied visit.
                .environment(\.passiveLazyOwnedTextVisit, inline?.markers[message.id] == nil ? lazyPrepend.map {
                    $0.registry.ownedText.offer(stamp: $0.stamp, rowID: message.id)
                } : nil)
                .environment(\.passiveInlineNativeTextVisit, inline.flatMap { preview in
                    preview.markers[message.id].map {
                        preview.registry.inlineText.offer(stamp: preview.stamp, key: $0.key)
                    }
                })
                .id(message.id)
                .chatRowFrameReporter(
                    id: message.id,
                    isUser: message.role == .user,
                    isLatest: message.id == feed.lastMessageID,
                    passiveAnchorStamp: frameStamp,
                    focusTarget: focusTarget?.messageID.utf8.elementsEqual(message.id.utf8) == true ? focusTarget : nil
                )
                .background {
                    if let inline, let entry = inline.markers[message.id] {
                        PassiveLazyRowMarker(registry: inline.registry, stamp: inline.stamp, rowID: entry.nativeID)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    } else if let lazyPrepend,
                       confirmedChatID()?.utf8.elementsEqual(lazyPrepend.stamp.owner.chatID.utf8) == true {
                        PassiveLazyRowMarker(registry: lazyPrepend.registry, stamp: lazyPrepend.stamp, rowID: message.id)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
        }
    }
}
