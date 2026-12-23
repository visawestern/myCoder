import Foundation
import Testing
import MyCoderTestSupport

/// Книга улучшений, п. 6.3: тесты оставляли в ~/Library/Preferences сотни
/// доменов `com.mycoder.tests.*`. Страж фикстуры `TestDefaults`: домен,
/// который создал тест, после теста пуст и не числится живым — при выходе
/// из области `withTestDefaults`, при освобождении объекта и при явном
/// `removeDomain()`, после упавшей проверки и при параллельной работе.
/// Без реального ожидания и без чтения исходников: только поведение.
@Suite("Фикстура TestDefaults: тест не оставляет доменов UserDefaults")
struct TestDefaultsFixtureTests {

    /// Holder that keeps a suite alive the way `AppState(defaults:)` does.
    private final class Holder {
        let defaults: UserDefaults

        init(defaults: UserDefaults) {
            self.defaults = defaults
        }
    }

    /// What one concurrent simulated test saw while its suite was alive.
    private struct ParallelResult: Sendable {
        let name: String
        let wasLive: Bool
        let hadOwnValue: Bool
    }

    /// Simulated test body: creates suites in every supported way, writes to
    /// them and returns their names after all owners are gone.
    ///
    /// - Input: none.
    /// - Output: names of every domain the simulated test created.
    /// - What: an owned suite (released with its holder), a scoped suite and
    ///   a suite removed explicitly while still referenced.
    /// - Dependencies: `TestDefaults`, `withTestDefaults`.
    private func runSimulatedTest() -> [String] {
        var names: [String] = []
        autoreleasepool {
            let owned = TestDefaults("guard-owned")
            names.append(owned.suiteName)
            let holder = Holder(defaults: owned)
            holder.defaults.set("value", forKey: "com.mycoder.test.key")
            names.append(withTestDefaults("guard-scoped") { defaults in
                defaults.set(42, forKey: "com.mycoder.test.number")
                return defaults.suiteName
            })
            let explicit = TestDefaults("guard-explicit")
            explicit.set(true, forKey: "com.mycoder.test.flag")
            explicit.removeDomain()
            names.append(explicit.suiteName)
        }
        return names
    }

    @Test("Страж: домены, созданные тестом, после теста пусты и не живы")
    func suitesAreGoneAfterTheTest() {
        let names = runSimulatedTest()
        #expect(names.count == 3)
        for name in names {
            #expect(name.hasPrefix(TestDefaults.domainPrefix))
            #expect(!TestDefaults.domainHasData(name), "домен \(name) остался")
            #expect(!TestDefaults.liveSuiteNames.contains(name), "домен \(name) не убран")
        }
    }

    @Test("Пока тест идёт, домен существует и числится живым")
    func suiteIsLiveDuringTheTest() {
        withTestDefaults("guard-live") { defaults in
            defaults.set("value", forKey: "com.mycoder.test.key")
            #expect(defaults.string(forKey: "com.mycoder.test.key") == "value")
            #expect(TestDefaults.domainHasData(defaults.suiteName))
            #expect(TestDefaults.liveSuiteNames.contains(defaults.suiteName))
        }
    }

    @Test("Ошибка внутри области всё равно убирает домен")
    func throwingScopeStillRemovesDomain() {
        struct Boom: Error {}
        var created = ""
        do {
            try withTestDefaults("guard-throws") { defaults in
                defaults.set(1, forKey: "com.mycoder.test.number")
                created = defaults.suiteName
                throw Boom()
            }
            Issue.record("область должна была выбросить ошибку")
        } catch {
            #expect(error is Boom)
        }
        #expect(!created.isEmpty)
        #expect(!TestDefaults.domainHasData(created))
        #expect(!TestDefaults.liveSuiteNames.contains(created))
    }

