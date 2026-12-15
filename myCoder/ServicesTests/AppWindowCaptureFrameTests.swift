import Testing
import AppKit
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// `ui.screenshot` с `frame: true` снимает окно вместе со строкой заголовка
/// (там живут вкладки чатов); без параметра — только контент, как раньше.
@MainActor
@Suite("Снимок окна: с рамкой и без", .serialized)
struct AppWindowCaptureFrameTests {
    @Test("с рамкой снимок выше контента на строку заголовка")
    func frameIncludesTitleBar() throws {
        _ = NSApplication.shared // без NSApp рамка окна (NSThemeFrame) не строится
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        // Иначе close() освобождает окно второй раз поверх ARC → SIGSEGV.
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.title = "capture-test"
        // Захват отбрасывает пустые снимки (isBlank) — нужен видимый контент.
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let label = NSTextField(labelWithString: "myCoder capture test")
        label.font = .systemFont(ofSize: 32, weight: .bold)
        label.frame = NSRect(x: 20, y: 120, width: 360, height: 50)
        content.addSubview(label)
        window.contentView = content
        defer { window.close() }

        let contentShot = try #require(AppWindowCapture.capture(window: window))
        let framed = try #require(AppWindowCapture.capture(window: window, includeFrame: true))
        let scale = Int(window.backingScaleFactor)
        #expect(contentShot.height == 300 * scale)
        #expect(framed.height > contentShot.height, "framed=\(framed.height) content=\(contentShot.height)")
        #expect(framed.width >= contentShot.width)
    }
}
