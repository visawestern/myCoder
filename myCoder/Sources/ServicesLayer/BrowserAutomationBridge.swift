import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
/// Abstraction over a controllable browser (plan Раздел 12 Блок 3 п.27). The
/// live implementation drives Playwright MCP; tests inject a scripted bridge.
/// All methods are async and side-effecting on a real browser tab.
package protocol BrowserAutomationBridge {
    /// Navigate the tab to a URL.
    /// - Input: `url` — адрес перехода.
    /// - Output: none; throws on transport failure.
    /// - What: переход вкладки по адресу.
    /// - Dependencies: none.
    func navigate(to url: String) async throws
    /// Type text into the element matching `selector` (optionally char-by-char).
    /// `pressEnter: false` skips the Enter sequence — Round 30: some vendors
    /// (qwen.ai) clear the input on a synthetic Enter instead of submitting;
    /// button-driven submission with verification is then used.
    /// - Input: текст, селектор, режим ввода и Enter.
    /// - Output: none; throws on transport failure.
    /// - What: печать в элемент по селектору.
    /// - Dependencies: none.
    func typeText(_ text: String, into selector: String, humanized: Bool, pressEnter: Bool) async throws
    /// Click the element matching `selector`.
    /// - Input: `selector` элемента.
    /// - Output: none; throws on transport failure.
    /// - What: клик по элементу.
    /// - Dependencies: none.
    func click(selector: String) async throws
    /// Click the first element matching `selector` whose visible text equals
    /// `text` (exact match, then partial fallback). Returns true if matched.
    /// Default implementation falls back to `click(selector:)` for test fakes.
    /// - Input: селектор и видимый текст.
    /// - Output: true при совпадении и клике.
    /// - What: клик по тексту внутри селектора.
    /// - Dependencies: `click(selector:)` в дефолтной реализации.
    @discardableResult func clickByText(selector: String, text: String) async throws -> Bool
    /// Read the text content of the element matching `selector` (latest response).
    func readText(selector: String) async throws -> String
    /// Read the text of the LAST element matching `selector` (F-LLM-3): bound
    /// remote chats accumulate answers, and first-match reads watched the
    /// oldest assistant message forever. Default falls back to `readText`.
    func readTextLast(selector: String) async throws -> String
    /// Return a lightweight DOM fingerprint so a newly appended response can be
    /// distinguished from an unchanged response with identical text.
    func responseFingerprint(selector: String) async throws -> String
    /// Fingerprint of the LAST element matching `selector` (F-LLM-3).
    /// Default falls back to `responseFingerprint`.
    func responseFingerprintLast(selector: String) async throws -> String
    /// Whether an element matching `selector` currently exists/visible.
    func exists(selector: String) async throws -> Bool
    /// Full visible page text (for captcha/login inference).
    func pageText() async throws -> String
    /// Current tab URL.
    func currentURL() async throws -> String
    /// All cookies for the current origin (name, value, expiry epoch).
    func cookies() async throws -> [BrowserCookie]
    /// Restore cookies into the browser context.
    func setCookies(_ cookies: [BrowserCookie]) async throws
    /// Restore origin-scoped localStorage into the browser page before navigation.
    func setLocalStorage(_ values: [String: String]) async throws
    /// Take a screenshot of a region (for showing captcha in-chat); returns PNG bytes.
    func screenshot(selector: String?) async throws -> Data
    /// Request the vendor UI to stop the current generation.
    /// Test doubles may keep the default no-op implementation.
    func stopGeneration() async throws
    /// Sleep for the given milliseconds (host-controlled so tests are instant).
    func wait(ms: Int) async
    /// Wait for a selector to appear in the DOM (up to timeoutMs).
    func waitForSelector(selector: String, timeout: Int) async throws
    /// Read model names from a custom dropdown using a vendor-specific selector.
    func readModelItems(modelItemSelector: String) async throws -> [String]
    /// Read visible, selectable leaf candidates with DOM metadata.
    func readModelCandidates(modelItemSelector: String) async throws -> [WebModelDOMItem]
    /// Click a visible element whose normalized text exactly matches the label.
    @discardableResult func clickVisibleTextExact(selector: String, text: String) async throws -> Bool
    /// Read selectable model labels from the currently open model surface,
    /// including vendors whose menu items have no stable model class/role.
    func readVisibleModelCandidates() async throws -> [WebModelDOMItem]
    /// Evaluate JavaScript in the web view and return the result.
    func evaluateJS(_ script: String) async throws -> Any?
}

extension BrowserAutomationBridge {
    /// Default: fall back to `click(selector:)` so test fakes don't break.
    @discardableResult package func clickByText(selector: String, text: String) async throws -> Bool {
        try await click(selector: selector)
        return true
    }