    @Test("Упавшая проверка не оставляет домен: ни в области, ни у владельца")
    func failedTestStillRemovesDomains() {
        struct Boom: Error {}
        var scoped = ""
        var owned = ""
        autoreleasepool {
            withKnownIssue("намеренный провал: проверяем уборку после упавшего теста") {
                let defaults = TestDefaults("guard-failed-owned")
                defaults.set(true, forKey: "com.mycoder.test.flag")
                owned = defaults.suiteName
                try withTestDefaults("guard-failed-scoped") { inner in
                    inner.set("value", forKey: "com.mycoder.test.key")
                    scoped = inner.suiteName
                    Issue.record("тест упал посреди работы с доменом")
                    throw Boom()
                }
            }
        }
        for name in [scoped, owned] {
            #expect(!name.isEmpty)
            #expect(!TestDefaults.domainHasData(name), "домен \(name) остался после провала")
            #expect(!TestDefaults.liveSuiteNames.contains(name), "домен \(name) не убран")
        }
    }

    @Test("Параллельные тесты получают разные домены и каждый убирает свой")
    func parallelSuitesAreUniqueAndRemoved() async {
        let count = 32
        let results = await withTaskGroup(of: ParallelResult.self) { group in
            for index in 0..<count {
                group.addTask {
                    let defaults = TestDefaults("guard-parallel")
                    defaults.set(index, forKey: "com.mycoder.test.number")
                    let result = ParallelResult(
                        name: defaults.suiteName,
                        wasLive: TestDefaults.liveSuiteNames.contains(defaults.suiteName),
                        hadOwnValue: defaults.integer(forKey: "com.mycoder.test.number") == index)
                    defaults.removeDomain()
                    return result
                }
            }
            var collected: [ParallelResult] = []
            for await result in group {
                collected.append(result)
            }
            return collected
        }
        #expect(results.count == count)
        #expect(Set(results.map(\.name)).count == count)
        for result in results {
            #expect(result.wasLive, "домен \(result.name) не числился живым во время теста")
            #expect(result.hadOwnValue, "домен \(result.name) видел чужое значение")
            #expect(!TestDefaults.domainHasData(result.name))
            #expect(!TestDefaults.liveSuiteNames.contains(result.name))
        }
    }

    @Test("Асинхронная область убирает домен после await")
    func asyncScopeRemovesDomain() async {
        let name = await withTestDefaults("guard-async") { defaults in
            await Task.yield()
            defaults.set("async", forKey: "com.mycoder.test.key")
            return defaults.suiteName
        }
        #expect(!TestDefaults.domainHasData(name))
        #expect(!TestDefaults.liveSuiteNames.contains(name))
    }

    @Test("Имена уникальны, с общим префиксом и без опасных символов")
    func namesAreUniqueAndDomainSafe() {
        let first = TestDefaults("same(label:)")
        let second = TestDefaults("same(label:)")
        #expect(first.suiteName != second.suiteName)
        for name in [first.suiteName, second.suiteName] {
            #expect(name.hasPrefix("com.mycoder.tests.same-label--."))
            #expect(!name.contains("("))
            #expect(!name.contains(":"))
            #expect(!name.contains("/"))
        }
        #expect(TestDefaults.domainSafe("") == "suite")
        #expect(TestDefaults.domainSafe("a b/ü") == "a-b--")
    }

    @Test("Длинная метка помещается в имя файла домена и не мешает уборке")
    func longLabelsFitPersistentDomainNames() throws {
        let label = String(repeating: "nested label/", count: 80)
        let safeLabel = TestDefaults.domainSafe(label)
        let domainLength = TestDefaults.domainPrefix.utf8.count + safeLabel.utf8.count
            + 1 + UUID().uuidString.utf8.count
        // Fail before registration on a regression, not by trapping on file creation.
        try #require(domainLength + ".plist".utf8.count <= 255)
        #expect(safeLabel.hasPrefix("nested-label-"))

        let name = withTestDefaults(label) { fixture in
            #expect(fixture.suiteName.hasPrefix(TestDefaults.domainPrefix + safeLabel + "."))
            #expect(fixture.suiteName.utf8.count == domainLength)
            fixture.set(true, forKey: "com.mycoder.test.long-label")
            #expect(TestDefaults.domainHasData(fixture.suiteName))
            #expect(TestDefaults.liveSuiteNames.contains(fixture.suiteName))
            return fixture.suiteName
        }
        #expect(!TestDefaults.domainHasData(name))
        #expect(!TestDefaults.liveSuiteNames.contains(name))
    }

