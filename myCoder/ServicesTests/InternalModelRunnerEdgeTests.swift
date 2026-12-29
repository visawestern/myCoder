import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// Ветви `InternalModelRunner.complete`: пустой список → NoModelError,
/// успех через completer, продолжение после ошибки и lastError. DI-швы
/// `routeResolver`/`completer` подменяют реальный локальный OpenCode.
@Suite("Internal model runner — ветви обхода моделей", .serialized)
struct InternalModelRunnerEdgeTests {

    private func store(_ refs: [InternalModelRef]) -> InternalModelStore {
        let s = InternalModelStore(defaults: TestDefaults("runner"))
        s.replaceAll(refs)
        return s
    }

    private func route(_ ref: InternalModelRef) -> SpecPlannerRoute {
        .openAICompatible(baseURL: "http://127.0.0.1:4096/v1", apiKey: nil, model: ref.modelID)
    }

    @Test("complete: пустой список моделей → NoModelError")
    func emptyStoreThrows() async {
        do {
            _ = try await InternalModelRunner.complete(
                messages: [DirectChatMessage(role: "user", content: "hi")],
                store: store([]))
            Issue.record("expected NoModelError")
        } catch let error as InternalModelRunner.NoModelError {
            #expect(error.errorDescription?.contains("No internal model") == true)
        } catch {
            Issue.record("wrong error: \(error)")
        }
    }

    @Test("complete: маршрут не найден → NoModelError, completer не вызывается")
    func noRouteSkipsAll() async {
        let called = SendableBox(false)
        do {
            _ = try await InternalModelRunner.complete(
                messages: [DirectChatMessage(role: "user", content: "hi")],
                store: store([InternalModelRef(providerID: "p", modelID: "m")]),
                completer: { _ in called.set(true); return "ok" },
                routeResolver: { _ in nil })
            Issue.record("expected NoModelError")
        } catch is InternalModelRunner.NoModelError {
            // ожидаемо
        } catch {
            Issue.record("wrong error: \(error)")
        }
        #expect(called.value == false)
    }

    @Test("complete: успех первой модели возвращает ответ")
    func firstSucceeds() async throws {
        let out = try await InternalModelRunner.complete(
            messages: [DirectChatMessage(role: "user", content: "hi")],
            store: store([InternalModelRef(providerID: "p", modelID: "m")]),
            completer: { _ in "answer" },
            routeResolver: { self.route($0) })
        #expect(out == "answer")
    }

    @Test("complete: ошибка первой модели → вторая модель, последняя ошибка пробрасывается")
    func fallsThroughToNextAndSurfacesLastError() async {
        enum TestError: Error { case first, second }
        let attempts = SendableBox(0)
        let refs = [
            InternalModelRef(providerID: "p1", modelID: "m1"),
            InternalModelRef(providerID: "p2", modelID: "m2")
        ]
        do {
            _ = try await InternalModelRunner.complete(
                messages: [DirectChatMessage(role: "user", content: "hi")],
                store: store(refs),
                rounds: 1,
                completer: { _ in
                    let n = attempts.update { $0 += 1; return $0 }
                    throw n == 1 ? TestError.first : TestError.second
                },
                routeResolver: { self.route($0) })
            Issue.record("expected last error")
        } catch let error as TestError {
            #expect(error == .second)
            #expect(attempts.value == 2)
        } catch {
            Issue.record("wrong error: \(error)")
        }
    }

    @Test("F6: пустой ответ первой модели → переключение на вторую")
    func emptyAnswerSwitchesModel() async throws {
        let refs = [
            InternalModelRef(providerID: "p1", modelID: "m1"),
            InternalModelRef(providerID: "p2", modelID: "m2")
        ]
        let out = try await InternalModelRunner.completeDetailed(
            messages: [DirectChatMessage(role: "user", content: "hi")],
            store: store(refs),
            roundDelay: 0,
            completer: { request in
                if case .openAICompatible(_, _, let model, _) = request.route, model == "m1" { return "  " }
                return "answer"
            },
            routeResolver: { self.route($0) })
        #expect(out.text == "answer")
        #expect(out.model.modelID == "m2")
    }

    @Test("F6: весь список упал — второй проход по списку (ретрай)")
    func secondRoundRetries() async throws {
        enum TestError: Error { case down }
        let attempts = SendableBox(0)
        let tried = SendableBox<[Int]>([])
        let out = try await InternalModelRunner.completeDetailed(
            messages: [DirectChatMessage(role: "user", content: "hi")],
            store: store([InternalModelRef(providerID: "p", modelID: "m")]),
            roundDelay: 0,
            completer: { _ in
                let n = attempts.update { $0 += 1; return $0 }
                if n == 1 { throw TestError.down }
                return "ok"
            },
            routeResolver: { self.route($0) },
            onAttempt: { _, round in tried.mutate { $0.append(round) } })
        #expect(out.text == "ok")
        #expect(attempts.value == 2)
        #expect(tried.value == [1, 2])
    }
    @Test(arguments: [false, true])
    func staleOwnerStopsActualNestedAssignedProviderAfterFirstFailure(firstWasEmpty: Bool) async {
        enum TestError: Error { case unavailable }
        let refs = [InternalModelRef(providerID: "fixture-A", modelID: "m1"),
                    InternalModelRef(providerID: "fixture-B", modelID: "m2")]
        let ownerCurrent = SendableBox(true)
        let attempts = SendableBox<[String]>([])
        do {
            _ = try await InternalModelRunner.complete(
                messages: [.init(role: "user", content: "synthetic historical draft")],
                store: store(refs), rounds: 2, roundDelay: 0,
                completer: { request in
                    if case .openAICompatible(_, _, let model, _) = request.route {
                        attempts.mutate { $0.append(model) }
                    }
                    ownerCurrent.set(false)
                    if firstWasEmpty { return " " }
                    throw TestError.unavailable
                }, routeResolver: { self.route($0) },
                admitDispatch: { ownerCurrent.value })
            Issue.record("A stale owner cannot dispatch a fallback provider.")
        } catch is CancellationError {
            #expect(attempts.value == ["m1"])
        } catch {
            Issue.record("Expected owner cancellation, got \(error).")
        }
    }

}
