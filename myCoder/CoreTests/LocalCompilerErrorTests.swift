import Foundation
import Testing
@testable import MyCoderCore

/// Покрытие `LocalCompilerError`: описание КАЖДОГО случая (директива D4 —
/// ошибка доходит до пользователя текстом) + Equatable между случаями с
/// ассоциированными значениями.
@Suite("LocalCompilerError — ошибки компилятора контекста")
struct LocalCompilerErrorTests {

    @Test("errorDescription: каждый случай несёт пользовательский текст")
    func descriptions() {
        let cases: [(LocalCompilerError, String)] = [
            (.noLocalModels, "No local model is configured"),
            (.transportFailed(model: "qwen", reason: "refused"),
             "Local model 'qwen' is unreachable: refused"),
            (.emptyResponse(model: "qwen"), "returned an empty answer"),
            (.invalidJSON(detail: "bad brace", raw: "{"), "invalid JSON: bad brace"),
            (.missingField("title"), "missing the required field 'title'"),
            (.unknownReference(path: "/p/x.swift"), "not in the project"),
            (.materializationFailed(path: "/p/x.swift", reason: "locked"),
             "Cannot read '/p/x.swift'"),
            (.outsideProject(path: "/etc"), "outside the project"),
            (.promptDoesNotFit(model: "m", bytes: 100, limit: 50), "does not fit the window")
        ]
        for (error, needle) in cases {
            let text = error.errorDescription ?? ""
            #expect(text.contains(needle), "\(error) → \(text)")
            #expect(!text.isEmpty)
        }
    }

    @Test("Equatable: одинаковые значения равны, разные — нет")
    func equality() {
        #expect(LocalCompilerError.noLocalModels == .noLocalModels)
        #expect(LocalCompilerError.missingField("a") == .missingField("a"))
        #expect(LocalCompilerError.missingField("a") != .missingField("b"))
        #expect(LocalCompilerError.promptDoesNotFit(model: "m", bytes: 1, limit: 2)
                == .promptDoesNotFit(model: "m", bytes: 1, limit: 2))
        #expect(LocalCompilerError.promptDoesNotFit(model: "m", bytes: 2, limit: 2)
                != .promptDoesNotFit(model: "m", bytes: 1, limit: 2))
        #expect(LocalCompilerError.emptyResponse(model: "m") != .noLocalModels)
    }
}