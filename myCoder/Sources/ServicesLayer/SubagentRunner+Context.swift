import Foundation

import MyCoderCore
import MyCoderStorage
import MyCoderServicesLogging
/// Captured invocation values and provider transport for one sub-agent’s exact owner.
extension SubagentRunner {
    /// Where the sub-agent model call goes. Mirrors the parent chat's send
    /// route so the child runs on the same provider the user selected.
    package enum Transport {
        case openAICompatible(baseURL: URL, apiKey: String, model: String)
        case unsupported(reason: String)
    }

    package struct Context {
        /// Strictly scoped external search for an independently assigned expected-task strategy review.
        var strategySearchAuthorization: ExpectedTaskStrategySearchAuthorization?
        /// Test-only transport injection; production remains the native web_search implementation.
        var strategySearchFetch: ((URL) async throws -> String)?
        package let parentSessionID: String
        package let projectKey: String
        package let directory: String
        package let projectRoot: String
        package let transport: Transport
        var directTransport: DirectChatTransport = URLSessionDirectChatTransport()
        /// Extra instructions appended to the sub-agent system prompt. Empty
        /// for legacy callers; the orchestrator fills them per task.
        package var directives: [String] = []
        /// Only the actual parent tool host may attach captured guidance.
        package var capturedGuidance: CapturedSubagentGuidance?
        var capturedChild: CapturedGuidedSubagentChildWitness?
        /// Tools this child may run on its own. Defaults to the read-only set.
        package var allowedTools: Set<String> = SubagentRunner.readOnlyTools
        /// Isolated worktree this child works in. Nil = the project itself;
        /// when set, the executor refuses every path outside it.
        package var workingRoot: String? = nil
        /// Одобрение вызова у РОДИТЕЛЯ (книга/владелец 17.12): карточка всплывает
        /// в родительском чате с пометкой субагента. nil — вызовы исполняются
        /// без карточки (read-only набор, прежнее поведение).
        package var approvalRequest: ((WebToolCall) async -> Bool)?
        /// Гейт квот приложения (книга, п. 3.4); nil — без учёта квот.
        package var quotaGate: QuotaGate?
        package var requestDomain: RoleRequestDomain?
        /// A captured legacy expected-task route names its provider explicitly for quota resolution.
        package var requestProviderID: String?
        /// An explicitly quiet/test-owned diagnostic sink takes precedence over ambient diagnostics.
        package var requestDiagnostics: StreamDiagnostics.Sink?
        /// Opt-in captured expected-task owner checked at every physical request.
        package var requestAuthorization: DirectRequestDispatch.Authorization?
        /// Captured expected-task child persistence belongs to the explicit parent database.
        package var requestDatabase: DatabaseBridge?
        /// Only captured expected-task owners may opt into checked child creation/persistence.
        package var expectedTaskChildOwner: ExpectedTaskChildOwner?
        var expectedTaskChild: ExpectedTaskChildExecution?
        /// Local host receipt capture; never advertised to the worker model or its tools.
        var expectedTaskTerminalEvidenceSink: ExpectedTaskTerminalEvidenceSink?
        package var requestQuotaProviders: [CustomProvider]?
        package var console: ChatConsole?
        /// Сервисы инструментов приложения: фоновые команды субагента видны
        /// в панели терминала, память плана — общая с родителем.
        package var toolServices: ToolRuntimeServices

        package init(parentSessionID: String, projectKey: String, directory: String, projectRoot: String, transport: Transport, directives: [String] = [], allowedTools: Set<String> = SubagentRunner.readOnlyTools, workingRoot: String? = nil, approvalRequest: ((WebToolCall) async -> Bool)? = nil, quotaGate: QuotaGate? = nil, console: ChatConsole? = nil, toolServices: ToolRuntimeServices = ToolRuntimeServices()) {
            self.parentSessionID = parentSessionID
            self.projectKey = projectKey
            self.directory = directory
            self.projectRoot = projectRoot
            self.transport = transport
            self.directives = directives
            self.allowedTools = allowedTools
            self.workingRoot = workingRoot
            self.approvalRequest = approvalRequest
            self.quotaGate = quotaGate
            self.console = console
            self.toolServices = toolServices
        }

    }
}
