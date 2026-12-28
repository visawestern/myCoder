import Foundation

/// Section keys and historical summaries are stored in Russian.
/// Only translate interface strings. Never rewrite the recorded prompt.
package enum ContextInterfaceCopy {
    /// - Input: saved row and window language.
    /// - Output: a disclosure label for a prompt or for its absence.
    /// - What: avoid advertising a full prompt for summary-only rows.
    /// - Dependencies: AppLocalization.
    package static func promptTitle(hasPrompt: Bool, language: AppLanguage) -> String {
        hasPrompt
            ? tab("Итоговый промпт", language: language)
            : AppLocalization.string(.locContextAssemblyLog, language: language)
    }

    /// - Input: a stable inspection group and the window language.
    /// - Output: localized label.
    /// - What: preserve unknown groups and exact raw tab contents.
    /// - Dependencies: TurnPresentation.inspectionTabs.
    package static func tab(_ title: String, language: AppLanguage) -> String {
        switch title {
        case "Контекст": AppLocalization.string(.locShowCompiledContext, language: language)
        case "Запрос": PointCopy.input.localized(language)
        default: label(title, language)
        }
    }

    /// - Input: an assembly summary, possibly from an older chat.
    /// - Output: localized status and counts or the original diagnostic.
    /// - What: only interpret known summaries, leaving arbitrary errors intact.
    /// - Dependencies: SendContextPreparationLogic.summary.
    package static func summary(_ value: String?, language: AppLanguage) -> String {
        let saved = value ?? "Контекст не собран."
        let prefix = "Собран точечный контекст: "
        guard language != .russian, saved.hasPrefix(prefix) else { return label(saved, language) }
        let facts = saved.dropFirst(prefix.count).components(separatedBy: ", ").map { fact in
            if fact == "приложенные файлы" { return PointCopy.attachment.localized(language) }
            if fact == "состояние задачи" { return label(fact, language) }
            for key in ["файлов", "память"] where fact.hasPrefix(key + ": ") {
                let n = fact.dropFirst(key.count + 2)
                if let count = Int(n), count >= 0 { return "\(label(key == "файлов" ? "Файлы" : "Память", language)) \(count)" }
            }
            if fact.hasSuffix(" Б"), let bytes = Int(fact.dropLast(2)), bytes >= 0 { return "\(bytes) B" }
            return fact
        }
        return label("Собран точечный контекст.", language) + " " + facts.joined(separator: " · ")
    }

    /// - Input: one exact internal key and a language.
    /// - Output: translated display text with the original as a safe fallback.
    /// - What: keep persisted identifiers independent of translation order.
    /// - Dependencies: AppLanguage.
    private static func label(_ key: String, _ language: AppLanguage) -> String {
        guard let values = labels[key] else { return key }
        switch language {
        case .english: return values.en
        case .spanish: return values.es
        case .french: return values.fr
        case .german: return values.de
        case .chineseSimplified: return values.zh
        case .japanese: return values.ja
        case .korean: return values.ko
        case .portuguese: return values.pt
        case .arabic: return values.ar
        case .russian: return key
        }
    }

    private typealias Labels = (en: String, es: String, fr: String, de: String, zh: String,
                                ja: String, ko: String, pt: String, ar: String)
    private static let labels: [String: Labels] = [
        "Итоговый промпт": ("Final prompt", "Prompt final", "Prompt final", "Finaler Prompt", "最终提示词", "最終プロンプト", "최종 프롬프트", "Prompt final", "التعليمات النهائية"),
        "Инструкции": ("Instructions", "Instrucciones", "Instructions", "Anweisungen", "指令", "指示", "지침", "Instruções", "التعليمات"),
        "Задача": ("Task", "Tarea", "Tâche", "Aufgabe", "任务", "タスク", "작업", "Tarefa", "المهمة"),
        "Диалог": ("Chat", "Chat", "Discussion", "Chat", "对话", "チャット", "대화", "Conversa", "المحادثة"),
        "Память": ("Memory", "Memoria", "Mémoire", "Speicher", "记忆", "メモリ", "메모리", "Memória", "الذاكرة"),
        "Навыки": ("Skills", "Habilidades", "Compétences", "Skills", "技能", "スキル", "스킬", "Competências", "المهارات"),
        "Связи": ("Relations", "Relaciones", "Relations", "Bezüge", "关联", "関連", "관계", "Relações", "العلاقات"),
        "Файлы": ("Files", "Archivos", "Fichiers", "Dateien", "文件", "ファイル", "파일", "Ficheiros", "الملفات"),
        "Пробелы": ("Gaps", "Lagunas", "Lacunes", "Lücken", "缺失项", "不足情報", "누락", "Lacunas", "الفجوات"),
        "состояние задачи": ("Task state", "Estado de la tarea", "État de la tâche", "Aufgabenstatus", "任务状态", "タスクの状態", "작업 상태", "Estado da tarefa", "حالة المهمة"),
        "Собран точечный контекст.": ("Point context ready.", "Contexto preparado.", "Contexte prêt.", "Kontext bereit.", "已构建精准上下文。", "コンテキスト準備完了。", "컨텍스트 준비 완료.", "Contexto pronto.", "السياق جاهز."),
        "Проект не открыт — контекст собран из истории чата.": (
            "No open project. Used chat history.", "Sin proyecto abierto. Se usó el historial.", "Aucun projet ouvert. Historique utilisé.",
            "Kein Projekt geöffnet. Chatverlauf verwendet.", "未打开项目，已使用聊天记录。", "プロジェクトが開かれていないため、履歴を使用しました。",
            "열린 프로젝트가 없어 대화 기록을 사용했습니다.", "Sem projeto aberto. Usou-se o histórico.", "لا يوجد مشروع مفتوح. استُخدم سجل المحادثة."),
        "Первый промпт в чате — контекст не собирался (правило: ещё нечего собирать).": (
            "First message. No chat history yet.", "Primer mensaje. Aún no hay historial.", "Premier message. Pas encore d’historique.",
            "Erste Nachricht. Noch kein Chatverlauf.", "第一条消息，暂无聊天记录。", "最初のメッセージです。履歴はまだありません。",
            "첫 메시지입니다. 대화 기록이 없습니다.", "Primeira mensagem. Ainda não há histórico.", "أول رسالة. لا يوجد سجل بعد."),
        "Чат без проекта — точечного проектного контекста нет.": (
            "No project context in this chat.", "Este chat no tiene contexto de proyecto.", "Pas de contexte de projet dans cette discussion.",
            "Kein Projektkontext in diesem Chat.", "此对话无项目上下文。", "このチャットにプロジェクトのコンテキストはありません。",
            "프로젝트 컨텍스트가 없는 대화입니다.", "Sem contexto de projeto nesta conversa.", "لا يوجد سياق مشروع لهذه المحادثة."),
        "Совпадений в коде не найдено — отправлены доступные инструкции, история и пробелы контекста.": (
            "No code matches. Sent available instructions, history and context gaps.", "Sin coincidencias. Se enviaron instrucciones disponibles, historial y lagunas.",
            "Aucun code trouvé. Instructions disponibles, historique et lacunes envoyés.", "Keine Codetreffer. Anweisungen, Verlauf und Kontextlücken gesendet.",
            "未匹配代码，已发送可用指令、历史记录和上下文缺失项。", "コードに一致なし。利用可能な指示、履歴、不足情報を送信しました。",
            "일치하는 코드가 없어 지침, 기록 및 누락 정보를 보냈습니다.", "Sem correspondências no código. Enviaram-se instruções, histórico e lacunas.",
            "لا تطابق في الشفرة. أُرسلت التعليمات المتاحة والسجل والفجوات."),
        "Ошибка сборки контекста.": ("Context assembly failed.", "Error al preparar el contexto.", "Échec de la préparation du contexte.", "Kontextaufbau fehlgeschlagen.", "上下文构建失败。", "コンテキスト作成失敗。", "컨텍스트 구성 실패.", "Erro ao preparar contexto.", "تعذّر جمع السياق."),
        "Точечный контекст выключен.": ("Point context is off.", "Contexto puntual desactivado.", "Contexte ciblé désactivé.", "Gezielter Kontext ist aus.", "精准上下文已关闭。", "ポイントコンテキストはオフです。", "포인트 컨텍스트가 꺼져 있습니다.", "Contexto pontual desativado.", "السياق المحدد معطّل."),
        "Контекст не собран.": ("Context was not collected.", "No se recopiló el contexto.", "Contexte non recueilli.", "Kein Kontext erfasst.", "未收集上下文。", "コンテキスト未収集。", "컨텍스트를 수집하지 않았습니다.", "Contexto não recolhido.", "لم يُجمع السياق.")
    ]
}