    @Test("Новый домен пуст и не видит значений другого теста")
    func freshSuiteIsEmptyAndIsolated() {
        withTestDefaults("guard-isolation-a") { first in
            first.set("a", forKey: "com.mycoder.test.key")
            let secondName = withTestDefaults("guard-isolation-a") { second in
                #expect(second.string(forKey: "com.mycoder.test.key") == nil)
                #expect(!TestDefaults.domainHasData(second.suiteName))
                second.set("b", forKey: "com.mycoder.test.key")
                #expect(second.string(forKey: "com.mycoder.test.key") == "b")
                #expect(TestDefaults.domainHasData(second.suiteName))
                #expect(TestDefaults.liveSuiteNames.contains(second.suiteName))
                return second.suiteName
            }
            #expect(!TestDefaults.domainHasData(secondName))
            #expect(!TestDefaults.liveSuiteNames.contains(secondName))
            #expect(first.string(forKey: "com.mycoder.test.key") == "a")
            #expect(TestDefaults.domainHasData(first.suiteName))
            #expect(TestDefaults.liveSuiteNames.contains(first.suiteName))
        }
    }

    @Test("Вновь записанный домен удаляется при освобождении фикстуры")
    func retainedFixtureRewriteIsRemoved() {
        func retainPastScopeThenRewrite() -> String {
            let fixture = withTestDefaults("guard-reopened") { $0 }
            let name = fixture.suiteName
            #expect(!TestDefaults.domainHasData(name))
            #expect(!TestDefaults.liveSuiteNames.contains(name))
            fixture.set("late", forKey: "com.mycoder.test.reopened")
            #expect(TestDefaults.domainHasData(name))
            return name
        }
        let name = retainPastScopeThenRewrite()
        #expect(!TestDefaults.domainHasData(name))
        #expect(!TestDefaults.liveSuiteNames.contains(name))
    }

    @Test("Повторная очистка убирает запись через удержанную фикстуру")
    func repeatedClearRemovesRewrite() {
        let fixture = TestDefaults("guard-clear-again")
        fixture.set(1, forKey: "com.mycoder.test.number")
        fixture.removeDomain()
        fixture.set(2, forKey: "com.mycoder.test.number")
        #expect(TestDefaults.domainHasData(fixture.suiteName))
        fixture.removeDomain()
        #expect(!TestDefaults.domainHasData(fixture.suiteName))
        #expect(!TestDefaults.liveSuiteNames.contains(fixture.suiteName))
    }

    @Test("Отмена асинхронной области освобождает домен")
    func cancelledAsyncScopeRemovesDomain() async {
        let (started, start) = AsyncStream<Void>.makeStream()
        let (waiting, wait) = AsyncStream<Void>.makeStream()
        defer { wait.finish() }

        let task = Task {
            await withTestDefaults("guard-cancelled-scope") { fixture in
                fixture.set("before", forKey: "com.mycoder.test.cancelled")
                start.yield(())
                start.finish()
                for await _ in waiting {}
                #expect(Task.isCancelled)
                fixture.set("during cancellation", forKey: "com.mycoder.test.cancelled")
                #expect(TestDefaults.domainHasData(fixture.suiteName))
                return fixture.suiteName
            }
        }
        for await _ in started {}
        task.cancel()
        let name = await task.value
        #expect(!TestDefaults.domainHasData(name))
        #expect(!TestDefaults.liveSuiteNames.contains(name))
    }

    @Test("Повторное удаление безопасно")
    func removeDomainIsIdempotent() {
        let defaults = TestDefaults("guard-twice")
        defaults.set(1, forKey: "com.mycoder.test.number")
        defaults.removeDomain()
        defaults.removeDomain()
        #expect(!TestDefaults.domainHasData(defaults.suiteName))
        #expect(!TestDefaults.liveSuiteNames.contains(defaults.suiteName))
    }
}
