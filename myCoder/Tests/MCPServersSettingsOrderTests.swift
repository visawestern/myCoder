import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderTestSupport

/// Порядок секций на вкладке MCP: сначала уже добавленные/установленные
/// серверы, затем библиотека для добавления — как у LSP, плагинов и команд
/// (пользовательская директива 2026-12-01).
///
/// Входы: исходник `MCPServersSettingsView` и его рендер. Выходы: секция
/// «Configured» идёт раньше `AgentResourceLibraryView`, вью рендерится и с
/// пустым списком.
@MainActor
@Suite("MCP — порядок секций настроек")
struct MCPServersSettingsOrderTests {

    @Test("Секция Configured идёт ПЕРЕД библиотекой AgentResourceLibraryView")
    func configuredBeforeLibrary() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Settings/MCPServersSettingsView.swift")
        // Тело body самого экрана (не InstalledMCPRow ниже по файлу).
        guard let bodyStart = source.range(of: "struct MCPServersSettingsView") else {
            Issue.record("не найден MCPServersSettingsView")
            return
        }
        let body = String(source[bodyStart.lowerBound...])
        let configured = body.range(of: "locConfigured")
        let library = body.range(of: "AgentResourceLibraryView(")
        #expect(configured != nil, "секция Configured должна остаться на экране")
        #expect(library != nil, "библиотека должна остаться на экране")
        if let configured, let library {
            #expect(configured.lowerBound < library.lowerBound,
                    "уже добавленные серверы показываются раньше библиотеки (как LSP/плагины/команды)")
        }
    }

    @Test("MCPServersSettingsView рендерится (пустой список, bundled-каталог)")
    func rendersEmptyList() {
        let state = ViewSmokeHarness.makeState(#function)
        // onAppear подгружает bundled-каталог (без сети) и список установленных.
        ViewSmokeHarness.render(MCPServersSettingsView(), state: state, pump: 0.05)
    }
}
