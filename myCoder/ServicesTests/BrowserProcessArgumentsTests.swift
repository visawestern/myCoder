import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

@Suite("Engine launch arguments")
@MainActor
struct BrowserProcessArgumentsTests {
    @Test func onlyPersistentProfileIsPassed() {
        let app = URL(fileURLWithPath: "/not-launched/Chromium.app")
        let engine = AntiBrowserEngineInfo(appURL: app,
                                          binaryURL: app.appendingPathComponent("Contents/MacOS/Chromium"),
                                          version: "156")
        let profile = URL(fileURLWithPath: "/tmp/profile with spaces")
        let config = BrowserProcess.Config(profileDir: profile, engine: engine)
        #expect(config.launchArguments == ["--user-data-dir=/tmp/profile with spaces"])
    }

    @Test func legacyHeadlessSettingCannotAddAnArgument() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/ServicesLayer/EngineStatusCenter.swift")
        #expect(!source.contains("config.headless"))
        let launcher = try RepoRoot.sourceText("myCoder/Sources/ServicesLayer/BrowserProcess.swift")
        #expect(!launcher.contains("args.append(\"--headless\")"))
        #expect(launcher.contains("process.arguments = config.launchArguments"))
    }

    // MARK: - Headless для рабочих сессий (owner directive 2026-12-03)

    @Test("headless добавляет флаг безоконного режима")
    func headlessAddsWindowlessFlag() {
        let app = URL(fileURLWithPath: "/not-launched/Chromium.app")
        let engine = AntiBrowserEngineInfo(appURL: app,
                                          binaryURL: app.appendingPathComponent("Contents/MacOS/Chromium"),
                                          version: "156")
        let config = BrowserProcess.Config(profileDir: URL(fileURLWithPath: "/tmp/p"),
                                          engine: engine,
                                          headless: true)
        #expect(config.launchArguments.contains("--headless=new"))
        // Профиль в headless тот же постоянный: сессия и логин сохраняются.
        #expect(config.launchArguments.contains("--user-data-dir=/tmp/p"))
    }

    @Test("Headless выключен по умолчанию — окно только по явному «Войти»")
    func loginKeepsVisibleWindow() {
        #expect(!BrowserLaunchModeLogic.isHeadless(isLoginRequest: true))
        #expect(BrowserLaunchModeLogic.isHeadless(isLoginRequest: false))
    }

    @Test("Флаг headless — стиль Chromium")
    func headlessFlagIsChromiumStyle() {
        #expect(BrowserLaunchModeLogic.headlessFlag == "--headless=new")
    }

    @Test("Сигнал старта браузерной сессии существует и постукивается из browser_fetch")
    func sessionStartSignalIsWired() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/ServicesLayer/ProjectWebToolExecutor+Tools.swift")
        #expect(source.contains("Notification.Name.antiBrowserSessionDidStart") || source.contains(".antiBrowserSessionDidStart"))
        #expect(source.contains("antiBrowserSessionDidStart, object: nil"))
    }

    @Test("Миниокно браузера поднимается по сигналу, не дожидаясь конца вызова")
    func panelPresentsOnSessionStart() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/App/AppState+WebPanel.swift")
        #expect(source.contains("func presentBrowserPanelForCurrentChat()"))
        let appState = try RepoRoot.sourceText("myCoder/Sources/UILayer/App/AppState.swift")
        #expect(appState.contains("forName: .antiBrowserSessionDidStart"))
        #expect(appState.contains("presentBrowserPanelForCurrentChat()"))
    }
}
