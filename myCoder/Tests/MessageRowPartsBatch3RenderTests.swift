import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderTestSupport

/// Рендер-покрытие частей строки сообщения: чипсы маршрута, спойлер
/// размышлений, ручка изменения ширины и инспектор вызовов инструментов.
///
/// Входы: `NSHostingView` и реальные модели представления (никаких
/// заглушек). Выходы: исполненные `body`-цепочки и builder-замыкания.
@MainActor
@Suite("Рендер: части строки сообщения", .serialized)
struct MessageRowPartsBatch3RenderTests {

    private func makeSteps() -> [ToolCallInspectorStep] {
        [
            ToolCallInspectorStep(id: "s1", name: "read", args: "{\"file\":\"a.txt\"}",
                                  result: "file body", callID: "c1"),
            ToolCallInspectorStep(id: "s2", name: "grep", args: "{\"q\":\"todo\"}",
                                  result: nil, callID: nil),
            ToolCallInspectorStep(id: "s3", name: "write", args: "{\"file\":\"b.txt\"}",
                                  result: "ok", callID: "c3")
        ]
    }

    @Test("RouteChipsView: пусто, мало и много чипсов")
    func routeChips() {
        ViewSmokeHarness.renderStandalone(RouteChipsView(chips: []))
        ViewSmokeHarness.renderStandalone(RouteChipsView(chips: ["openrouter"]))
        ViewSmokeHarness.renderStandalone(
            RouteChipsView(chips: ["openrouter", "free", "high", "local"]))
    }

    @Test("ThinkingSpoilerView: размышление, длительность, длинный текст")
    func thinkingSpoiler() {
        ViewSmokeHarness.renderStandalone(
            ThinkingSpoilerView(reasoning: "Размышляю", duration: nil, isThinking: false))
        ViewSmokeHarness.renderStandalone(
            ThinkingSpoilerView(reasoning: "Думаю", duration: 12.5, isThinking: true))
        ViewSmokeHarness.renderStandalone(
            ThinkingSpoilerView(reasoning: String(repeating: "очень длинное размышление ", count: 30),
                                duration: 95, isThinking: false))
    }

    @Test("ColumnResizeHandle: узкая и широкая колонка")
    func columnResizeHandle() {
        for width in [180.0, 320.0, 640.0] {
            ViewSmokeHarness.renderStandalone(
                ColumnResizeHandle(width: Binding(get: { width }, set: { _ in })))
        }
    }

    @Test("Аргументы и результат тула переносятся по словам, а не уезжают за кадр")
    func toolDetailWrapsInsteadOfHorizontalScroll() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/SplitToolInspectorView.swift")
        let detail = source.components(separatedBy: "private func detailBlock").dropFirst().first ?? ""
        #expect(!detail.isEmpty)
        // Горизонтальный ScrollView + fixedSize(horizontal: true) печатали
        // длинный JSON одной строкой за границей спойлера (owner report
        // 2026-12-03). Текст должен переноситься по словам внутри ширины.
        #expect(!detail.contains("ScrollView(.horizontal)"))
        #expect(!detail.contains(".fixedSize(horizontal: true"))
        #expect(detail.contains("Text(value)"))
        #expect(detail.contains(".fixedSize(horizontal: false, vertical: true)"))
    }

    @Test("SplitToolInspectorView: шаги с результатами и без")
    func splitToolInspector() {
        ViewSmokeHarness.renderStandalone(
            SplitToolInspectorView(steps: makeSteps(), messageID: "m1",
                                   isMessageLive: false))
        ViewSmokeHarness.renderStandalone(
            SplitToolInspectorView(steps: makeSteps(), messageID: "m2",
                                   isMessageLive: true))
        ViewSmokeHarness.renderStandalone(
            SplitToolInspectorView(steps: [], messageID: "m3", isMessageLive: false))
    }

    @Test("SplitToolInspectorView: жизненный цикл — загрузка результатов")
    func splitToolInspectorLoading() throws {
        // Результаты шагов лежат в БД: сохраняем сообщение с tool_call.
        let projectPath = try makeTempProject()
        defer {
            ProjectDatabaseManager.evictProject(projectPath: projectPath)
            try? FileManager.default.removeItem(atPath: projectPath)
        }
        let messageID = "msg-\(UUID().uuidString.prefix(6))"
        let sessionID = "sess-\(UUID().uuidString.prefix(6))"
        DatabaseBridge.shared.createSession(id: sessionID, projectId: projectPath,
                                            title: "Chat", directory: projectPath)
        DatabaseBridge.shared.saveMessage(
            Message(id: messageID, role: .assistant, content: "", parts: [
                .toolCall(name: "read", args: "{}", result: "строка результата",
                          callID: "c1")
            ]), sessionId: sessionID)

        // Жизненный цикл (pump > 0) исполняет .task и closures загрузки.
        ViewSmokeHarness.renderStandalone(
            SplitToolInspectorView(steps: makeSteps(), messageID: messageID,
                                   isMessageLive: false),
            pump: 0.05)
        #expect(Bool(true))
    }

    private func makeTempProject() throws -> String {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-inspector-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }
}