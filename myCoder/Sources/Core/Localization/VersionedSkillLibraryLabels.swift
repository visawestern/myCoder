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
    package let failed: String
    package let inserted: String
    package let existing: String
    package let reused: String
    package let retry: String

    /// - Input: display language.
    /// - Output: explicit local-library labels independent of install/activation.
    /// - What: describes reviewed local provisioning, not an executable registry.
    /// - Dependencies: AppLanguage.
    package static func localized(_ language: AppLanguage) -> Self {
        switch language {
        case .english:
            return .init(installed: "Installed skills", library: "Local versioned skill library", currentVersion: "Current edition version",
                reviewedSeed: "Reviewed bundled guides", guides: "Guides", editions: "Editions",
                preparing: "Preparing local reference library…", ready: "Local reference library prepared",
                failed: "Reviewed local guides could not be provisioned.", inserted: "New editions",
                existing: "Already stored", reused: "Existing preparation reused", retry: "Retry local preparation")
        case .russian:
            return .init(installed: "Установленные навыки", library: "Локальная версионная библиотека навыков", currentVersion: "Версия текущей редакции",
                reviewedSeed: "Проверенные встроенные справки", guides: "Справки", editions: "Редакции",
                preparing: "Подготовка локальной библиотеки справок…", ready: "Локальная библиотека подготовлена",
                failed: "Не удалось подготовить проверенные локальные справки.", inserted: "Новые редакции",
                existing: "Уже сохранено", reused: "Использован результат предыдущей подготовки", retry: "Повторить локальную подготовку")
        case .spanish:
            return .init(installed: "Habilidades instaladas", library: "Biblioteca local de habilidades versionadas", currentVersion: "Versión de la edición vigente",
                reviewedSeed: "Guías incluidas revisadas", guides: "Guías", editions: "Ediciones",
                preparing: "Preparando la biblioteca local…", ready: "Biblioteca local preparada",
                failed: "No se pudieron preparar las guías locales revisadas.", inserted: "Ediciones nuevas",
                existing: "Ya guardadas", reused: "Preparación previa reutilizada", retry: "Reintentar preparación local")
        case .french:
            return .init(installed: "Compétences installées", library: "Bibliothèque locale de compétences versionnées", currentVersion: "Version de l’édition courante",
                reviewedSeed: "Guides intégrés révisés", guides: "Guides", editions: "Éditions",
                preparing: "Préparation de la bibliothèque locale…", ready: "Bibliothèque locale préparée",
                failed: "Impossible de préparer les guides locaux révisés.", inserted: "Nouvelles éditions",
                existing: "Déjà enregistrées", reused: "Préparation précédente réutilisée", retry: "Réessayer la préparation locale")
        case .german:
            return .init(installed: "Installierte Skills", library: "Lokale versionierte Skill-Bibliothek", currentVersion: "Version der aktuellen Edition",
                reviewedSeed: "Geprüfte enthaltene Leitfäden", guides: "Leitfäden", editions: "Editionen",
                preparing: "Lokale Bibliothek wird vorbereitet…", ready: "Lokale Bibliothek vorbereitet",
                failed: "Geprüfte lokale Leitfäden konnten nicht vorbereitet werden.", inserted: "Neue Editionen",
                existing: "Bereits gespeichert", reused: "Vorherige Vorbereitung wiederverwendet", retry: "Lokale Vorbereitung wiederholen")
        case .chineseSimplified:
            return .init(installed: "已安装技能", library: "本地版本化技能库", currentVersion: "当前版本号",
                reviewedSeed: "已审查的内置指南", guides: "指南", editions: "版本",
                preparing: "正在准备本地资料库…", ready: "本地资料库已准备好",
                failed: "无法准备已审查的本地指南。", inserted: "新版本",
                existing: "已保存", reused: "已复用先前的准备结果", retry: "重试本地准备")
        case .japanese:
            return .init(installed: "インストール済みスキル", library: "ローカル版管理スキルライブラリ", currentVersion: "現行版のバージョン",
                reviewedSeed: "レビュー済み同梱ガイド", guides: "ガイド", editions: "版",
                preparing: "ローカル資料ライブラリを準備中…", ready: "ローカル資料ライブラリ準備完了",
                failed: "レビュー済みローカルガイドを準備できませんでした。", inserted: "新しい版",
                existing: "保存済み", reused: "以前の準備結果を再利用", retry: "ローカル準備を再試行")
        case .korean:
            return .init(installed: "설치된 스킬", library: "로컬 버전 관리 스킬 라이브러리", currentVersion: "현재 판 버전",
                reviewedSeed: "검토된 내장 가이드", guides: "가이드", editions: "판",
                preparing: "로컬 참고 라이브러리 준비 중…", ready: "로컬 참고 라이브러리 준비 완료",
                failed: "검토된 로컬 가이드를 준비할 수 없습니다.", inserted: "새 판",
                existing: "이미 저장됨", reused: "이전 준비 결과 재사용", retry: "로컬 준비 재시도")
        case .portuguese:
            return .init(installed: "Competências instaladas", library: "Biblioteca local de competências versionadas", currentVersion: "Versão da edição atual",
                reviewedSeed: "Guias incluídos revistos", guides: "Guias", editions: "Edições",
                preparing: "A preparar a biblioteca local…", ready: "Biblioteca local preparada",
                failed: "Não foi possível preparar os guias locais revistos.", inserted: "Novas edições",
                existing: "Já guardadas", reused: "Preparação anterior reutilizada", retry: "Repetir preparação local")
        case .arabic:
            return .init(installed: "المهارات المثبتة", library: "مكتبة المهارات المحلية ذات الإصدارات", currentVersion: "نسخة الإصدار الحالي",
                reviewedSeed: "الأدلة المضمنة التي تمت مراجعتها", guides: "الأدلة", editions: "الإصدارات",
                preparing: "جارٍ إعداد مكتبة المراجع المحلية…", ready: "تم إعداد مكتبة المراجع المحلية",
                failed: "تعذر إعداد الأدلة المحلية التي تمت مراجعتها.", inserted: "إصدارات جديدة",
                existing: "محفوظة بالفعل", reused: "أعيد استخدام الإعداد السابق", retry: "إعادة محاولة الإعداد المحلي")
        }
    }
}
