/// Labels for the inert SQLite-backed guide library, not operational skills.
package struct SkillCatalogIndexLabels {
    package let displayed: String
    package let refine: String
    package let sourceRevision: String
    package let license: String
    package let imported: String
    package let currentAtRead: String
    package let otherEdition: String
    package let preview: String
    package let bodyUnavailable: String
    package let checksNotLoaded: String
    package let recordedChecks: String
    package let earlierChecks: String
    package let invalidChecks: String
    package let editions: String
    package let compareSelect: String
    package let suggestion: String

    /// - Input: display language.
    /// - Output: distinct labels for reference text and recorded observations.
    /// - What: makes no compatibility, installation or execution claim.
    /// - Dependencies: AppLanguage.
    package static func localized(_ language: AppLanguage) -> Self {
        switch language {
        case .english:
            return .init(displayed: "Displayed: ", refine: "More results exist; refine the search.",
                sourceRevision: "Source revision", license: "Declared license", imported: "Imported (UTC)",
                currentAtRead: "Current edition when read", otherEdition: "Stored edition", preview: "Read guide",
                bodyUnavailable: "Guide text unavailable", checksNotLoaded: "Verification details not loaded",
                recordedChecks: "Recorded checks for this edition (UTC)", earlierChecks: "Earlier checks are not shown.", invalidChecks: "Some recorded checks are unavailable or invalid.",
                editions: "Stored versions", compareSelect: "Select for comparison", suggestion: "Local guide suggestions")
        case .russian:
            return .init(displayed: "Показано: ", refine: "Есть другие результаты; уточните поиск.",
                sourceRevision: "Ревизия источника", license: "Заявленная лицензия", imported: "Импорт (UTC)",
                currentAtRead: "Текущая редакция на момент чтения", otherEdition: "Сохранённая редакция", preview: "Читать справку",
                bodyUnavailable: "Текст справки недоступен", checksNotLoaded: "Данные проверок не загружены",
                recordedChecks: "Записанные проверки этой редакции (UTC)", earlierChecks: "Более ранние проверки не показаны.", invalidChecks: "Часть записанных проверок недоступна или некорректна.",
                editions: "Сохранённые версии", compareSelect: "Выбрать для сравнения", suggestion: "Локально подобранные справки")
        case .spanish:
            return .init(displayed: "Mostrados: ", refine: "Hay más resultados; refine la búsqueda.",
                sourceRevision: "Revisión de origen", license: "Licencia declarada", imported: "Importado (UTC)",
                currentAtRead: "Edición vigente al leer", otherEdition: "Edición guardada", preview: "Leer guía",
                bodyUnavailable: "Texto de guía no disponible", checksNotLoaded: "Detalles de verificación no cargados",
                recordedChecks: "Verificaciones registradas de esta edición (UTC)", earlierChecks: "No se muestran comprobaciones anteriores.", invalidChecks: "Algunas comprobaciones registradas no son válidas o no están disponibles.",
                editions: "Versiones guardadas", compareSelect: "Seleccionar para comparar", suggestion: "Guías sugeridas localmente")
        case .french:
            return .init(displayed: "Affichés : ", refine: "D'autres résultats existent ; affinez la recherche.",
                sourceRevision: "Révision de la source", license: "Licence déclarée", imported: "Importé (UTC)",
                currentAtRead: "Édition courante lors de la lecture", otherEdition: "Édition enregistrée", preview: "Lire le guide",
                bodyUnavailable: "Texte du guide indisponible", checksNotLoaded: "Détails de vérification non chargés",
                recordedChecks: "Vérifications enregistrées de cette édition (UTC)", earlierChecks: "Les vérifications plus anciennes ne sont pas affichées.", invalidChecks: "Certaines vérifications enregistrées sont indisponibles ou invalides.",
                editions: "Versions enregistrées", compareSelect: "Sélectionner pour comparer", suggestion: "Guides suggérés localement")
        case .german:
            return .init(displayed: "Angezeigt: ", refine: "Weitere Ergebnisse vorhanden; Suche verfeinern.",
                sourceRevision: "Quellrevision", license: "Angegebene Lizenz", imported: "Importiert (UTC)",
                currentAtRead: "Zum Lesezeitpunkt aktuelle Edition", otherEdition: "Gespeicherte Edition", preview: "Leitfaden lesen",
                bodyUnavailable: "Leitfadentext nicht verfügbar", checksNotLoaded: "Prüfdetails nicht geladen",
                recordedChecks: "Aufgezeichnete Prüfungen dieser Edition (UTC)", earlierChecks: "Ältere Prüfungen werden nicht angezeigt.", invalidChecks: "Einige aufgezeichnete Prüfungen sind nicht verfügbar oder ungültig.",
                editions: "Gespeicherte Versionen", compareSelect: "Zum Vergleich auswählen", suggestion: "Lokal vorgeschlagene Leitfäden")
        case .chineseSimplified:
            return .init(displayed: "已显示：", refine: "还有更多结果，请缩小搜索范围。",
                sourceRevision: "来源修订", license: "声明的许可证", imported: "导入时间（UTC）",
                currentAtRead: "读取时的当前版本", otherEdition: "已保存版本", preview: "阅读指南",
                bodyUnavailable: "指南正文不可用", checksNotLoaded: "尚未加载验证详情",
                recordedChecks: "此版本的已记录检查（UTC）", earlierChecks: "未显示更早的检查。", invalidChecks: "部分已记录的检查不可用或无效。",
                editions: "已保存版本", compareSelect: "选择以比较", suggestion: "本地推荐指南")
        case .japanese:
            return .init(displayed: "表示件数：", refine: "他にも結果があります。検索を絞り込んでください。",
                sourceRevision: "出典リビジョン", license: "記載されたライセンス", imported: "インポート時刻（UTC）",
                currentAtRead: "読み取り時の現行版", otherEdition: "保存済み版", preview: "ガイドを読む",
                bodyUnavailable: "ガイド本文は利用できません", checksNotLoaded: "検証の詳細は未読み込み",
                recordedChecks: "この版の記録済み検証（UTC）", earlierChecks: "以前の検証は表示されていません。", invalidChecks: "記録された検証の一部は利用できないか無効です。",
                editions: "保存済みバージョン", compareSelect: "比較対象に選択", suggestion: "ローカルで提案されたガイド")
        case .korean:
            return .init(displayed: "표시: ", refine: "결과가 더 있습니다. 검색을 구체화하세요.",
                sourceRevision: "출처 리비전", license: "명시된 라이선스", imported: "가져온 시각(UTC)",
                currentAtRead: "조회 당시 현재 판", otherEdition: "저장된 판", preview: "가이드 읽기",
                bodyUnavailable: "가이드 본문을 사용할 수 없음", checksNotLoaded: "검증 세부 정보 미로드",
                recordedChecks: "이 판의 기록된 검사(UTC)", earlierChecks: "이전 검사는 표시되지 않습니다.", invalidChecks: "기록된 일부 검사를 사용할 수 없거나 유효하지 않습니다.",
                editions: "저장된 버전", compareSelect: "비교 대상으로 선택", suggestion: "로컬에서 추천된 가이드")
        case .portuguese:
            return .init(displayed: "Apresentados: ", refine: "Existem mais resultados; refine a pesquisa.",
                sourceRevision: "Revisão da origem", license: "Licença declarada", imported: "Importado (UTC)",
                currentAtRead: "Edição atual quando consultada", otherEdition: "Edição guardada", preview: "Ler guia",
                bodyUnavailable: "Texto do guia indisponível", checksNotLoaded: "Detalhes de verificação não carregados",
                recordedChecks: "Verificações registadas desta edição (UTC)", earlierChecks: "As verificações anteriores não são apresentadas.", invalidChecks: "Algumas verificações registadas estão indisponíveis ou são inválidas.",
                editions: "Versões guardadas", compareSelect: "Selecionar para comparação", suggestion: "Guias sugeridos localmente")
        case .arabic:
            return .init(displayed: "المعروض: ", refine: "توجد نتائج أخرى؛ ضيّق نطاق البحث.",
                sourceRevision: "مراجعة المصدر", license: "الترخيص المعلن", imported: "تاريخ الاستيراد (UTC)",
                currentAtRead: "الإصدار الحالي عند القراءة", otherEdition: "إصدار محفوظ", preview: "قراءة الدليل",
                bodyUnavailable: "نص الدليل غير متاح", checksNotLoaded: "لم تُحمّل تفاصيل التحقق",
                recordedChecks: "الفحوص المسجلة لهذا الإصدار (UTC)", earlierChecks: "لا تظهر الفحوص الأقدم.", invalidChecks: "بعض الفحوص المسجلة غير متاحة أو غير صالحة.",
                editions: "الإصدارات المحفوظة", compareSelect: "اختيار للمقارنة", suggestion: "أدلة مقترحة محليًا")
        }
    }
}
