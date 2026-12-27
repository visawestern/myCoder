/// Headings for declared guidance and explicitly scoped local observations.
package struct SkillCatalogManualGuideSectionLabels {
    package let limitations: String
    package let checks: String
    package let example: String
    package let observation: String
    package let observationUnrecorded: String
    package let sectionsUnavailable: String

    /// - Input: the supplied catalog language.
    /// - Output: labels for literal guide details and missing data.
    /// - What: distinguishes an example, an observed fixture and general compatibility.
    /// - Dependencies: AppLanguage.
    package static func localized(_ language: AppLanguage) -> Self {
        switch language {
        case .english:
            return .init(limitations: "Declared limitations", checks: "Declared quality checks",
                         example: "Example", observation: "Recorded fixture observation (not a compatibility claim)",
                         observationUnrecorded: "No fixture observation recorded",
                         sectionsUnavailable: "Structured guide details unavailable")
        case .russian:
            return .init(limitations: "Заявленные ограничения", checks: "Заявленные критерии качества",
                         example: "Пример", observation: "Записанное наблюдение на фикстуре (не подтверждает совместимость)",
                         observationUnrecorded: "Наблюдение на фикстуре не записано",
                         sectionsUnavailable: "Структурированные сведения справки недоступны")
        case .spanish:
            return .init(limitations: "Limitaciones declaradas", checks: "Criterios de calidad declarados",
                         example: "Ejemplo", observation: "Observación de la prueba registrada (no acredita compatibilidad)",
                         observationUnrecorded: "No se registró una observación de prueba",
                         sectionsUnavailable: "Detalles estructurados de la guía no disponibles")
        case .french:
            return .init(limitations: "Limites déclarées", checks: "Critères de qualité déclarés",
                         example: "Exemple", observation: "Observation de test consignée (sans preuve de compatibilité)",
                         observationUnrecorded: "Aucune observation de test consignée",
                         sectionsUnavailable: "Détails structurés du guide indisponibles")
        case .german:
            return .init(limitations: "Angegebene Einschränkungen", checks: "Angegebene Qualitätskriterien",
                         example: "Beispiel", observation: "Protokollierte Testbeobachtung (kein Kompatibilitätsnachweis)",
                         observationUnrecorded: "Keine Testbeobachtung protokolliert",
                         sectionsUnavailable: "Strukturierte Leitfadendetails nicht verfügbar")
        case .chineseSimplified:
            return .init(limitations: "声明的限制", checks: "声明的质量检查",
                         example: "示例", observation: "已记录的测试观察（不证明兼容性）",
                         observationUnrecorded: "未记录测试观察", sectionsUnavailable: "无法获取结构化指南详情")
        case .japanese:
            return .init(limitations: "記載された制約", checks: "記載された品質基準",
                         example: "例", observation: "記録されたテスト観察（互換性の証明ではありません）",
                         observationUnrecorded: "テスト観察の記録なし", sectionsUnavailable: "構造化ガイドの詳細は取得できません")
        case .korean:
            return .init(limitations: "명시된 제한", checks: "명시된 품질 기준",
                         example: "예시", observation: "기록된 테스트 관찰 (호환성 증명 아님)",
                         observationUnrecorded: "기록된 테스트 관찰 없음", sectionsUnavailable: "구조화된 가이드 세부 정보 없음")
        case .portuguese:
            return .init(limitations: "Limitações declaradas", checks: "Critérios de qualidade declarados",
                         example: "Exemplo", observation: "Observação de teste registrada (não comprova compatibilidade)",
                         observationUnrecorded: "Nenhuma observação de teste registrada",
                         sectionsUnavailable: "Detalhes estruturados do guia indisponíveis")
        case .arabic:
            return .init(limitations: "القيود المعلنة", checks: "معايير الجودة المعلنة",
                         example: "مثال", observation: "ملاحظة اختبار مسجلة (ليست إثباتًا للتوافق)",
                         observationUnrecorded: "لم تُسجَّل ملاحظة اختبار", sectionsUnavailable: "تفاصيل الدليل المنظمة غير متاحة")
        }
    }
}