    /// Default: poll exists() until timeout.
    package func waitForSelector(selector: String, timeout: Int = 5000) async throws {
        let deadline = Date().addingTimeInterval(Double(timeout) / 1000.0)
        while Date() < deadline {
            if try await exists(selector: selector) { return }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }

    /// Default: derive a conservative fingerprint from visible text. Real
    /// bridges override this with DOM node count/markup so repeated text still
    /// counts as a new response after a successful submit.
    package func responseFingerprint(selector: String) async throws -> String {
        try await readText(selector: selector)
    }

    /// Default: last-element reads fall back to first-match reads so test
    /// fakes stay source-compatible; the real bridge overrides with
    /// querySelectorAll-last (F-LLM-3).
    package func readTextLast(selector: String) async throws -> String {
        try await readText(selector: selector)
    }

    package func responseFingerprintLast(selector: String) async throws -> String {
        try await responseFingerprint(selector: selector)
    }

    /// Default: no-op for test doubles without a real browser.
    package func stopGeneration() async throws {}

    /// Default: empty list (test fakes override).
    package func readModelItems(modelItemSelector: String) async throws -> [String] { [] }

    package func readModelCandidates(modelItemSelector: String) async throws -> [WebModelDOMItem] {
        let labels = try await readModelItems(modelItemSelector: modelItemSelector)
        return labels.enumerated().map { index, label in
            WebModelDOMItem(label: label,
                            identity: "fallback-\(index)-\(label)",
                            isVisible: true,
                            isSelectable: true,
                            isDisabled: false,
                            isLeaf: true,
                            sourceSelector: modelItemSelector)
        }
    }

    @discardableResult package func clickVisibleTextExact(selector: String, text: String) async throws -> Bool {
        try await clickByText(selector: selector, text: text)
    }

    /// Default: reuse the structured selector fallback so existing test fakes
    /// remain source-compatible; the real DOM scan runs in the browser engine
    /// via the REST bridge (/page/evaluate).
    package func readVisibleModelCandidates() async throws -> [WebModelDOMItem] {
        var result: [WebModelDOMItem] = []
        for selector in ["[role='option']", "[role='menuitem']", "[class*='model-item']", "[class*='model-option']"] {
            result.append(contentsOf: try await readModelCandidates(modelItemSelector: selector))
        }
        return result
    }

    /// Default: no-op for test doubles without a real browser.
    package func setLocalStorage(_ values: [String: String]) async throws {}

    /// Default: nil (test fakes override).
    package func evaluateJS(_ script: String) async throws -> Any? { nil }

    /// Attach an image (raw bytes + MIME) to the chat composer so the web
    /// model receives it as a real attachment — web chats (Kimi/Qwen/
    /// ChatGPT/Claude) all support vision, but only through their upload
    /// flow, not through pasted base64 text. Default: unsupported (false).
    package func attachImageToComposer(data: Data, mime: String) async throws -> Bool { false }
}

package struct WebModelDOMItem: Codable, Equatable, Hashable {
    package let label: String
    package let identity: String
    package let isVisible: Bool
    package let isSelectable: Bool
    package let isDisabled: Bool
    package let isLeaf: Bool
    package let sourceSelector: String
    /// Full multiline innerText of the item (tier badges, "Upgrade" actions).
    /// Nil for legacy producers; consumers must treat it as "".
    package var fullText: String?

    package init(label: String, identity: String, isVisible: Bool, isSelectable: Bool, isDisabled: Bool, isLeaf: Bool, sourceSelector: String, fullText: String? = nil) {
        self.label = label
        self.identity = identity
        self.isVisible = isVisible
        self.isSelectable = isSelectable
        self.isDisabled = isDisabled
        self.isLeaf = isLeaf
        self.sourceSelector = sourceSelector
        self.fullText = fullText
    }

    /// Convenience: fullText when present, else the label.
    package var displayFullText: String { fullText ?? label }
}

package struct BrowserCookie: Codable, Equatable {
    package let name: String
    package let value: String
    package let domain: String
    package let path: String
    package let expiresEpoch: TimeInterval?
    package let httpOnly: Bool
    package let secure: Bool

    package init(name: String, value: String, domain: String, path: String = "/",
         expiresEpoch: TimeInterval? = nil, httpOnly: Bool = false, secure: Bool = true) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.expiresEpoch = expiresEpoch
        self.httpOnly = httpOnly
        self.secure = secure
    }
}

/// Executes an emulated tool call against the real project (plan Блок 2 п.16).
/// Injected so WebChatDriver can be tested with a fake executor and used in the
/// app with the same executors that back native ACP/serve tool calls.
package protocol WebToolExecutor {
    func execute(_ call: WebToolCall) async -> String
    /// Execute a call the driver already approved (user tapped Allow on the
    /// approval card). Implementations MUST NOT re-run the approval gate
    /// when userApproved is true — otherwise Allow can never take effect
    /// (live 2026-09-12: the user approved run_command, the driver called
    /// execute, the executor re-blocked it with the same gate message).
    func execute(_ call: WebToolCall, userApproved: Bool) async -> String
}

