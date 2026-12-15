import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("ContextStateSnapshotLogic")
struct ContextStateSnapshotLogicTests {
    @Test("block: базовая структура")
    func basic() {
        let snap = ContextStateSnapshotLogic.block(
            isPointContextEnabled: true,
            isLocalQueryPlannerEnabled: false,
            isCompiling: true,
            stageLine: "stage",
            internalModels: [],
            indexedFileCount: 5
        )
        #expect(snap["isPointContextEnabled"] as? Bool == true)
        #expect(snap["isLocalQueryPlannerEnabled"] as? Bool == false)
        #expect(snap["isCompiling"] as? Bool == true)
        #expect(snap["stage"] as? String == "stage")
        #expect(snap["indexedFileCount"] as? Int == 5)
        #expect((snap["internalModels"] as? [[String: Any]])?.isEmpty == true)
        #expect(snap["assemblyRunning"] as? Bool == false)
    }

    @Test("block: internalModels маппятся")
    func internalModels() {
        let ref = InternalModelRef(providerID: "p", modelID: "m")
        let snap = ContextStateSnapshotLogic.block(
            isPointContextEnabled: false,
            isLocalQueryPlannerEnabled: false,
            isCompiling: false,
            stageLine: "",
            internalModels: [ref],
            indexedFileCount: 0
        )
        let models = snap["internalModels"] as? [[String: Any]]
        #expect(models?.count == 1)
        #expect(models?.first?["providerID"] as? String == "p")
        #expect(models?.first?["modelID"] as? String == "m")
    }
}
