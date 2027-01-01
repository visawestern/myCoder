import SwiftUI
import MyCoderCore

extension MessageRow {
    /// Raw unformatted answer remains one selectable Text. The optional
    /// provider-usage inspection is separate and never modifies copied text.
    var rawTextBubble: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if message.role == .assistant, !message.isStreaming {
                    RecordedLocalPreparationDetails(attempts: message.recordedLocalPreparationAttempts)
                    if message.recordedLocalPreparationAttempts?.observations.contains(where: { $0.apiAttempts != nil }) == true {
                        RecordedAPIAttemptDetails(message: message)
                    }
                    ProviderCacheUsageDetails(reports: CapturedProviderCacheUsageReader.recentReports(
                        events: message.rawResponses
                    ))
                }
                Text(TurnPresentation.rawText(events: message.rawResponses, fallback: messageText))
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(appearance?.color(\.textPrimary) ?? Color.mimo.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance?.color(\.surface) ?? Color.mimo.surface)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    /// - Input: row action selected by the user.
    /// - Output: none.
    /// - What: delivers only to this row's mounted window and session.
    /// - Dependencies: ChatMessageActionScope.
    private func postMessageAction(_ name: Notification.Name) {
        guard let scope = ChatMessageActionScope(windowID: messageActionWindowID, sessionID: sessionID),
              let request = scope.request(name, messageID: message.id) else { return }
        NotificationCenter.default.post(request)
    }

    var messageActions: some View {
        HStack(spacing: 2) {
            if !messageText.isEmpty {
                MessageActionButton(
                    icon: copied ? "checkmark" : "doc.on.doc",
                    tooltip: copied ? L.t(AppLocalizationKey.locCopied) : L.t(AppLocalizationKey.locCopyAll),
                    isActive: copied, appearance: appearance
                ) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(messageText, forType: .string)
                    withAnimation { copied = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        withAnimation { copied = false }
                    }
                }
            }

            // Raw/formatted toggle, next to resend/retry: swaps the rendered
            // answer for the raw wire response and back (user directive
            // 2026-11-03, п.3). It no longer exists to make the text
            // selectable — that job is gone. It sits outside the copy block
            // so a message with only raw events can still be switched.
            if RawAnswerToggleLogic.canToggle(
                messageText: messageText,
                rawEvents: message.rawResponses
            ) {
                MessageActionButton(
                    icon: RawAnswerToggleLogic.icon(isRaw: showRawText),
                    tooltip: L.t(RawAnswerToggleLogic.tooltipKey(isRaw: showRawText)),
                    isActive: showRawText, appearance: appearance
                ) {
                    withAnimation { showRawText = RawAnswerToggleLogic.toggled(isRaw: showRawText) }
                }
            }

            if MessageEditLogic.canEdit(message) {
                MessageActionButton(icon: "pencil", tooltip: "Edit", appearance: appearance) {
                    postMessageAction(.editMessage)
                }

                if MessageEditLogic.canResend(message) {
                    MessageActionButton(
                        icon: message.role == .user ? "arrow.up.circle" : "arrow.counterclockwise",
                        tooltip: message.role == .user ? L.t(AppLocalizationKey.locResend) : L.t(AppLocalizationKey.locRetry),
                        appearance: appearance
                    ) {
                        let name: Notification.Name = message.role == .user ? .resendMessage : .retryMessage
                        postMessageAction(name)
                    }
                }
            }

            // Откат диалога к этому запросу пользователя: возвращает состояние
            // чата и файлов к моменту запроса (через RollbackCoordinator).
            if message.role == .user && !message.isStreaming {
                MessageActionButton(icon: "arrow.uturn.backward", tooltip: L.t("Roll back to this request"),
                                    appearance: appearance) {
                    postMessageAction(.visibleChatRollbackRequested)
                }
            }
        }
        .padding(4)
        .background(appearance?.color(\.surface) ?? Color.mimo.surface)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(appearance?.color(\.border) ?? Color.mimo.border, lineWidth: 1)
        )
    }
}
