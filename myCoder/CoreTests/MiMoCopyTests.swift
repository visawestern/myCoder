import Foundation
import Testing
@testable import MyCoderCore

/// Покрытие `MiMoCopy`: тексты компOSER'а на ВСЕХ локалях — каждая ветка
/// switch'а каждой из 4 функций + watermarkText. Проверяем непустоту,
/// неотрицаемость (никакой локали не досталось дефолтного текста по ошибке),
/// интерполяцию имени workspace и English-дефолт по умолчанию.
@Suite("MiMoCopy — тексты composer'а по локалям")
struct MiMoCopyTests {

    private let allLanguages: [AppLanguage] = AppLanguage.allCases

    @Test("promptPlaceholder: все локали непусты и различны")
    func promptPlaceholder() {
        for language in allLanguages {
            let text = MiMoCopy.promptPlaceholder(language: language)
            #expect(!text.isEmpty, "\(language) пустой")
            #expect(text.lowercased().contains("mycoder"), "\(language) не упоминает myCoder: \(text)")
        }
        // Каждая локаль — свой текст (не дефолт по ошибке).
        let distinct = Set(allLanguages.map { MiMoCopy.promptPlaceholder(language: $0) })
        #expect(distinct.count == allLanguages.count,
                "все \(allLanguages.count) локалей различны, получено \(distinct.count)")
        // Дефолт — английский.
        #expect(MiMoCopy.promptPlaceholder() == MiMoCopy.promptPlaceholder(language: .english))
        #expect(MiMoCopy.promptPlaceholder().contains("@"))
    }

    @Test("followUpPlaceholder: все локали непусты и различны")
    func followUpPlaceholder() {
        for language in allLanguages {
            #expect(!MiMoCopy.followUpPlaceholder(language: language).isEmpty, "\(language) пустой")
        }
        let distinct = Set(allLanguages.map { MiMoCopy.followUpPlaceholder(language: $0) })
        #expect(distinct.count == allLanguages.count)
        #expect(MiMoCopy.followUpPlaceholder() == MiMoCopy.followUpPlaceholder(language: .english))
    }

    @Test("emptyStateSelectWorkspace: все локали непусты и различны")
    func emptyStateSelectWorkspace() {
        for language in allLanguages {
            #expect(!MiMoCopy.emptyStateSelectWorkspace(language: language).isEmpty, "\(language) пустой")
        }
        let distinct = Set(allLanguages.map { MiMoCopy.emptyStateSelectWorkspace(language: $0) })
        #expect(distinct.count == allLanguages.count)
        #expect(MiMoCopy.emptyStateSelectWorkspace() == MiMoCopy.emptyStateSelectWorkspace(language: .english))
    }

    @Test("emptyStateTitle: имя workspace интерполируется в каждой локали")
    func emptyStateTitle() {
        for language in allLanguages {
            let text = MiMoCopy.emptyStateTitle(workspaceName: "MyProject", language: language)
            #expect(text.contains("MyProject"), "\(language) не содержит имя: \(text)")
        }
        let distinct = Set(allLanguages.map {
            MiMoCopy.emptyStateTitle(workspaceName: "W", language: $0)
        })
        #expect(distinct.count == allLanguages.count)
        #expect(MiMoCopy.emptyStateTitle(workspaceName: "W").contains("W"))
        // Пустое имя не ломает интерполяцию.
        #expect(!MiMoCopy.emptyStateTitle(workspaceName: "").isEmpty)
    }

    @Test("watermarkText: константа «mi»")
    func watermark() {
        #expect(MiMoCopy.watermarkText == "mi")
    }
}