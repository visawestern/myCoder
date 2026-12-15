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

    @Test("OpenCodeModelWindows.load: реальный JSON с context/output")
    func modelWindowsLoad() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oc-windows-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("models.json")
        let json = """
        {"provider":{"p1":{"models":{
          "m1":{"limit":{"context":8192,"output":2048}},
          "m2":{"limit":{"context":4096}}
        }},"p2":{"models":{"m3":{}}}}}
        """
        try json.write(to: file, atomically: true, encoding: .utf8)
        let windows = OpenCodeModelWindows.load(from: file.path)
        #expect(windows["m1"]?.context == 8192)
        #expect(windows["m1"]?.output == 2048)
        #expect(windows["m2"]?.context == 4096)
        #expect(windows["m3"] == nil)
        #expect(OpenCodeModelWindows.load(from: "/nonexistent/file").isEmpty)
    }
}
