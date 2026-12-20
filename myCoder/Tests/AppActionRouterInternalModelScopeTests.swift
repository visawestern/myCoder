import Foundation
import Testing
import MyCoderTestSupport
@testable import myCoder
@testable import MyCoderUI

@MainActor
@Suite("Internal model actions use the supplied window environment")
struct AppActionRouterInternalModelScopeTests {
    @Test("A shared router reads and writes only the supplied environment")
    func internalModelActionsBelongToTheirWindow() async throws {
        let defaultsA = TestDefaults("internal-model-owner-a")
        let defaultsB = TestDefaults("internal-model-owner-b")
        let windowDefaultsB = TestDefaults("internal-model-owner-b-ui")
        let stateA = AppState(defaults: defaultsA, databaseBridge: DatabaseBridge(db: .createInMemory()))
        let environmentB = AppEnvironment(internalModelDefaults: defaultsB)
        let stateB = AppState(defaults: windowDefaultsB, databaseBridge: DatabaseBridge(db: .createInMemory()),
                              environment: environmentB)
        let refA = InternalModelRef(providerID: "fixture-a", modelID: "owner-a-model")
        let refB = InternalModelRef(providerID: "fixture-b", modelID: "owner-b-model")
        let addition = InternalModelRef(providerID: "fixture-b", modelID: "added-to-b")
        stateA.environment.internalModels.add(refA)
        stateB.environment.internalModels.add(refB)

        let router = AppActionRouter.shared
        let listed = try await router.perform(action: "internalModel.list", params: [:], appState: stateB)
        #expect(modelIDs(listed["models"]) == [refB.modelID])
        let snapshot = router.snapshot(appState: stateB)
        let context = try #require(snapshot["context"] as? [String: Any])
        #expect(modelIDs(context["internalModels"]) == [refB.modelID])

        let params = ["providerId": addition.providerID, "modelId": addition.modelID]
        let added = try await router.perform(action: "internalModel.add", params: params, appState: stateB)
        #expect(modelIDs(added["models"]) == [refB.modelID, addition.modelID])
        #expect(stateA.environment.internalModels.models == [refA])
        #expect(InternalModelStore(defaults: defaultsA).models == [refA])
        #expect(InternalModelStore(defaults: defaultsB).models == [refB, addition])
        #expect(InternalModelStore(defaults: windowDefaultsB).models.isEmpty)

        let removed = try await router.perform(action: "internalModel.remove", params: params, appState: stateB)
        #expect(modelIDs(removed["models"]) == [refB.modelID])
        #expect(InternalModelStore(defaults: defaultsB).models == [refB])
        let stillA = try await router.perform(action: "internalModel.list", params: [:], appState: stateA)
        #expect(modelIDs(stillA["models"]) == [refA.modelID])
    }

    private func modelIDs(_ value: Any?) -> [String]? {
        (value as? [[String: String]])?.compactMap { $0["modelID"] }
    }
}