/// Events surfaced to the UI during a web-chat turn (plan Блок 3 п.34).
package enum WebChatEvent: Equatable {
    case streaming(String)              // partial response text
    case toolCall(WebToolCall)          // model requested a tool
    case toolResult(name: String, result: String)
    case captchaDetected(screenshotPNG: Data)
    case loggedOut
    case final(String)                  // final answer text
    case error(String)
    case iterationLimitReached
    case idleLoopStopped(tool: String)   // harness-tax C3: same call 3rd time — stopped before re-executing
    case promptSplit(parts: Int)        // large prompt sent as N messages
    case sessionLimitReached            // model reported conversation too long
    case sessionRestarted               // fresh session seeded with carry-over
    case modelInjectionFailed(String)   // could not set the selected model in web UI
    case effortInjectionFailed(String)  // could not set the selected effort in web UI
    case approvalRequired(tool: String, message: String) // user approval is required before a mutation
    case approvalRequest(WebToolApprovalRequest)          // blocking Allow/Deny dialog, driver awaits the verdict
    case kimiQuotaExhausted                    // Kimi HARD quota hit, switching to Fast
    case kimiOverloaded                        // Kimi TRANSIENT overload modal — dismiss, wait, retry same session
}

/// Tool-approval request with a continuation the driver awaits: the UI
/// records the pending request, shows the Allow/Deny card, and resolves the
/// box when the user answers. The driver blocks (bounded) until then.
package struct WebToolApprovalRequest: Equatable, Sendable {
    package let id: String
    package let tool: String
    package let message: String
    /// True when the call is a destructive shell command; the chat renders
    /// the RED confirmation card.
    package var isDestructive: Bool = false

    package init(id: String, tool: String, message: String, isDestructive: Bool = false) {
        self.id = id
        self.tool = tool
        self.message = message
        self.isDestructive = isDestructive
    }

}

/// Thread-safe one-slot approval mailbox + bounded wait for the driver.
/// Состояние ящика под `Mutex` (книга, п. 4.2); ожидание — на семафоре вне замка.
package final class WebToolApprovalBox: Sendable {

    private struct State: Sendable {
        var pending: WebToolApprovalRequest?
        var answer: Bool?
        var answeredID: String?
    }

    package init() {}

    private let state = Mutex(State())
    private let answerSemaphore = DispatchSemaphore(value: 0)

    /// Called by the driver (any thread) right before emitting the event.
    /// - Input: новый запрос одобрения.
    /// - Output: нет.
    /// - What: открывает новое поколение ящика одной операцией `withLock`.
    /// - Dependencies: `Mutex`.
    package func post(_ request: WebToolApprovalRequest) {
        state.withLock { state in
            state.pending = request
            state.answer = nil
            // Новое поколение: вердикт прошлого запроса больше не действует.
            state.answeredID = nil
        }
    }

    /// Called by the UI when the user taps Allow/Deny.
    /// - Input: id запроса и вердикт.
    /// - Output: нет.
    /// - What: проверка id и запись вердикта — один `withLock`; семафор — вне замка.
    /// - Dependencies: `Mutex`, `DispatchSemaphore`.
    package func resolve(id: String, approved: Bool) {
        let accepted = state.withLock { state -> Bool in
            // Only the current request may be resolved; a stale answer is dropped.
            guard state.pending?.id == id, state.answer == nil else { return false }
            state.answer = approved
            state.answeredID = id
            state.pending = nil
            return true
        }
        if accepted { answerSemaphore.signal() }
    }

    /// The currently pending request, if any (for UI restore after re-render).
    /// - Input: нет.
    /// - Output: ожидающий запрос или nil.
    /// - What: чтение под замком.
    /// - Dependencies: `Mutex`.
    package func current() -> WebToolApprovalRequest? {
        state.withLock { $0.pending }
    }

    /// Whether the request `id` was answered and with what verdict.
    /// - Input: id запроса.
    /// - Output: вердикт или nil.
    /// - What: чтение под замком.
    /// - Dependencies: `Mutex`.
    package func verdict(for id: String) -> Bool? {
        state.withLock { state in
            guard state.answeredID == id else { return nil }
            return state.answer
        }
    }

    /// Bounded wait for the user's verdict; nil on timeout/cancellation.
    ///
    /// Остаточный сигнал прошлого поколения (пользователь ответил уже после
    /// таймаута) потребляется, но не завершает ТЕКУЩЕЕ ожидание: без
    /// answeredID текущего запроса ждём дальше до дедлайна (аудит 2026-12-09).
    /// - Input: тайм-аут в секундах.
    /// - Output: вердикт или nil по тайм-ауту.
    /// - What: ждёт семафор до дедлайна, вердикт читает под замком.
    /// - Dependencies: `DispatchSemaphore`, `Mutex`.
    package func awaitAnswer(timeoutSeconds: Int) -> Bool? {
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutSeconds))
        while true {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { return nil }
            if answerSemaphore.wait(timeout: .now() + remaining) == .timedOut {
                return nil
            }
            let (verdict, answered) = state.withLock { ($0.answer, $0.answeredID) }
            if answered != nil { return verdict }
        }
    }
}

/// Vendor selector set resolved from web_providers_catalog.json (plan Блок 1 п.10).
package struct WebVendorSelectors: Equatable {
    package let input: String
    package let sendButton: String
    package let responseContainer: String
    package let stopButton: String

    package init(input: String, sendButton: String, responseContainer: String, stopButton: String) {
        self.input = input
        self.sendButton = sendButton
        self.responseContainer = responseContainer
        self.stopButton = stopButton
    }

}
