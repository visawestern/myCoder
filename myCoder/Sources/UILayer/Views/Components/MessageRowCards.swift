import SwiftUI
package struct MessageActionButton: View {
    package let icon: String
    package let tooltip: String
    package var isActive: Bool = false
    package var appearance: PassiveRenderAppearance? = nil
    package let action: () -> Void

    @State private var isHovering = false

    package var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .interfaceFont(size: 11)
                .foregroundColor(isActive ? Color.mimo.success : (appearance?.color(\.textMuted) ?? Color.mimo.textMuted))
                .frame(width: 24, height: 24)
                .background(isHovering ? (appearance?.color(\.surfaceHover) ?? Color.mimo.surfaceHover) : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(HandCursorButtonStyle())
        .onHover { isHovering = $0 }
        .help(tooltip)
    }
}

package struct FileChangeSummaryRow: View {
    package let path: String
    package let additions: Int
    package let deletions: Int

    package var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.text")
                .interfaceFont(size: 12)
                .foregroundColor(Color.mimo.textMuted)
            Text((path as NSString).lastPathComponent)
                .interfaceFont(size: 12, design: .monospaced)
                .foregroundColor(Color.mimo.textPrimary)
                .lineLimit(1)
            Spacer()
            Text("+\(additions)")
                .interfaceFont(size: 11, weight: .medium)
                .foregroundColor(Color.mimo.success)
            Text("-\(deletions)")
                .interfaceFont(size: 11, weight: .medium)
                .foregroundColor(Color.mimo.error)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.mimo.surface)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// Interactive Allow/Deny card for a web-agent tool that needs user approval
/// before execution. The driver is blocked awaiting the verdict; the card
/// resolves the pending request through `webToolApprovalResolved` and the
/// chat panel forwards the answer to the driver's approval mailbox.

package struct WebToolApprovalCardView: View {
    @Environment(AppEnvironment.self) private var environment: AppEnvironment?
    package let approvalID: String
    package let tool: String
    package let message: String
    package var notificationName: Notification.Name = .webToolApprovalResolved
    /// Destructive commands render the RED card even at Full access.
    package var isDestructive: Bool = false

    private var presentation: ApprovalCardPresentation {
        ApprovalCardPresentation(isDestructive: isDestructive)
    }

    /// Разобранный текст карточки: инструмент крупно, пояснения строками,
    /// параметры вызова таблицей (владелец 17.12: непонятно, что вызывается).
    private var approvalDetails: some View {
        let detail = ApprovalMessageLogic.parse(message)
        return VStack(alignment: .leading, spacing: 8) {
            if let tool = detail.tool {
                Text(tool)
                    .interfaceFont(size: 13, weight: .bold, design: .monospaced)
                    .foregroundColor(isDestructive ? presentation.accentColor : Color.mimo.textPrimary)
                    .textSelection(.enabled)
            }
            ForEach(Array(detail.rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 6) {
                    if !row.label.isEmpty {
                        Text(row.label + ":")
                            .interfaceFont(size: 11, weight: .semibold)
                            .foregroundColor(Color.mimo.textMuted)
                    }
                    Text(row.value)
                        .interfaceFont(size: 12)
                        .foregroundColor(Color.mimo.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            if !detail.parameters.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(detail.parameters.enumerated()), id: \.offset) { _, row in
                        HStack(alignment: .top, spacing: 8) {
                            if !row.label.isEmpty {
                                Text(row.label)
                                    .interfaceFont(size: 11, weight: .semibold, design: .monospaced)
                                    .foregroundColor(Color.mimo.textMuted)
                                    .frame(minWidth: 70, alignment: .leading)
                            }
                            Text(row.value)
                                .interfaceFont(size: 11, design: .monospaced)
                                .foregroundColor(Color.mimo.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.mimo.surface)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: presentation.iconName)
                    .interfaceFont(size: 14)
                    .foregroundColor(presentation.accentColor)
                Text(L.t(presentation.titleKey))
                    .interfaceFont(size: 13, weight: .semibold)
                    .foregroundColor(isDestructive ? presentation.accentColor : Color.mimo.textPrimary)
                Spacer()
            }
            if let warningKey = presentation.warningKey {
                Text(L.t(warningKey))
                    .interfaceFont(size: 12, weight: .semibold)
                    .foregroundColor(presentation.accentColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            approvalDetails
            HStack(spacing: 10) {
                Button {
                    resolve(approved: true)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isDestructive ? "exclamationmark.triangle.fill" : "checkmark")
                            .interfaceFont(size: 11, weight: .bold)
                        Text(L.t(presentation.allowTitleKey))
                            .interfaceFont(size: 12, weight: .semibold)
                    }
                    .foregroundColor(Color.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(presentation.allowBackgroundColor)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(HandCursorButtonStyle())
                .accessibilityIdentifier("toolApproval.allow")
                Button {
                    resolve(approved: false)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "xmark")
                            .interfaceFont(size: 11, weight: .bold)
                        Text(L.t("Deny"))
                            .interfaceFont(size: 12, weight: .semibold)
                    }
                    .foregroundColor(Color.mimo.error)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(Color.mimo.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.mimo.error, lineWidth: 1)
                    )
                }
                .buttonStyle(HandCursorButtonStyle())
                .accessibilityIdentifier("toolApproval.deny")
                Spacer()
            }
        }
        .padding(12)
        .background(presentation.backgroundColor)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(presentation.borderColor, lineWidth: presentation.borderWidth)
        )
    }

    /// - Input: `approved` — решение пользователя.
    /// - Output: нет.
    /// - What: на следующем тике run-loop закрывает approval и будит ожидающий ход.
    /// - Dependencies: `notificationName`, `approvalID`, Combine.
    private func resolve(approved: Bool) {
        // Resolve on the next run-loop turn: the Combine receiver resumes
        // the waiting turn and mutates MessageStore. Doing that inline from
        // the button action can re-enter SwiftUI's update and spin.
        let name = notificationName
        let id = approvalID
        let toolName = tool
        let owner = environment
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: name,
                object: owner,
                userInfo: [
                    "approvalID": id,
                    "tool": toolName,
                    "approved": approved
                ]
            )
        }
    }
}

