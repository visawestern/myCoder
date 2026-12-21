import Foundation

import MyCoderCore
import MyCoderStorage
/// Фаза жизненного цикла движка AntiBrowser.
package enum EnginePhase: Equatable {
    case idle
    case locating
    case launching
    case ready(AntiBrowserEngineInfo)
    case error(String)

    package static func == (lhs: EnginePhase, rhs: EnginePhase) -> Bool {
        switch (lhs, rhs) {
        case (.idle, .idle), (.locating, .locating), (.launching, .launching):
            return true
        case (.ready(let a), .ready(let b)):
            return a.appURL == b.appURL
        case (.error(let a), .error(let b)):
            return a == b
        default:
            return false
        }
    }
}

/// Центр состояния движка: ищет AntiBrowser, запускает процесс, конфигурирует
/// менеджер вкладок (`AntiBrowserTabManager`) и следит за живостью процесса.
/// Мост создаётся на чат (`AntiBrowserAutomationBridge`), через общий
/// менеджер вкладок — по одному браузеру и одной вкладке на чат.
@MainActor
package final class EngineStatusCenter: ObservableObject {

    /// Общий экземпляр процесса (книга, п. 3.4): браузерный движок — один
    /// процесс на приложение с одним портом; второй центр запускал бы вторую копию.
    package static let shared = EngineStatusCenter()

    @Published package private(set) var phase: EnginePhase = .idle

    private var browserProcess: BrowserProcess?
    private var watchdogTask: Task<Void, Never>?
    private var didConfigureTabs = false
    /// The start currently in progress: a second lazy start waits for it
    /// instead of launching another engine (audit 2026-12-11, F47).
    private var pendingStart: Task<Void, Never>?

    private init() {}

    package var acceptsRequests: Bool {
        isReady && browserProcess?.acceptsRequests == true
    }

    package var isReady: Bool {
        if case .ready = phase { return true }
        return false
    }

    /// Возвращает готовность движка или понятную ошибку.
    /// - Input: нет
    /// - Output: нет
    /// - What: Возвращает готовность движка или понятную ошибку.
    /// - Dependencies: `EngineStatusCenter`, `NSLocalizedDescriptionKey`, `AntiBrowser`
    package func requireEngine() throws {
        guard isReady else {
            switch phase {
            case .error(let message):
                throw NSError(domain: "EngineStatusCenter", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: message])
            case .launching, .locating:
                throw NSError(domain: "EngineStatusCenter", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "Движок ещё запускается, повторите через секунду"])
            default:
                throw NSError(domain: "EngineStatusCenter", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "Движок AntiBrowser не запущен"])
            }
        }
    }

    /// Требование `EngineBootstrapping` (мост сам поднимает движок при первом
    /// REST-запросе): поиск + настройки по умолчанию.
    /// - Input: нет
    /// - Output: нет
    /// - What: Требование `EngineBootstrapping` (мост сам поднимает движок при первом REST-запросе): поиск + настройки по умолчанию.
    /// - Dependencies: нет
    package func start() async {
        await start(config: nil)
    }

    /// Явный вход: движок поднимается с ВИДИМЫМ окном — экран логина нужен
    /// пользователю (owner directive 2026-12-03, вариант B).
    /// - Input: нет
    /// - Output: нет
    /// - What: Явный вход: движок поднимается с ВИДИМЫМ окном — экран логина нужен пользователю (owner directive 2026-12-03, вариант B).
    /// - Dependencies: нет
    package func startForLogin() async {
        await start(isLoginRequest: true)
    }

    /// Поднимает движок: поиск → запуск → готовность → конфигурация вкладок.
    /// `config` инъецируется для тестов: иначе `start()` запускал бы движок
    /// с профилем по умолчанию и писал бы в реальный профиль пользователя.
    /// - Input: `isLoginRequest` — Bool, `config` — BrowserProcess.Config?
    /// - Output: нет
    /// - What: Поднимает движок: поиск → запуск → готовность → конфигурация вкладок. `config` инъецируется для тестов: иначе `start()` запускал бы движок с профилем по умолчанию и писал бы в реальный профиль пользователя.
    /// - Dependencies: `BrowserProcess`, `Config`
    package func start(isLoginRequest: Bool = false, config: BrowserProcess.Config? = nil) async {
        guard !isReady else { return }
        if config == nil, let pendingStart {
            await pendingStart.value
            return
        }
        let attempt = Task { await self.launch(isLoginRequest: isLoginRequest, config: config) }
        pendingStart = attempt
        await attempt.value
        if pendingStart == attempt { pendingStart = nil }
    }

    /// - Input: признак входа (видимое окно), явный конфиг (тесты).
    /// - Output: нет; результат — `phase`.
    /// - What: поиск → запуск → готовность → конфигурация вкладок. Запуск,
    ///   который за время ожидания заменили (новый `start` или `stop`),
    ///   гасит свой процесс и не трогает `phase` — раньше он оставался
    ///   сиротой (F47).
    /// - Dependencies: `EngineLocator`, `BrowserProcess`, `AntiBrowserTabManager`.
    private func launch(isLoginRequest: Bool, config: BrowserProcess.Config?) async {
        phase = .locating
        var effectiveConfig: BrowserProcess.Config
        if let config {
            effectiveConfig = config
        } else {
            guard let engine = EngineLocator.locate() else {
                phase = .error(EngineLocatorError.notFound.localizedDescription)
                return
            }
            effectiveConfig = BrowserProcess.Config(engine: engine)
            effectiveConfig.headless = BrowserLaunchModeLogic.isHeadless(
                isLoginRequest: isLoginRequest)
            if effectiveConfig.headless {
                do {
                    effectiveConfig = try BrowserProcess.Config.isolated(engine: engine)
                } catch {
                    phase = .error(error.localizedDescription)
                    return
                }
            } else if let apiPort = UserDefaults.standard.object(forKey: "engine.apiPort") as? Int {
                effectiveConfig.apiPort = apiPort
            }
        }

        let process = BrowserProcess(config: effectiveConfig)
        browserProcess = process
        do {
            try await process.ensureRunning()
        } catch {
            process.discardPrivateProfile()
            guard browserProcess === process else { return }
            phase = .error(error.localizedDescription)
            return
        }
        guard browserProcess === process else {
            process.terminate()
            process.discardPrivateProfile()
            return
        }

        // Явный конфиг (тестовый harness) перенастраивает вкладки всегда:
        // параллельный ленивый start(nil) мог успеть выставить флаг с
        // реальным портом, и фейковые мосты уезжали в настоящий AntiBrowser.
        if !didConfigureTabs || config != nil || effectiveConfig.headless {
            AntiBrowserTabManager.shared.configure(apiPort: effectiveConfig.apiPort,
                                                  profileDir: effectiveConfig.profileDir)
            didConfigureTabs = true
        }
        phase = .ready(effectiveConfig.engine)
        startWatchdog()
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: отменяет watchdog, завершает браузер и сбрасывает фазу в idle.
    /// - Dependencies: `watchdogTask`, `browserProcess`, `phase`.
    package func stop() {
        watchdogTask?.cancel()
        watchdogTask = nil
        browserProcess?.terminate()
        browserProcess?.discardPrivateProfile()
        didConfigureTabs = false
        browserProcess = nil
        phase = .idle
    }

    /// Тестовый хук: разрешает `start(config:)` переконфигурировать менеджер
    /// вкладок под новый движок (синглоны переживают suites'ы процесса).
    /// - Input: нет
    /// - Output: нет
    /// - What: Тестовый хук: разрешает `start(config:)` переконфигурировать менеджер вкладок под новый движок (синглоны переживают suites'ы процесса).
    /// - Dependencies: `AntiBrowserTabManager.shared`
    package func resetTabConfigurationForTesting() {
        didConfigureTabs = false
        AntiBrowserTabManager.shared.resetConfiguration()
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: перезапускает watchdog-задачу с проверкой готовности каждые 15 с.
    /// - Dependencies: `watchdogTask`, `isReady`, `Task.sleep`.
    private func startWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let self, self.isReady else { return }
                guard let process = self.browserProcess else { return }
                // Решение о перезапуске принимает сам BrowserProcess:
                // одиночная медленная проба API не должна убивать живой движок.
                do {
                    try await process.watchdogRestartIfNeeded()
                } catch {
                    self.phase = .error(error.localizedDescription)
                    return
                }
            }
        }
    }
}
