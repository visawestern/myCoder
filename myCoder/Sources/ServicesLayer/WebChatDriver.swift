import Foundation

import MyCoderCore
import MyCoderStorage
/// Drives a full agentic loop over a plain web chat, turning a tool-less web
/// model into a coding agent (plan Раздел 12 Блок 2 п.15). Pure orchestration:
/// all browser I/O goes through `BrowserAutomationBridge` and all tool execution
/// through `WebToolExecutor`, so the loop is fully unit-testable with fakes and
/// runs against Playwright MCP + real executors in the app — no stubs.
package struct WebChatDriver {
    package let bridge: BrowserAutomationBridge
    package let executor: WebToolExecutor
    package let selectors: WebVendorSelectors
    package let config: WebProviderConfig
    package let projectRoot: String
    package let accessLevel: AccessLevel

    package init(bridge: BrowserAutomationBridge, executor: WebToolExecutor, selectors: WebVendorSelectors, config: WebProviderConfig, projectRoot: String, accessLevel: AccessLevel, randomUnit: @escaping () -> Double = { Double.random(in: 0..<1) }, pollIntervalMs: Int = 200, stabilityChecks: Int = 5, sendEnabledTimeoutMs: Int = 15000, injectModelAndEffortEnabled: Bool = true, approvalBox: WebToolApprovalBox? = nil, approvalWaitSeconds: Int = WebChatDriver.defaultApprovalWaitSeconds, preparedSystemPrompt: String? = nil, providerStoreDefaults: UserDefaults? = nil) {
        self.bridge = bridge
        self.executor = executor
        self.selectors = selectors
        self.config = config
        self.projectRoot = projectRoot
        self.accessLevel = accessLevel
        self.randomUnit = randomUnit
        self.pollIntervalMs = pollIntervalMs
        self.stabilityChecks = stabilityChecks
        self.sendEnabledTimeoutMs = sendEnabledTimeoutMs
        self.injectModelAndEffortEnabled = injectModelAndEffortEnabled
        self.approvalBox = approvalBox
        self.approvalWaitSeconds = approvalWaitSeconds
        self.preparedSystemPrompt = preparedSystemPrompt
        self.providerStoreDefaults = providerStoreDefaults
    }

    /// Injectable RNG for deterministic anti-ban jitter in tests.
    package var randomUnit: () -> Double = { Double.random(in: 0..<1) }
    /// Poll interval and stability window for end-of-generation detection.
    /// Audit 2026-09-08 (Kimi): bursty streams can pause >600 ms between the
    /// first token and the rest — 3 polls finalized on the first word
    /// ("Need") of a longer answer. 5 polls = 1 s of stillness.
    package var pollIntervalMs: Int = 200
    package var stabilityChecks: Int = 5
    /// Bound for waiting on a present AND enabled send button after typing
    /// (audit 2026-09-09: ChatGPT materializes it late; Qwen enables it
    /// late). Injectable so tests stay instant.
    package var sendEnabledTimeoutMs: Int = 15000
    /// When false, model/effort injection is skipped (used in unit tests where
    /// the fake bridge has no real web UI to configure).
    package var injectModelAndEffortEnabled: Bool = true
    /// Mailbox for blocking tool approvals: the driver posts a request, the
    /// UI shows an Allow/Deny card, and the driver waits for the verdict.
    /// Nil in unit tests — gated tools are then auto-declined.
    package var approvalBox: WebToolApprovalBox?
    /// How long the driver waits for the user to answer an approval card.
    /// Injectable so unit tests stay instant.
    package var approvalWaitSeconds: Int = WebChatDriver.defaultApprovalWaitSeconds
    package var preparedSystemPrompt: String? = nil
    /// UserDefaults domain used to persist the provider config after an
    /// emergency model switch. Production keeps `.standard`; tests inject an
    /// isolated suite so parallel suites cannot overwrite each other's config.
    package var providerStoreDefaults: UserDefaults? = nil
    /// Chat whose console gets the tool-call repair lines (book item 2.4); nil — AppLog only.
    package var consoleSessionID: String? = nil
    /// Счётчик ходов с ремонтом вызовов: панель ставит счётчик приложения
    /// (`AppEnvironment`), иначе счёт ведётся только в пределах драйвера.
    package var repairStats = ToolCallRepairStats()
    /// Vendor-retry pauses: clock, Retry-now button and status line (book item 1.2).
    package var retry = WebRetryControls()
    /// Production default: five minutes for the user to answer.
    package static let defaultApprovalWaitSeconds = 300

    /// Harness-tax C3: effective iteration ceiling — the configured budget
    /// capped at the 40-turn hard limit (KDD 2026: cuts TIME/HANG tails).
    /// - Input: `configured` — Int
    /// - Output: Int
    /// - What: Harness-tax C3: effective iteration ceiling — the configured budget capped at the 40-turn hard limit (KDD 2026: cuts TIME/HANG tails).
    /// - Dependencies: `IdleLoopDetector.hardIterationCap`
    package static func effectiveMaxIterations(configured: Int) -> Int {
        min(configured, IdleLoopDetector.hardIterationCap)
    }

    package struct ResponseBaseline {
        package let text: String
        package let fingerprint: String

        package init(text: String, fingerprint: String) {
            self.text = text
            self.fingerprint = fingerprint
        }

    }

    /// Run one user turn: inject the message, then loop tool-calls until the
    /// model produces a final answer or hits the iteration limit. Emits events
    /// (streaming/toolCall/toolResult/captcha/final) via `emit`.
    /// - Input: `userMessage` — String, `isFirstMessage` — Bool, `emit` — (WebChatEvent) -> Void, `skipSend` — Bool, `preSendFingerprint` — String?
    /// - Output: нет
    /// - What: Run one user turn: inject the message, then loop tool-calls until the model produces a final answer or hits the iteration limit. Emits events (streaming/toolCall/toolResult/captcha/final) via `emit`.
    /// - Dependencies: `WebChatEvent`, `StreamDiagnostics.log`, `WebChatDriver`, `LimitStabilityBox`, `RestartCountBox`, `WebChatSurfaceLogic.isKimiAgentModel`
    package func runTurn(userMessage: String, isFirstMessage: Bool, emit: (WebChatEvent) -> Void, skipSend: Bool = false, preSendFingerprint: String? = nil) async {
       StreamDiagnostics.log("🔄 [WebChatDriver] runTurn started, skipSend=\(skipSend)", channel: .agent)
        // Stability box for vendor-limit detection (audit 2026-09-09): a
        // single poll can catch a transient flash — the limit error throws
        // only after consecutive confirmations.
        let limitStability = LimitStabilityBox()
        // Reference-type counter for session restarts (progressive summarization).
        let restartCount = RestartCountBox()
        let repairTurnID = UUID().uuidString // "turns with repair" counter (book item 2.4)
        // One model-switch attempt per turn: after switching to Быстрый a
        // lingering paywall marker must fail honestly, not re-enter the
        // switch/restart cycle forever.
        var kimiSwitchAttempted = false
        // Set when the turn started directly on the Fast model after a
        // proactive switch: the browser is already on the verified model, so
        // model injection (which would re-select K3 from the stale config)
        // must be skipped.
        var kimiSwitchedAtStart = false
        do {
            try Task.checkCancellation()
            // Audit 2026-09-11: Kimi K3 is persistently overloaded (fullscreen
            // "too many people" dialog on the /agent surface). If the page
            // already shows quota markers with a K3-family model selected,
            // switch to Fast NOW instead of burning a send on K3 first. A
            // single poll suffices here — a false positive only costs a
            // switch to the usable Fast model, and SmartSend-submitted turns
            // are excluded (the message is already in flight).
            if !skipSend,
               config.vendor.id == "kimi",
               WebChatSurfaceLogic.isKimiAgentModel(config.selectedModel, vendor: config.vendor),
               await kimiQuotaImmediatelyVisible() {
                kimiSwitchAttempted = true
                emit(.streaming("Kimi \(config.selectedModel) unavailable — switching to Быстрый…"))
                let switched = await switchToFastModel(emit: emit)
                AppLog.append("🔀 [WebChatDriver] turn-start kimiQuota: switchToFastModel → \(switched)")
                if switched {
                    kimiSwitchedAtStart = true
                }
                // Не сдаёмся (директива 16.12, книга п. 1.2): проверка ниже
                // подождёт и повторит попытку, ход прекращает только «Стоп».
            }
            // Check session state before touching any model/effort controls. A
            // logged-out or captcha page must produce its actionable interruption
            // event rather than a misleading injection failure.
            // Лимит и перегрузка Kimi не завершают ход (директива 16.12):
            // ждём с растущей паузой и проверяем снова до «Стоп».
            guard try await waitForStartInterruptions(emit: emit, limitStability: limitStability) else { return }

            // Inject the selected model and effort before sending, so the web
            // UI reflects the user's current selection (plan Раздел 13 п.5).
            // Audit 2026-09-09 (ChatGPT live): when SmartSend already
            // submitted (skipSend), the page is mid-navigation to the new
            // remote chat — opening model/effort menus NOW races and kills
            // the in-flight submit (verified submit, empty home page, dead
            // turn). Injection runs only when THIS driver will type+click
            // itself; a submitted message already went out under the active
            // model and menus cannot retroactively change it.
            // A proactive turn-start switch to Fast already left the browser
            // on the verified model — injecting now would re-select K3 from
            // the stale config copy and undo the switch.
            if injectModelAndEffortEnabled && !skipSend && !kimiSwitchedAtStart {
                let injectionSucceeded = await injectModelAndEffort(emit: emit)
                guard injectionSucceeded else {
                    // Never type/send when the browser did not confirm the
                    // selected model or required effort. The caller may refresh
                    // the live catalog and retry this same local turn safely.
                   StreamDiagnostics.log("🔄 [WebChatDriver] runTurn: injection failed", channel: .agent)
                    return
                }
            }

            // Every user turn carries the complete instruction. SmartSend uses
            // the identical text and skipSend prevents duplicate submission.
            let preamble = turnSystemPreamble()
            let message = TurnDelivery.withSystem(preamble, modelText: userMessage)

            // If skipSend is true, SmartSend already typed and clicked.
            // Just get the baseline response and wait for the answer.
            let responseBaseline: ResponseBaseline
            if skipSend {
               StreamDiagnostics.log("🔄 [WebChatDriver] skipSend=true, getting baseline response", channel: .agent)
                let baselineText: String
                let baselineFingerprint: String
                if let preSendFingerprint {
                    // Round 30b: the answer may ALREADY be fully rendered by the
                    // time we get here (binding + injection took seconds). Use
                    // the fingerprint captured BEFORE SmartSend submitted so any
                    // post-send content counts as new.
                    baselineText = ""
                    baselineFingerprint = preSendFingerprint
                } else {
                    baselineText = (try? await readLatestResponse()) ?? ""
                    baselineFingerprint = (try? await bridge.responseFingerprintLast(selector: selectors.responseContainer)) ?? baselineText
                }
               StreamDiagnostics.log("🔄 [WebChatDriver] baseline: text_len=\(baselineText.count), fingerprint_len=\(baselineFingerprint.count)", channel: .agent)
                responseBaseline = ResponseBaseline(text: baselineText, fingerprint: baselineFingerprint)
            } else {
               StreamDiagnostics.log("🔄 [WebChatDriver] skipSend=false, calling sendPossiblyChunked", channel: .agent)
                responseBaseline = try await sendPossiblyChunked(message, emit: emit)
            }
            // Reference text for the own-echo guard in awaitResponse: what we
            // actually submitted last (SmartSend submits the raw user text,
            // the driver the preamble-wrapped message, tool turns the results
            // block). The loop state updates it after every later submit.
            let lastSentText = skipSend ? userMessage : message

            // Цикл инструментов идёт через общий движок хода (книга, п. 2.2).
            let loop = WebTurnLoopState(
                responseBaseline: responseBaseline, lastSentText: lastSentText, userMessage: userMessage,
                limitStability: limitStability, restartCount: restartCount, repairTurnID: repairTurnID,
                kimiSwitchAttempted: kimiSwitchAttempted)
            try await runEngineLoop(loop, emit: emit)
        } catch is CancellationError {
            return
        } catch let error as WebChatError {
            switch error {
            case .captchaResolutionAborted, .sessionLoggedOut:
                return
            default:
                emit(.error(error.localizedDescription))
            }
        } catch {
            emit(.error("\(error)"))
        }
    }
}
