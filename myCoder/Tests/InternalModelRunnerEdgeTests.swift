import Foundation
import Testing
@testable import myCoder

/// Ветви `InternalModelRunner.complete`: пустой список → NoModelError,
/// успех через completer, продолжение после ошибки и lastError. DI-швы
/// `routeResolver`/`completer` подменяют реальный локальный OpenCode.
@Suite("Internal model runner — ветви обхода моделей", .serialized)
struct InternalModelRunnerEdgeTests {

    private func store(_ refs: [InternalModelRef]) -> InternalModelStore {
        let s = InternalModelStore(defaults: UserDefaults(suiteName: "runner-\(UUID().uuidString)")!)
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
}
