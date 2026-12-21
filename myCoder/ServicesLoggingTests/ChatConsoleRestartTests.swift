import Foundation
import Testing

@testable import MyCoderServicesLogging

/// Книга, п. 7.2: история консоли восстанавливается из файла после полного
/// закрытия приложения. «Запуск» здесь — новый `ChatConsole` с новым
/// `GenerationLogStore` и новым файловым приёмником над тем же домашним
/// каталогом, как при старте приложения (`MyCoderApp`). Два чата пишут больше
/// 2 000 строк вперемешку; после перезапуска каждый чат видит ровно свои
/// последние строки, без дублей и без строк соседа.
@MainActor
@Suite("Консоль чата: восстановление истории после перезапуска")
struct ChatConsoleRestartTests {
    private let chatA = "restart-chat-a"
    private let chatB = "restart-chat-b"
    private let linesA = 2_105
    private let linesB = 2_130

    /// Временный домашний каталог одного теста; удаляется в `remove()`.
    private struct TemporaryHome {
        let url: URL

        /// - Input: none.
        /// - Output: новый пустой каталог во временной папке.
        /// - What: у каждого теста свой «домашний каталог» приложения.
        /// - Dependencies: FileManager, TMPDIR.
        init() throws {
            let temporary = ProcessInfo.processInfo.environment["TMPDIR"]
                .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
            url = temporary.appendingPathComponent("console-restart-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        /// - Input: none. - Output: none.
        /// - What: удаляет каталог; ошибка удаления на результат теста не влияет.
        /// - Dependencies: FileManager.
        func remove() {
            do { try FileManager.default.removeItem(at: url) } catch {
                // Временный каталог: при неудаче его уберёт система.
            }
        }
    }

    /// - Input: домашний каталог.
    /// - Output: консоль «нового запуска приложения»: пустая память и новый
    ///   файловый приёмник над стандартной папкой логов.
    /// - What: повторяет сборку консоли в `MyCoderApp`.
    /// - Dependencies: ChatConsole, ChatConsoleFileSink.appLogs.
    private func launch(home: URL) -> ChatConsole {
        ChatConsole(store: GenerationLogStore(), fileSink: .appLogs(homeDirectory: home))
    }

    /// - Input: чат и номер строки.
    /// - Output: текст строки консоли.
    /// - What: у каждой строки уникальный текст с именем чата.
    /// - Dependencies: нет.
    private func line(_ chat: String, _ index: Int) -> String {
        "→ \(chat) request #\(index) model=qwen bytes=\(index * 17)"
    }

    /// - Input: консоль первого запуска.
    /// - Output: none.
    /// - What: пишет строки двух чатов вперемешку, как идут параллельные ходы.
    /// - Dependencies: ChatConsole.record.
    private func writeFirstRun(_ console: ChatConsole) async {
        for index in 0..<max(linesA, linesB) {
            if index < linesA { await console.record(chatA, line(chatA, index)) }
            if index < linesB { await console.record(chatB, line(chatB, index)) }
        }
    }

    @Test("два чата по 2 100+ строк: после перезапуска каждый видит свои последние 2 000 строк")
    func restartRestoresBothChats() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        await writeFirstRun(launch(home: home.url))

        let second = launch(home: home.url)
        await second.record(chatA, "A live after restart")
        await second.loadPreviousRun(sessionID: chatA)
        await second.loadPreviousRun(sessionID: chatB)

        let entriesA = second.store.entries(sessionID: chatA)
        let entriesB = second.store.entries(sessionID: chatB)
        let window = ChatConsoleHistory.maxLines
        let expectedA = (linesA - window..<linesA).map { line(chatA, $0) } + ["A live after restart"]
        let expectedB = (linesB - window..<linesB).map { line(chatB, $0) }
        #expect(entriesA.map(\.text) == expectedA)
        #expect(entriesB.map(\.text) == expectedB)
        #expect(entriesA.map(\.fromPreviousRun) == Array(repeating: true, count: window) + [false])
        #expect(entriesB.allSatisfy { $0.fromPreviousRun })
        #expect(!entriesA.contains { $0.text.contains(chatB) }, "строки B не попали в A")
        #expect(!entriesB.contains { $0.text.contains(chatA) || $0.text == "A live after restart" },
                "строки A не попали в B")
        #expect(zip(entriesA, entriesA.dropFirst()).allSatisfy { $0.date <= $1.date }, "порядок по времени")

