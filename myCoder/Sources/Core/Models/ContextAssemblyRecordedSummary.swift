import Foundation

/// Metadata-only view of an already recorded context assembly report.
/// No request, processing, result or summary body is inspected here.
package struct ContextAssemblyRecordedSummary: Equatable, Sendable {
    package enum State: Equatable, Sendable {
        case noRecordedStages
        case recordedIssues
        case unfinished
        case recordedSkips
        case allRecordedDone
    }

    package let done: Int
    package let running: Int
    package let warning: Int
    package let failed: Int
    package let skipped: Int
    package let total: Int
    package let durationMilliseconds: Int?

    /// - Input: the stored report, including incomplete and skipped stages.
    /// - Output: exact counts and only a valid recorded overall duration.
    /// - What: never reads the stage bodies, invents timing or verifies execution.
    /// - Dependencies: ContextAssemblyReport.Status.
    package init(report: ContextAssemblyReport) {
        var done = 0, running = 0, warning = 0, failed = 0, skipped = 0
        for entry in report.entries {
            switch entry.status {
            case .done: done += 1
            case .running: running += 1
            case .warning: warning += 1
            case .failed: failed += 1
            case .skipped: skipped += 1
            }
        }
        self.done = done
        self.running = running
        self.warning = warning
        self.failed = failed
        self.skipped = skipped
        total = report.entries.count
        durationMilliseconds = report.durationMilliseconds.flatMap { $0 >= 0 ? $0 : nil }
    }

    /// Completion refers only to the recorded stages, never to task execution.
    package var state: State {
        if total == 0 { return .noRecordedStages }
        if warning > 0 || failed > 0 { return .recordedIssues }
        if running > 0 { return .unfinished }
        if skipped > 0 { return .recordedSkips }
        return .allRecordedDone
    }

    /// - Input: explicit interface language.
    /// - Output: a label for the actual recorded state.
    /// - What: absent, skipped and unfinished entries are not successful completion.
    /// - Dependencies: ContextAssemblyRecordedLabels.
    package func statusLabel(language: AppLanguage) -> String {
        let key: ContextAssemblyRecordedLabels.Key
        switch state {
        case .noRecordedStages: key = .empty
        case .recordedIssues: key = .issues
        case .unfinished: key = .unfinished
        case .recordedSkips: key = .skips
        case .allRecordedDone: key = .allDone
        }
        return ContextAssemblyRecordedLabels.text(key, language: language)
    }

    /// - Input: explicit interface language.
    /// - Output: all five recorded counts, including zero.
    /// - What: no inferred status, no report text and no duplicate stage suppression.
    /// - Dependencies: stored statuses and ContextAssemblyRecordedLabels.
    package func countsLabel(language: AppLanguage) -> String {
        let counts: [(ContextAssemblyRecordedLabels.Key, Int)] = [
            (.done, done), (.running, running), (.warning, warning), (.failed, failed), (.skipped, skipped)
        ]
        return counts.map { key, count in
            ContextAssemblyRecordedLabels.text(key, language: language) + ": " + String(count)
        }.joined(separator: " · ")
    }

    /// - Input: explicit interface language.
    /// - Output: the recorded duration or a distinct unknown label.
    /// - What: does not add stage durations, use a wall clock or replace missing time with zero.
    /// - Dependencies: valid stored duration and ContextAssemblyRecordedLabels.
    package func durationLabel(language: AppLanguage) -> String {
        guard let durationMilliseconds else {
            return ContextAssemblyRecordedLabels.text(.durationMissing, language: language)
        }
        return ContextAssemblyRecordedLabels.text(.duration, language: language) + ": " + String(durationMilliseconds)
    }

    /// - Input: explicit interface language.
    /// - Output: the scope of these stored context assembly observations.
    /// - What: avoids attributing a model call, execution or independent verification.
    /// - Dependencies: ContextAssemblyRecordedLabels.
    package static func sourceNotice(language: AppLanguage) -> String {
        ContextAssemblyRecordedLabels.text(.notice, language: language)
    }
}

private enum ContextAssemblyRecordedLabels {
    enum Key: String, Hashable {
        case empty, issues, unfinished, skips, allDone
        case done, running, warning, failed, skipped
        case duration, durationMissing, notice
    }

    /// - Input: fixed metadata label and supported language.
    /// - Output: an explicit localized label.
    /// - What: does not consult preferences, report body or provider configuration.
    /// - Dependencies: AppLanguage and literal translations.
    static func text(_ key: Key, language: AppLanguage) -> String {
        let index: Int
        switch language {
        case .english: index = 0
        case .russian: index = 1
        case .spanish: index = 2
        case .french: index = 3
        case .german: index = 4
        case .chineseSimplified: index = 5
        case .japanese: index = 6
        case .korean: index = 7
        case .portuguese: index = 8
        case .arabic: index = 9
        }
        guard let labels = translations[key], labels.indices.contains(index) else { return key.rawValue }
        return labels[index]
    }

