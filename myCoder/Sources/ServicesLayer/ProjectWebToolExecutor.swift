import Foundation

import MyCoderCore
import MyCoderServicesLogging
import MyCoderStorage
/// Real WebToolExecutor that runs the emulated tools against the current
/// project directory (plan Раздел 12 Блок 2 п.16). Used when a web model asks
/// for a tool via the emulated protocol. Path-safety is enforced by the driver
/// (validate) before execution; this executor still resolves inside the root.
/// When an `undoManager` is provided (normal production use), file-modifying
/// tools snapshot + record undo entries and append `request_history` rows, so
/// real tool operations feed the project's undo stack (Раздел 7 п.12-14).
/// `accessLevel` enforces the gate (Раздел 12 п.18): mutating tools follow the
/// edit policy, `run_command` only ever executes at `.fullAccess` and runs as a
/// real bounded shell process against the project directory.
package struct ProjectWebToolExecutor: WebToolExecutor {
    package var singleFileDeliverable = false
    var creatingFirstProjectFile = false
    /// Working root of the executor; a project-less chat rebound to a project
    /// updates it (and `isProjectless`) in place so the SAME turn continues.
    package var projectRoot: String
    package let fileManager: FileManager
    package let undoManager: ProjectUndoManager?
    package let sessionId: String?
    /// Журнал окружения; у отдельного вызова без чата может отсутствовать.
    package let console: ChatConsole?

    /// - Input: строка диагностики этого исполнителя.
    /// - Output: нет.
    /// - What: Direct передаёт журнал окружения; прежние callers сохраняют
    ///   старый путь записи без изменения настроек или прав.
    /// - Dependencies: ChatConsole, ChatConsoleLog.
    func recordConsole(_ line: String) async {
        await console?.record(sessionId, line)
    }
    /// Номер сообщения модели, во время которого выполняется инструмент:
    /// правки файлов привязываются к нему для точного отката диалога.
    package let messageId: String?
    package let accessLevel: AccessLevel
    /// True when the open chat has no project folder. File-changing tools are
    /// then refused until the user creates a project (see `ProjectlessWriteLogic`).
    package var isProjectless: Bool
    /// Scoped find shortcut requires the host's exact registered chat owner.
    /// Default nil for generic callers; rebinding invalidates any captured scope.
    package var projectSearchScope: ProjectContinuationEvidence.ProjectSearchScope?
    /// Host implementation dependency; production uses fixed installed-runtime metadata.
    var runtimeProbeMetadata: ProjectRuntimeProbe.Metadata = .installed
    var effectiveProjectSearchScope: ProjectContinuationEvidence.ProjectSearchScope? {
        guard !isProjectless, let scope = projectSearchScope,
              scope.matches(sessionID: sessionId, workingDirectory: projectRoot) else { return nil }
        return scope
    }
    /// Host hook that asks the user to create a project folder. Input is the
    /// suggested folder name; output is the created project root, or nil when
    /// the user declined. Called only for file-changing tools in a projectless
    /// chat, before any write happens.
    package var projectlessWritePrompt: (@MainActor (String) async -> String?)?
    /// Host-only validity check performed immediately before the selected-root write.
    package var projectlessWriteSelectionCurrent: (@MainActor (String) -> Bool)?
    /// Host-only receipt for a successful, exclusive first write in the selected folder.
    package var projectlessFirstWriteCompleted: (@MainActor (URL) -> Void)?
    /// Home directory for user-global reads (installed skills). Defaults to
    /// the real home; injectable so skill tests use a temp sandbox.
    package let homeDirectory: URL
    package var bridge: BrowserAutomationBridge?
    package var selectors: WebVendorSelectors?
    /// When true, a successful write/edit of a code file appends the language
    /// server's diagnostics to the tool result. Production turns enable it;
    /// unit tests stay hermetic (no server processes).
    package var automaticDiagnostics = false
    /// Авто-перенаправление plan-режима (owner 2026-12-08): write/edit идут
    /// в виртуальную память чата по обычным путям модели, читать — сначала
    /// виртуальный оверлей. Хост выставляет флаг по AgentMode == .plan;
    /// модели про plan:// знать не нужно.
    package var planWorkspaceRedirect = false
    /// Инъекция fetch-функции для `web_search` (мок ТОЛЬКО в тестах):
    /// принимает URL запроса, возвращает HTML-выдачу. `nil` — реальный
    /// сетевой запрос через `URLSession`.
    package var webSearchFetch: ((URL) async throws -> String)? = nil
    /// DI-шов для тестов: заменяет решение access gate. Дефолт nil — реальный
    /// `WebToolAccessGate.permission` (прод-поведение не меняется).
    package var accessDecision: ((WebToolCall, AccessLevel, String) -> Bool)? = nil
    /// Optional per-call host receipt only from a typed local quote-shaped listing failure.
    var repeatReadEvidence: (@Sendable (ToolCallRepeatCache.ReadEvidence) -> Void)? = nil
    /// Per-dispatch receipt emitted only by successful physical text/list I/O.
    var physicalLocalReadObservation: (@Sendable (OrdinaryPhysicalLocalReadObservation) -> Void)? = nil
    /// Per-dispatch fact emitted only by a caught project-contained local read failure or failed text window.
    var physicalLocalReadFailureObservation: (@Sendable (OrdinaryPhysicalLocalReadFailureObservation) -> Void)? = nil
    /// MCP-рантайм для квалифицированных вызовов `mcp__<server>__<tool>`:
    /// по умолчанию живой рантайм из `services`, в тестах подставляется фейк.
    package var mcpRuntime: (any MCPToolCalling)?
    /// Installed only by the exact captured local turn runtime, once per invocation.
    var capturedExecutionFence: CapturedToolExecutionFence?
    /// Сервисы инструментов приложения (книга, п. 3.4): фоновые команды,
    /// журнал доказательств, память плана, LSP и MCP. Копии исполнителя
    /// делят один набор.
    package let services: ToolRuntimeServices
    /// T2 (ревью 2026-12-13): вызов одобрен пользователем на красной
    /// карточке разрушительной команды — внутренняя модель его не
    /// перепроверяет. Ставится только в `execute(_:userApproved:destructiveCardApproved:)`.
    private(set) var destructiveCardApproved = false
    /// Внешние источники этого хода (книга, п. 8.2); копии исполнителя делят одну запись.
    package var untrustedSources = TurnUntrustedSources()
    /// True only on the private executor copy of a single assessed dispatch.
    var assessedCommand = false
    /// Only the originating runtime can install this short-lived physical admission check.
    var delegatedCurrent: (@MainActor @Sendable () -> Bool)?
    var delegatedDispatch: (call: WebToolCall, risk: OrchestratorToolRisk)?

    /// Whether this call needs an explicit approval card.
    ///
    /// - Input: canonicalized tool call plus the injected test decision.
    /// - Output: true when the call may not run without the user.
    /// - What: delegates to the injected decision in tests, otherwise to the
    ///   real access gate.
    /// - Dependencies: `WebToolAccessGate`.
    private func needsApproval(for call: WebToolCall) -> Bool {
        if let accessDecision { return accessDecision(call, accessLevel, projectRoot) }
        return WebToolAccessGate.permission(for: call, accessLevel: accessLevel, projectRoot: projectRoot,
            projectSearchScope: effectiveProjectSearchScope,
            afterExternalRead: untrustedSources.hasExternalRead) == .requireApproval
    }

    /// - Input: корень проекта, файловая система, журнал отката, чат,
    ///   сообщение, уровень доступа, флаг «без проекта», запрос создания
    ///   проекта, домашний каталог, консоль и сервисы инструментов
    ///   (без них — свой пустой набор, как в тестах).
    /// - Output: исполнитель.
    /// - What: запоминает параметры; MCP-рантайм берётся из сервисов.
    /// - Dependencies: `ToolRuntimeServices`.
    package init(projectRoot: String,
         fileManager: FileManager = .default,
         undoManager: ProjectUndoManager? = nil,
         sessionId: String? = nil,
         messageId: String? = nil,
         accessLevel: AccessLevel = .askBeforeChanges,
         isProjectless: Bool = false,
         projectlessWritePrompt: (@MainActor (String) async -> String?)? = nil,
         homeDirectory: URL? = nil,
         console: ChatConsole? = nil,
         services: ToolRuntimeServices = ToolRuntimeServices()) {
        self.services = services
        self.mcpRuntime = services.mcp
        self.projectRoot = projectRoot
        self.fileManager = fileManager
        self.undoManager = undoManager
        self.sessionId = sessionId
        self.console = console
        self.messageId = messageId
        self.accessLevel = accessLevel
        self.isProjectless = isProjectless
        self.projectlessWritePrompt = projectlessWritePrompt
        self.homeDirectory = homeDirectory ?? fileManager.homeDirectoryForCurrentUser
    }

    /// Исполнитель с подключённым мостом браузера.
    ///
    /// Direct-модели (локальные и OpenAI-совместимые) исполняют инструменты
    /// на хосте, но исполнитель создавался без моста — и `browser_fetch`
    /// отвечал «requires an active browser session (bridge not available)»
    /// даже при живом движке на 5390 (живой прогон 2026-11-04: mercury-3
    /// получил эту ошибку и ушёл на web_fetch). Мост берётся из общего
    /// менеджера, поэтому профиль и порт те же, что у движка.
    /// Executor with the browser bridge connected.
    ///
    /// - Input: project root, access level, optional session/message IDs,
    ///   projectless flag, browser tab key and the app's tool services.
    /// - Output: a configured executor.
    /// - What: attaches the shared anti-browser bridge and automatic
    ///   diagnostics so `browser_fetch` works for direct models.
    /// - Dependencies: `AntiBrowserTabManager`, `ProjectUndoManager`.
    @MainActor
    package static func bridged(projectRoot: String,
                        accessLevel: AccessLevel = .askBeforeChanges,
                        sessionId: String? = nil,
                        messageId: String? = nil,
                        isProjectless: Bool = false,
                        tabKey: String? = "tools",
                        planWorkspaceRedirect: Bool = false,
                        console: ChatConsole? = nil,
                        services: ToolRuntimeServices,
                        makeUndoManager: (String) throws -> ProjectUndoManager = ProjectUndoManager.init(projectPath:)
    ) -> ProjectWebToolExecutor {
        // A standalone chat's fallback working directory is not a project. Creating
        // an undo namespace there changes the schema of the pinned predecessor store.
        var executor = ProjectWebToolExecutor(
            projectRoot: projectRoot,
            undoManager: isProjectless ? nil : (try? makeUndoManager(projectRoot)),
            sessionId: sessionId,
            messageId: messageId,
            accessLevel: accessLevel,
            isProjectless: isProjectless,
            console: console,
            services: services
        )
        if let tabKey, !tabKey.isEmpty {
            let bridge = AntiBrowserTabManager.shared.bridge(tabKey: tabKey)
            if bridge.tabKey.utf8.elementsEqual(tabKey.utf8) { executor.bridge = bridge }
        }
        executor.automaticDiagnostics = true
        executor.planWorkspaceRedirect = planWorkspaceRedirect
        return executor
    }

    /// Execute one call when no direct user verdict exists.
    ///
    /// - Input: canonicalized model call.
    /// - Output: tool result text; refusals are returned, never thrown.
    /// - What: applies the host git policy, project rules and projectless
    ///   guard before the access gate, then runs the tool.
    /// - Dependencies: `GitToolPolicy`, `ProjectToolRuleGate`,
    ///   `WebToolAccessGate`.
    package func execute(_ call: WebToolCall) async -> String {
        await executeAutomatically(call, liveAccessLevel: nil).text
    }

    /// A refusal from a changed permission or stopped turn is not a tool
    /// result: the caller must not cache it over a later explicit verdict.
    enum AutomaticExecution {
        case result(String)
        case admissionRefused(String)
        case cancelled(String)

        var text: String {
            switch self {
            case .result(let text), .admissionRefused(let text), .cancelled(let text): return text
            }
        }
    }

    /// - Input: call and optional late read of the active turn's permission.
    /// - Output: normal tool result or a refusal before dispatch.
    /// - What: the snapshot and current permission must both allow automatic
    ///   execution. An explicit per-call verdict uses the separate entry point.
    /// - Dependencies: host git/project gates, WebToolAccessGate, run.
    func executeAutomatically(
        _ call: WebToolCall,
        decision: OrchestratorToolRisk? = nil,
        liveAccessLevel: (@MainActor () -> AccessLevel?)?
    ) async -> AutomaticExecution {
        // Keep the original ordering of the host git, project rules,
        // projectless prompt and captured access gates.
        if let refusal = GitToolPolicy.refusal(call: call, hasDirectUserApproval: false) {
            return .admissionRefused(refusal)
        }
        if let refusal = ProjectToolRuleGate.refusal(call: call, projectRoot: projectRoot) {
            return .admissionRefused(refusal)
        }
        if let outcome = await projectlessWriteOutcome(for: call, approved: false, decision: decision, liveAccessLevel: liveAccessLevel) {
            return outcome
        }
        if let decision {
            guard let liveAccessLevel, accessLevel == .askBeforeChanges, accessDecision == nil,
                  await liveAccessLevel() == .askBeforeChanges, !Task.isCancelled else {
                return .cancelled(ToolCallSkipReason.cancelled.text)
            }
            guard decision != .manual, OrchestratorToolRisk.route(call, executor: self) == decision else {
                return .admissionRefused("denied: project, target or trust boundary changed before execution")
            }
            if case .blocked(let refusal) = WebToolAccessGate.permission(for: call,
                accessLevel: accessLevel, projectRoot: projectRoot,
                projectSearchScope: effectiveProjectSearchScope, afterExternalRead: untrustedSources.hasExternalRead) {
                return .admissionRefused(refusal)
            }
            guard let delegatedCurrent, await delegatedCurrent(), !Task.isCancelled else {
                return .cancelled(ToolCallSkipReason.cancelled.text)
            }
            var scoped = self
            scoped.assessedCommand = decision == .assess
            scoped.delegatedDispatch = (call, decision)
            return .result(await scoped.run(call))
        }
        if needsApproval(for: call) {
            return .admissionRefused(approvalMessage(for: call))
        }
        if let liveAccessLevel {
            // Check after asynchronous preflight, at the actual automatic
            // dispatch boundary. A later grant cannot relax the snapshot above.
            guard let current = await liveAccessLevel(), !Task.isCancelled else {
                return .cancelled(ToolCallSkipReason.cancelled.text)
            }
            if let refusal = automaticAccessRefusal(for: call, current: current) {
                return .admissionRefused(refusal)
            }
        }
        return .result(await run(call))
    }

    /// - Input: the exact tool call and live permission already read before dispatch.
    /// - Output: the refusal text, or nil when the automatic access gate admits the call.
    /// - What: synchronously rechecks changed permission and captured search scope.
    /// - Dependencies: WebToolAccessGate, effectiveProjectSearchScope, approvalMessage.
    private func automaticAccessRefusal(for call: WebToolCall, current: AccessLevel) -> String? {
        // The selected directory can become stale while awaiting the live gate.
        // Revalidate any captured search scope even when the access level is unchanged.
        guard current != accessLevel || (projectSearchScope != nil
            && WebToolProtocolEmulator.canonicalized(call).name == WebEmulatedTool.runCommand.rawValue) else {
            return nil
        }
        switch WebToolAccessGate.permission(
            for: call, accessLevel: current, projectRoot: projectRoot,
            projectSearchScope: effectiveProjectSearchScope,
            afterExternalRead: untrustedSources.hasExternalRead
        ) {
        case .allow: return nil
        case .blocked(let reason): return reason
        case .requireApproval: return approvalMessage(for: call, accessLevel: current)
        }
    }

    /// - Input: the scoped executor copy of a single delegated invocation.
    /// - Output: a late refusal or nil for an unchanged current route.
    /// - What: rechecks owner and project policy after async dispatch preparation.
    /// - Dependencies: capturedExecutionFence, OrchestratorToolRisk.
    func delegatedDispatchRefusal() async -> String? {
        guard let delegatedDispatch else { return nil }
        guard let delegatedCurrent, await delegatedCurrent(), !Task.isCancelled else {
            return capturedExecutionFence?.refuse(.cancelled) ?? ToolCallSkipReason.cancelled.text
        }
        guard OrchestratorToolRisk.route(delegatedDispatch.call, executor: self) == delegatedDispatch.risk else {
            let reason = "denied: project, target or trust boundary changed before physical dispatch"
            return capturedExecutionFence?.refuse(.denied(reason)) ?? reason
        }
        return nil
    }

    /// Исполнить вызов после ответа пользователя на карточку.
    ///
    /// - Input: вызов; `userApproved` — пользователь разрешил вызов;
    ///   `destructiveCardApproved` — разрешил именно на красной карточке
    ///   разрушительной команды.
    /// - Output: результат инструмента или отказ.
    /// - What: правила проекта и git остаются обязательными; одобрение
    ///   снимает только гейт доступа, а красная карточка — ещё и повторную
    ///   проверку команды внутренней моделью (T2, ревью 2026-12-13).
    /// - Dependencies: `GitToolPolicy`, `ProjectToolRuleGate`, `run`.
    package func execute(_ call: WebToolCall, userApproved: Bool, destructiveCardApproved: Bool) async -> String {
        guard destructiveCardApproved, userApproved else {
            return await execute(call, userApproved: userApproved)
        }
        var approved = self
        approved.destructiveCardApproved = true
        return await approved.execute(call, userApproved: true)
    }

    /// - Input: `call`; `userApproved` — прямое решение пользователя.
    /// - Output: текст результата инструмента.
    /// - What: прямое одобрение снимает gate для guarded git-действия, но не для shell git.
    /// - Dependencies: `GitToolPolicy`, `planModeDenial`, `needsApproval`, `run`.
    package func execute(_ call: WebToolCall, userApproved: Bool) async -> String {
        // Direct approval unlocks a guarded git action, never shell git and
        // never a checkout-based file restore. Project rules stay binding.
        if let refusal = GitToolPolicy.refusal(
            call: call, hasDirectUserApproval: userApproved) {
            return refusal
        }
        // An explicit approval covers the access gate, never the project's own
        // rules: "only git commit and push" stays binding even at Full access.
        if let refusal = ProjectToolRuleGate.refusal(call: call, projectRoot: projectRoot) {
            return refusal
        }
        if let outcome = await projectlessWriteOutcome(for: call, approved: userApproved, liveAccessLevel: nil) {
            return outcome.text
        }
        if userApproved { return await run(call) }
        if let denial = planModeDenial(for: call) { return denial }
        // Do not re-enter execute(_:) here: it would run the project gate a
        // second time and ask the user twice.
        if needsApproval(for: call) {
            return approvalMessage(for: call)
        }
        return await run(call)
    }
    // MARK: - Shell-safe git command construction (Round 29 R1)
    //
    // Model-supplied git arguments used to be interpolated raw into a
    // `/bin/zsh -c <command>` invocation, so a crafted commit message like
    // `x" && touch pwned && echo "` escaped the surrounding quotes and ran
    // arbitrary shell beyond what the approved operation implies. Every
    // interpolated value now goes through `shellQuoted`, and numeric options
    // through `sanitizedNumber`.

    /// Injected by the chat panel for API-backed routes: launches the task as
    /// a real sub-agent chat (child session in the database, listed in the
    /// right panel). nil keeps the legacy browser-session path.
    package var subagentLauncher: ((String, String) async -> String)?

    /// Injected by the chat panel: the chat's expected tasks that may still
    /// change files. While any is in flight, commit and push are refused.
    package var expectedTaskGate: (() -> [ExpectedTask])?

    /// When set, this executor belongs to a sub-agent working in an isolated
    /// worktree: every file path and shell command must stay inside it.
    package var workerWorktreeRoot: String?
}
