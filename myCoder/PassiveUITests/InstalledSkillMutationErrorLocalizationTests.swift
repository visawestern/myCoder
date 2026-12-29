import Testing
import MyCoderCore
@testable import MyCoderUI

@Suite("Installed skill registry error localization")
struct InstalledSkillMutationErrorLocalizationTests {
    @Test("Missing registry state follows the selected language; underlying diagnostics stay literal",
          arguments: AppLanguage.allCases)
    func retainedErrorUsesDisplayLanguage(_ language: AppLanguage) {
        let error = InstalledSkillMutationError.registryEntryMissing
        let expected = switch language {
        case .english: "The skill registry entry is missing."
        case .russian: "Запись навыка в реестре отсутствует."
        case .spanish: "No se encuentra la entrada del registro de habilidades."
        case .french: "L’entrée du registre des compétences est introuvable."
        case .german: "Der Eintrag in der Skill-Registrierung fehlt."
        case .chineseSimplified: "技能注册表中缺少该条目。"
        case .japanese: "スキルレジストリの項目が見つかりません。"
        case .korean: "스킬 레지스트리 항목을 찾을 수 없습니다."
        case .portuguese: "A entrada no registo de competências está em falta."
        case .arabic: "إدخال المهارة غير موجود في السجل."
        }
        #expect(error.message(language: language) == expected)
        let diagnostic = "Synthetic diagnostic with invariant identifier А-1"
        #expect(InstalledSkillMutationError.underlying(diagnostic).message(language: language) == diagnostic)
    }
}
