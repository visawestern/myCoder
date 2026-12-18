import AppKit
import Foundation
import Darwin

/// AppDelegate: единственная точка, которая гарантирует закрытие движка при
/// выходе из приложения. До этого myCoder при выходе не глушил форк Chromium:
/// процесс оставался жить в фоне и продолжал слушать порт 5390 (живой прогон
/// 2026-11-04). Это нарушает правило «движок запускается только из myCoder»
/// и съедает память после закрытия приложения.
@MainActor
final class MyCoderAppDelegate: NSObject, NSApplicationDelegate {
    private var didShutdown = false
    private let lock = NSLock()
    private let windowFitter = WindowFrameFitter()

    /// DI-швы для тестов: заменяют реальные сайд-эффекты (signal handlers,
    /// window fitting, остановку синглтонов). Дефолт — прод-поведение.
    var installSignals: ((MyCoderAppDelegate) -> Void)? = nil
    var startWindowFitting: ((MyCoderAppDelegate) -> Void)? = nil
    var performShutdown: (() -> Void)? = nil

    /// Старт приложения: сигналы, подгонка окна, фоновый импорт архива, бюджет журналов.
    ///
    /// - Input: уведомление о завершении запуска.
    /// - Output: none.
    /// - What: ставит signal handlers (движок не должен жить после выхода),
    ///   подгоняет восстановленное окно под экран, прелоадит архив промптов
    ///   и приводит папку журналов к общему бюджету 50 МБ.
    /// - Dependencies: `installSignalHandlers`, `WindowFrameFitter`,
    ///   `PromptArchiveService`, `LogFile.enforceAppBudgetAtLaunch`.
    func applicationDidFinishLaunching(_ notification: Notification) {
        // SwiftUI App не вызывает applicationWillTerminate при SIGTERM/SIGINT.
        // Без хендлеров движок остаётся жить в фоне после kill (живой прогон
        // 2026-11-04). Хендлеры ставим один раз на старте.
        if let installSignals { installSignals(self) } else { installSignalHandlers() }
        // Восстановленный frame окна мог остаться шире экрана (прогон
        // 2026-11-21: композер раздувал ширину, обрезались оба сайдбара).
        // Как только основное окно станет key — вжимаем его в видимую область.
        if let startWindowFitting { startWindowFitting(self) } else { windowFitter.start() }
        // Архив промптов: импорт в фоне один раз (идемпотентен); отправка
        // хода без импорта просто идёт без блока архива.
        DispatchQueue.global(qos: .utility).async {
            PromptArchiveService.shared.preloadIfNeeded()
        }
        // Журналы: общий бюджет 50 МБ проверяется сразу при запуске, даже если
        // прошлый запуск или старая версия оставили больше (книга, п. 5.2).
        DispatchQueue.global(qos: .utility).async {
            LogFile.enforceAppBudgetAtLaunch()
        }
    }

    /// Вызывается при обычном выходе (Cmd+Q, меню док-станции, osascript quit).
    /// - Input: `notification` — Notification
    /// - Output: нет
    /// - What: Вызывается при обычном выходе (Cmd+Q, меню док-станции, osascript quit).
    /// - Dependencies: `Notification`
    func applicationWillTerminate(_ notification: Notification) {
        shutdownOnce()
    }

