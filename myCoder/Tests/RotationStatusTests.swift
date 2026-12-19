import Testing
@testable import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderUI

@Suite("1.8 · Причина паузы в панели моделей")
@MainActor
struct RotationStatusTests {
    @Test("Отклонённый ключ, квота, отсутствие модели и сбой различаются")
    func captions() {
        let cases: [(ModelCooldownReason, String)] = [
            (.credentialsRejected, "Ключ не принят"),
            (.rateLimited, "В лимите"),
            (.notFound, "Модель не найдена"),
            (.unavailable, "Недоступна")
        ]
        for (reason, expected) in cases {
            let key = ModelRotationSection.countdownFormat(reason)
            let translation = LocalizationRuntime.t(key, language: .russian)
            #expect(translation.hasPrefix(expected))
            #expect(translation.contains("%@"))
        }
    }
}
