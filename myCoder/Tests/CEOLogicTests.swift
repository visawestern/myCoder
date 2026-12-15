import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Чистая логика автономного режима CEO. Все проверки детерминированы и не
/// зависят от модели, UI, сети или файловой системы.
@Suite("CEO mode — pure logic")
struct CEOLogicTests {

    let spec = """
    # Product spec
    ## MOD-01: Parser
    parent: MOD-00
    children: MOD-02
    source: docs/reference/parser.md
    - REQ: Accept UTF-8 input
    - AC: Parser returns AST for valid UTF-8
    - AC: Invalid UTF-8 produces SOURCE_REQUIRED, not a crash
    test: TEST_MOD-01
    ## MOD-02: Tokenizer
    parent: MOD-01
    children:
    source: docs/reference/tokenizer.md
    - REQ: Token stream is deterministic
    - AC: Same input yields identical token IDs
    test: TEST_MOD-02
    """

    @Test func decompositionExtractsAutonomousModules() {
        let plan = CEOSpecDecomposer.decompose(spec)
        #expect(plan.modules.count == 2)
        #expect(plan.modules[0].id == "MOD-01")
        #expect(plan.modules[0].title == "Parser")
        #expect(plan.modules[0].parentID == "MOD-00")
        #expect(plan.modules[0].childIDs == ["MOD-02"])
        #expect(plan.modules[0].requirements == ["Accept UTF-8 input"])
        #expect(plan.modules[0].acceptanceCriteria.count == 2)
        #expect(plan.modules[0].standaloneTest == "TEST_MOD-01")
        #expect(plan.modules[1].sourceReference == "docs/reference/tokenizer.md")
    }

    @Test func briefIsIsolatedAndMentionsOnlyDeclaredChildren() {
        let plan = CEOSpecDecomposer.decompose(spec)
        let brief = CEOSpecDecomposer.brief(for: plan.modules[0])
        #expect(brief.contains("MOD-01"))
        #expect(brief.contains("MOD-02"))
        #expect(!brief.contains("MOD-00"))
        #expect(brief.contains("No sibling or ancestor reads"))
        #expect(brief.contains("TEST_MOD-01"))
    }

    @Test func specWithoutHeadingsBecomesOneModuleWithoutInventedCriteria() {
        let plan = CEOSpecDecomposer.decompose("Plain task without structure")
        #expect(plan.modules.count == 1)
        #expect(plan.modules[0].title == "Whole task")
        #expect(plan.modules[0].acceptanceCriteria.isEmpty)
    }

    @Test func validatorFlagsBrokenAndUpwardDependencies() {
        let plan = CEOSpecDecomposer.decompose(spec)
        let valid = CEOPlanValidator.validate(plan)
        #expect(valid.isEmpty)

        var broken = plan
        broken.modules[0].childIDs = ["MOD-99", "MOD-01"]
        let issues = CEOPlanValidator.validate(broken)
        #expect(issues.contains { $0.code == "BROKEN_CHILD" })
        #expect(issues.contains { $0.code == "SELF_DEPENDENCY" })
    }

    @Test func validatorRequiresBinaryCriteriaAndStandaloneTest() {
        var plan = CEOSpecDecomposer.decompose(spec)
        plan.modules[1].acceptanceCriteria = []
        plan.modules[1].standaloneTest = ""
        let issues = CEOPlanValidator.validate(plan)
        #expect(issues.contains { $0.code == "NO_ACCEPTANCE" })
        #expect(issues.contains { $0.code == "NO_STANDALONE_TEST" })
    }

    @Test func validatorDetectsSourceRequired() {
        var module = CEOSpecDecomposer.decompose(spec).modules[0]
        module.requiresSource = true
        module.sourceReference = nil
        let issues = CEOPlanValidator.validate(CEOPlan(spec: "x", modules: [module]))
        #expect(issues.contains { $0.code == "SOURCE_REQUIRED" })
    }

    @Test func wavesAreBottomUp() {
        let plan = CEOSpecDecomposer.decompose(spec)
        let waves = CEOWavePlanner.waves(for: plan)
        #expect(waves.count == 2)
        #expect(waves[0] == ["MOD-02"])
        #expect(waves[1] == ["MOD-01"])
    }

    @Test func goalsCoverEveryModulePlusIntegration() {
        let plan = CEOSpecDecomposer.decompose(spec)
        let goals = CEOGoalDeriver.goals(for: plan)
        #expect(goals.count == plan.modules.count + 1)
        #expect(goals.last?.id == "INTEGRATION")
    }

