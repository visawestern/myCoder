/// Labels for passive exact bundled legal text and user-controlled local export.
package struct SkillCatalogLegalLabels {
    package let read: String
    package let close: String
    package let unavailable: String
    package let export: String
    package let exportUnavailable: String

    /// - Input: explicit app language.
    /// - Output: passive disclosure and local export labels.
    /// - What: no translation or rewriting of the actual legal text.
    /// - Dependencies: AppLanguage.
    package static func localized(_ language: AppLanguage) -> Self {
        switch language {
        case .english:
            .init(read: "Read complete license and notices", close: "Hide legal texts",
                  unavailable: "Complete verified legal text unavailable", export: "Save exact legal text",
                  exportUnavailable: "Could not save legal text")
        case .russian:
            .init(read: "Читать полную лицензию и уведомления", close: "Скрыть правовые тексты",
                  unavailable: "Полный проверенный правовой текст недоступен", export: "Сохранить точный правовой текст",
                  exportUnavailable: "Не удалось сохранить правовой текст")
        case .spanish:
            .init(read: "Leer licencia y avisos completos", close: "Ocultar textos legales",
                  unavailable: "Texto legal completo verificado no disponible", export: "Guardar texto legal exacto",
                  exportUnavailable: "No se pudo guardar el texto legal")
        case .french:
            .init(read: "Lire la licence et les avis complets", close: "Masquer les textes juridiques",
                  unavailable: "Texte juridique complet vérifié indisponible", export: "Enregistrer le texte juridique exact",
                  exportUnavailable: "Impossible d’enregistrer le texte juridique")
        case .german:
            .init(read: "Vollständige Lizenz und Hinweise lesen", close: "Rechtstexte ausblenden",
                  unavailable: "Vollständiger geprüfter Rechtstext nicht verfügbar", export: "Exakten Rechtstext speichern",
                  exportUnavailable: "Rechtstext konnte nicht gespeichert werden")
        case .chineseSimplified:
            .init(read: "阅读完整许可证和声明", close: "隐藏法律文本",
                  unavailable: "完整的已验证法律文本不可用", export: "保存准确法律文本",
                  exportUnavailable: "无法保存法律文本")
        case .japanese:
            .init(read: "完全なライセンスと通知を読む", close: "法的文書を非表示",
                  unavailable: "検証済みの完全な法的文書を利用できません", export: "正確な法的文書を保存",
                  exportUnavailable: "法的文書を保存できませんでした")
        case .korean:
            .init(read: "전체 라이선스 및 고지 읽기", close: "법률 문서 숨기기",
                  unavailable: "검증된 전체 법률 문서를 사용할 수 없음", export: "정확한 법률 문서 저장",
                  exportUnavailable: "법률 문서를 저장하지 못함")
        case .portuguese:
            .init(read: "Ler licença e avisos completos", close: "Ocultar textos jurídicos",
                  unavailable: "Texto jurídico completo verificado indisponível", export: "Guardar texto jurídico exato",
                  exportUnavailable: "Não foi possível guardar o texto jurídico")
        case .arabic:
            .init(read: "قراءة الترخيص والإشعارات كاملة", close: "إخفاء النصوص القانونية",
                  unavailable: "النص القانوني الكامل الذي تم التحقق منه غير متاح", export: "حفظ النص القانوني الدقيق",
                  exportUnavailable: "تعذّر حفظ النص القانوني")
        }
    }
}
