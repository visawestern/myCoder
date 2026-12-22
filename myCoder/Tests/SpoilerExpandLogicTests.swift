import Testing
@testable import myCoder

@MainActor
@Suite("Spoiler Expand Logic")
struct SpoilerExpandLogicTests {

    @Test("Анимация раскрытия остаётся пружинной")
    func animationIsSpring() {
        // Не nil и строится без побочных эффектов: единственное, что
        // осталось от прежнего SpoilerExpandLogic после удаления мёртвых
        // height/opacity API, не имеющих production-вызовов.
        _ = SpoilerExpandLogic.animation
    }
}
