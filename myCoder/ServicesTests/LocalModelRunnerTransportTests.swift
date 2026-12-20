import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие `LocalModelRunner.run` через мок-транспорт: успех первой модели,
/// пропуск неудачливых, пустой каталог, ошибка.
@Suite("LocalModelRunner — мок-транспорт")
struct LocalModelRunnerTransportTests {

    private actor MockTransport: LocalCompilerTransporting {
        var responses: [Result<String, Error>]
        private(set) var calls: [String] = []

        init(_ responses: [Result<String, Error>]) { self.responses = responses }

        func complete(candidate: LocalModelCandidate, prompt: String, system: String?) async throws -> String {
            calls.append(candidate.model)
            guard !responses.isEmpty else { throw LocalCompilerError.noLocalModels }
            return try responses.removeFirst().get()
        }
    }

    private func candidate(_ model: String) -> LocalModelCandidate {
        LocalModelCandidate(providerID: "p", providerName: "P", baseURL: "http://127.0.0.1:1/v1", apiKey: nil, model: model)
    }

    @Test("run: пустой каталог → noLocalModels")
    func emptyDirectory() async throws {
        let dir = LocalModelDirectory(candidates: [])
        let runner = LocalModelRunner(directory: dir, transport: MockTransport([]))
        do {
            _ = try await runner.run(prompt: "p", system: nil)
            Issue.record("expected noLocalModels")
        } catch LocalCompilerError.noLocalModels { /* ожидаемо */ }
    }

    @Test("run: первая модель отвечает → outcome")
    func firstSuccess() async throws {
        let c = candidate("m1")
        let transport = MockTransport([.success("answer")])
        let runner = LocalModelRunner(directory: LocalModelDirectory(candidates: [c]), transport: transport)
        let outcome = try await runner.run(prompt: "p", system: "s")
        #expect(outcome.text == "answer")
        #expect(outcome.candidate.model == "m1")
        #expect(await transport.calls == ["m1"])
    }

    @Test("run: первая падает → вторая используется")
    func fallbackToSecond() async throws {
        let c1 = candidate("m1"), c2 = candidate("m2")
        let transport = MockTransport([.failure(LocalCompilerError.noLocalModels), .success("second")])
        let runner = LocalModelRunner(directory: LocalModelDirectory(candidates: [c1, c2]), transport: transport)
        let outcome = try await runner.run(prompt: "p", system: nil)
        #expect(outcome.text == "second")
        #expect(outcome.candidate.model == "m2")
        #expect(await transport.calls.count == 2)
    }
}
