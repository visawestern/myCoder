/// Explicit labels for the independent, non-installable reference edition list.
/// These labels do not change global app language or infer dependencies.
package struct SkillCatalogManualReferenceLabels {
    package let manual: String
    package let stack: String
    package let task: String
    package let unavailable: String
    package let catalogCount: String
    package let guideID: String

    /// - Input: the supplied display language.
    /// - Output: localized passive labels for authored references and selectors.
    /// - What: distinguishes new manual editions from catalog inventory and installs.
    /// - Dependencies: AppLanguage.
    package static func localized(_ language: AppLanguage) -> Self {
        switch language {
        case .english:
            return .init(manual: "Manual reference (read-only, not installable)", stack: "Declared stack", task: "Declared task",
                         unavailable: "Manual references unavailable", catalogCount: "Catalog cards", guideID: "Guide ID")
        case .russian:
            return .init(manual: "Ручная справка (только чтение, не устанавливается)", stack: "Заявленный стек", task: "Заявленная задача",
                         unavailable: "Ручные справки недоступны", catalogCount: "Карточки каталога", guideID: "ID справки")
        case .spanish:
            return .init(manual: "Referencia manual (solo lectura, no instalable)", stack: "Tecnologías declaradas", task: "Tarea declarada",
                         unavailable: "Referencias manuales no disponibles", catalogCount: "Fichas del catálogo", guideID: "ID de la guía")
        case .french:
            return .init(manual: "Référence manuelle (lecture seule, non installable)", stack: "Pile déclarée", task: "Tâche déclarée",
                         unavailable: "Références manuelles indisponibles", catalogCount: "Fiches du catalogue", guideID: "ID du guide")
        case .german:
            return .init(manual: "Manuelle Referenz (schreibgeschützt, nicht installierbar)", stack: "Angegebener Stack", task: "Angegebene Aufgabe",
                         unavailable: "Manuelle Referenzen nicht verfügbar", catalogCount: "Katalogkarten", guideID: "Leitfaden-ID")
        case .chineseSimplified:
            return .init(manual: "手动参考（只读，不可安装）", stack: "声明的技术栈", task: "声明的任务",
                         unavailable: "手动参考不可用", catalogCount: "目录卡片", guideID: "指南 ID")
        case .japanese:
            return .init(manual: "手動リファレンス（読み取り専用、インストール不可）", stack: "記載された技術スタック", task: "記載されたタスク",
                         unavailable: "手動リファレンスは利用できません", catalogCount: "カタログカード", guideID: "ガイド ID")
        case .korean:
            return .init(manual: "수동 참고 자료 (읽기 전용, 설치 불가)", stack: "명시된 기술 스택", task: "명시된 작업",
                         unavailable: "수동 참고 자료를 사용할 수 없음", catalogCount: "카탈로그 카드", guideID: "가이드 ID")
        case .portuguese:
            return .init(manual: "Referência manual (só leitura, não instalável)", stack: "Tecnologias declaradas", task: "Tarefa declarada",
                         unavailable: "Referências manuais indisponíveis", catalogCount: "Fichas do catálogo", guideID: "ID do guia")
        case .arabic:
            return .init(manual: "مرجع يدوي (للقراءة فقط، غير قابل للتثبيت)", stack: "التقنيات المعلنة", task: "المهمة المعلنة",
                         unavailable: "المراجع اليدوية غير متاحة", catalogCount: "بطاقات الفهرس", guideID: "معرّف الدليل")
        }
    }
}
