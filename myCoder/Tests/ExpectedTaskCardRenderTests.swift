import Testing
import Foundation
@testable import myCoder
import MyCoderTestSupport

/// Карточка отложенной директивы: длинный комментарий не должен теряться
/// (владелец 17.12: «чтобы можно было прочитать весь комментарий»).
@MainActor
@Suite("Карточка отложенной директивы")
struct ExpectedTaskCardRenderTests {

    private func longTask(status: ExpectedTask.Status = .deferred) -> ExpectedTask {
        ExpectedTask(
            sessionID: "s1",
            text: String(repeating: "только на мой взгляд это не аквариум а скорее морское дно ", count: 3),
            status: status,
            reason: String(repeating: "Директива содержит требования к правкам дизайна/декора, а не read-only анализ. ", count: 8)
        )
    }

    @Test("карточка рендерится со скрытым по умолчанию полным текстом")
    func rendersCollapsed() {
        let state = ViewSmokeHarness.makeState()
        ViewSmokeHarness.render(ExpectedTaskCard(task: longTask()), state: state)
    }

    @Test("карточка рендерится для каждого действия статуса")
    func rendersEveryStatus() {
        let state = ViewSmokeHarness.makeState()
        for status in ExpectedTask.Status.allCases {
            ViewSmokeHarness.render(ExpectedTaskCard(task: longTask(status: status)), state: state)
        }
    }
}
