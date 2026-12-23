import Testing
import MyCoderTestSupport

/// Native placement still has a wiring guard. Numeric behavior itself is
/// covered by the control-order and edit-transition tests in Core.
struct SettingsNumberRowTests {
    @Test("Настройки агента: число — полем между −/+, не Stepper")
    func agentSettingsUseNumberRow() throws {
        let source = try RepoRoot.sourceText(
            "myCoder/Sources/UILayer/Views/Settings/AgentSettingsView.swift")
        #expect(!source.contains("Stepper(value:"))
        #expect(source.contains("SettingsNumberRow("))
        #expect(source.contains("value: maxParallelBinding, range: 1...5)"))
        #expect(source.contains("value: maxPerChatBinding, range: 1...50)"))
    }
}
