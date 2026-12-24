import SwiftUI
package struct MessageActionButton: View {
    package let icon: String
    package let tooltip: String
    package var isActive: Bool = false
    package let action: () -> Void

    @State private var isHovering = false

    package var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .interfaceFont(size: 11)
                .foregroundColor(isActive ? Color.mimo.success : Color.mimo.textMuted)
                .frame(width: 24, height: 24)
                .background(isHovering ? Color.mimo.surfaceHover : Color.clear)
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
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: name,
                object: nil,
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
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    private var displayText: String {
        if !text.isEmpty { return text }
        return fallback ?? L.t("Context was not collected.")
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(L.t(AppLocalizationKey.locCompiledContextTitle))
                    .interfaceFont(size: 13, weight: .semibold)
                    .foregroundColor(Color.mimo.textPrimary)
                Spacer(minLength: 8)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(displayText, forType: .string)
                    copied = true
                } label: {
                    Label(L.t(AppLocalizationKey.locCopyAll), systemImage: "doc.on.doc")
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
                        Label(section.title, systemImage: "doc.text.fill")
                            .foregroundColor(Color.mimo.success)
                    } else {
                        Text(section.title)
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
        .padding(16)
        .frame(minWidth: 920, minHeight: 540)
        .background(Color.mimo.background)
    }
}

/// Telegram-style sender line for a message: send time + small provider/model/
/// parameter chips that open a metadata card on tap (user directive
/// 2026-10-29, §15.5).

package struct MessageSendInfoFooter: View {
    package let info: MessageSendInfo

    @State private var showCard = false

    private var isCustomized: Bool {
        info.temperature != nil || info.topP != nil || info.maxTokens != nil
            || !(info.systemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || info.variant != nil
    }

    package var body: some View {
        HStack(spacing: 6) {
            Text(info.sentAt.formatted(date: .omitted, time: .shortened))
                .interfaceFont(size: 10)
                .foregroundColor(Color.mimo.textMuted)
                .help(Text(verbatim: MessageSendMetadataDisplay(sentAt: info.sentAt)
                    .timeLabel(language: LocalizationRuntime.currentLanguage)))

            if let provider = info.providerID, !provider.isEmpty {
                chip(icon: "network", label: provider, tooltip: "Provider: \(provider)")
            }
            if let model = info.modelID, !model.isEmpty {
                chip(icon: "cpu", label: model, tooltip: "Model: \(model)")
            }
            if isCustomized {
                chip(icon: "slider.horizontal.3", label: "params", tooltip: "Send parameters")
            }
        }
        .padding(.top, 2)
    }

    /// - Input: иконка, подпись, подсказка.
    /// - Output: кнопка-чип, открывающая карточку.
    /// - What: рисует компактный чип и ставит showCard = true по нажатию.
    /// - Dependencies: `showCard`, SwiftUI.
    private func chip(icon: String, label: String, tooltip: String) -> some View {
        Button {
            showCard = true
        } label: {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .interfaceFont(size: 9)
                Text(label)
                    .interfaceFont(size: 10, design: .monospaced)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.mimo.surfaceHover.opacity(0.6))
            .clipShape(Capsule())
            .overlay(
                Capsule().stroke(Color.mimo.border.opacity(0.6), lineWidth: 1)
            )
            .foregroundColor(Color.mimo.textSecondary)
        }
        .buttonStyle(.plain)
        .help(tooltip)
        .popover(isPresented: $showCard) {
            MessageSendInfoCard(info: info)
        }
    }
}

package struct MessageSendInfoCard: View {
    package let info: MessageSendInfo

    package var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L.t("Message details"))
                .interfaceFont(size: 13, weight: .semibold)
                .foregroundColor(Color.mimo.textPrimary)
            row(L.t("Sent"), info.sentAt.formatted(date: .abbreviated, time: .standard))
            Text(verbatim: MessageSendMetadataDisplay(sentAt: info.sentAt)
                .timeLabel(language: LocalizationRuntime.currentLanguage))
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: MessageSendMetadataDisplay.sourceNotice(language: LocalizationRuntime.currentLanguage))
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            row(L.t(AppLocalizationKey.locProvider), info.providerID ?? "—")
            row(L.t("Model"), info.modelID ?? "—")
            if let variant = info.variant { row(L.t("Variant"), variant) }
            if let temperature = info.temperature { row(L.t(AppLocalizationKey.locTemperature), String(format: "%.2f", temperature)) }
            if let topP = info.topP { row(L.t(AppLocalizationKey.locTopP), String(format: "%.2f", topP)) }
            if let maxTokens = info.maxTokens { row(L.t(AppLocalizationKey.locMaxTokens), "\(maxTokens)") }
            if let system = info.systemPrompt, !system.isEmpty {
                row(L.t("System"), system)
            }
        }
        .padding(14)
        .frame(minWidth: 260)
        .background(Color.mimo.background)
    }

    /// - Input: подпись и значение.
    /// - Output: строка «подпись — значение».
    /// - What: фиксирует ширину подписи и выравнивает по верху.
    /// - Dependencies: `Color.mimo`, `interfaceFont`.
    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(label)
                .interfaceFont(size: 11, weight: .medium)
                .foregroundColor(Color.mimo.textMuted)
                .frame(width: 78, alignment: .leading)
            Text(value)
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textSecondary)
                .textSelection(.enabled)
                .lineLimit(4)
            Spacer(minLength: 0)
        }
    }
}
