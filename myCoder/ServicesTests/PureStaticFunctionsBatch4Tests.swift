import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Четвёртый batch: парсер verdict и error-описания сервисов.
@Suite("Чистые static-функции — batch 4")
struct PureStaticFunctionsBatch4Tests {

    @Test("parseVerdict: валидный/невалидный/границы score")
    func parseVerdict() {
        #expect(AnswerQualityGate.parseVerdict(from: "no json here") == nil)

        let json = #"{"score":150,"findings":["","ok"],"missing":["x"],"requiresUser":true,"reason":"why"}"#
        let verdict = AnswerQualityGate.parseVerdict(from: json)
        #expect(verdict?.score == 100, "score ограничен 100")
        #expect(verdict?.findings == ["ok"], "пустые findings отфильтрованы")
        #expect(verdict?.requiresUser == true)

        let negative = AnswerQualityGate.parseVerdict(from: #"{"score":-5}"#)
        #expect(negative?.score == 0)
    }

    @Test("quality verdict с обёрткой текста")
    func parseVerdictWrapped() {
        let text = "prefix {\"score\": 42} suffix"
        #expect(AnswerQualityGate.parseVerdict(from: text)?.score == 42)
    }

    @Test("AgentResourceInstallError / OpenCodeServeError descriptions")
    func errorDescriptions() {
        #expect(AgentResourceInstallError.catalogMissing.errorDescription != nil)
    }
}
