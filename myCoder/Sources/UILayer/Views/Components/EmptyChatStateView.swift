import SwiftUI

package struct EmptyChatStateView: View {
    @EnvironmentObject package var appState: AppState
    @Binding package var messageText: String
    @ObservedObject package var attachmentStore: MessageAttachmentStore
    @Binding package var showFilePicker: Bool
    @ObservedObject package var messageQueue: MessageQueue
    @ObservedObject package var expectedTaskStore: ExpectedTaskStore
    package let onSend: () -> Void
    package let onStop: () -> Void
    package let isLoading: Bool
    package let isLoadingChat: Bool
    package var onForceSendQueued: (QueuedMessage) -> Void = { _ in }
    package var onEditQueued: (QueuedMessage) -> Void = { _ in }
    package var onForceSendExpectedTask: ((ExpectedTask) -> Void)? = nil

    package var body: some View {
        GeometryReader { geometry in
            let maxTextHeight = geometry.size.height * 0.8

            VStack(spacing: 0) {
                Spacer(minLength: 0)

                VStack(spacing: ChatPanelLayoutLogic.emptyStateStackSpacing) {
                    if isLoadingChat {
                        ProgressView()
                            .controlSize(.regular)
                            .scaleEffect(1.15)
                        Text(L.t(AppLocalizationKey.locLoadingMessages))
                            .interfaceFont(size: 14, weight: .medium)
                            .foregroundColor(Color.mimo.textMuted)
                            .multilineTextAlignment(.center)
                    } else {
                        MiMoLogoMark(size: 140)

                        if let session = appState.selectedSession {
                            Text(session.title)
                                .interfaceFont(size: 22, weight: .medium)
                                .foregroundColor(Color.mimo.textPrimary)
                                .multilineTextAlignment(.center)
                        } else if let workspace = appState.selectedWorkspace {
                            Text(MiMoCopy.emptyStateTitle(workspaceName: workspace.name, language: appState.appLanguage))
                                .interfaceFont(size: 22, weight: .medium)
                                .foregroundColor(Color.mimo.textPrimary)
                                .multilineTextAlignment(.center)
                        } else {
                            Text(MiMoCopy.emptyStateSelectWorkspace(language: appState.appLanguage))
                                .interfaceFont(size: 22, weight: .medium)
                                .foregroundColor(Color.mimo.textPrimary)
                                .multilineTextAlignment(.center)
                        }
                    }

                    CenteredInputCard(
                        messageText: $messageText,
                        onSend: onSend,
                        onStop: onStop,
                        isLoading: isLoading,
                        attachmentStore: attachmentStore,
                        showFilePicker: $showFilePicker,
                        messageQueue: messageQueue,
                        expectedTaskStore: expectedTaskStore,
                        requestInputFocus: true,
                        autoGrow: true,
                        maxTextHeight: maxTextHeight,
                        onForceSendQueued: onForceSendQueued,
                        onEditQueued: onEditQueued,
                        onForceSendExpectedTask: onForceSendExpectedTask
                    )
                    .frame(maxWidth: InputLayout.cardMaxWidth)
                }
                .padding(.horizontal, 24)

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
