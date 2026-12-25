import Foundation

/// Labels for the explicit, read-only saved-history browser. This surface
/// never depends on the global localization runtime or a user profile.
package enum PassiveVisualHistoryLabels {
    package enum Key: String, CaseIterable, Sendable {
        case title
        case explanation
        case loading
        case unavailable
        case retrySavedHistory
        case empty
        case olderPage
        case newerPage
        case detailsOmitted
        case noText
        case savedStreaming
        case savedUnfinished
        case savedInterrupted
        case userMessage
        case assistantMessage
        case systemMessage
        case showSavedText
        case savedTextUnavailable
    }

    /// - Input: one preview label and the mounted scene's language.
    /// - Output: localized text, English only as a defensive fallback.
    /// - What: keeps read-only/partial-history meaning explicit in every locale.
    /// - Dependencies: AppLanguage, translations.
    package static func text(_ key: Key, language: AppLanguage) -> String {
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
        guard let values = translations[key], values.indices.contains(index) else { return key.rawValue }
        return values[index]
    }

    private static let translations: [Key: [String]] = [
        .title: [
            "Saved history (read-only)", "Сохранённая история (только чтение)",
            "Historial guardado (solo lectura)", "Historique enregistré (lecture seule)",
            "Gespeicherter Verlauf (nur Lesen)", "已保存的历史记录（只读）",
            "保存済みの履歴（読み取り専用）", "저장된 기록(읽기 전용)",
            "Histórico salvo (somente leitura)", "السجل المحفوظ (للقراءة فقط)"
        ],
        .explanation: [
            "Preview of the latest ten saved requests and their replies. Full details and actions remain in the ordinary chat.",
            "Просмотр последних десяти сохранённых запросов и ответов. Полные сведения и действия доступны в обычном чате.",
            "Vista previa de las últimas diez solicitudes guardadas y sus respuestas. Los detalles y las acciones siguen disponibles en el chat habitual.",
            "Aperçu des dix dernières demandes enregistrées et de leurs réponses. Les détails et actions restent accessibles dans le chat habituel.",
            "Vorschau der letzten zehn gespeicherten Anfragen und ihrer Antworten. Vollständige Details und Aktionen bleiben im normalen Chat verfügbar.",
            "预览最近十个已保存的请求及其回复。完整详情和操作仍可在普通聊天中使用。",
            "保存済みの直近十件のリクエストと回答のプレビューです。詳細と操作は通常のチャットで利用できます。",
            "최근 저장된 요청 10개와 답변의 미리보기입니다. 전체 세부 정보와 작업은 일반 채팅에서 이용할 수 있습니다.",
            "Prévia das últimas dez solicitações salvas e de suas respostas. Os detalhes completos e as ações continuam disponíveis no chat normal.",
            "معاينة آخر عشرة طلبات محفوظة وردودها. تظل التفاصيل الكاملة والإجراءات متاحة في المحادثة العادية."
        ],
        .loading: [
            "Loading saved history…", "Загрузка сохранённой истории…", "Cargando historial guardado…",
            "Chargement de l’historique enregistré…", "Gespeicherter Verlauf wird geladen…",
            "正在加载已保存的历史记录…", "保存済みの履歴を読み込み中…", "저장된 기록을 불러오는 중…",
            "Carregando histórico salvo…", "جارٍ تحميل السجل المحفوظ…"
        ],
        .unavailable: [
            "Saved history is unavailable. The ordinary chat has not been changed.",
            "Сохранённая история недоступна. Обычный чат не изменён.",
            "El historial guardado no está disponible. El chat habitual no ha cambiado.",
            "L’historique enregistré est indisponible. Le chat habituel n’a pas été modifié.",
            "Der gespeicherte Verlauf ist nicht verfügbar. Der normale Chat wurde nicht geändert.",
            "已保存的历史记录不可用。普通聊天未发生更改。",
            "保存済みの履歴を利用できません。通常のチャットは変更されていません。",
            "저장된 기록을 사용할 수 없습니다. 일반 채팅은 변경되지 않았습니다.",
            "O histórico salvo está indisponível. O chat normal não foi alterado.",
            "السجل المحفوظ غير متاح. لم تتغير المحادثة العادية."
        ],
        .retrySavedHistory: [
            "Retry saved history", "Повторить загрузку сохранённой истории",
            "Reintentar el historial guardado", "Réessayer l’historique enregistré",
            "Gespeicherten Verlauf erneut laden", "重试加载已保存的历史记录",
            "保存済みの履歴を再読み込み", "저장된 기록 다시 불러오기",
            "Carregar novamente o histórico salvo", "إعادة تحميل السجل المحفوظ"
        ],
        .empty: [
            "No saved messages in this range.", "В этом диапазоне нет сохранённых сообщений.",
            "No hay mensajes guardados en este intervalo.", "Aucun message enregistré dans cette plage.",
            "Keine gespeicherten Nachrichten in diesem Bereich.", "此范围内没有已保存的消息。",
            "この範囲に保存済みメッセージはありません。", "이 범위에 저장된 메시지가 없습니다.",
            "Não há mensagens salvas neste intervalo.", "لا توجد رسائل محفوظة في هذا النطاق."
        ],
        .olderPage: [
            "Older page", "Более ранняя страница", "Página anterior", "Page précédente",
            "Ältere Seite", "较早的一页", "古いページ", "이전 페이지", "Página anterior", "الصفحة الأقدم"
        ],
        .newerPage: [
            "Newer page", "Более поздняя страница", "Página posterior", "Page suivante",
            "Neuere Seite", "较新的一页", "新しいページ", "다음 페이지", "Página posterior", "الصفحة الأحدث"
        ],
        .detailsOmitted: [
            "Some details are not shown in this preview.", "Часть сведений не показана в этом просмотре.",
            "Algunos detalles no se muestran en esta vista previa.", "Certains détails ne sont pas affichés dans cet aperçu.",
            "Einige Details werden in dieser Vorschau nicht angezeigt.", "此预览未显示部分详情。",
            "一部の詳細はこのプレビューに表示されません。", "일부 세부 정보는 이 미리보기에 표시되지 않습니다.",
            "Alguns detalhes não aparecem nesta prévia.", "بعض التفاصيل غير معروضة في هذه المعاينة."
        ],
        .noText: [
            "No saved display text.", "Нет сохранённого текста для показа.", "No hay texto guardado para mostrar.",
            "Aucun texte enregistré à afficher.", "Kein gespeicherter Anzeigetext.", "没有已保存的显示文本。",
            "表示用の保存テキストはありません。", "저장된 표시 텍스트가 없습니다.",
            "Não há texto salvo para exibição.", "لا يوجد نص محفوظ للعرض."
        ],
        .savedStreaming: [
            "Saved as streaming", "Сохранено в процессе генерации", "Guardado durante la generación",
            "Enregistré pendant la génération", "Während der Generierung gespeichert", "保存时仍在生成",
            "生成中に保存", "생성 중에 저장됨", "Salvo durante a geração", "تم الحفظ أثناء التوليد"
        ],
        .savedUnfinished: [
            "Saved as unfinished", "Сохранено незавершённым", "Guardado sin terminar",
            "Enregistré comme inachevé", "Als unvollständig gespeichert", "保存为未完成",
            "未完了として保存", "미완료 상태로 저장됨", "Salvo como inacabado", "تم الحفظ كرسالة غير مكتملة"
        ],
        .savedInterrupted: [
            "Saved as interrupted", "Сохранено прерванным", "Guardado como interrumpido",
            "Enregistré comme interrompu", "Als unterbrochen gespeichert", "保存为已中断",
            "中断状態として保存", "중단 상태로 저장됨", "Salvo como interrompido", "تم الحفظ كرسالة متوقفة"
        ],
        .userMessage: [
            "User message", "Сообщение пользователя", "Mensaje del usuario", "Message de l’utilisateur",
            "Benutzernachricht", "用户消息", "ユーザーメッセージ", "사용자 메시지", "Mensagem do usuário", "رسالة المستخدم"
        ],
        .assistantMessage: [
            "Assistant message", "Сообщение ассистента", "Mensaje del asistente", "Message de l’assistant",
            "Assistentennachricht", "助手消息", "アシスタントメッセージ", "어시스턴트 메시지", "Mensagem do assistente", "رسالة المساعد"
        ],
        .systemMessage: [
            "System message", "Системное сообщение", "Mensaje del sistema", "Message système",
            "Systemnachricht", "系统消息", "システムメッセージ", "시스템 메시지", "Mensagem do sistema", "رسالة النظام"
        ],
        .showSavedText: [
            "Show saved text", "Показать сохранённый текст", "Mostrar texto guardado", "Afficher le texte enregistré",
            "Gespeicherten Text anzeigen", "显示已保存的文本", "保存済みのテキストを表示",
            "저장된 텍스트 보기", "Mostrar texto salvo", "عرض النص المحفوظ"
        ],
        .savedTextUnavailable: [
            "Saved text is unavailable.", "Сохранённый текст недоступен.",
            "El texto guardado no está disponible.", "Le texte enregistré est indisponible.",
            "Der gespeicherte Text ist nicht verfügbar.", "已保存的文本不可用。",
            "保存済みのテキストを利用できません。", "저장된 텍스트를 사용할 수 없습니다.",
            "O texto salvo está indisponível.", "النص المحفوظ غير متاح."
        ]
    ]
}
