import Testing
import Foundation
@testable import myCoder

/// Открытие чата, пока список моделей провайдера ещё не загружен (сервер
/// не подключён), не должно затирать модель чата: пустой список — это
/// «неизвестно», а не «модели больше нет».
@MainActor
@Suite("Модель чата при незагруженном списке моделей", .serialized)
struct SessionModelRestoreUnknownListTests {
    private func freshState() -> AppState {
        let suite = "test.session-model-restore.\(UUID().uuidString)"
        return AppState(defaults: UserDefaults(suiteName: suite)!)
    }

    @Test("pure: пустой список — модель чата сохраняется")
    func unknownListKeepsChatModel() {
        #expect(SessionModelSelectionLogic.modelToRestore("qwen-35b", availableModels: []) == "qwen-35b")
    }

    @Test("pure: загруженный список без модели — модель не применяется")
    func knownListWithoutModelRejects() {
        #expect(SessionModelSelectionLogic.modelToRestore("qwen-35b", availableModels: ["other"]) == nil)
        #expect(SessionModelSelectionLogic.modelToRestore("qwen-35b", availableModels: ["qwen-35b"]) == "qwen-35b")
        #expect(SessionModelSelectionLogic.modelToRestore("  ", availableModels: []) == nil)
    }

    @Test("restoreSelection не обнуляет модель чата, пока список пуст")
    func restoreKeepsModelWhileListUnknown() {
        let state = freshState()
        #expect(state.modelsForSelectedProvider.isEmpty)
        var session = ChatSession(title: "чат")
        session.providerID = "unloaded-provider"
        session.modelID = "qwen-35b"

        state.restoreSelection(for: session)

        #expect(state.selectedProviderID == "unloaded-provider")
        #expect(state.selectedModel == "qwen-35b", "модель затёрта: '\(state.selectedModel)'")
    }

    @Test("restoreSelection по-прежнему отбрасывает модель, которой нет в загруженном списке")
    func restoreRejectsMissingModelWhenListKnown() {
        let state = freshState()
        state.serverProviders = [MimoProviderResponse(id: "srv", name: "Srv",
                                                       models: ["m1": MimoProviderModel(id: "m1")])]
        var session = ChatSession(title: "чат")
        session.providerID = "srv"
        session.modelID = "gone-model"

        state.restoreSelection(for: session)

        #expect(state.selectedProviderID == "srv")
        #expect(state.selectedModel != "gone-model")
    }
}
