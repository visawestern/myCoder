import Testing
import Foundation
@testable import myCoder
import MyCoderTestSupport
import MyCoderCore

/// Книга улучшений, п. 7.4: блок результатов хода рендерится с существующим
/// файлом (кнопки) и с удалённым (неактивно с пояснением).
@MainActor
@Suite("Блок результатов хода")
struct TurnArtifactsBlockRenderTests {

    @Test("рендерится с существующим и удалённым файлом")
    func rendersExistingAndMissing() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("artifacts-render-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "<html>aquarium</html>".write(
            to: root.appendingPathComponent("out.html"), atomically: true, encoding: .utf8)
        let parts: [MessagePartContent] = [
            .toolCall(name: "write_file", args: #"{"path":"out.html","content":"x"}"#,
                      result: "ok", callID: "1"),
            .toolCall(name: "write_file", args: #"{"path":"gone.html","content":"x"}"#,
                      result: "ok", callID: "2"),
        ]
        ViewSmokeHarness.render(
            TurnArtifactsBlock(parts: parts, projectRoot: root.path),
            state: ViewSmokeHarness.makeState())
    }

    @Test("без файловых вызовов блок пуст и не падает")
    func emptyWhenNoArtifacts() {
        ViewSmokeHarness.render(
            TurnArtifactsBlock(parts: [.text("просто ответ")], projectRoot: "/tmp"),
            state: ViewSmokeHarness.makeState())
    }
}
