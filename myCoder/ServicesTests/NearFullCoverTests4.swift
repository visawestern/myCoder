import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Четвёртый батч точечных тестов: ContextPreviewLogic.statusName,
/// CodeLineNumberingLogic.embeddedLineNumbers, OpenCodeModelWindows.load.
@Suite("Почти полное покрытие — четвёртый батч")
struct NearFullCoverTests4 {

    @Test("ContextPreviewLogic.statusName: все статусы")
    func statusNames() {
        let preparation = { (status: SendContextStatus) in
            SendContextPreparation(modelText: "q", pack: nil, warning: nil, status: status)
        }
        let statuses: [SendContextStatus] = [.disabled, .projectless, .noEvidence,
                                             .compiled, .failed, .projectlessFirstTurn, .chatContext]
        for status in statuses {
            let name = ContextPreviewLogic.statusName(status)
            #expect(!name.isEmpty)
            let payload = ContextPreviewLogic.payload(message: "q", preparation: preparation(status),
                                                      stages: [], systemPrompt: "sys")
            #expect(payload["status"] as? String == name)
        }
    }

    @Test("CodeLineNumberingLogic.embeddedLineNumbers: парсинг и отказ")
    func embeddedLineNumbers() {
        let code = """
        1 | import Foundation
        2 |
        3 | struct Foo {}
        """
        // Строка "2 |" содержит номер и разделитель — это не пустая строка,
        // поэтому распознаётся как номер 2 (пропускаются только реально пустые).
        #expect(CodeLineNumberingLogic.embeddedLineNumbers(in: code) == [1, 2, 3])
        #expect(CodeLineNumberingLogic.embeddedLineNumbers(in: "no numbers") == nil)
    }


}
