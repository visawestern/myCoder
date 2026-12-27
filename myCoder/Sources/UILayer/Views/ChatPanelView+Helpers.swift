import SwiftUI
import AppKit

/// Telegram-style floating button that jumps the chat back to the latest message.
package struct ScrollToBottomButton: View {
    package let action: () -> Void
    @State package var isHovering = false

    package var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.down")
                .interfaceFont(size: 14, weight: .semibold)
                .foregroundColor(Color.mimo.textPrimary)
                .frame(width: 36, height: 36)
                .background(
                    Circle()
                        .fill(Color.mimo.surface)
                        .shadow(color: .black.opacity(0.25), radius: 8, x: 0, y: 3)
                )
                .overlay(
                    Circle().stroke(Color.mimo.border.opacity(isHovering ? 0.9 : 0.5), lineWidth: 1)
                )
                .contentShape(Circle())
        }
        .buttonStyle(HandCursorButtonStyle())
        .onHover { isHovering = $0 }
        .accessibilityLabel(L.t("Scroll to latest message"))
    }
}



/// One measurement for a pending explicit focus, independent of the
/// navigator's user/latest-only preference and never reused across attempts.
package struct ChatFocusGeometryTarget: Equatable {
    package let nonce: UUID
    package let measurement: UUID
    package let sourceRevision: UUID
    package let messageID: String
}

package struct ChatFocusGeometryFrame: Equatable {
    package let target: ChatFocusGeometryTarget
    package let rect: CGRect
}

package struct ChatFocusGeometryFrameKey: PreferenceKey {
    package static var defaultValue: [ChatFocusGeometryFrame] { [] }

    /// - Input: frames reported by the current explicit target only.
    /// - Output: all matching reports; ambiguous duplicates are denied by the reader.
    /// - What: ordinary rows remain in the normal navigator preference.
    /// - Dependencies: current landing nonce.
    package static func reduce(value: inout [ChatFocusGeometryFrame],
                               nextValue: () -> [ChatFocusGeometryFrame]) {
        value.append(contentsOf: nextValue())
    }
}

/// Reports a chat message row's frame in the chat scroll space (used to
/// resolve the currently visible user message for the navigator).
package struct ChatRowFrameReporter: ViewModifier {
    package let rowID: String
    package let isUser: Bool
    package let isLatest: Bool
    package let passiveAnchorStamp: PassiveEagerRevealAnchorController.Stamp?
    package let focusTarget: ChatFocusGeometryTarget?

    package init(rowID: String, isUser: Bool, isLatest: Bool,
                 passiveAnchorStamp: PassiveEagerRevealAnchorController.Stamp? = nil,
                 focusTarget: ChatFocusGeometryTarget? = nil) {
        self.rowID = rowID
        self.isUser = isUser
        self.isLatest = isLatest
        self.passiveAnchorStamp = passiveAnchorStamp
        self.focusTarget = focusTarget
    }

    /// - Input: `content`.
    /// - Output: контент с фоном строки.
    /// - What: всегда рисует фон, меняя только значение (стабильная идентичность).
    /// - Dependencies: `isUser`, `isLatest`.
    package func body(content: Content) -> some View {
        // A5 (ревью 2026-12-13): фон есть ВСЕГДА, меняется только значение.
        // Раньше `if isUser || isLatest` давал строке другую ветку и, значит,
        // другую идентичность: когда ответ переставал быть последним, SwiftUI
        // пересоздавал всю строку с её NSTextView (мигание под читателем).
        let reports = isUser || isLatest
        content.background(
            GeometryReader { geo in
                let frame = reports || passiveAnchorStamp != nil || focusTarget != nil
                    ? geo.frame(in: .named(ChatScrollSpace.content)) : .zero
                Color.clear.preference(
                    key: ChatRowFrameKey.self,
                    // Content-relative: стабильно при скролле, меняется
                    // только когда реально меняется контент.
                    value: reports
                        ? [rowID: frame]
                        : [:]
                )
                .preference(
                    key: PassiveEagerAnchorFrameKey.self,
                    value: passiveAnchorStamp.map {
                        [PassiveEagerAnchorFramePacket(stamp: $0, rowID: rowID, rect: frame)]
                    } ?? []
                )
                .preference(key: ChatFocusGeometryFrameKey.self,
                            value: focusTarget.map { [.init(target: $0, rect: frame)] } ?? [])
            }
        )
    }
}

extension View {
    /// - Input: id строки, флаги пользователя/последней.
    /// - Output: вью с репортером фрейма.
    /// - What: применяет `ChatRowFrameReporter`.
    /// - Dependencies: `ChatRowFrameReporter`.
    package func chatRowFrameReporter(id: String, isUser: Bool, isLatest: Bool = false,
                                      passiveAnchorStamp: PassiveEagerRevealAnchorController.Stamp? = nil,
                                      focusTarget: ChatFocusGeometryTarget? = nil) -> some View {
        modifier(ChatRowFrameReporter(rowID: id, isUser: isUser, isLatest: isLatest,
                                      passiveAnchorStamp: passiveAnchorStamp, focusTarget: focusTarget))
    }
}

/// Names the chat scroll coordinate space and reports the visible viewport
/// frame inside it.
package struct ChatScrollSpaceReporter: ViewModifier {
    /// - Input: `content`.
    /// - Output: контент с координатным пространством чата.
    /// - What: добавляет `ChatScrollSpace` и репортер.
    /// - Dependencies: `ChatScrollSpace.name`.
    package func body(content: Content) -> some View {
        content
            .coordinateSpace(name: ChatScrollSpace.name)
            .background(
                GeometryReader { geo in
                    Color.clear.preference(
                        key: ChatViewportFrameKey.self,
                        value: geo.frame(in: .named(ChatScrollSpace.name))
                    )
                }
            )
    }
}

extension View {
    /// - Input: нет.
    /// - Output: вью с модификатором репортера.
    /// - What: применяет `ChatScrollSpaceReporter`.
    /// - Dependencies: `ChatScrollSpaceReporter`.
    package func chatScrollSpaceReporter() -> some View {
        modifier(ChatScrollSpaceReporter())
    }
}
