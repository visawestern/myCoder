import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("ContextStageLogLogic")
struct ContextStageLogLogicTests {
    @Test("line: все стадии без detail")
    func linesNoDetail() {
        for stage in ContextStageLogLogic.Stage.allCases {
            let l = ContextStageLogLogic.line(for: stage)
            #expect(!l.isEmpty)
            #expect(!l.contains("·"))
        }
    }

    @Test("line: detail добавляется")
    func lineDetail() {
        let l = ContextStageLogLogic.line(for: .files, detail: "  foo  ")
        #expect(l.contains("· foo"))
    }

    @Test("line: пустой detail не добавляется")
    func lineEmptyDetail() {
        let l = ContextStageLogLogic.line(for: .files, detail: "   ")
        #expect(!l.contains("·"))
    }

    @Test("doneLine: без источников")
    func doneNone() {
        #expect(ContextStageLogLogic.doneLine(fileCount: 0, memoryCount: 0, hasGraph: false) == "Контекст собран без источников")
    }

    @Test("doneLine: все части")
    func doneAll() {
        let l = ContextStageLogLogic.doneLine(fileCount: 3, memoryCount: 2, hasGraph: true, hasImpact: true)
        #expect(l.contains("файлов: 3"))
        #expect(l.contains("память: 2"))
        #expect(l.contains("граф: да"))
        #expect(l.contains("связи: да"))
    }

    @Test("doneLine: только файлы")
    func doneFilesOnly() {
        let l = ContextStageLogLogic.doneLine(fileCount: 1, memoryCount: 0, hasGraph: false)
        #expect(l == "Контекст собран: файлов: 1")
    }
}
