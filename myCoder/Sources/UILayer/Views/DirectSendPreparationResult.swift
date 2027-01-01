import SwiftUI
import AppKit
import MyCoderStorage
import MyCoderServices

/// Everything the send coordinator needs after validation, session selection
/// and the optimistic user bubble. A nil result means the send was rejected
/// and already reported to the user.
package struct DirectSendPreparationResult {
    package var assistantID: String
    package var selectedID: String?
    package var messageID: String
    package var agentMode: AgentMode
    package var sendOptions: MessageSendOptions
    package var localProviders: [LocalProviderConfig]
    package let capturedRoute: CapturedDirectRoute
    package var turnSessionID: String?
    package var capturedProjectRoot: String
    package var capturedToolRoot: String
    package var capturedModelID: String
    package var capturedParameters: ModelCallParameters
    package var priorTurnsForContext: [ChatHistoryBuilder.Turn]
    package var earlyPreparedSessionID: String?
    package var sendSessionID: String?
    package var appendedUserMessageID: String?
    package var earlySendInfo: MessageSendInfo
    package var collectionMode: ContextMode = .normal
    package var projectContinuationHandoff: ProjectContinuationHandoff? = nil
    package var capturedRoutingMode: ModelRoutingMode = .single
    package var capturedACPSource: CapturedACPSource?
    package var capturedACPBridgeID: ObjectIdentifier?
    var legacyServeSource: LegacyServeRetrySource?
    var legacyServeStoredOwner: LegacyServeStoredDispatchOwner?
    var serveOrchestratorIntake: LegacyServeOrchestratorIntake?
    package var capturedRoutedWriterAuthorization: CapturedRoutedWriterAuthorization?
    package var capturedRoutedReaderRegistry: CapturedRoutedProjectRegistryWitness?
    package var capturedRoutedRoleRoutes: CapturedRoutedWriterRoutes?
    /// Exact directory captured for the selected ordinary direct chat (not today's workspace).
    package var ordinaryHistoryDirectory: String?
    package var ordinaryPredecessorScope: OrdinaryStoredHistoryScope?
    package var capturedBrowserTab: CapturedBrowserTabKey?
    package var collectionRecordingOwner: ContextCollectionRecordingOwner? = nil
    /// Provisional saved composer proof. Not an active prompt/route/phase grant.
    package var composerGuidance: ComposerTaskGuidanceCapture.Prepared? = nil
    /// Файлы, приложенные в прошлых сообщениях чата: перечитываются с диска
    /// каждый ход (модель видит текущую версию, а не снимок в истории).
    package var priorAttachedFiles: [FileInfo] = []
    /// Пути из прошлых вызовов инструментов (читал/правил), самые свежие
    /// первыми: кандидаты точечного контекста на «продолжай».
    package var focusFiles: [String] = []

    package init(assistantID: String, selectedID: String? = nil, messageID: String, agentMode: AgentMode, sendOptions: MessageSendOptions, localProviders: [LocalProviderConfig], capturedRoute: CapturedDirectRoute, turnSessionID: String? = nil, capturedProjectRoot: String, capturedToolRoot: String, capturedModelID: String, capturedParameters: ModelCallParameters, priorTurnsForContext: [ChatHistoryBuilder.Turn], earlyPreparedSessionID: String? = nil, sendSessionID: String? = nil, appendedUserMessageID: String? = nil, earlySendInfo: MessageSendInfo) {
        self.assistantID = assistantID
        self.selectedID = selectedID
        self.messageID = messageID
        self.agentMode = agentMode
        self.sendOptions = sendOptions
        self.localProviders = localProviders
        self.capturedRoute = capturedRoute
        self.turnSessionID = turnSessionID
        self.capturedProjectRoot = capturedProjectRoot
        self.capturedToolRoot = capturedToolRoot
        self.capturedModelID = capturedModelID
        self.capturedParameters = capturedParameters
        self.priorTurnsForContext = priorTurnsForContext
        self.earlyPreparedSessionID = earlyPreparedSessionID
        self.sendSessionID = sendSessionID
        self.appendedUserMessageID = appendedUserMessageID
        self.earlySendInfo = earlySendInfo
    }
}
