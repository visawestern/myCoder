import Testing
import Foundation
@testable import myCoder
import MyCoderTestSupport

/// Аудит B2: состояние приложения должно жить на главном акторе.
/// Аудит B1 (остаток): сервер обязан быть полностью асинхронным — без
/// семафоров, без блокировки потоков и с отдельной задачей на запрос.
///
/// Эти проверки фиксируют оба свойства: класс изолирован, а обработчики
/// переходят на главный актор через `await`, а не через ожидание семафора.
@MainActor
@Suite("B2: AppState изолирован, сервер полностью асинхронный")
struct AppStateMainActorTests {

    @Test("Класс AppState помечен @MainActor")
    func classIsMainActor() throws {
        let source = try RepoRoot.appStateSourceText
        // После модулизации (раунд 4) — `@MainActor\npackage class AppState`.
        #expect(source.contains("@MainActor\npackage class AppState: ObservableObject"))
    }

    @Test("В сервере не осталось ни одного семафора")
    func serverHasNoSemaphores() throws {
        let source = try RepoRoot.apiServerSourceText
        #expect(!source.contains("DispatchSemaphore"))
        #expect(!source.contains("Thread.sleep"))
    }

    @Test("Каждый запрос обслуживается отдельной задачей")
    func eachRequestGetsItsOwnTask() throws {
        let source = try RepoRoot.apiServerSourceText
        let taskStart = try #require(source.range(of: "Task(priority: priority) {"))
        let taskEnd = try #require(source.range(
            of: "\n                }", range: taskStart.upperBound..<source.endIndex))
        let task = source[taskStart.upperBound..<taskEnd.lowerBound]
        #expect(task.contains("let response = await self.performRoutedRequest(request)"))
        #expect(task.contains("self.sendResponse(response, on: connection)"))

        let handlerStart = try #require(source.range(of: "func performRoutedRequest("))
        let handlerEnd = try #require(source.range(
            of: "\n    }", range: handlerStart.upperBound..<source.endIndex))
        let handler = source[handlerStart.upperBound..<handlerEnd.lowerBound]
        #expect(handler.contains("return await routeRequest("))
        let route = try #require(source.range(of: "func routeRequest("))
        let signature = source[route.lowerBound...].prefix { $0 != "{" }
        #expect(signature.contains("async -> String"))
    }

    @Test("Чтение состояния с фоновой задачи попадает на главный поток")
    func backgroundReadLandsOnMainThread() async {
        let landedOnMain = await Task.detached {
            await MyCoderAPIServer.mainRead({ Thread.isMainThread })
        }.value
        #expect(landedOnMain)
    }
}
