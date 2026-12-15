import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Аудит 2026-12-11, F06: `browser_fetch` со `script`/`click` выполнял JS и
/// клики в браузерном профиле с логинами пользователя без подтверждения.
@MainActor
@Suite("browser_fetch — script/click требуют подтверждения")
struct BrowserFetchInteractionGateTests {

    private func call(_ extra: [String: String]) -> WebToolCall {
        WebToolCall(name: "browser_fetch",
                    arguments: ["url": "https://example.com/"].merging(extra) { _, new in new })
    }

    @Test("script и click ниже Full access требуют подтверждения")
    func interactionNeedsApproval() {
        for level in [AccessLevel.askBeforeChanges, .editAutomatically] {
            #expect(WebToolAccessGate.permission(for: call(["script": "document.title"]),
                                                 accessLevel: level) == .requireApproval)
            #expect(WebToolAccessGate.permission(for: call(["click": "button.delete"]),
                                                 accessLevel: level) == .requireApproval)
        }
        #expect(WebToolAccessGate.permission(for: call(["script": "document.title"]),
                                             accessLevel: .fullAccess) == .allow)
    }

    @Test("Чтение страницы и селектора остаётся без подтверждения")
    func plainReadStaysAllowed() {
        #expect(WebToolAccessGate.permission(for: call(["selector": "main"]),
                                             accessLevel: .askBeforeChanges) == .allow)
        #expect(WebToolAccessGate.permission(for: call(["script": "  "]),
                                             accessLevel: .askBeforeChanges) == .allow)
    }

    @Test("В plan-режиме script отклоняется, чтение выполняется")
    func planMode() {
        if case .deny = PlanModeToolPolicy.decision(for: call(["script": "x"]), mode: .plan) {} else {
            Issue.record("script в plan-режиме должен отклоняться")
        }
        if case .execute = PlanModeToolPolicy.decision(for: call([:]), mode: .plan) {} else {
            Issue.record("чтение в plan-режиме должно выполняться")
        }
    }
}
