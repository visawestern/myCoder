/// Labels for the separately opened, local versioned library and its reviewed seed.
package struct VersionedSkillLibraryLabels {
    package let installed: String
    package let library: String
    package let currentVersion: String
    package let reviewedSeed: String
    package let guides: String
    package let editions: String
    package let preparing: String
    package let ready: String
    package let partial: String
    package let batches: String
    package let failedBatch: String
    package let failed: String
    package let inserted: String
    package let existing: String
    package let reused: String
    package let retry: String
    package let referenceNotes: String
    package let noteInserted: String
    package let noteExisting: String
    package let notesPending: String
    package let notesFailed: String

    /// - Input: display language.
    /// - Output: explicit local-library labels independent of install/activation.
    /// - What: describes reviewed local provisioning, not an executable registry.
    /// - Dependencies: AppLanguage.
    package static func localized(_ language: AppLanguage) -> Self {
        switch language {
        case .english: return english
        case .russian: return russian
        case .spanish: return spanish
        case .french: return french
        case .german: return german
        case .chineseSimplified: return chineseSimplified
        case .japanese: return japanese
        case .korean: return korean
        case .portuguese: return portuguese
        case .arabic: return arabic
        }
    }

    private static var english: Self {
        .init(installed: "Installed skills", library: "Local versioned skill library", currentVersion: "Current edition version",
            reviewedSeed: "Reviewed bundled guides", guides: "Guides", editions: "Editions",
            preparing: "Preparing local reference library…", ready: "Local reference library prepared",
            partial: "Local reference library partially prepared", batches: "Reviewed batches", failedBatch: "Failed batch",
            failed: "Reviewed local guides could not be provisioned.", inserted: "New editions",
            existing: "Already stored", reused: "Existing preparation reused", retry: "Retry local preparation",
            referenceNotes: "Reviewed reference notes", noteInserted: "New notes", noteExisting: "Notes already stored",
            notesPending: "Reference notes await completion of guide batches", notesFailed: "Reviewed reference notes could not be prepared.")
    }

    private static var russian: Self {
        .init(installed: "Установленные навыки", library: "Локальная версионная библиотека навыков", currentVersion: "Версия текущей редакции",
            reviewedSeed: "Проверенные встроенные справки", guides: "Справки", editions: "Редакции",
            preparing: "Подготовка локальной библиотеки справок…", ready: "Локальная библиотека подготовлена",
            partial: "Локальная библиотека подготовлена частично", batches: "Проверенные пакеты", failedBatch: "Пакет с ошибкой",
            failed: "Не удалось подготовить проверенные локальные справки.", inserted: "Новые редакции",
            existing: "Уже сохранено", reused: "Использован результат предыдущей подготовки", retry: "Повторить локальную подготовку",
            referenceNotes: "Проверенные справочные заметки", noteInserted: "Новые заметки", noteExisting: "Заметки уже сохранены",
            notesPending: "Заметки ожидают завершения подготовки пакетов справок", notesFailed: "Не удалось подготовить проверенные справочные заметки.")
    }

    private static var spanish: Self {
        .init(installed: "Habilidades instaladas", library: "Biblioteca local de habilidades versionadas", currentVersion: "Versión de la edición vigente",
            reviewedSeed: "Guías incluidas revisadas", guides: "Guías", editions: "Ediciones",
            preparing: "Preparando la biblioteca local…", ready: "Biblioteca local preparada",
            partial: "Biblioteca local preparada parcialmente", batches: "Lotes revisados", failedBatch: "Lote con error",
            failed: "No se pudieron preparar las guías locales revisadas.", inserted: "Ediciones nuevas",
            existing: "Ya guardadas", reused: "Preparación previa reutilizada", retry: "Reintentar preparación local",
            referenceNotes: "Notas de referencia revisadas", noteInserted: "Notas nuevas", noteExisting: "Notas ya guardadas",
            notesPending: "Las notas esperan la preparación de los lotes de guías", notesFailed: "No se pudieron preparar las notas de referencia revisadas.")
    }

    private static var french: Self {
        .init(installed: "Compétences installées", library: "Bibliothèque locale de compétences versionnées", currentVersion: "Version de l’édition courante",
            reviewedSeed: "Guides intégrés révisés", guides: "Guides", editions: "Éditions",
            preparing: "Préparation de la bibliothèque locale…", ready: "Bibliothèque locale préparée",
            partial: "Bibliothèque locale partiellement préparée", batches: "Lots révisés", failedBatch: "Lot en échec",
            failed: "Impossible de préparer les guides locaux révisés.", inserted: "Nouvelles éditions",
            existing: "Déjà enregistrées", reused: "Préparation précédente réutilisée", retry: "Réessayer la préparation locale",
            referenceNotes: "Notes de référence révisées", noteInserted: "Nouvelles notes", noteExisting: "Notes déjà enregistrées",
            notesPending: "Les notes attendent la préparation des lots de guides", notesFailed: "Impossible de préparer les notes de référence révisées.")
    }

    private static var german: Self {
        .init(installed: "Installierte Skills", library: "Lokale versionierte Skill-Bibliothek", currentVersion: "Version der aktuellen Edition",
            reviewedSeed: "Geprüfte enthaltene Leitfäden", guides: "Leitfäden", editions: "Editionen",
            preparing: "Lokale Bibliothek wird vorbereitet…", ready: "Lokale Bibliothek vorbereitet",
            partial: "Lokale Bibliothek teilweise vorbereitet", batches: "Geprüfte Pakete", failedBatch: "Fehlgeschlagenes Paket",
            failed: "Geprüfte lokale Leitfäden konnten nicht vorbereitet werden.", inserted: "Neue Editionen",
            existing: "Bereits gespeichert", reused: "Vorherige Vorbereitung wiederverwendet", retry: "Lokale Vorbereitung wiederholen",
            referenceNotes: "Geprüfte Referenznotizen", noteInserted: "Neue Notizen", noteExisting: "Bereits gespeicherte Notizen",
            notesPending: "Notizen warten auf die Vorbereitung der Leitfadenpakete", notesFailed: "Geprüfte Referenznotizen konnten nicht vorbereitet werden.")
    }

    private static var chineseSimplified: Self {
        .init(installed: "已安装技能", library: "本地版本化技能库", currentVersion: "当前版本号",
            reviewedSeed: "已审查的内置指南", guides: "指南", editions: "版本",
            preparing: "正在准备本地资料库…", ready: "本地资料库已准备好",
            partial: "本地资料库已部分准备", batches: "已审查的批次", failedBatch: "失败批次",
            failed: "无法准备已审查的本地指南。", inserted: "新版本",
            existing: "已保存", reused: "已复用先前的准备结果", retry: "重试本地准备",
            referenceNotes: "已审查的参考笔记", noteInserted: "新笔记", noteExisting: "已保存的笔记",
            notesPending: "参考笔记正在等待指南批次完成", notesFailed: "无法准备已审查的参考笔记。")
    }

    private static var japanese: Self {
        .init(installed: "インストール済みスキル", library: "ローカル版管理スキルライブラリ", currentVersion: "現行版のバージョン",
            reviewedSeed: "レビュー済み同梱ガイド", guides: "ガイド", editions: "版",
            preparing: "ローカル資料ライブラリを準備中…", ready: "ローカル資料ライブラリ準備完了",
            partial: "ローカル資料ライブラリを一部準備済み", batches: "レビュー済みバッチ", failedBatch: "失敗したバッチ",
            failed: "レビュー済みローカルガイドを準備できませんでした。", inserted: "新しい版",
            existing: "保存済み", reused: "以前の準備結果を再利用", retry: "ローカル準備を再試行",
            referenceNotes: "レビュー済み参考ノート", noteInserted: "新しいノート", noteExisting: "保存済みノート",
            notesPending: "参考ノートはガイドのバッチ準備完了を待っています", notesFailed: "レビュー済み参考ノートを準備できませんでした。")
    }

    private static var korean: Self {
        .init(installed: "설치된 스킬", library: "로컬 버전 관리 스킬 라이브러리", currentVersion: "현재 판 버전",
            reviewedSeed: "검토된 내장 가이드", guides: "가이드", editions: "판",
            preparing: "로컬 참고 라이브러리 준비 중…", ready: "로컬 참고 라이브러리 준비 완료",
            partial: "로컬 참고 라이브러리 일부 준비 완료", batches: "검토된 배치", failedBatch: "실패 배치",
            failed: "검토된 로컬 가이드를 준비할 수 없습니다.", inserted: "새 판",
            existing: "이미 저장됨", reused: "이전 준비 결과 재사용", retry: "로컬 준비 재시도",
            referenceNotes: "검토된 참고 노트", noteInserted: "새 노트", noteExisting: "이미 저장된 노트",
            notesPending: "참고 노트가 가이드 배치 준비 완료를 기다리는 중", notesFailed: "검토된 참고 노트를 준비할 수 없습니다.")
    }

    private static var portuguese: Self {
        .init(installed: "Competências instaladas", library: "Biblioteca local de competências versionadas", currentVersion: "Versão da edição atual",
            reviewedSeed: "Guias incluídos revistos", guides: "Guias", editions: "Edições",
            preparing: "A preparar a biblioteca local…", ready: "Biblioteca local preparada",
            partial: "Biblioteca local preparada parcialmente", batches: "Lotes revistos", failedBatch: "Lote com erro",
            failed: "Não foi possível preparar os guias locais revistos.", inserted: "Novas edições",
            existing: "Já guardadas", reused: "Preparação anterior reutilizada", retry: "Repetir preparação local",
            referenceNotes: "Notas de referência revistas", noteInserted: "Novas notas", noteExisting: "Notas já guardadas",
            notesPending: "As notas aguardam a preparação dos lotes de guias", notesFailed: "Não foi possível preparar as notas de referência revistas.")
    }

    private static var arabic: Self {
        .init(installed: "المهارات المثبتة", library: "مكتبة المهارات المحلية ذات الإصدارات", currentVersion: "نسخة الإصدار الحالي",
            reviewedSeed: "الأدلة المضمنة التي تمت مراجعتها", guides: "الأدلة", editions: "الإصدارات",
            preparing: "جارٍ إعداد مكتبة المراجع المحلية…", ready: "تم إعداد مكتبة المراجع المحلية",
            partial: "تم إعداد مكتبة المراجع المحلية جزئيًا", batches: "الحزم التي تمت مراجعتها", failedBatch: "الحزمة التي تعذر إعدادها",
            failed: "تعذر إعداد الأدلة المحلية التي تمت مراجعتها.", inserted: "إصدارات جديدة",
            existing: "محفوظة بالفعل", reused: "أعيد استخدام الإعداد السابق", retry: "إعادة محاولة الإعداد المحلي",
            referenceNotes: "ملاحظات مرجعية تمت مراجعتها", noteInserted: "ملاحظات جديدة", noteExisting: "ملاحظات محفوظة بالفعل",
            notesPending: "تنتظر الملاحظات إكمال إعداد حزم الأدلة", notesFailed: "تعذر إعداد الملاحظات المرجعية التي تمت مراجعتها.")
    }

}
