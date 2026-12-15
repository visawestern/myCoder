import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// `signIn` запускает реальный процесс — тест подменяет только *исполняемый
/// файл* временным shell-скриптом. Это не стаб в проде: весь парсинг потока,
/// обратный вызов кода и обработка статуса выполняется настоящим кодом.
@Suite("GitHub CLI — signIn device code")
struct GitHubCLISignInTests {

    private final class CodeBox: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var values: [String] = []
        func add(_ value: String) {
            lock.lock()
            defer { lock.unlock() }
            values.append(value)
        }
    }

    private func fakeGH(_ body: String) throws -> String {
        let path = "/tmp/mycoder-fake-gh-\(UUID().uuidString).sh"
        try "#!/bin/sh\ncat >/dev/null\n\(body)\n".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }

    @Test("signIn: код из вывода gh передаётся ровно один раз")
    func signInReportsCode() async throws {
        let path = try fakeGH(#"echo "Open https://github.com/login/device — code ABCD-1234""#)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let box = CodeBox()

        try await GitHubCLIService.signIn(ghPath: path) { code in box.add(code) }
        // onCode — @MainActor: даем запланированному GUI-колбэку выполниться.
        await MainActor.run {}

        #expect(box.values == ["ABCD-1234"])
    }

    @Test("signIn: ненулевой выход → commandFailed с текстом ошибки, код не сообщён")
    func signInFailure() async throws {
        let path = try fakeGH("echo 'fatal: device flow refused' >&2\nexit 3")
        defer { try? FileManager.default.removeItem(atPath: path) }
        let box = CodeBox()

        do {
            try await GitHubCLIService.signIn(ghPath: path) { code in box.add(code) }
            Issue.record("expected commandFailed")
        } catch GitHubCLIError.commandFailed(let output) {
            #expect(output.contains("fatal: device flow refused"))
        } catch {
            Issue.record("wrong error: \(error)")
        }
        #expect(box.values.isEmpty)
    }
}
