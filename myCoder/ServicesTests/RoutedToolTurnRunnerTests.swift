import Foundation
import Testing
import MyCoderStorage
@testable import MyCoderCore
@testable import MyCoderServices

/// Книга, п. 3.1: граф ролей маршрута с инструментами идёт вне вью; чат
/// получает только показ через `RoutedTurnPresenter`. Непригодное назначение
/// роли останавливает ход до любого запроса и честно закрывает ответ.
@MainActor
@Suite("Граф ролей маршрута без вью (3.1)")
struct RoutedToolTurnRunnerTests {
    @MainActor
    private final class FakePresenter: RoutedTurnPresenter {
        private(set) var progress: [ModelRole] = []
        private(set) var writers = 0
        var writerAnswer = ""
        private(set) var finished: [(messageID: String, text: String?, entries: Int)] = []

        func showRouteProgress(role: ModelRole, assignment: ModelAssignment, messageID: String?) {
            progress.append(role)
        }
        func appendRouteNotice(_ text: String, sessionID: String?) {}
        func startCorrectionMessage(sessionID: String?) -> String { "correction" }
        func markWriterTextOnly(messageID: String) {}
        func runWriter(target: RoutedToolTurnLogic.WriterTarget, text: String, messageID: String,
                       input: RoutedToolTurnInput) async -> String {
            writers += 1
            return writerAnswer
        }
        func finish(_ input: RoutedToolTurnInput, messageID: String, entries: [TurnRouteJournalEntry],
                    text: String?, writerAnswered: Bool) {
            finished.append((messageID, text, entries.count))
        }
        func isCapturedReaderCurrent(_ scope: CapturedRoutedReaderScope) -> Bool { false }
        func isCapturedReaderDirectRouteCurrent(_ target: RotationTarget) -> Bool { false }
    }

    @Test("Captured first writer and correction carry the exact refusal instead of completing an empty bubble")
    func capturedWriterRefusals() async throws {
        let db = DatabaseManager.createInMemory()
        let chat = "captured-routed-chat", root = "/synthetic-routed"
        try db.insertProject(id: root, name: "Synthetic", path: root)
        try db.insertSession(id: chat, projectId: root, title: "Synthetic", directory: root)
        let generation = try #require(db.startupReadReceipt)
        let scope = try db.readOrdinaryHistoryScope(sessionID: chat, expectedDirectory: root, expectedGeneration: generation)
        let registry = try #require(try db.captureRoutedProjectRegistry(scope))
        let assignment = ModelAssignment(providerID: "fixture-writer", modelID: "fixture-model")
        let config = ModelRoutingConfiguration(mode: .perRole, assignments: [.execution: assignment, .correction: assignment],
            enabledRoles: [.execution])
        let context = RoleTransportContext(customProviders: [], localProviders: [
            LocalProviderConfig(id: assignment.providerID, kind: .strata, port: 1, models: [assignment.modelID])
        ], serverProviders: [], serverConnected: false, serverPort: 1, agentMode: .compose)
        let routes = CapturedRoutedWriterRoutes(configuration: config, primary: assignment, context: context)
        let auth = CapturedRoutedWriterAuthorization(registry: registry, routes: routes)
        let instruction = TurnDelivery.build(route: .openAICompatible(baseURL: "http://127.0.0.1:1/v1", apiKey: nil,
            model: assignment.modelID), userRules: "", projectRoot: root, isProject: true, agentMode: .compose,
            homeDirectory: URL(fileURLWithPath: root), message: "Synthetic", capturedMCPBindings: [])
        let input = RoutedToolTurnInput(assistantID: "first", sendSessionID: chat, request: "Synthetic",
            modelText: "Synthetic", files: [], images: [], preparation: .init(modelText: "Synthetic", status: .disabled),
            instruction: instruction, agentMode: .compose, isProjectlessTurn: false,
            ordinaryPredecessorScope: scope, capturedWriterAuthorization: auth)
        let snapshot = RoutedTurnSnapshot(configuration: config, primary: assignment, context: context,
            availableModels: [assignment.providerID: [assignment.modelID]], visionSupport: [:],
            agentMode: .compose, sessionID: chat, request: "Synthetic", images: [])
        let presenter = FakePresenter()
        presenter.writerAnswer = RoutedToolTurnInput.capturedOwnerRefusal
        let runner = RoutedToolTurnRunner(input: input, snapshot: snapshot, presenter: presenter)
        await runner.run()
        #expect(presenter.writers == 1 && presenter.finished.first?.messageID == "first")
        #expect(presenter.finished.first?.text == RoutedToolTurnInput.capturedOwnerRefusal)
        var correction = RoutedToolTurnState(assistantID: "correction")
        let corrected = await runner.runWriterRole(.correction, assignment: assignment, text: "Synthetic", state: &correction)
        #expect(!corrected && correction.writerRefusal == RoutedToolTurnInput.capturedOwnerRefusal)
        #expect(correction.entries.last?.error == RoutedToolTurnInput.capturedOwnerRefusal)
        var changed = snapshot
        changed.primary = .init(providerID: assignment.providerID, modelID: "changed")
        let wrong = FakePresenter()
        await RoutedToolTurnRunner(input: input, snapshot: changed, presenter: wrong).run()
        #expect(wrong.writers == 0 && wrong.finished.first?.text == RoutedToolTurnInput.capturedRouteRefusal)
    }

    @Test("Модель роли не в каталоге: ход закрыт с причиной до запросов и писателя")
    func invalidAssignmentStopsBeforeRequests() async {
        let missing = ModelAssignment(providerID: "routed-strata", modelID: "absent-model")
        let configuration = ModelRoutingConfiguration(mode: .perRole, assignments: [
            .dispatch: missing, .execution: missing, .finalResponse: missing,
        ])
        let context = RoleTransportContext(
            customProviders: [],
            localProviders: [LocalProviderConfig(id: "routed-strata", kind: .strata, port: 8399, models: ["gemma4"])],
            serverProviders: [], serverConnected: false, webProviderIDs: [], serverPort: 4096, agentMode: .build)
        let snapshot = RoutedTurnSnapshot(
            configuration: configuration, primary: missing, context: context,
            availableModels: ["routed-strata": ["gemma4"]], visionSupport: [:], mainSupportsVision: nil,
            agentMode: .build, sessionID: "s1", request: "do it", images: [])
        let input = RoutedToolTurnInput(
            assistantID: "a1", sendSessionID: "s1", request: "do it", modelText: "do it", files: [], images: [],
            preparation: SendContextPreparation(modelText: "do it", status: .disabled),
            instruction: TurnDelivery.build(
                route: .openAICompatible(baseURL: "http://127.0.0.1:1", apiKey: nil, model: "m"),
                userRules: "", projectRoot: "/tmp", isProject: true, agentMode: .build, message: "do it"),
            agentMode: .build, isProjectlessTurn: false)
        let presenter = FakePresenter()

        await RoutedToolTurnRunner(input: input, snapshot: snapshot, presenter: presenter).run()

        #expect(presenter.progress.isEmpty)
        #expect(presenter.writers == 0)
        #expect(presenter.finished.count == 1)
        #expect(presenter.finished.first?.messageID == "a1")
        #expect(presenter.finished.first?.text?.isEmpty == false)
        #expect(presenter.finished.first?.entries == 0)
    }
}
