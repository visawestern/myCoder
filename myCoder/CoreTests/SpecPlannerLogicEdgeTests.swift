import Foundation
import Testing
@testable import MyCoderCore

/// Непокрытые ветви `SpecPlannerLogic`: дефолты декодеров, whitespace-summary,
/// валидация узлов, camelCase-ключи, сортировка и описания ошибок.
@Suite("Планировщик спеки — граничные ветви")
struct SpecPlannerLogicEdgeTests {

    private func node(key: String, title: String = "T", description: String = "D",
                      acceptance: [String]? = ["a"], dependsOn: [String]? = nil,
                      order: Int? = nil) -> String {
        var o = "\"key\":\"\(key)\",\"title\":\"\(title)\",\"description\":\"\(description)\""
        if let acceptance {
            let list = acceptance.map { "\"\($0)\"" }.joined(separator: ",")
            o += ",\"acceptance_criteria\":[\(list)]"
        }
        if let dependsOn {
            let list = dependsOn.map { "\"\($0)\"" }.joined(separator: ",")
            o += ",\"depends_on\":[\(list)]"
        }
        if let order { o += ",\"order\":\(order)" }
        return "{\(o)}"
    }

    private func decomposition(_ nodes: [String]) -> String {
        "{\"nodes\":[\(nodes.joined(separator: ","))]}"
    }

    // MARK: - Interview decoder defaults

    @Test("Интервью: отсутствующие id/done получают дефолты и отклоняются")
    func interviewDecoderDefaults() {
        // Нет id и done → id="" (line 102), done=false (line 105) → ошибка «нет id»
        #expect(throws: SpecPlannerParseError.self) {
            try SpecInterviewLogic.decode(#"{"question":"q"}"#)
        }
        // Есть id, но нет done → done=false → валидно
        let q = try! SpecInterviewLogic.decode(#"{"id":"q1","question":"text"}"#)
        #expect(q.id == "q1")
        #expect(q.done == false)
    }

    @Test("Интервью: summary из пробелов схлопывается в nil")
    func interviewWhitespaceSummary() {
        let q = try! SpecInterviewLogic.decode(#"{"id":"q1","done":true,"summary":"   \n "}"#)
        #expect(q.summary == nil)
    }

    // MARK: - Decomposition model helpers

    @Test("Узел декомпозиции: id == key, nodeCount == числу узлов")
    func decompositionModelHelpers() throws {
        let raw = decomposition([
            node(key: "N1", order: 0),
            node(key: "N2", dependsOn: ["N1"], order: 1)
        ])
        let d = try SpecDecompositionLogic.decode(raw)
        #expect(d.nodeCount == 2)
        #expect(d.nodes[0].id == "N1")
    }

    @Test("nextNode: равный order — побеждает меньший key; меньший order — раньше")
    func nextNodeTieBreaking() throws {
        let d = try SpecDecompositionLogic.decode(decomposition([
            node(key: "B", order: 5),
            node(key: "A", order: 5),
            node(key: "Z", order: 1)
        ]))
        #expect(d.nextNode(completed: [])?.key == "Z")
        #expect(d.nextNode(completed: ["Z"])?.key == "A")
    }

    @Test("Финальная сортировка узлов: равный order — по key")
    func finalSortTieBreaking() throws {
        let d = try SpecDecompositionLogic.decode(decomposition([
            node(key: "B", order: 2),
            node(key: "A", order: 2)
        ]))
        #expect(d.nodes.map(\.key) == ["A", "B"])
    }

    // MARK: - RawNode decoder defaults / validation

    @Test("Декомпозиция: пустой key/title/description отклоняются")
    func decompositionRejectsEmptyFields() {
        #expect(throws: SpecDecompositionError.emptyKey) {
            try SpecDecompositionLogic.decode(decomposition([node(key: "   ")]))
        }
        #expect(throws: SpecDecompositionError.emptyTitle("k")) {
            try SpecDecompositionLogic.decode(decomposition([node(key: "k", title: "  ")]))
        }
        #expect(throws: SpecDecompositionError.emptyDescription("k")) {
            try SpecDecompositionLogic.decode(decomposition([node(key: "k", description: "  ")]))
        }
    }

    @Test("Декомпозиция: camelCase acceptanceCriteria/dependsOn и дефолт kind")
    func decompositionCamelKeysAndKindDefault() throws {
        let raw = """
        {"nodes":[
          {"key":"A","title":"T","description":"D","acceptanceCriteria":["c1"],"order":0},
          {"key":"B","title":"T","description":"D","acceptanceCriteria":["c2"],"dependsOn":["A"],"kind":"  ","order":1}
        ]}
        """
        let d = try SpecDecompositionLogic.decode(raw)
        #expect(d.nodes[0].acceptanceCriteria == ["c1"])
        #expect(d.nodes[1].dependsOn == ["A"])
        #expect(d.nodes[1].kind == "task")
    }

    @Test("Декомпозиция: depends_on с неизвестным узлом — missingDependency")
    func decompositionMissingDependency() {
        #expect(throws: SpecDecompositionError.self) {
            try SpecDecompositionLogic.decode(decomposition([
                node(key: "A", dependsOn: ["ghost"])
            ]))
        }
    }

    // MARK: - Error descriptions

    @Test("SpecDecompositionError: все описания")
    func decompositionErrorDescriptions() {
        let cases: [(SpecDecompositionError, String)] = [
            (.empty, "no nodes"),
            (.emptyKey, "key"),
            (.duplicateKey("k"), "k"),
            (.emptyTitle("k"), "k"),
            (.emptyDescription("k"), "k"),
            (.missingAcceptance("k"), "k"),
            (.missingDependency(node: "a", dependency: "b"), "b"),
            (.selfDependency("k"), "k"),
            (.cycle(["a", "b"]), "a")
        ]
        for (error, needle) in cases {
            #expect(error.errorDescription?.contains(needle) == true,
                    "\(error) должно содержать \(needle)")
        }
    }
}
