import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Единый файловый лог приложения (шов S3 плана модулизации):
/// раньше жил только в `MyCoderAPIServer.appendLog`, из-за чего
/// нижние слои (Core/Storage) не могли писать в лог, не тянув
/// весь API-сервер. Теперь реализация здесь, в Core;
/// `MyCoderAPIServer.appendLog` — тонкая обёртка для старых вызовов.
package enum AppLog {
    /// Порог ротации файла; сумма всех журналов ограничена общим `LogBudget`.
    package static let maxBytes: UInt64 = LogFile.maxBytes

    /// - Input: текст сообщения.
    /// - Output: нет (побочный эффект — запись в файл).
    /// - What: формирует строку `[HH:mm:ss.SSS] message` и дописывает её;
    ///   файл от `maxBytes` ротируется в `.1`, поэтому лог не растёт вечно.
    /// - Dependencies: `MyCoderPaths.logFile`, `LogFile`.
    package static func append(_ message: String) {
        if TestRunDetector.isRunningTests {
            // Never append to, rotate, or enforce the budget of the user's
            // application log from a test runner. An unscoped test is silent.
            guard let url = scopedTestLogDestination else { return }
            append(message, to: url, maxBytes: maxBytes, now: Date(),
                   budget: LogBudget(root: url.deletingLastPathComponent()))
            return
        }
        let url = MyCoderPaths.logFile(
            name: "api-server.log",
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
        append(message, to: url, maxBytes: maxBytes, now: Date())
    }

    /// Lazily create exactly one process-private log directory. Test
    /// traits and appends share this receipt; a new env value cannot retarget it.
    private static let defaultTestLogScope: TestLogScope? = {
        guard TestRunDetector.isRunningTests else { return nil }
        return makeTestLogScope(environment: ProcessInfo.processInfo.environment,
                                temporaryDirectory: FileManager.default.temporaryDirectory)
    }()

    /// The shared application log is confined to the script-owned scratch
    /// only in test mode; no HOME override or profile check is necessary.
    package static var scopedTestLogDestination: URL? {
        guard TestRunDetector.isRunningTests, let scope = defaultTestLogScope,
              validatedTestScratch(environment: ProcessInfo.processInfo.environment,
                                   temporaryDirectory: FileManager.default.temporaryDirectory) == scope.root
        else { return nil }
        return scope.destination
    }

    fileprivate struct TestDirectoryIdentity: Equatable, Sendable {
        let fileSystem: UInt64
        let inode: UInt64
    }

    /// Exact process-private log generation; no path is reused after a replacement.
    package struct TestLogScope: Sendable {
        fileprivate let root: String
        fileprivate let directory: String
        fileprivate let rootIdentity: TestDirectoryIdentity
        fileprivate let directoryIdentity: TestDirectoryIdentity

        package var destination: URL? {
            guard AppLog.privateDirectoryIdentity(root) == rootIdentity,
                  AppLog.privateDirectoryIdentity(directory) == directoryIdentity else { return nil }
            let path = directory + "/api-server.log"
            guard AppLog.safeOwnedTestLogFile(path),
                  (1...LogFile.archiveCount).allSatisfy({
                      AppLog.safeOwnedTestLogFile(path + "." + String($0))
                  }) else { return nil }
            return URL(fileURLWithPath: path)
        }
    }

    /// - Input: explicit scoped test root, TMPDIR and actual system temporary directory.
    /// - Output: an exclusive process-local 0700 log scope or nil.
    /// - What: never reuse pre-existing directory/log in a shared or redirected path.
    /// - Dependencies: exact root proof, POSIX mkdtemp and immutable directory identities.
    package static func makeTestLogScope(environment: [String: String], temporaryDirectory: URL) -> TestLogScope? {
        guard let root = validatedTestScratch(environment: environment, temporaryDirectory: temporaryDirectory),
              let rootIdentity = privateDirectoryIdentity(root) else { return nil }
        var template = Array((root + "/mycoder-test-app-logs.XXXXXX").utf8CString)
        let created = template.withUnsafeMutableBufferPointer { buffer -> String? in
            guard let base = buffer.baseAddress, mkdtemp(base) != nil else { return nil }
            return String(cString: base)
        }
        guard let directory = created, directory.hasPrefix(root + "/mycoder-test-app-logs."),
              !directory.dropFirst(root.count + 1).contains("/"), canonicalPath(directory) == directory,
              let directoryIdentity = privateDirectoryIdentity(directory),
              privateDirectoryIdentity(root) == rootIdentity else { return nil }
        return TestLogScope(root: root, directory: directory, rootIdentity: rootIdentity,
                            directoryIdentity: directoryIdentity)
    }

    /// - Input: both explicit temp paths and the actual system temporary directory.
    /// - Output: exact canonical private scratch, without writing the filesystem.
    /// - What: Foundation's temp is an allowed parent only, never a fallback.
    /// - Dependencies: POSIX realpath and current owner-only directory metadata.
    private static func validatedTestScratch(environment: [String: String], temporaryDirectory: URL) -> String? {
        guard let raw = environment["MYCODER_TEST_TMP"], let root = canonicalScratchDirectory(raw),
              let tmp = environment["TMPDIR"], let supplied = canonicalScratchDirectory(tmp),
              root == supplied, allowedSystemScratch(root, temporaryDirectory: temporaryDirectory),
              privateDirectoryIdentity(root) != nil else { return nil }
        return root
    }

    /// - Input: an existing local absolute name.
    /// - Output: filesystem canonical path independent of Foundation's URL alias spelling.
    /// - What: realpath resolves native symlinks; its allocated buffer is always released.
    /// - Dependencies: POSIX realpath and free.
    private static func canonicalPath(_ path: String) -> String? {
        path.withCString { source in
            guard let buffer = realpath(source, nil) else { return nil }
            defer { free(buffer) }
            return String(cString: buffer)
        }
    }

    /// - Input: one explicit absolute scratch path.
    /// - Output: its canonical existing directory, never a new location via a symlink.
    /// - What: allow Darwin's system /tmp and /var aliases, but no other path redirection.
    /// - Dependencies: exact spelling, lstat (no follow) and realpath.
    private static func canonicalScratchDirectory(_ raw: String) -> String? {
        guard raw.hasPrefix("/") else { return nil }
        let components = raw.split(separator: "/")
        guard !components.isEmpty, !components.contains("."), !components.contains("..") else { return nil }
        let original = "/" + components.joined(separator: "/")
        var info = stat()
        guard original.withCString({ lstat($0, &info) }) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              let canonical = canonicalPath(original) else { return nil }
        #if os(macOS)
        let spelling = original.hasPrefix("/tmp/") || original.hasPrefix("/var/") ? "/private" + original : original
        #else
        let spelling = original
        #endif
        return spelling == canonical ? canonical : nil
    }

    /// - Input: canonical candidate and Foundation's actual temporary directory.
    /// - Output: true only for a strict child of an allowed system scratch root.
    /// - What: both roots use realpath, not Foundation's potentially different /tmp spellings.
    /// - Dependencies: canonical /tmp and OS per-user temporary directory.
    private static func allowedSystemScratch(_ root: String, temporaryDirectory: URL) -> Bool {
        if let system = canonicalPath("/tmp"), root.hasPrefix(system + "/") { return true }
        guard let actual = canonicalPath(temporaryDirectory.path) else { return false }
        let systemPrefixes = ["/private/var/folders/", "/var/folders/", "/private/var/tmp/", "/var/tmp/"]
        return systemPrefixes.contains(where: { actual.hasPrefix($0) }) && root.hasPrefix(actual + "/")
    }

    /// - Input: actual canonical directory and its native POSIX metadata.
    /// - Output: exact directory identity only for effective owner and mode 0700.
    /// - What: reject any shared directory, symlink or replaced destination.
    /// - Dependencies: lstat, effective UID, native device and inode.
    private static func privateDirectoryIdentity(_ path: String) -> TestDirectoryIdentity? {
        var info = stat()
        guard path.withCString({ lstat($0, &info) }) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              info.st_uid == geteuid(), info.st_mode & mode_t(0o7777) == mode_t(0o700),
              canonicalPath(path) == path else { return nil }
        return .init(fileSystem: UInt64(truncatingIfNeeded: info.st_dev),
                     inode: UInt64(truncatingIfNeeded: info.st_ino))
    }

    /// - Input: one existing or prospective file in an exclusive log directory.
    /// - Output: false for an alias, non-regular file, reused inode or wrong owner.
    /// - What: missing files are allowed only on ENOENT; links and unreadable entries are denied.
    /// - Dependencies: native lstat, permissions and link count.
    private static func safeOwnedTestLogFile(_ path: String) -> Bool {
        var info = stat()
        let outcome = path.withCString { source in
            let status = lstat(source, &info)
            return (status, errno)
        }
        if outcome.0 != 0 { return outcome.1 == ENOENT }
        return info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
            && info.st_uid == geteuid() && info.st_mode & mode_t(0o022) == 0 && info.st_nlink == 1
    }

    /// Пишет шумную диагностическую строку только при уровне Debug.
    ///
    /// - Input: текст сообщения.
    /// - Output: нет.
    /// - What: по умолчанию (`Info`) запись пропускается; уровень берётся из
    ///   тех же сохранённых настроек, которые меняет экран General.
    /// - Dependencies: `AppSettings.load`, `append`.
    package static func debug(_ message: String) {
        // Tests use the default Info policy, not the user's settings domain.
        guard !TestRunDetector.isRunningTests else { return }
        let level = AppSettings.load().logLevel
        guard shouldLog(.debug, minimum: level) else { return }
        append(message)
    }

    /// Должна ли запись данного уровня попасть в лог.
    ///
    /// - Input: уровень записи и выбранный пользователем минимум.
    /// - Output: false только для Debug при минимуме Info.
    /// - What: чистая функция фильтра, покрыта без глобальных UserDefaults.
    /// - Dependencies: нет.
    package static func shouldLog(
        _ level: AppSettings.LogLevel,
        minimum: AppSettings.LogLevel
    ) -> Bool {
        level == .info || minimum == .debug
    }

    /// Куда уходят строки об ошибках `attempt` вместо файла лога (книга, п. 5.1).
    /// Шов для тестов: значение привязано к задаче через `withValue`, поэтому
    /// параллельные тесты не видят строк друг друга, а прод (nil) пишет в файл.
    @TaskLocal package static var failureSink: (@Sendable (String) -> Void)? = nil

    /// Видимая замена молчаливому `try` с вопросом (книга улучшений, п. 5.1).
    ///
    /// - Input: `context` — что делали (попадёт в лог), `body` — бросающая работа.
    /// - Output: результат `body` или nil, если она бросила ошибку.
    /// - What: выполняет `body`; при ошибке пишет строку с контекстом и
    ///   ошибкой через `reportFailure` и возвращает nil — вызывающий
    ///   продолжает как раньше, но ошибка больше не исчезает молча.
    /// - Dependencies: `reportFailure`.
    @discardableResult
    package static func attempt<T>(
        _ context: @autoclosure () -> String,
        _ body: () throws -> T
    ) -> T? {
        do {
            return try body()
        } catch {
            reportFailure(context(), error: error)
            return nil
        }
    }

    /// Асинхронный вариант `attempt` для `await`-работы.
    ///
    /// - Input: контекст, асинхронная работа и изоляция вызывающего по умолчанию.
    /// - Output: результат `body` или nil при ошибке.
    /// - What: то же, что `attempt`, но ждёт `body` на акторе вызывающего; ошибка уходит в лог.
    /// - Dependencies: `reportFailure`.
    @discardableResult
    package static func attemptAsync<T>(
        _ context: @autoclosure () -> String,
        isolation: isolated (any Actor)? = #isolation,
        _ body: () async throws -> T
    ) async -> T? {
        do {
            return try await body()
        } catch {
            reportFailure(context(), error: error)
            return nil
        }
    }

    /// Пишет строку о проглоченной ошибке: в `failureSink`, если он задан, иначе в файл.
    ///
    /// - Input: контекст операции и пойманная ошибка.
    /// - Output: нет (побочный эффект — строка в логе).
    /// - What: общий путь для `attempt` и ручных `do/catch`, которые
    ///   продолжают работу после ошибки, — формат строки один.
    /// - Dependencies: `failureLine`, `failureSink`, `append`.
    package static func reportFailure(_ context: String, error: Error) {
        let line = failureLine(context: context, error: error)
        if let sink = failureSink {
            sink(line)
        } else {
            append(line)
        }
    }

    /// Текст строки лога о проглоченной ошибке.
    ///
    /// - Input: контекст операции и ошибка.
    /// - Output: строка вида `⚠️ <context> failed: <error>`.
    /// - What: чистая функция формата, чтобы тесты и grep по логу опирались на одно.
    /// - Dependencies: нет.
    package static func failureLine(context: String, error: Error) -> String {
        "⚠️ \(context) failed: \(error)"
    }

    /// Тестируемый шов записи общего лога.
    ///
    /// - Input: сообщение, файл, порог ротации, время записи и общий бюджет
    ///   (nil — бюджет папки логов приложения, в которой лежит файл).
    /// - Output: нет (побочный эффект — запись в файл).
    /// - What: форматирует одну строку и передаёт её общему `LogFile`.
    /// - Dependencies: `LogFile.append`.
    package static func append(_ message: String, to url: URL, maxBytes: UInt64, now: Date,
                               budget: LogBudget? = nil) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        let line = "[\(formatter.string(from: now))] \(message)\n"
        LogFile.append(line, to: url, maxBytes: maxBytes, budget: budget)
    }
}
