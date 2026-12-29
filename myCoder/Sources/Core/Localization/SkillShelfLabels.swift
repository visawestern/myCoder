/// Labels describe only library browsing preferences, not operational selection.
package struct SkillShelfLabels {
    package let visible: String
    package let hidden: String
    package let hide: String
    package let restore: String
    package let scope: String
    package let unavailable: String

    /// - Input: the selected application display language.
    /// - Output: local shelf labels and an explicit passive scope explanation.
    /// - What: no language-dependent behavior or implied active-skill exclusion.
    /// - Dependencies: fixed display-language enum.
    package static func localized(_ language: AppLanguage) -> Self {
        switch language {
        case .english:
            .init(visible: "Shown in library", hidden: "Hidden in library", hide: "Hide from library",
                  restore: "Show in library", scope: "Library only. Does not change agent suggestions or reviewed editions.",
                  unavailable: "The library preference could not be changed. Search again.")
        case .russian:
            .init(visible: "В библиотеке", hidden: "Скрытые в библиотеке", hide: "Скрыть из библиотеки",
                  restore: "Вернуть в библиотеку", scope: "Только библиотека. Не меняет подбор агентом и проверенные редакции.",
                  unavailable: "Не удалось изменить видимость. Повторите поиск.")
        case .spanish:
            .init(visible: "Visibles en la biblioteca", hidden: "Ocultos en la biblioteca", hide: "Ocultar de la biblioteca",
                  restore: "Mostrar en la biblioteca", scope: "Solo la biblioteca. No cambia las sugerencias del agente ni las ediciones revisadas.",
                  unavailable: "No se pudo cambiar la visibilidad. Busque de nuevo.")
        case .french:
            .init(visible: "Visibles dans la bibliothèque", hidden: "Masqués dans la bibliothèque", hide: "Masquer dans la bibliothèque",
                  restore: "Afficher dans la bibliothèque", scope: "Bibliothèque uniquement. Ne modifie ni les suggestions ni les éditions vérifiées.",
                  unavailable: "Impossible de modifier la visibilité. Relancez la recherche.")
        case .german:
            .init(visible: "In Bibliothek sichtbar", hidden: "In Bibliothek verborgen", hide: "In Bibliothek verbergen",
                  restore: "In Bibliothek anzeigen", scope: "Nur Bibliothek. Agentenvorschläge und geprüfte Ausgaben bleiben unverändert.",
                  unavailable: "Sichtbarkeit konnte nicht geändert werden. Bitte erneut suchen.")
        case .chineseSimplified:
            .init(visible: "库中显示", hidden: "库中隐藏", hide: "在库中隐藏",
                  restore: "在库中显示", scope: "仅适用于库。不更改智能体建议或已审核版本。",
                  unavailable: "无法更改显示状态。请重新搜索。")
        case .japanese:
            .init(visible: "ライブラリに表示", hidden: "ライブラリで非表示", hide: "ライブラリで非表示にする",
                  restore: "ライブラリに表示する", scope: "ライブラリのみ。エージェントの提案や確認済みの版は変わりません。",
                  unavailable: "表示設定を変更できませんでした。もう一度検索してください。")
        case .korean:
            .init(visible: "라이브러리에 표시", hidden: "라이브러리에서 숨김", hide: "라이브러리에서 숨기기",
                  restore: "라이브러리에 표시하기", scope: "라이브러리에만 적용됩니다. 에이전트 추천이나 검토된 판본을 변경하지 않습니다.",
                  unavailable: "표시 설정을 바꿀 수 없습니다. 다시 검색하세요.")
        case .portuguese:
            .init(visible: "Visíveis na biblioteca", hidden: "Ocultos na biblioteca", hide: "Ocultar na biblioteca",
                  restore: "Mostrar na biblioteca", scope: "Só na biblioteca. Não altera sugestões do agente nem edições verificadas.",
                  unavailable: "Não foi possível alterar a visibilidade. Pesquise novamente.")
        case .arabic:
            .init(visible: "ظاهرة في المكتبة", hidden: "مخفية في المكتبة", hide: "إخفاء من المكتبة",
                  restore: "إظهار في المكتبة", scope: "المكتبة فقط. لا يغيّر اقتراحات الوكيل أو الإصدارات التي تمت مراجعتها.",
                  unavailable: "تعذر تغيير الظهور. أعد البحث.")
        }
    }
}
