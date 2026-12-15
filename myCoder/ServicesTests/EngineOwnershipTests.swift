import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Аудит 2026-12-11, F21: при выходе убивается только движок с нашим
/// профилем, а не любая программа на порту 5390.
@MainActor
@Suite("F21: чей процесс слушает порт движка")
struct EngineOwnershipTests {

    private let profile = "/Users/u/Library/Application Support/MyCoder/AntiBrowserProfile"

    @Test("Движок с нашим профилем опознаётся")
    func ourEngineIsRecognised() {
        let line = "/Applications/AntiBrowser.app/Contents/MacOS/AntiBrowser --user-data-dir=\(profile) --headless=new"
        #expect(BrowserProcess.commandLineBelongsToOurEngine(line, profileDir: profile))
        #expect(BrowserProcess.commandLineBelongsToOurEngine("x --user-data-dir=\(profile)", profileDir: profile))
    }

    @Test("Чужой процесс и чужой профиль не трогаются")
    func foreignProcessesAreLeftAlone() {
        #expect(!BrowserProcess.commandLineBelongsToOurEngine("python3 -m http.server 5390", profileDir: profile))
        #expect(!BrowserProcess.commandLineBelongsToOurEngine("chrome --user-data-dir=\(profile)-other", profileDir: profile))
        #expect(!BrowserProcess.commandLineBelongsToOurEngine("", profileDir: profile))
    }
}
