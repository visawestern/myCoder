/// Display copy for a real checked project revision, not a chat execution checklist.
package struct ReviewedAcceptedProjectPlanLabels {
    package let title: String
    package let revision: String
    package let notice: String
    package let unavailable: String
    package let requirements: String
    package let tasks: String
    package let pending: String
    package let done: String
    package let skipped: String
    package let failed: String
    package let blocked: String

    /// - Input: explicit selected interface language.
    /// - Output: project-plan labels, including localized real stored node statuses.
    /// - What: scope receipt claims to the exact reloaded graph, not future execution.
    /// - Dependencies: AppLanguage.
    package static func localized(_ language: AppLanguage) -> Self {
        switch language {
        case .english: return .init(title: "Accepted project plan", revision: "Accepted revision",
            notice: "The saved revision and full graph matched the acceptance receipt at read. Separate from chat execution steps.",
            unavailable: "The accepted revision could not be reloaded against its exact receipt. The graph may have changed. Refresh to check.",
            requirements: "Requirements", tasks: "Tasks", pending: "Waiting", done: "Done", skipped: "Skipped", failed: "Failed", blocked: "Blocked")
        case .russian: return .init(title: "Принятый план проекта", revision: "Принятая версия",
            notice: "При чтении сохранённая версия и полный граф совпали с подтверждением принятия. Это не шаги выполнения чата.",
            unavailable: "Не удалось перечитать принятую версию по её точному подтверждению. Возможно, граф изменился. Обновите для проверки.",
            requirements: "Требования", tasks: "Задачи", pending: "Ожидает", done: "Готово", skipped: "Пропущено", failed: "Ошибка", blocked: "Заблокировано")
        case .spanish: return .init(title: "Plan de proyecto aceptado", revision: "Revisión aceptada",
            notice: "Al leer, la revisión guardada y el grafo completo coincidían con el registro de aceptación. No son los pasos de ejecución del chat.",
            unavailable: "No se pudo recargar la revisión aceptada con su registro exacto. El grafo puede haber cambiado. Actualice para comprobarlo.",
            requirements: "Requisitos", tasks: "Tareas", pending: "En espera", done: "Hecho", skipped: "Omitido", failed: "Falló", blocked: "Bloqueado")
        case .french: return .init(title: "Plan de projet accepté", revision: "Révision acceptée",
            notice: "À la lecture, la révision enregistrée et le graphe complet correspondaient au reçu d’acceptation. Ce ne sont pas les étapes d’exécution du chat.",
            unavailable: "Impossible de recharger la révision acceptée selon son reçu exact. Le graphe a peut-être changé. Actualisez pour vérifier.",
            requirements: "Exigences", tasks: "Tâches", pending: "En attente", done: "Terminé", skipped: "Ignoré", failed: "Échec", blocked: "Bloqué")
        case .german: return .init(title: "Angenommener Projektplan", revision: "Angenommene Revision",
            notice: "Beim Lesen entsprachen gespeicherte Revision und vollständiger Graph dem Annahmebeleg. Dies sind keine Chat-Ausführungsschritte.",
            unavailable: "Die angenommene Revision konnte nicht anhand ihres genauen Belegs geladen werden. Der Graph wurde möglicherweise geändert. Erneut prüfen.",
            requirements: "Anforderungen", tasks: "Aufgaben", pending: "Wartet", done: "Fertig", skipped: "Übersprungen", failed: "Fehlgeschlagen", blocked: "Blockiert")
        case .chineseSimplified: return .init(title: "已接受的项目计划", revision: "已接受的版本",
            notice: "读取时，保存版本及完整任务图与接受凭证一致。这不是聊天执行步骤。",
            unavailable: "无法根据精确凭证重新加载已接受的版本。任务图可能已变化。请刷新检查。",
            requirements: "需求", tasks: "任务", pending: "等待中", done: "完成", skipped: "已跳过", failed: "失败", blocked: "已阻塞")
        case .japanese: return .init(title: "承認済みプロジェクト計画", revision: "承認済みリビジョン",
            notice: "読み取り時に保存リビジョンと完全なグラフが承認記録と一致しました。チャットの実行手順とは別です。",
            unavailable: "正確な承認記録と一致するリビジョンを再読み込みできません。グラフが変更された可能性があります。更新して確認してください。",
            requirements: "要件", tasks: "タスク", pending: "待機中", done: "完了", skipped: "スキップ済み", failed: "失敗", blocked: "ブロック済み")
        case .korean: return .init(title: "승인된 프로젝트 계획", revision: "승인된 리비전",
            notice: "읽기 시 저장된 리비전과 전체 그래프가 승인 기록과 일치했습니다. 채팅 실행 단계와 별개입니다.",
            unavailable: "정확한 승인 기록과 일치하는 리비전을 다시 읽을 수 없습니다. 그래프가 바뀌었을 수 있습니다. 새로 고침하여 확인하세요.",
            requirements: "요구 사항", tasks: "작업", pending: "대기 중", done: "완료", skipped: "건너뜀", failed: "실패", blocked: "차단됨")
        case .portuguese: return .init(title: "Plano de projeto aceito", revision: "Revisão aceita",
            notice: "Na leitura, a revisão salva e o grafo completo correspondiam ao registro de aceitação. São distintos dos passos de execução do chat.",
            unavailable: "Não foi possível recarregar a revisão aceita com seu registro exato. O grafo pode ter mudado. Atualize para verificar.",
            requirements: "Requisitos", tasks: "Tarefas", pending: "Aguardando", done: "Concluído", skipped: "Ignorado", failed: "Falhou", blocked: "Bloqueado")
        case .arabic: return .init(title: "خطة المشروع المقبولة", revision: "المراجعة المقبولة",
            notice: "تطابقت المراجعة المحفوظة والرسم البياني الكامل مع سجل القبول عند القراءة. هذه ليست خطوات تنفيذ المحادثة.",
            unavailable: "تعذّر إعادة تحميل المراجعة المقبولة وفق سجلها الدقيق. قد يكون الرسم البياني قد تغيّر. حدّث للتحقق.",
            requirements: "المتطلبات", tasks: "المهام", pending: "بالانتظار", done: "تم", skipped: "تم التخطي", failed: "فشل", blocked: "محظور")
        }
    }

    /// - Input: actual persisted known node status.
    /// - Output: localized checklist label, or exact inert unexpected code.
    /// - What: do not fabricate progress from proposal data.
    /// - Dependencies: stored status and selected language labels.
    package func nodeStatus(_ value: String) -> String {
        switch value {
        case "pending": return "⬜ " + pending
        case "done": return "✅ " + done
        case "skipped": return "↷ " + skipped
        case "failed": return "❌ " + failed
        case "blocked": return "⏸ " + blocked
        default: return value
        }
    }
}