    private static let translations: [Key: [String]] = [
        .empty: [
            "No recorded stages", "Нет записанных этапов", "No hay etapas registradas",
            "Aucune étape enregistrée", "Keine erfassten Schritte", "没有记录的阶段",
            "記録済みの段階なし", "기록된 단계 없음", "Nenhuma etapa registrada", "لا توجد مراحل مسجلة"
        ],
        .issues: [
            "Recorded issues", "Записаны проблемы", "Problemas registrados",
            "Problèmes enregistrés", "Erfasste Probleme", "已记录问题",
            "問題の記録あり", "기록된 문제", "Problemas registrados", "مشكلات مسجلة"
        ],
        .unfinished: [
            "Unfinished recorded stages", "Незавершённые этапы", "Etapas registradas sin terminar",
            "Étapes enregistrées non terminées", "Nicht abgeschlossene erfasste Schritte", "记录的阶段尚未完成",
            "未完了の記録済み段階", "미완료 기록 단계", "Etapas registradas não concluídas", "مراحل مسجلة غير مكتملة"
        ],
        .skips: [
            "Skipped stages recorded", "Записаны пропуски этапов", "Etapas omitidas registradas",
            "Étapes ignorées enregistrées", "Übersprungene Schritte erfasst", "已记录跳过的阶段",
            "スキップした段階の記録あり", "건너뛴 단계 기록됨", "Etapas ignoradas registradas", "مراحل متخطاة مسجلة"
        ],
        .allDone: [
            "All recorded stages done", "Все записанные этапы завершены", "Todas las etapas registradas terminadas",
            "Toutes les étapes enregistrées terminées", "Alle erfassten Schritte abgeschlossen", "记录的阶段均已完成",
            "記録済みの全段階が完了", "모든 기록 단계 완료", "Todas as etapas registradas concluídas", "كل المراحل المسجلة مكتملة"
        ],
        .done: [
            "Done", "Завершено", "Terminadas", "Terminées", "Abgeschlossen", "完成",
            "完了", "완료", "Concluídas", "مكتملة"
        ],
        .running: [
            "Running", "Незавершено", "En curso", "En cours", "Laufend", "进行中",
            "実行中", "진행 중", "Em andamento", "قيد التنفيذ"
        ],
        .warning: [
            "Warnings", "Предупреждения", "Advertencias", "Avertissements", "Warnungen", "警告",
            "警告", "경고", "Avisos", "تحذيرات"
        ],
        .failed: [
            "Failed", "Ошибки", "Fallidas", "Échouées", "Fehlgeschlagen", "失败",
            "失敗", "실패", "Falhas", "فشل"
        ],
        .skipped: [
            "Skipped", "Пропущено", "Omitidas", "Ignorées", "Übersprungen", "跳过",
            "スキップ", "건너뜀", "Ignoradas", "متخطاة"
        ],
        .duration: [
            "Recorded duration (ms)", "Записанная длительность (мс)", "Duración registrada (ms)",
            "Durée enregistrée (ms)", "Erfasste Dauer (ms)", "记录的时长（毫秒）",
            "記録された時間（ミリ秒）", "기록된 시간(ms)", "Duração registrada (ms)", "المدة المسجلة (مللي ثانية)"
        ],
        .durationMissing: [
            "Duration not recorded", "Длительность не указана", "Duración no registrada",
            "Durée non enregistrée", "Dauer nicht erfasst", "未记录时长",
            "時間の記録なし", "시간 미기록", "Duração não registrada", "المدة غير مسجلة"
        ],
        .notice: [
            "Recorded assembly stages only. Not independent verification, proof of a model call, or proof of task execution.",
            "Только записанные этапы сборки. Это не независимая проверка, не доказательство вызова модели или исполнения задачи.",
            "Solo etapas de ensamblaje registradas. No son verificación independiente ni prueba de llamada al modelo o ejecución de la tarea.",
            "Étapes d’assemblage enregistrées uniquement. Ni vérification indépendante, ni preuve d’appel du modèle ou d’exécution de la tâche.",
            "Nur erfasste Zusammenstellungsschritte. Kein unabhängiger Nachweis, kein Beleg für Modellaufruf oder Aufgabenausführung.",
            "仅显示记录的组装阶段。不代表独立验证、模型调用或任务执行的证明。",
            "記録済みの組み立て段階のみ。独立した検証、モデルの呼び出し、タスクの実行を証明するものではありません。",
            "기록된 조립 단계만 표시합니다. 독립 검증이나 모델 호출 또는 작업 수행의 증거가 아닙니다.",
            "Apenas etapas de montagem registradas. Não são verificação independente nem prova de chamada do modelo ou execução da tarefa.",
            "مراحل التجميع المسجلة فقط. ليست تحققاً مستقلاً أو دليلاً على استدعاء النموذج أو تنفيذ المهمة."
        ]
    ]
}
