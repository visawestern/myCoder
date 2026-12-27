import Testing
import Foundation
@testable import MyCoderCore
import MyCoderTestSupport

/// Книга улучшений, п. 5.1: `AppLog.attempt` — видимая замена голому `try?`.
/// Строки ловятся через task-local `failureSink`, файл лога не трогается.
@Suite("AppLog.attempt — ошибка не исчезает молча (книга, п. 5.1)", .timeLimit(.minutes(1)))
struct AppLogAttemptTests {

    @Test("The actual default test append stays under the current scoped scratch",
          .enabled(if: ProcessInfo.processInfo.environment["MYCODER_SCOPED_TEST_TARGET"] == "MyCoderCoreTests"
                   || AppLog.scopedTestLogDestination != nil))
    func sharedAppendUsesOnlyScopedScratch() throws {
        let root = try #require(ProcessInfo.processInfo.environment["MYCODER_TEST_TMP"])
        let scratch = URL(fileURLWithPath: root, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        let destination = try #require(AppLog.scopedTestLogDestination)
        let enclosing = destination.deletingLastPathComponent().deletingLastPathComponent()
            .resolvingSymlinksInPath().standardizedFileURL
        #expect(enclosing.path == scratch.path)
        let marker = "test-only-app-log-" + UUID().uuidString
        let debugMarker = "test-only-debug-" + UUID().uuidString
        AppLog.debug(debugMarker)
        AppLog.append(marker)
        let content = try String(contentsOf: destination, encoding: .utf8)
        #expect(content.contains(marker))
        #expect(!content.contains(debugMarker))
    }

    @Test("Only agreeing owner-only scratch roots issue fresh private log scopes")
    func conflictingOrRedirectedScratchIsRejected() throws {
        let manager = FileManager.default
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("mc-log-proof-" + UUID().uuidString, isDirectory: true)
        let ownerOnly: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: ownerOnly)
        defer { try? manager.removeItem(at: root) }
        let scratch = root.appendingPathComponent("scratch", isDirectory: true)
        let other = root.appendingPathComponent("other", isDirectory: true)
        try manager.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: ownerOnly)
        try manager.createDirectory(at: other, withIntermediateDirectories: false, attributes: ownerOnly)
        let environment = ["MYCODER_TEST_TMP": scratch.path, "TMPDIR": scratch.path + "/"]
        let mismatched = ["MYCODER_TEST_TMP": scratch.path, "TMPDIR": other.path]
        #expect(AppLog.makeTestLogScope(environment: [:], temporaryDirectory: other) == nil)
        #expect(AppLog.makeTestLogScope(environment: mismatched, temporaryDirectory: other) == nil)
        // macOS Foundation ignores explicit TMPDIR. The actual temp is not a
        // fallback: the matching private /tmp scratch still wins.
        let scope = try #require(AppLog.makeTestLogScope(environment: environment, temporaryDirectory: other))
        let destination = try #require(scope.destination)
        let canonical = scratch.resolvingSymlinksInPath().standardizedFileURL
        let logDir = destination.deletingLastPathComponent()
        #expect(logDir.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path == canonical.path)
        #expect(!manager.fileExists(atPath: destination.path))
        let second = try #require(AppLog.makeTestLogScope(environment: environment, temporaryDirectory: other))
        #expect(second.destination != destination)
        let info = try manager.attributesOfItem(atPath: logDir.path)
        #expect((info[.posixPermissions] as? NSNumber)?.uint16Value == 0o700)

        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scratch.path)
        #expect(AppLog.makeTestLogScope(environment: environment, temporaryDirectory: other) == nil)
        #expect(scope.destination == nil)
        try manager.setAttributes(ownerOnly, ofItemAtPath: scratch.path)
        let alias = root.appendingPathComponent("alias")
        try manager.createSymbolicLink(at: alias, withDestinationURL: scratch)
        let redirected = ["MYCODER_TEST_TMP": alias.path, "TMPDIR": alias.path]
        #expect(AppLog.makeTestLogScope(environment: redirected, temporaryDirectory: other) == nil)

        let archive = destination.appendingPathExtension("1")
        let unrelated = other.appendingPathComponent("archive")
        try manager.createSymbolicLink(at: archive, withDestinationURL: unrelated)
        #expect(scope.destination == nil)
        #expect(!manager.fileExists(atPath: unrelated.path))
        try manager.removeItem(at: archive)

        let marker = "unrelated-file"
        try Data(marker.utf8).write(to: unrelated)
        try manager.linkItem(at: unrelated, to: archive)
        #expect(scope.destination == nil)
        #expect(try String(contentsOf: unrelated, encoding: .utf8) == marker)
        try manager.removeItem(at: archive)
        #expect(scope.destination == destination)

        // Empty, correctly owned replacement directories still cannot inherit
        // the old process-local log receipt.
        let retired = scratch.appendingPathComponent("retired")
        try manager.moveItem(at: logDir, to: retired)
        try manager.createDirectory(at: logDir, withIntermediateDirectories: false, attributes: ownerOnly)
        #expect(scope.destination == nil)
        #expect(!manager.fileExists(atPath: destination.path))
    }

    private struct Boom: Error, CustomStringConvertible {
        var description: String { "disk is full" }
    }

    @Test("Успех: значение проходит насквозь, лог пуст")
    func successPassesValueThrough() {
        let lines = SendableBox<[String]>([])
        let value = AppLog.$failureSink.withValue({ line in lines.mutate { $0.append(line) } }) {
            AppLog.attempt("Read answer") { () throws -> Int in 42 }
        }
        #expect(value == 42)
        #expect(lines.value.isEmpty)
    }

    @Test("Ошибка: nil, как у try?, но строка с контекстом и причиной в логе")
    func failureIsLoggedWithContext() {
        let lines = SendableBox<[String]>([])
        let value = AppLog.$failureSink.withValue({ line in lines.mutate { $0.append(line) } }) {
            AppLog.attempt("Save chat 42") { () throws -> Int in throw Boom() }
        }
        #expect(value == nil)
        #expect(lines.value == ["⚠️ Save chat 42 failed: disk is full"])
    }

    @Test("Контекст строится только при ошибке")
    func contextIsLazy() {
        let built = SendableBox(0)
        let lines = SendableBox<[String]>([])
        _ = AppLog.$failureSink.withValue({ line in lines.mutate { $0.append(line) } }) {
            AppLog.attempt(String(built.update { count -> Int in count += 1; return count })) { () throws -> Int in 1 }
        }
        #expect(built.value == 0)
        #expect(lines.value.isEmpty)
    }

    @Test("Асинхронный вариант тоже пишет ошибку и возвращает nil")
    func asyncFailureIsLogged() async {
        let lines = SendableBox<[String]>([])
        let value = await AppLog.$failureSink.withValue({ line in lines.mutate { $0.append(line) } }) {
            await AppLog.attemptAsync("Fetch models") { () async throws -> String in throw Boom() }
        }
        #expect(value == nil)
        #expect(lines.value == ["⚠️ Fetch models failed: disk is full"])
    }

    @Test("Формат строки один для attempt и ручного reportFailure")
    func failureLineFormat() {
        #expect(AppLog.failureLine(context: "Open db", error: Boom()) == "⚠️ Open db failed: disk is full")
    }

    private final class CallerOwnedValue {
        var count = 0
    }

    @MainActor
    @Test("Async attempt keeps the caller's actor and does not transfer its value")
    func asyncAttemptKeepsCallerIsolation() async {
        let owned = CallerOwnedValue()
        let result = await AppLog.attemptAsync("Actor-owned operation") {
            await Task.yield()
            MainActor.assertIsolated()
            owned.count += 1
            return owned
        }
        #expect(result === owned)
        #expect(owned.count == 1)
    }
}