        // Повторное открытие чатов не дублирует историю.
        await second.loadPreviousRun(sessionID: chatA)
        await second.loadPreviousRun(sessionID: chatB)
        #expect(second.store.entries(sessionID: chatA).map(\.text) == expectedA)
        #expect(second.store.entries(sessionID: chatB).map(\.text) == expectedB)
    }

    @Test("ранняя история за окном 2 000 строк остаётся в файле, открываемом кнопкой консоли")
    func earlyHistoryStaysInLogFile() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        await writeFirstRun(launch(home: home.url))

        let second = launch(home: home.url)
        await second.loadPreviousRun(sessionID: chatA)
        let url = try #require(second.logURL(sessionID: chatA))
        let fileLines = try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: true)
        #expect(fileLines.count == linesA)
        #expect(fileLines.first?.hasSuffix(" " + line(chatA, 0)) == true)
        #expect(fileLines.last?.hasSuffix(" " + line(chatA, linesA - 1)) == true)
        #expect(!fileLines.contains { $0.contains(chatB) }, "файл A не содержит строк B")
        let shown = second.store.entries(sessionID: chatA)
        #expect(shown.first?.text == line(chatA, linesA - ChatConsoleHistory.maxLines))
        #expect(!shown.contains { $0.text == line(chatA, 0) }, "консоль держит только хвост")
    }

    @Test("Restored console hides secrets in legacy current and rotated logs without rewriting them")
    func legacySecretsAreMaskedBeforeDisplay() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let console = launch(home: home.url)
        let url = try #require(console.logURL(sessionID: chatA))
        let rotated = url.appendingPathExtension("1")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        let oldLine = "01.01 00:00:00.123 Архив: Bearer fixtureOnlyArchiveCredential\n"
        let latestLines = "Без штампа api_key=fixtureOnlyLatestCredential\n01.01 00:00:00.456 Обычная строка\n"
        try oldLine.write(to: rotated, atomically: true, encoding: .utf8)
        try latestLines.write(to: url, atomically: true, encoding: .utf8)
        console.store.log(sessionID: chatA, "Visible live line")

        await console.loadPreviousRun(sessionID: chatA)

        let visible = console.store.entries(sessionID: chatA)
        #expect(visible.map(\.text) == ["Архив: Bearer …[masked]", "Без штампа api_key=…[masked]",
                                        "Обычная строка", "Visible live line"])
        #expect(visible.map(\.fromPreviousRun) == [true, true, true, false])
        #expect(try String(contentsOf: rotated, encoding: .utf8) == oldLine)
        #expect(try String(contentsOf: url, encoding: .utf8) == latestLines)
    }

    @Test("второй перезапуск: строки прошлых двух запусков без дублей и с живой строкой в конце окна")
    func secondRestartHasNoDuplicates() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        await writeFirstRun(launch(home: home.url))

        let second = launch(home: home.url)
        await second.record(chatA, "A live after restart")
        await second.loadPreviousRun(sessionID: chatA)

        let third = launch(home: home.url)
        await third.loadPreviousRun(sessionID: chatA)
        await third.loadPreviousRun(sessionID: chatB)
        let window = ChatConsoleHistory.maxLines
        let textsA = third.store.entries(sessionID: chatA).map(\.text)
        let expectedA = (linesA - window + 1..<linesA).map { line(chatA, $0) } + ["A live after restart"]
        #expect(textsA == expectedA)
        #expect(Set(textsA).count == textsA.count, "нет дублей")
        #expect(third.store.entries(sessionID: chatA).allSatisfy { $0.fromPreviousRun })
        #expect(third.store.entries(sessionID: chatB).map(\.text) == (linesB - window..<linesB).map { line(chatB, $0) })
    }
}