/// The full point context that was compiled locally for a message.
/// Shows the text as-is (no summary) with a copy button.

package struct CompiledContextSheet: View {
    package let text: String
    /// Показывается, когда `text` пуст — честная причина, почему контекст
    /// не собран (первый промпт, чат без проекта, нет соответствий, ошибка).
    package var fallback: String? = nil
    @Environment(\.contextInterfaceLanguage) private var language
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    private var displayText: String {
        if !text.isEmpty { return text }
        return ContextInterfaceCopy.summary(fallback, language: language)
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(text.isEmpty ? PointCopy.requestCard.localized(language) : AppLocalization.string(.locCompiledContextTitle, language: language))
                    .interfaceFont(size: 13, weight: .semibold)
                    .foregroundColor(Color.mimo.textPrimary)
                Spacer(minLength: 8)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(displayText, forType: .string)
                    copied = true
                } label: {
                    Label(AppLocalization.string(.locCopyAll, language: language), systemImage: "doc.on.doc")
                        .interfaceFont(size: 11)
                }
                .buttonStyle(HandCursorButtonStyle())
                .foregroundColor(copied ? Color.mimo.success : Color.mimo.textSecondary)
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .interfaceFont(size: 11, weight: .semibold)
                }
                .buttonStyle(HandCursorButtonStyle())
                .foregroundColor(Color.mimo.textSecondary)
            }

            if text.isEmpty {
                Text(displayText)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TabView {
                ForEach(Array(TurnPresentation.inspectionTabs(displayText).enumerated()), id: \.offset) { index, section in
                ScrollView {
                Text(section.body)
                    .interfaceFont(size: 11, design: .monospaced)
                    .foregroundColor(Color.mimo.textSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
                .tabItem {
                    if index == 0 {
                        // Первая вкладка «Итоговый промпт» — зелёная и открыта
                        // по умолчанию (директива 2026-11-08).
                        Label(ContextInterfaceCopy.tab(section.title, language: language), systemImage: "doc.text.fill")
                            .foregroundColor(Color.mimo.success)
                    } else {
                        Text(ContextInterfaceCopy.tab(section.title, language: language))
                    }
                }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(10)
            .background(Color.mimo.codeBg)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.mimo.border.opacity(0.55), lineWidth: 1)
            )
            }
        }
        .padding(16)
        .frame(minWidth: text.isEmpty ? 420 : 920, minHeight: text.isEmpty ? 120 : 540)
        .background(Color.mimo.background)
    }
}
