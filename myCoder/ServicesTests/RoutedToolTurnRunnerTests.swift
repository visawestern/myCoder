import Foundation
import Testing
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
            return ""
        }
        func finish(_ input: RoutedToolTurnInput, messageID: String, entries: [TurnRouteJournalEntry],
                    text: String?, writerAnswered: Bool) {
            finished.append((messageID, text, entries.count))
        }
        func toolWorkingDirectory(sessionID: String?) -> String { "/tmp" }
    }

    @Test("Модель роли не в каталоге: ход закрыт с причиной до запросов и писателя")
    func invalidAssignmentStopsBeforeRequests() async {
        let missing = ModelAssignment(providerID: "routed-ollama", modelID: "absent-model")
        let configuration = ModelRoutingConfiguration(mode: .perRole, assignments: [
            .dispatch: missing, .execution: missing, .finalResponse: missing,
        ])
        let context = RoleTransportContext(
            customProviders: [],
            localProviders: [LocalProviderConfig(id: "routed-ollama", kind: .ollama, port: 11434, models: ["gemma4"])],
            serverProviders: [], serverConnected: false, webProviderIDs: [], serverPort: 4096, agentMode: .build)
        let snapshot = RoutedTurnSnapshot(
            configuration: configuration, primary: missing, context: context,
            availableModels: ["routed-ollama": ["gemma4"]], visionSupport: [:], mainSupportsVision: nil,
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
