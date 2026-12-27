/// Separate authorship, editorial checks and environment evidence for passive guides.
package struct SkillCatalogEvidenceLabels {
    package let scope: String
    package let note: String
    package let review: String
    package let guideAuthor: String
    package let originalSkillAuthor: String
    package let range: String
    package let unknown: String
    package let verified: String
    package let obsolete: String

    /// - Input: the language of the reference view.
    /// - Output: labels for date and evidence boundaries in the existing catalogue locales.
    /// - What: keeps each review tied to the declared guide and stack.
    /// - Dependencies: AppLanguage.
    package static func localized(_ language: AppLanguage) -> Self {
        switch language {
        case .english:
            return .init(scope: "Open a guide for its sources, limits and verification details.",
                         note: "Catalog guide", review: "Guide review", guideAuthor: "Guide author",
                         originalSkillAuthor: "Original skill author", range: "Declared stack versions",
                         unknown: "Compatibility unverified", verified: "Verified for this stack", obsolete: "Outdated for this stack")
        case .russian:
            return .init(scope: "В справке к карточке указаны источники, ограничения и результаты проверки.",
                         note: "Справка к навыку", review: "Проверка справки", guideAuthor: "Автор справки",
                         originalSkillAuthor: "Автор исходного навыка", range: "Заявленные версии стека",
                         unknown: "Совместимость не установлена", verified: "Проверено для этого стека", obsolete: "Устарело для этого стека")
        case .spanish:
            return .init(scope: "Abre una guía para ver fuentes, límites y verificaciones.",
                         note: "Guía del catálogo", review: "Revisión de la guía", guideAuthor: "Autor de la guía",
                         originalSkillAuthor: "Autor de la habilidad original", range: "Versiones declaradas",
                         unknown: "Compatibilidad sin verificar", verified: "Verificado para este entorno", obsolete: "Obsoleto para este entorno")
        case .french:
            return .init(scope: "Ouvrez un guide pour consulter ses sources, limites et vérifications.",
                         note: "Guide du catalogue", review: "Révision du guide", guideAuthor: "Auteur du guide",
                         originalSkillAuthor: "Auteur de la compétence d’origine", range: "Versions déclarées",
                         unknown: "Compatibilité non vérifiée", verified: "Vérifié pour cet environnement", obsolete: "Obsolète pour cet environnement")
        case .german:
            return .init(scope: "Quellen, Einschränkungen und Prüfungen stehen im Leitfaden.",
                         note: "Katalogleitfaden", review: "Leitfadenprüfung", guideAuthor: "Autor des Leitfadens",
                         originalSkillAuthor: "Autor des ursprünglichen Skills", range: "Angegebene Versionen",
                         unknown: "Kompatibilität ungeprüft", verified: "Für diese Umgebung geprüft", obsolete: "Für diese Umgebung veraltet")
        case .chineseSimplified:
            return .init(scope: "打开指南以查看来源、限制和验证详情。",
                         note: "目录指南", review: "指南审查", guideAuthor: "指南作者",
                         originalSkillAuthor: "原始技能作者", range: "声明的技术栈版本",
                         unknown: "兼容性未经验证", verified: "已在此技术栈上验证", obsolete: "不再适用于此技术栈")
        case .japanese:
            return .init(scope: "ガイドを開くと出典、制約、検証の詳細を確認できます。",
                         note: "カタログガイド", review: "ガイドの確認", guideAuthor: "ガイドの著者",
                         originalSkillAuthor: "元のスキルの著者", range: "記載された対象バージョン",
                         unknown: "互換性未確認", verified: "この環境で検証済み", obsolete: "この環境では旧式")
        case .korean:
            return .init(scope: "가이드를 열어 출처, 제한 사항 및 검증 내용을 확인하세요.",
                         note: "카탈로그 가이드", review: "가이드 검토", guideAuthor: "가이드 작성자",
                         originalSkillAuthor: "원본 스킬 작성자", range: "명시된 기술 스택 버전",
                         unknown: "호환성 미확인", verified: "이 환경에서 검증됨", obsolete: "이 환경에서 더 이상 유효하지 않음")
        case .portuguese:
            return .init(scope: "Abra o guia para consultar fontes, limites e verificações.",
                         note: "Guia do catálogo", review: "Revisão do guia", guideAuthor: "Autor do guia",
                         originalSkillAuthor: "Autor da habilidade original", range: "Versões declaradas",
                         unknown: "Compatibilidade por verificar", verified: "Verificado neste ambiente", obsolete: "Obsoleto neste ambiente")
        case .arabic:
            return .init(scope: "افتح الدليل للاطلاع على المصادر والقيود ونتائج التحقق.",
                         note: "دليل الفهرس", review: "مراجعة الدليل", guideAuthor: "مؤلف الدليل",
                         originalSkillAuthor: "مؤلف المهارة الأصلية", range: "إصدارات البيئة المعلنة",
                         unknown: "لم يتم التحقق من التوافق", verified: "تم التحقق لهذه البيئة", obsolete: "قديم بالنسبة لهذه البيئة")
        }
    }
}
