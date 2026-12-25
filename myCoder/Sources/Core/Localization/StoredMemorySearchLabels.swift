import Foundation

/// Labels for a manually requested exact stored-memory search.
package struct StoredMemorySearchLabels {
    package let placeholder: String
    package let action: String
    package let empty: String
    package let notice: String

    /// - Input: explicit supported interface language.
    /// - Output: local search labels, separate from the active context.
    /// - What: identifies a literal bounded search, not inferred facts.
    /// - Dependencies: literal supported-language translations.
    package static func localized(_ language: AppLanguage) -> Self {
        switch language {
        case .english:
            return .init(placeholder: "Literal text (up to 256 bytes)", action: "Search stored memory",
                empty: "No displayable matches in the bounded search",
                notice: "Exact case-sensitive stored text search, up to 4,096 bytes per record. At most 50 matched candidates; hidden or invalid content is omitted.")
        case .russian:
            return .init(placeholder: "Точный текст (до 256 байт)", action: "Поиск в сохранённой памяти",
                empty: "В ограниченной выдаче нет отображаемых совпадений",
                notice: "Буквальный поиск с учётом регистра в сохранённом тексте до 4096 байт на запись. Не более 50 совпавших кандидатов; скрытое и невалидное содержимое исключается.")
        case .spanish:
            return .init(placeholder: "Texto literal (hasta 256 bytes)", action: "Buscar en la memoria guardada",
                empty: "Sin coincidencias visibles en la búsqueda limitada",
                notice: "Búsqueda literal con distinción de mayúsculas, hasta 4096 bytes por registro. Máximo 50 candidatos; se omite contenido oculto o no válido.")
        case .french:
            return .init(placeholder: "Texte littéral (256 octets max.)", action: "Rechercher dans la mémoire enregistrée",
                empty: "Aucun résultat affichable dans la recherche limitée",
                notice: "Recherche littérale sensible à la casse, jusqu’à 4096 octets par entrée. Au plus 50 candidats; contenu masqué ou invalide exclu.")
        case .german:
            return .init(placeholder: "Wörtlicher Text (bis 256 Byte)", action: "Gespeicherten Speicher durchsuchen",
                empty: "Keine anzeigbaren Treffer in der begrenzten Suche",
                notice: "Exakte Suche mit Groß-/Kleinschreibung, bis 4096 Byte pro Eintrag. Höchstens 50 Kandidaten; verborgene oder ungültige Inhalte entfallen.")
        case .chineseSimplified:
            return .init(placeholder: "文本原文（最多256字节）", action: "搜索已存记忆",
                empty: "有限搜索中无可显示的匹配",
                notice: "区分大小写的原文搜索，每条记录最多4096字节。最多50条候选记录，隐藏或无效内容不显示。")
        case .japanese:
            return .init(placeholder: "文字列（256バイトまで）", action: "保存済みメモリを検索",
                empty: "制限付き検索で表示可能な一致なし",
                notice: "大文字小文字を区別する文字列検索。1件4096バイトまで、候補は最大50件。非表示・無効な内容は除外します。")
        case .korean:
            return .init(placeholder: "정확한 텍스트 (최대 256바이트)", action: "저장된 메모리 검색",
                empty: "제한된 검색에서 표시 가능한 일치 없음",
                notice: "대소문자를 구분하는 정확한 검색, 레코드당 최대 4096바이트. 후보는 최대 50개, 숨겨지거나 잘못된 내용은 제외됩니다.")
        case .portuguese:
            return .init(placeholder: "Texto literal (até 256 bytes)", action: "Pesquisar memória guardada",
                empty: "Nenhuma correspondência exibível na pesquisa limitada",
                notice: "Pesquisa literal com distinção de maiúsculas, até 4096 bytes por registo. Máximo de 50 candidatos; conteúdo oculto ou inválido é omitido.")
        case .arabic:
            return .init(placeholder: "نص حرفي (حتى 256 بايت)", action: "البحث في الذاكرة المحفوظة",
                empty: "لا توجد نتائج قابلة للعرض في البحث المحدود",
                notice: "بحث حرفي حساس لحالة الأحرف، حتى 4096 بايت لكل سجل. 50 نتيجة مرشحة كحد أقصى، ويُستبعد المحتوى المخفي أو غير الصالح.")
        }
    }
}
