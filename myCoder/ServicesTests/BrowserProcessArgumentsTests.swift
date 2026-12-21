import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

@Suite("Engine launch arguments")
@MainActor
struct BrowserProcessArgumentsTests {
    @Test("Headless sessions reserve loopback ports and do not share profiles")
    func isolatedProfiles() throws {
        let app = URL(fileURLWithPath: "/not-launched/Chromium.app")
        let engine = AntiBrowserEngineInfo(appURL: app, binaryURL: app, version: "156")
        let one = try BrowserProcess.Config.isolated(engine: engine)
        let two = try BrowserProcess.Config.isolated(engine: engine)
        #expect(one.headless && two.headless)
        #expect(one.profileDir != two.profileDir)
        #expect(one.profileDir != BrowserProcess.Config.defaultProfileDir)
        #expect((1...65535).contains(one.apiPort))
        #expect(one.apiBase == "http://127.0.0.1:\(one.apiPort)")
        #expect(!BrowserProcess(config: one).acceptsRequests)
        #expect(!BrowserProcess(config: one).ownsEndpoint)
    }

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

    @Test("Фоновый browser_fetch не открывает панель текущего чата")
    func sessionStartKeepsPanelHidden() throws {
        let fetch = try RepoRoot.sourceText("myCoder/Sources/ServicesLayer/ProjectWebToolExecutor+WebFetch.swift")
        let app = try RepoRoot.sourceText("myCoder/Sources/UILayer/App/AppState.swift")
        #expect(!fetch.contains("antiBrowserSessionDidStart"))
        #expect(!app.contains("presentBrowserPanelForCurrentChat()"))
    }
}