    @Test func critiqueIsEmptyOnlyWhenEvidenceIsComplete() {
        let module = CEOSpecDecomposer.decompose(spec).modules[1]
        let complete = CEOEvidence(
            testResult: "PASS",
            criteria: [module.acceptanceCriteria[0]: true],
            hasReferenceComparison: true,
            deviations: [])
        #expect(CEOCritiqueEngine.critique(module: module, answer: "done",
                                           evidence: complete, reference: "reference.pdf").isEmpty)

        let missing = CEOEvidence(testResult: "FAIL", criteria: [:],
                                  hasReferenceComparison: false, deviations: [])
        let notes = CEOCritiqueEngine.critique(module: module, answer: "TODO: later",
                                               evidence: missing, reference: "reference.pdf")
        #expect(notes.count == 4)
        #expect(notes.allSatisfy { !$0.contains("например") && !$0.contains("hint") })
        #expect(notes.contains { $0.contains("TEST_MOD-02") })
        #expect(notes.contains { $0.localizedCaseInsensitiveContains("todo") })
    }

    @Test func critiqueWithoutReferenceDoesNotDemandComparison() {
        let module = CEOSpecDecomposer.decompose(spec).modules[1]
        let evidence = CEOEvidence(testResult: "PASS",
                                   criteria: [module.acceptanceCriteria[0]: true],
                                   hasReferenceComparison: false, deviations: [])
        #expect(CEOCritiqueEngine.critique(module: module, answer: "done",
                                           evidence: evidence, reference: nil).isEmpty)
    }

    @Test func manualDirectiveAppearsOnlyAfterThreeFailures() {
        #expect(CEOCritiqueEngine.manualDirective(attempts: 2) == nil)
        let directive = CEOCritiqueEngine.manualDirective(attempts: 3)
        #expect(directive?.contains("manuals") == true)
        #expect(directive?.contains("SOURCE_REQUIRED") == true)
    }

    @Test func completionRequiresAcceptedModulesAndNoCritique() {
        let plan = CEOSpecDecomposer.decompose(spec)
        var statuses: [String: CEOModuleStatus] = [:]
        var evidence: [String: CEOEvidence] = [:]
        for module in plan.modules {
            statuses[module.id] = .accepted
            evidence[module.id] = CEOEvidence(
                testResult: "PASS",
                criteria: Dictionary(uniqueKeysWithValues: module.acceptanceCriteria.map { ($0, true) }),
                hasReferenceComparison: true, deviations: [])
        }
        #expect(CEOCompletion.isComplete(plan: plan, statuses: statuses,
                                         critiques: [:], evidence: evidence))
        statuses["MOD-02"] = .inProgress
        #expect(!CEOCompletion.isComplete(plan: plan, statuses: statuses,
                                          critiques: [:], evidence: evidence))
        statuses["MOD-02"] = .accepted
        #expect(!CEOCompletion.isComplete(plan: plan, statuses: statuses,
                                          critiques: ["MOD-01": ["problem"]], evidence: evidence))
        var badEvidence = evidence
        badEvidence["MOD-01"] = CEOEvidence(testResult: "FAIL", criteria: [:],
                                            hasReferenceComparison: true, deviations: [])
        #expect(!CEOCompletion.isComplete(plan: plan, statuses: statuses,
                                          critiques: [:], evidence: badEvidence))
        #expect(!CEOCompletion.isComplete(plan: plan, statuses: statuses,
                                          critiques: [:], evidence: [:]))
    }

    @Test func evidenceParserReadsBinaryVerdictsFromAnswer() {
        let module = CEOSpecDecomposer.decompose(spec).modules[1]
        let answer = """
        TEST_MOD-02: PASS
        PASS: Same input yields identical token IDs
        Reference: tokenizer.md
        comparison: deviations listed below
        - deviation: none
        """
        let proof = CEOEvidenceParser.parse(answer: answer, for: module)
        #expect(proof.testResult == "PASS")
        #expect(proof.criteria[module.acceptanceCriteria[0]] == true)
        #expect(proof.hasReferenceComparison)
        #expect(proof.deviations.isEmpty)

        let failed = CEOEvidenceParser.parse(answer: "TEST_MOD-02: FAIL", for: module)
        #expect(failed.testResult == "FAIL")
        #expect(failed.criteria.isEmpty)
    }

    @Test func evidenceParserFailWinsOverPassWord() {
        // F-GSM-3: строка «FAIL ... did not pass» не должна читаться как PASS.
        let module = CEOSpecDecomposer.decompose(spec).modules[1]
        let mixed = CEOEvidenceParser.parse(
            answer: "TEST_MOD-02: FAIL (2 checks did not pass)", for: module)
        #expect(mixed.testResult == "FAIL")
        let negated = CEOEvidenceParser.parse(
            answer: "TEST_MOD-02: did not pass", for: module)
        #expect(negated.testResult == "FAIL")
    }

    @Test func auditScoresBelow95AndSuggestsAlternative() {
        let items = [
            CEOAuditItem(id: "A", expected: "x", actual: "x", score: 100),
            CEOAuditItem(id: "B", expected: "y", actual: "z", score: 80)
        ]
        let score = CEOAudit.score(items)
        #expect(score == 90)
        #expect(CEOAudit.needsImprovement(items))
        #expect(CEOAudit.alternative(for: items[1]).contains("B"))
        let good = [CEOAuditItem(id: "A", expected: "x", actual: "x", score: 96),
                    CEOAuditItem(id: "B", expected: "y", actual: "y", score: 95)]
        #expect(!CEOAudit.needsImprovement(good))
    }
}
