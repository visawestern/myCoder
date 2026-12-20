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

    @Test("Снимок контекста сериализует итог и записи журнала")
    func assemblyJournalSurvivesSnapshotSerialization() throws {
        let start = Date(timeIntervalSince1970: 100)
        let summary = "Проверен один файл"
        let log = ContextAssemblyLogLogic.Log(
            entries: [
                .init(key: ContextAssemblyLogLogic.indexKey, title: "Индекс", request: "один файл",
                      processing: "проверка", result: "готово", status: .done,
                      startedAt: start, finishedAt: start.addingTimeInterval(1.25)),
                .init(key: ContextAssemblyLogLogic.planningKey, title: "План", request: "следующий шаг",
                      processing: "подготовка", status: .running, startedAt: start)
            ],
            isRunning: true, startedAt: start, finishedAt: nil, summary: summary
        )

        func serializedContext(_ log: ContextAssemblyLogLogic.Log) throws -> [String: Any] {
            let context = ContextStateSnapshotLogic.block(
                isPointContextEnabled: true,
                isLocalQueryPlannerEnabled: false,
                isCompiling: log.isRunning,
                stageLine: "fixture",
                internalModels: [],
                indexedFileCount: 1,
                log: log
            )
            let data = try JSONSerialization.data(withJSONObject: ["context": context])
            let envelope = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try #require(envelope["context"] as? [String: Any])
        }

        let active = try serializedContext(log)
        #expect(active["assemblySummary"] as? String == summary)
        #expect(active["assemblyRunning"] as? Bool == true)
        let entries = try #require(active["assemblyLog"] as? [[String: Any]])
        #expect(entries.compactMap { $0["key"] as? String } == [
            ContextAssemblyLogLogic.indexKey, ContextAssemblyLogLogic.planningKey
        ])
        let indexed = try #require(entries.first)
        #expect(indexed["request"] as? String == "один файл")
        #expect(indexed["processing"] as? String == "проверка")
        #expect(indexed["result"] as? String == "готово")
        #expect(indexed["status"] as? String == "done")
        #expect(indexed["durationMs"] as? Int == 1_250)
        let planning = try #require(entries.last)
        #expect(planning["status"] as? String == "running")
        #expect(planning["durationMs"] is NSNull)

        let empty = try serializedContext(.empty)
        #expect(empty["assemblySummary"] as? String == "")
        #expect(empty["assemblyRunning"] as? Bool == false)
        #expect((empty["assemblyLog"] as? [[String: Any]])?.isEmpty == true)
    }
}
