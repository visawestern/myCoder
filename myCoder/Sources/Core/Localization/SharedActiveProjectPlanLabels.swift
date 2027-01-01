/// Labels for the shared current project checklist, not a chat execution list or approval UI.
package struct SharedActiveProjectPlanLabels {
    package let title: String
    package let revision: String
    package let refresh: String
    package let notice: String
    package let unavailable: String
    package let matched: String
    package let changed: String
    package let receiptUnavailable: String
    package let running: String
    package let undecomposed: String

    /// - Input: actual selected interface language.
    /// - Output: labels that explicitly describe a last-read, not live, persisted graph.
    /// - What: no acceptance or execution claim without its separate stored proof.
    /// - Dependencies: AppLanguage.
    package static func localized(_ language: AppLanguage) -> Self {
        switch language {
        case .english: return .init(title: "Current project plan", revision: "Revision",
            refresh: "Refresh project plan and reviews", notice: "Saved project checklist at the last read. Separate from chat execution steps.",
            unavailable: "Current project plan is unavailable. Refresh to check.", matched: "Acceptance receipt matched at the last read.",
            changed: "The graph no longer matched the acceptance receipt. Showing current saved progress.",
            receiptUnavailable: "Acceptance receipt could not be verified. Showing the current saved graph.",
            running: "Running", undecomposed: "No decomposed tasks in this revision.")
        case .russian: return .init(title: "Текущий план проекта", revision: "Версия",
            refresh: "Обновить план и предложения", notice: "Сохранённый чеклист проекта на момент последнего чтения. Это не шаги выполнения чата.",
            unavailable: "Текущий план проекта недоступен. Обновите для проверки.", matched: "При последнем чтении подтверждение принятия совпадало.",
            changed: "Граф больше не совпадал с подтверждением принятия. Показан текущий сохранённый прогресс.",
            receiptUnavailable: "Не удалось проверить подтверждение принятия. Показан текущий сохранённый граф.",
            running: "Выполняется", undecomposed: "В этой версии задачи ещё не декомпозированы.")
        case .spanish: return .init(title: "Plan de proyecto actual", revision: "Revisión",
            refresh: "Actualizar plan y revisiones", notice: "Lista del proyecto guardada en la última lectura. Distinta de los pasos de ejecución del chat.",
            unavailable: "El plan actual no está disponible. Actualice para comprobarlo.", matched: "El registro de aceptación coincidía en la última lectura.",
            changed: "El grafo ya no coincidía con el registro de aceptación. Se muestra el progreso guardado actual.",
            receiptUnavailable: "No se pudo verificar el registro de aceptación. Se muestra el grafo guardado actual.",
            running: "En ejecución", undecomposed: "Esta revisión no tiene tareas descompuestas.")
        case .french: return .init(title: "Plan de projet actuel", revision: "Révision",
            refresh: "Actualiser le plan et les examens", notice: "Liste de contrôle enregistrée à la dernière lecture. Distincte des étapes d’exécution du chat.",
            unavailable: "Le plan actuel est indisponible. Actualisez pour vérifier.", matched: "Le reçu d’acceptation correspondait à la dernière lecture.",
            changed: "Le graphe ne correspondait plus au reçu d’acceptation. Progression enregistrée actuelle affichée.",
            receiptUnavailable: "Le reçu d’acceptation n’a pas pu être vérifié. Graphe enregistré actuel affiché.",
            running: "En cours", undecomposed: "Aucune tâche décomposée dans cette révision.")
        case .german: return .init(title: "Aktueller Projektplan", revision: "Revision",
            refresh: "Projektplan und Prüfungen aktualisieren", notice: "Gespeicherte Projektcheckliste beim letzten Lesen. Getrennt von den Chat-Ausführungsschritten.",
            unavailable: "Der aktuelle Projektplan ist nicht verfügbar. Erneut prüfen.", matched: "Der Annahmebeleg stimmte beim letzten Lesen überein.",
            changed: "Der Graph stimmte nicht mehr mit dem Annahmebeleg überein. Der aktuell gespeicherte Fortschritt wird angezeigt.",
            receiptUnavailable: "Der Annahmebeleg konnte nicht geprüft werden. Der aktuell gespeicherte Graph wird angezeigt.",
            running: "In Arbeit", undecomposed: "Keine zerlegten Aufgaben in dieser Revision.")
        case .chineseSimplified: return .init(title: "当前项目计划", revision: "版本",
            refresh: "刷新项目计划和审查", notice: "上次读取时保存的项目清单，与聊天执行步骤分开。",
            unavailable: "当前项目计划不可用。请刷新检查。", matched: "上次读取时接受凭证一致。",
            changed: "任务图不再与接受凭证一致。显示当前保存的进度。",
            receiptUnavailable: "无法验证接受凭证。显示当前保存的任务图。",
            running: "正在执行", undecomposed: "此版本尚未分解任务。")
        case .japanese: return .init(title: "現在のプロジェクト計画", revision: "リビジョン",
            refresh: "計画とレビューを更新", notice: "最後の読み取り時の保存済みチェックリスト。チャットの実行手順とは別です。",
            unavailable: "現在の計画を取得できません。更新して確認してください。", matched: "最後の読み取り時に承認記録と一致しました。",
            changed: "グラフは承認記録と一致しなくなりました。現在保存されている進捗を表示します。",
            receiptUnavailable: "承認記録を確認できません。現在保存されているグラフを表示します。",
            running: "実行中", undecomposed: "このリビジョンには分解済みタスクがありません。")
        case .korean: return .init(title: "현재 프로젝트 계획", revision: "리비전",
            refresh: "계획 및 검토 새로 고침", notice: "마지막 읽기 시 저장된 프로젝트 체크리스트입니다. 채팅 실행 단계와 별개입니다.",
            unavailable: "현재 프로젝트 계획을 읽을 수 없습니다. 새로 고침하여 확인하세요.", matched: "마지막 읽기 시 승인 기록과 일치했습니다.",
            changed: "그래프가 더 이상 승인 기록과 일치하지 않습니다. 현재 저장된 진행 상황을 표시합니다.",
            receiptUnavailable: "승인 기록을 확인할 수 없습니다. 현재 저장된 그래프를 표시합니다.",
            running: "실행 중", undecomposed: "이 리비전에는 분해된 작업이 없습니다.")
        case .portuguese: return .init(title: "Plano de projeto atual", revision: "Revisão",
            refresh: "Atualizar plano e revisões", notice: "Lista do projeto salva na última leitura. Separada dos passos de execução do chat.",
            unavailable: "O plano atual não está disponível. Atualize para verificar.", matched: "O registro de aceitação correspondia na última leitura.",
            changed: "O grafo não correspondia mais ao registro de aceitação. Mostrando o progresso salvo atual.",
            receiptUnavailable: "Não foi possível verificar o registro de aceitação. Mostrando o grafo salvo atual.",
            running: "Em execução", undecomposed: "Esta revisão não contém tarefas decompostas.")
        case .arabic: return .init(title: "خطة المشروع الحالية", revision: "المراجعة",
            refresh: "تحديث الخطة والمراجعات", notice: "قائمة المشروع المحفوظة عند آخر قراءة، وهي منفصلة عن خطوات تنفيذ المحادثة.",
            unavailable: "خطة المشروع الحالية غير متاحة. حدّث للتحقق.", matched: "كان سجل القبول مطابقًا عند آخر قراءة.",
            changed: "لم يعد الرسم البياني مطابقًا لسجل القبول. يُعرض التقدم المحفوظ الحالي.",
            receiptUnavailable: "تعذّر التحقق من سجل القبول. يُعرض الرسم البياني المحفوظ الحالي.",
            running: "قيد التنفيذ", undecomposed: "لا توجد مهام مفصّلة في هذه المراجعة.")
        }
    }
}
