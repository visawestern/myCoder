import Foundation

/// Viewer for recent, independently recorded dispatches. No turn totals,
/// billing estimates or raw provider fields are used to fill missing reports.
package struct RecordedAPIAttemptLabels {
    package struct Row: Identifiable {
        package let id: UUID
        package let title: String
        package let timing: String
        package let reports: [String]
    }

    package let title: String
    package let rows: [Row]
    package let note: String

    /// - Input: the selected physical assistant row and current interface language.
    /// - Output: recent sends and exact numeric usage, including explicit zeros.
    /// - What: preserve preparation, dispatch and event ordinals independently.
    /// - Dependencies: the locally recorded, bounded observation list.
    package init(message: Message, language: AppLanguage) {
        let copy = Copy(language)
        title = copy.title
        note = copy.note
        guard message.role == .assistant, let source = message.recordedLocalPreparationAttempts else {
            rows = []
            return
        }
        rows = source.observations.flatMap { preparation in
            (preparation.apiAttempts ?? []).map { attempt in
                let kind = attempt.kind == .stream ? "SSE" : "JSON"
                let status = copy.status(attempt.outcome)
                let start = MessageSendMetadataDisplay(sentAt: attempt.startedAt).utcTime ?? "—"
                let end = MessageSendMetadataDisplay(sentAt: attempt.finishedAt).utcTime ?? "—"
                return Row(id: attempt.id, title: "#\(preparation.ordinal).\(attempt.ordinal) · \(kind) · \(status)",
                           timing: "\(start) → \(end) · \(attempt.id.uuidString.prefix(8))",
                           reports: attempt.reports.map { copy.label($0) })
            }
        }
    }

    private struct Copy {
        let title: String
        let note: String
        let states: (response: String, interrupted: String, failed: String)
        let fields: (cache: String, input: String, price: String)

        init(_ language: AppLanguage) {
            switch language {
            case .english:
                title = "API attempts"
                note = "Recent sends by preparation and attempt. Each row shows a separate provider report. A dash means no confirmed value."
                states = ("Response received", "Interrupted", "Error")
                fields = ("Read from cache", "Input", "Cost")
            case .russian:
                title = "Попытки API"
                note = "Последние отправки по номеру подготовки и попытки. В каждой строке отдельный отчёт провайдера. Прочерк означает отсутствие подтверждённого значения."
                states = ("Получен ответ", "Прервано", "Ошибка")
                fields = ("Из кэша", "На входе", "Стоимость")
            case .spanish:
                title = "Intentos de API"
                note = "Envíos recientes por preparación e intento. Cada fila corresponde a un informe del proveedor. Un guion indica un valor sin confirmar."
                states = ("Respuesta recibida", "Interrumpido", "Error")
                fields = ("De caché", "Entrada", "Coste")
            case .french:
                title = "Tentatives API"
                note = "Envois récents par préparation et tentative. Chaque ligne représente un rapport du fournisseur. Un tiret indique une valeur non confirmée."
                states = ("Réponse reçue", "Interrompu", "Erreur")
                fields = ("Lu dans le cache", "Entrée", "Coût")
            case .german:
                title = "API-Versuche"
                note = "Letzte Anfragen nach Vorbereitung und Versuch. Jede Zeile zeigt eine Meldung des Anbieters. Ein Strich bedeutet, dass kein bestätigter Wert vorliegt."
                states = ("Antwort erhalten", "Unterbrochen", "Fehler")
                fields = ("Aus dem Cache", "Eingabe", "Kosten")
            case .chineseSimplified:
                title = "API 请求尝试"
                note = "按准备和尝试编号列出最近的发送记录。每行对应一份提供商报告。短横线表示没有已确认的值。"
                states = ("已收到响应", "已中断", "错误")
                fields = ("缓存读取", "输入", "费用")
            case .japanese:
                title = "API の試行"
                note = "準備と試行の番号ごとに最近の送信を表示します。各行はプロバイダーの個別の報告です。ダッシュは未確認を示します。"
                states = ("応答を受信", "中断", "エラー")
                fields = ("キャッシュ読取", "入力", "費用")
            case .korean:
                title = "API 시도"
                note = "준비 및 시도 번호별 최근 전송입니다. 각 행은 공급자의 별도 보고입니다. 대시는 확인된 값이 없음을 나타냅니다."
                states = ("응답 수신", "중단됨", "오류")
                fields = ("캐시 읽기", "입력", "비용")
            case .portuguese:
                title = "Tentativas de API"
                note = "Envios recentes por preparação e tentativa. Cada linha corresponde a um relatório do fornecedor. Um traço indica um valor não confirmado."
                states = ("Resposta recebida", "Interrompido", "Erro")
                fields = ("Da cache", "Entrada", "Custo")
            case .arabic:
                title = "محاولات واجهة API"
                note = "آخر عمليات الإرسال حسب التحضير والمحاولة. يعرض كل صف تقريرًا مستقلاً من المزوّد. تشير الشرطة إلى عدم وجود قيمة مؤكدة."
                states = ("تم استلام الرد", "متقطع", "خطأ")
                fields = ("قراءة من الذاكرة المؤقتة", "الإدخال", "التكلفة")
            }
        }

        /// - Input: status observed on the transport alone.
        /// - Output: localized text without inferring a successful task.
        /// - What: keep a failed request visible even after a retry.
        /// - Dependencies: localized status names.
        func status(_ outcome: RecordedAPIAttempt.Outcome) -> String {
            switch outcome {
            case .response: states.response
            case .failed: states.failed
            case .interrupted: states.interrupted
            }
        }

        /// - Input: individual provider report with optional numeric fields.
        /// - Output: event number, cached input tokens, input tokens and USD.
        /// - What: leave every unreported field independently unknown.
        /// - Dependencies: validated recorded numbers only.
        func label(_ report: RecordedAPIAttempt.Report) -> String {
            let cache = report.cacheReadTokens.map { String($0) } ?? "—"
            let input = report.promptTokens.map { String($0) } ?? "—"
            let price = report.costUSD.map { "\(String($0)) USD" } ?? "—"
            return "#\(report.eventNumber) · \(fields.cache) \(cache) · \(fields.input) \(input) · \(fields.price) \(price)"
        }
    }
}