    /// Живая работа при выходе: сначала спросить — пауза или остановка
    /// (owner report 2026-12-07). Без генерации и активных целей выход
    /// мгновенный, как раньше.
    /// - Input: `sender` — NSApplication
    /// - Output: NSApplication.TerminateReply
    /// - What: Живая работа при выходе: сначала спросить — пауза или остановка (owner report 2026-12-07). Без генерации и активных целей выход мгновенный, как раньше.
    /// - Dependencies: `NSApplication`, `TerminateReply`, `FileManager.default`, `GoalStore.load`, `AppTerminationLogic.needsConfirmation`, `DispatchQueue.main`
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let state = __myCoderAppState else { return .terminateNow }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let activeCount = GoalStore.load(homeDirectory: home)
            .filter { $0.state == .active }.count
        guard AppTerminationLogic.needsConfirmation(
            isStreaming: state.isStreaming, activeGoalCount: activeCount) else {
            return .terminateNow
        }
        let language = state.appLanguage
        let isStreaming = state.isStreaming
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                sender.reply(toApplicationShouldTerminate: true)
                return
            }
            self.presentTerminationAlert(
                activeGoalCount: activeCount, isStreaming: isStreaming, language: language) { choice in
                if choice != .cancel {
                    let reason = AppTerminationLogic.stoppedOnExitReason(language: language)
                    _ = AppTerminationLogic.apply(
                        choice: choice, homeDirectory: home, stoppedReason: reason)
                    NotificationCenter.default.post(name: .stopGeneration, object: nil)
                }
                sender.reply(toApplicationShouldTerminate: choice != .cancel)
            }
        }
        return .terminateLater
    }

    /// Удержание sheet-алерта выхода до ответа пользователя.
    private var terminationAlert: NSAlert?

    /// Диалог выбора при выходе с живой работой — НЕМОДАЛЬНЫЙ sheet:
    /// пока пользователь не решил, генерация и goal-цикл продолжают идти
    /// (owner report 2026-12-07: runModal блокировал главный поток и
    /// рабочий процесс вставал до решения).
    ///
    /// - Input: число активных целей; идёт ли генерация; язык; колбэк выбора.
    /// - Output: none — выбор приходит в колбэк после нажатия кнопки.
    /// - What: NSAlert как sheet главного окна; завершение — только после выбора.
    /// - Dependencies: AppKit `NSAlert.beginSheetModal`.
    private func presentTerminationAlert(activeGoalCount: Int, isStreaming: Bool,
                                         language: AppLanguage,
                                         onChoice: @escaping (AppTerminationLogic.Choice) -> Void) {
        guard let window = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }) else {
            onChoice(.cancel)
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        let text = AppTerminationLogic.alertText(
            activeGoalCount: activeGoalCount, isStreaming: isStreaming, language: language)
        alert.messageText = text.title
        alert.informativeText = text.message
        alert.addButton(withTitle: text.stopTitle)
        alert.addButton(withTitle: text.cancelTitle)
        terminationAlert = alert
        alert.beginSheetModal(for: window) { [weak self] response in
            self?.terminationAlert = nil
            switch response {
            case .alertFirstButtonReturn: onChoice(.stop)
            default: onChoice(.cancel)
            }
        }
    }

    /// Подстраховка: SwiftUI App не всегда вызывает applicationWillTerminate
    /// при внешних сигналах (SIGTERM/SIGINT от kill), а пользователь ждёт,
    /// что движок умрёт вместе с приложением (живой прогон 2026-11-04).
    /// Signal handler вызывает ту же логику и затем сам завершает процесс.
    /// - Input: нет
    /// - Output: нет
    /// - What: Подстраховка: SwiftUI App не всегда вызывает applicationWillTerminate при внешних сигналах (SIGTERM/SIGINT от kill), а пользователь ждёт, Signal handler вызывает ту же логику и затем сам завершает процесс.
    /// - Dependencies: `SIGTERM`, `SIGINT`, `SIGHUP`, `DispatchSource.makeSignalSource`, `SIG_IGN`, `SIGPIPE`
    func installSignalHandlers() {
        // SwiftUI App не вызывает applicationWillTerminate при SIGTERM/SIGINT
        // от kill — процесс умирает мгновенно, движок остаётся жить в фоне
        // (живой прогон 2026-11-04). dispatch_source даёт нормальный
        // Swift-обработчик: убиваем движок, потом сами завершаемся.
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { [weak self] in
                self?.shutdownOnce()
                _exit(0)
            }
            src.resume()
            // Храним, чтобы не освободился.
            signalSources.append(src)
        }
        // SIGTERM по умолчанию убивает процесс немедленно — отключаем это.
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        signal(SIGHUP, SIG_IGN)
        // A write into a pipe whose reader died (language server, git, gh)
        // must fail with EPIPE, not kill the whole app (audit 2026-12-11, F12).
        signal(SIGPIPE, SIG_IGN)
    }

    private var signalSources: [DispatchSourceSignal] = []

    /// - Input: нет.
    /// - Output: нет.
    /// - What: выполняет shutdown ровно один раз под lock, повторные вызовы игнорирует.
    /// - Dependencies: `lock`, `didShutdown`.
    private func shutdownOnce() {
        // Один раз. Повторный вызов (например, при SIGTERM после нашего же
        // stop()) не должен трогать процесс, который уже остановлен.
        lock.lock()
        let already = didShutdown
        didShutdown = true
        lock.unlock()
        guard !already else { return }

        // Наблюдатель за окном больше не нужен.
        windowFitter.stop()

        if let performShutdown {
            performShutdown()
        } else {
            // API-сервер должен перестать отвечать раньше, чем мы убьём движок:
            // иначе последний запрос может уйти в мост, который сейчас умрёт.
            MyCoderAPIServer.shared.stop()
            EngineStatusCenter.shared.stop()
            // Language servers are children of the app; stop them synchronously
            // so none survives as an orphan after the app exits.
            LSPProcessRegistry.shared.terminateAll()
            // На случай если движок был поднят мимо центра — зачищаем и сам
            // процесс по его порту.
            BrowserProcess.terminateAnyRunningEngine()
        }
    }
}
