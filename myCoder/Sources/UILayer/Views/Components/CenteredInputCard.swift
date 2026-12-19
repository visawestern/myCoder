import SwiftUI
import AppKit

package struct CenteredInputCard: View {
    @Environment(\.interfaceFontScale) private var interfaceFontScale
    @Binding package var messageText: String
    package let onSend: () -> Void
    package let onStop: () -> Void
    package var isLoading: Bool = false
    @ObservedObject package var attachmentStore: MessageAttachmentStore
    @Binding package var showFilePicker: Bool
    @ObservedObject package var messageQueue: MessageQueue
    /// Directives sent while a turn ran (orchestrator intake).
    @ObservedObject package var expectedTaskStore: ExpectedTaskStore
    @EnvironmentObject package var appState: AppState
    package var requestInputFocus: Bool = false
    package var autoGrow: Bool = false
    package var maxTextHeight: CGFloat? = nil
    package var onForceSendQueued: (QueuedMessage) -> Void = { _ in }
    package var onEditQueued: (QueuedMessage) -> Void = { _ in }
    package var onForceSendExpectedTask: ((ExpectedTask) -> Void)? = nil
    @State private var showWorkspaceDropdown = false
    @State private var showPlusMenu = false
    @State private var showPhotoPicker = false
    @State private var expansionProgress: CGFloat = 0
    /// Natural height of the input core, measured after the opening
    /// animation; the opening runs from 0 to this height over 2 seconds.
    @State private var inputNaturalHeight: CGFloat = 48
    @State private var hasAttemptedSend = false

    private var horizontalPadding: CGFloat {
        InputCardLayoutLogic.contentHorizontalPadding
    }

    private var canSend: Bool {
        SendReadinessLogic.canSendMessage(
            text: messageText,
            images: attachmentStore.attachedImages,
            files: attachmentStore.attachedFiles,
            modelID: appState.effectiveSelectedModel(),
            providerID: appState.selectedProviderID.isEmpty ? nil : appState.selectedProviderID,
            serverConnected: appState.serverConnected,
            customProviders: appState.customProviders,
            localProviderIDs: appState.localProviderIDs,
            webProviderIDs: appState.webProviderIDs,
            serverProviderIDs: appState.serverProviders.map(\.id),
            webConnected: WebProviderConnectivity.configID(fromOptionID: appState.selectedProviderID) == nil
                ? nil
                : appState.selectedProviderConnected
        )
    }

    /// Round 8 P1: human-readable reason sending is blocked, so the user sees
    /// WHY (instead of a silently disabled button).
    private var sendReason: String? {
        SendReadinessReason.reason(
            text: messageText,
            images: attachmentStore.attachedImages,
            files: attachmentStore.attachedFiles,
            modelID: appState.selectedModel,
            providerID: appState.selectedProviderID.isEmpty ? nil : appState.selectedProviderID,
            serverConnected: appState.serverConnected,
            customProviders: appState.customProviders,
            localProviderIDs: appState.localProviderIDs,
            webProviderIDs: appState.webProviderIDs,
            serverProviderIDs: appState.serverProviders.map(\.id),
            webConnected: WebProviderConnectivity.configID(fromOptionID: appState.selectedProviderID) == nil
                ? nil
                : appState.selectedProviderConnected,
            effectiveModelID: appState.effectiveSelectedModel()
        )
    }

    // Only show the "empty input" error after the user has actually tried to send.
    // Provider/model errors are always shown so the user knows how to unblock send.
    private var displayedReason: String? {
        guard let reason = sendReason else { return nil }
        let trimmed = messageText.trimmingCharacters(in: .whitespacesAndNewlines)
        let isEmptyInputError = trimmed.isEmpty && attachmentStore.attachedImages.isEmpty && attachmentStore.attachedFiles.isEmpty
        if isEmptyInputError && !hasAttemptedSend { return nil }
        return reason
    }

    package var body: some View {
        VStack(spacing: InputCardLayoutLogic.sectionSpacing) {
            if !expectedTaskStore.tasks(for: appState.selectedSession?.id ?? "")
                .filter(ExpectedTaskPresentationLogic.isActionable).isEmpty {
                ExpectedTasksSection(store: expectedTaskStore, onForceSend: onForceSendExpectedTask)
                capsuleDivider
            }

            if !messageQueue.pendingMessages.isEmpty {
                pendingQueueSection
                capsuleDivider
            }

            ComposerAttachmentPreview(store: attachmentStore)

            if !attachmentStore.attachedImages.isEmpty || !attachmentStore.attachedFiles.isEmpty {
                capsuleDivider
            }

            workspaceHeader

            capsuleDivider

            Group { inputCore }
                .frame(height: animatedInputHeight)
                .clipped()
                .background(
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { captureInputHeight(proxy.size.height) }
                            .onChange(of: proxy.size.height) { _, newValue in captureInputHeight(newValue) }
                    }
                )

            capsuleDivider

            if let reason = displayedReason, !isLoading {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .interfaceFont(size: 10)
                        .foregroundColor(Color.mimo.error)
                    Text(reason)
                        .interfaceFont(size: 11)
                        .foregroundColor(Color.mimo.error)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 2)
                .padding(.bottom, 2)
            }

            if !isReadOnlyChat {
                MessageInputToolbar(
                    messageText: $messageText,
                    showFilePicker: $showFilePicker,
                    showPlusMenu: $showPlusMenu,
                    showPhotoPicker: $showPhotoPicker,
                    isLoading: isLoading,
                    canSend: canSend,
                    onSend: onSend,
                    onStop: onStop,
                    disabledReason: sendReason
                )
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(capsuleBackground)
        .clipShape(RoundedRectangle(cornerRadius: InputCardLayoutLogic.capsuleCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: InputCardLayoutLogic.capsuleCornerRadius, style: .continuous)
                .stroke(capsuleStroke, lineWidth: 1)
        )
        .shadow(color: Color.mimo.brand.opacity(0.14), radius: 24, x: 0, y: 12)
        .fixedSize(horizontal: false, vertical: !autoGrow)
        .onAppear {
            // The card appears with header and footer already together; the
            // middle (input core) opens over 2 seconds.
            withAnimation(.easeInOut(duration: 2)) {
                expansionProgress = 1
            }
        }
        .messageAttachmentImportZone(store: attachmentStore)
        .fileImporter(isPresented: $showPhotoPicker, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                for url in urls {
                    if let data = try? Data(contentsOf: url),
                       let nsImage = NSImage(data: data) {
                        let clipImage = ClipboardImage.fromAppKit(nsImage: nsImage)
                        attachmentStore.importResult(ClipboardPasteResult(images: [clipImage]))
                    }
                }
            }
        }
    }

    private var workspaceHeader: some View {
        HStack(spacing: 6) {
            Button(action: { showWorkspaceDropdown.toggle() }) {
                HStack(spacing: 6) {
                    Image(systemName: "folder.fill")
                        .interfaceFont(size: 11)
                    Text(appState.selectedWorkspace?.name ?? L.t(AppLocalizationKey.locSelectWorkspace))
                        .interfaceFont(size: 12, weight: .medium)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .interfaceFont(size: 8)
                }
                .foregroundColor(Color.mimo.textSecondary)
            }
            .buttonStyle(HandCursorButtonStyle())
            .popover(isPresented: $showWorkspaceDropdown) {
                WorkspaceDropdown(isPresented: $showWorkspaceDropdown)
                    .environmentObject(appState)
                    .environment(appState.environment)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var inputCore: some View {
        if isReadOnlyChat {
            readOnlyChatNotice
        } else {
            CompactChatPromptField(
                text: $messageText,
                placeholder: MiMoCopy.promptPlaceholder(language: appState.appLanguage),
                onSubmit: {
                    hasAttemptedSend = true
                    guard SendButtonActivationLogic.canInvokeSend(canSend: canSend, isLoading: isLoading) else { return }
                    onSend()
                },
                focusRequest: appState.inputFocusRequest,
                maxHeightOverride: maxTextHeight
            )
            .padding(.vertical, 6)
        }
    }

    /// Height of the input core while the opening animation runs; nil (natural
    /// height) once it has finished, so the field can still grow with lines.
    private var animatedInputHeight: CGFloat? {
        expansionProgress >= 1 ? nil : inputNaturalHeight * expansionProgress
    }

    /// - Input: measured height of the input core container.
    /// - Output: none.
    /// - What: stores the natural height only after the opening animation, so
    ///   constrained frames never shrink the animation target.
    /// - Dependencies: `inputNaturalHeight`, `expansionProgress`.
    private func captureInputHeight(_ height: CGFloat) {
        guard expansionProgress >= 1, height > 0 else { return }
        inputNaturalHeight = height
    }

    /// A sub-agent chat is driven by its parent agent: the composer is
    /// replaced by a read-only notice (send paths are guarded separately).
    private var isReadOnlyChat: Bool {
        SubagentChatAccessLogic.isReadOnly(appState.selectedSession)
    }

    private var readOnlyChatNotice: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.fill")
                .interfaceFont(size: 10)
                .foregroundColor(Color.mimo.textMuted)
            Text(L.t(AppLocalizationKey.locSubagentChatReadOnly))
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textSecondary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var pendingQueueSection: some View {
        VStack(spacing: 4) {
            ForEach(Array(messageQueue.pendingMessages.enumerated()), id: \.element.id) { index, queued in
                PendingMessageCard(
                    queued: queued,
                    index: index,
                    onForceSend: { onForceSendQueued(queued) },
                    onEdit: { onEditQueued(queued) },
                    onCancel: { messageQueue.cancelPending(id: queued.id) }
                )
            }
        }
        .padding(.bottom, 4)
    }

    private var capsuleDivider: some View {
        Rectangle()
            .fill(Color.mimo.border.opacity(0.55))
            .frame(height: 1)
    }

    private var capsuleBackground: some View {
        RoundedRectangle(cornerRadius: InputCardLayoutLogic.capsuleCornerRadius, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [
                        Color.mimo.surface.opacity(0.96),
                        Color.mimo.surface.opacity(0.82)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
    }

    private var capsuleStroke: LinearGradient {
        LinearGradient(
            colors: [
                Color.mimo.brand.opacity(0.45),
                Color.mimo.border.opacity(0.8),
                Color.mimo.cyan.opacity(0.35)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

extension InputCardLayoutLogic {
    /// Spring used when the empty-state capsule expands; lives in the UI layer
    /// so the Models layer stays free of SwiftUI.
    package static var expansionAnimation: Animation {
        .spring(response: 0.52, dampingFraction: 0.84)
    }
}
