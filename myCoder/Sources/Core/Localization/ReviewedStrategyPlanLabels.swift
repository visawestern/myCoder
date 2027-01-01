/// Explicit UI labels for a read-only, saved reviewed proposal. No label
/// treats independent review or a displayed base match as user consent.
package struct ReviewedStrategyPlanLabels {
    package let title: String
    package let currentBase: String
    package let historicalBase: String
    package let notice: String
    package let refresh: String
    package let unavailable: String
    package let older: String
    package let base: String
    package let added: String
    package let prerequisite: String
    package let criteria: String
    package let dependencies: String
    package let worker: String
    package let verifier: String

    /// - Input: explicitly selected interface language.
    /// - Output: localized read-only proposal labels.
    /// - What: saved independent review only; current-base wording is scoped to the last read.
    /// - Dependencies: AppLanguage.
    package static func localized(_ language: AppLanguage) -> Self {
        switch language {
        case .english: return .init(title: "Reviewed strategy proposal", currentBase: "Base matched at last read",
            historicalBase: "Previous review — base changed or incomplete", notice: "Independently reviewed when saved. This view does not accept, apply or run changes.",
            refresh: "Refresh reviews", unavailable: "Reviewed proposals are unavailable.", older: "Older proposals are not shown.",
            base: "Base revision", added: "Added tasks", prerequisite: "New prerequisites for existing tasks",
            criteria: "Acceptance criteria", dependencies: "Depends on", worker: "Research agent", verifier: "Independent verifier")
        case .russian: return .init(title: "Проверенное предложение по стратегии", currentBase: "При последнем чтении базовый план совпадал",
            historicalBase: "Предыдущая проверка — базовый план изменён или неполон", notice: "Независимо проверено при сохранении. Этот просмотр не утверждает, не применяет и не запускает изменения.",
            refresh: "Обновить предложения", unavailable: "Проверенные предложения недоступны.", older: "Более ранние предложения не показаны.",
            base: "Базовая версия", added: "Новые задачи", prerequisite: "Новые предварительные требования для существующих задач",
            criteria: "Критерии приёмки", dependencies: "Зависит от", worker: "Агент-исследователь", verifier: "Независимый проверяющий")
        case .spanish: return .init(title: "Propuesta de estrategia revisada", currentBase: "La base coincidía en la última lectura",
            historicalBase: "Revisión anterior: base modificada o incompleta", notice: "Revisada de forma independiente al guardarse. Esta vista no aprueba, aplica ni ejecuta cambios.",
            refresh: "Actualizar revisiones", unavailable: "Las propuestas revisadas no están disponibles.", older: "No se muestran propuestas anteriores.",
            base: "Revisión base", added: "Tareas añadidas", prerequisite: "Nuevos requisitos previos para tareas existentes",
            criteria: "Criterios de aceptación", dependencies: "Depende de", worker: "Agente investigador", verifier: "Verificador independiente")
        case .french: return .init(title: "Proposition de stratégie examinée", currentBase: "Base conforme lors de la dernière lecture",
            historicalBase: "Examen précédent : base modifiée ou incomplète", notice: "Examinée indépendamment lors de l’enregistrement. Cette vue n’approuve, n’applique ni n’exécute les modifications.",
            refresh: "Actualiser les examens", unavailable: "Propositions examinées indisponibles.", older: "Les propositions plus anciennes ne sont pas affichées.",
            base: "Révision de base", added: "Tâches ajoutées", prerequisite: "Nouveaux prérequis pour les tâches existantes",
            criteria: "Critères d’acceptation", dependencies: "Dépend de", worker: "Agent de recherche", verifier: "Vérificateur indépendant")
        case .german: return .init(title: "Geprüfter Strategievorschlag", currentBase: "Basis stimmte beim letzten Lesen überein",
            historicalBase: "Frühere Prüfung: Basis geändert oder unvollständig", notice: "Beim Speichern unabhängig geprüft. Diese Ansicht genehmigt, übernimmt oder startet keine Änderungen.",
            refresh: "Prüfungen aktualisieren", unavailable: "Geprüfte Vorschläge sind nicht verfügbar.", older: "Ältere Vorschläge werden nicht angezeigt.",
            base: "Basisrevision", added: "Hinzugefügte Aufgaben", prerequisite: "Neue Voraussetzungen für vorhandene Aufgaben",
            criteria: "Abnahmekriterien", dependencies: "Abhängig von", worker: "Rechercheagent", verifier: "Unabhängiger Prüfer")
        case .chineseSimplified: return .init(title: "已审查的策略提案", currentBase: "上次读取时基线一致",
            historicalBase: "此前审查 — 基线已更改或不完整", notice: "保存时已独立审查。此视图不会批准、应用或执行更改。",
            refresh: "刷新审查记录", unavailable: "无法获取已审查的提案。", older: "未显示更早的提案。",
            base: "基础版本", added: "新增任务", prerequisite: "现有任务的新前置条件",
            criteria: "验收标准", dependencies: "依赖于", worker: "研究代理", verifier: "独立验证代理")
        case .japanese: return .init(title: "レビュー済みの戦略提案", currentBase: "前回の読み取り時に基準が一致",
            historicalBase: "過去のレビュー — 基準が変更済みまたは不完全", notice: "保存時に独立レビュー済みです。この表示は変更を承認、適用、実行しません。",
            refresh: "レビューを更新", unavailable: "レビュー済みの提案を取得できません。", older: "以前の提案は表示されません。",
            base: "基準リビジョン", added: "追加タスク", prerequisite: "既存タスクの新しい前提条件",
            criteria: "受入基準", dependencies: "依存先", worker: "調査エージェント", verifier: "独立検証エージェント")
        case .korean: return .init(title: "검토된 전략 제안", currentBase: "마지막 읽기 시 기준이 일치함",
            historicalBase: "이전 검토 — 기준 변경 또는 미완성", notice: "저장 시 독립 검토되었습니다. 이 화면은 변경 사항을 승인, 적용 또는 실행하지 않습니다.",
            refresh: "검토 새로 고침", unavailable: "검토된 제안을 사용할 수 없습니다.", older: "더 오래된 제안은 표시하지 않습니다.",
            base: "기준 리비전", added: "추가 작업", prerequisite: "기존 작업의 새 선행 조건",
            criteria: "인수 기준", dependencies: "의존 항목", worker: "조사 에이전트", verifier: "독립 검증자")
        case .portuguese: return .init(title: "Proposta de estratégia revisada", currentBase: "A base correspondia na última leitura",
            historicalBase: "Revisão anterior — base alterada ou incompleta", notice: "Revisada de forma independente ao salvar. Esta visualização não aprova, aplica nem executa alterações.",
            refresh: "Atualizar revisões", unavailable: "Propostas revisadas indisponíveis.", older: "Propostas mais antigas não são exibidas.",
            base: "Revisão base", added: "Tarefas adicionadas", prerequisite: "Novos pré-requisitos para tarefas existentes",
            criteria: "Critérios de aceitação", dependencies: "Depende de", worker: "Agente de pesquisa", verifier: "Verificador independente")
        case .arabic: return .init(title: "مقترح استراتيجية تمت مراجعته", currentBase: "تطابقت النسخة الأساسية عند آخر قراءة",
            historicalBase: "مراجعة سابقة — النسخة الأساسية تغيّرت أو لم تكتمل", notice: "تمت مراجعته بشكل مستقل عند الحفظ. لا تعتمد هذه الشاشة التغييرات ولا تطبقها أو تنفذها.",
            refresh: "تحديث المراجعات", unavailable: "المقترحات التي تمت مراجعتها غير متاحة.", older: "لا تظهر المقترحات الأقدم.",
            base: "المراجعة الأساسية", added: "المهام المضافة", prerequisite: "متطلبات مسبقة جديدة للمهام الحالية",
            criteria: "معايير القبول", dependencies: "يعتمد على", worker: "وكيل البحث", verifier: "المراجع المستقل")
        }
    }
}
