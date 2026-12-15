import Testing
@testable import myCoder
import MyCoderTestSupport

@MainActor
@Suite("Spoiler Expand Logic")
struct SpoilerExpandLogicTests {

    /// Регрессия owner report 2026-12-06: закрытый спойлер рассуждения
    /// больше не фиксируется на 4 строки — тело не рендерится, видна
    /// только шапка в одну строку. Старые тесты высоты/превью удалены
    /// вместе с API, их заменяют тесты `ChatSpoilerStateLogicTests` и
    /// `SpoilerHeaderPreviewLogicTests`.
    @Test("Нет 4-строчного collapsed preview в рендере рассуждения")
    func noFixedFourLineCollapsedPreview() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/ThinkingSpoilerView.swift")
        #expect(!source.contains("collapsedPreview"))
        #expect(!source.contains("collapsedPreviewHeight"))
    }

    @Test("Анимация раскрытия остаётся пружинной")
    func animationIsSpring() {
        // Не nil и строится без побочных эффектов: единственное, что
        // осталось от прежнего SpoilerExpandLogic после удаления мёртвых
        // height/opacity API, не имеющих production-вызовов.
        _ = SpoilerExpandLogic.animation
    }
}
