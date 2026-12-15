import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Разбор остановки 2026-12-12 (экспорт «аквариум», локальная Qwen):
/// ход молча упирался в лимит шагов, синхронные run_command второй раз
/// приходили модели как «фоновый результат», а «сейчас создам файл» без
/// вызова заканчивал ход обещанием.
@MainActor
@Suite("Прямой ход — лимит, толчок, фоновые дубли")
struct DirectTurnLoopTests {

    @Test("Предел шагов как у веб-драйвера, последний шаг достижим")
    func lastIterationIsReachable() {
        #expect(DirectTurnLoopLogic.maxIterations == IdleLoopDetector.hardIterationCap)
        #expect(!DirectTurnLoopLogic.isLastIteration(13, maxIterations: 15))
        #expect(DirectTurnLoopLogic.isLastIteration(14, maxIterations: 15))
        // В цикле 0..<max последняя итерация — max-1: проверка срабатывает.
        let reached = (0..<15).contains { DirectTurnLoopLogic.isLastIteration($0, maxIterations: 15) }
        #expect(reached)
    }

    @Test("Пояснение о лимите называет число шагов")
    func limitNoticeNamesLimit() {
        let notice = DirectTurnLoopLogic.limitNotice(maxIterations: 40)
        #expect(notice.contains("40"))
        #expect(!notice.isEmpty)
    }

    @Test("Обещание без вызова — один толчок за ход")
    func danglingIntentNudgedOnce() {
        let text = "Теперь у меня есть все зависимости. Я создам полный HTML файл."
        #expect(DirectTurnLoopLogic.shouldNudgeDanglingIntent(
            response: text, alreadyNudged: false, hadMalformedFeedback: false,
            iteration: 3, maxIterations: 40))
        #expect(!DirectTurnLoopLogic.shouldNudgeDanglingIntent(
            response: text, alreadyNudged: true, hadMalformedFeedback: false,
            iteration: 4, maxIterations: 40))
        #expect(!DirectTurnLoopLogic.shouldNudgeDanglingIntent(
            response: text, alreadyNudged: false, hadMalformedFeedback: true,
            iteration: 4, maxIterations: 40))
        #expect(!DirectTurnLoopLogic.shouldNudgeDanglingIntent(
            response: text, alreadyNudged: false, hadMalformedFeedback: false,
            iteration: 39, maxIterations: 40))
    }

    @Test("Итоговый ответ без обещаний не толкается")
    func finalAnswerNotNudged() {
        #expect(!DirectTurnLoopLogic.shouldNudgeDanglingIntent(
            response: "Готово: файл aquarium-3d.html создан, откройте его в браузере.",
            alreadyNudged: false, hadMalformedFeedback: false,
            iteration: 5, maxIterations: 40))
    }

    @Test("Результат синхронной команды не приходит второй раз фоновым")
    func inlineResultNotReinjected() {
        var task = BackgroundCommandTask(id: "t1", command: "ls", workingDirectory: "/")
        task.output = "a.txt"
        task.exitCode = 0
        // needsCompletionReport требует settled-вывода (гонка cancel/complete,
        // фикс 14.12): без outputSettled отчёт не приходит второй раз — пустой
        // «Результат недоступен» в карточке.
        task.outputSettled = true
        #expect(BackgroundCommandLogic.needsCompletionReport(task, reported: []))
        task.deliveredInline = true
        #expect(!BackgroundCommandLogic.needsCompletionReport(task, reported: []))
    }

    @Test("Уже показанная фоновая задача не повторяется")
    func reportedTaskNotRepeated() {
        var task = BackgroundCommandTask(id: "t2", command: "sleep 1", workingDirectory: "/")
        task.output = "done"
        task.exitCode = 0
        #expect(!BackgroundCommandLogic.needsCompletionReport(task, reported: ["t2"]))
    }
}
