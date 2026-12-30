/// Interface labels for explicit local reference preview and draft-only insertion. The
/// prepared source/author/license/body block itself remains literal data.
package struct ManualGuideChooserLabels {
    package let title: String
    package let description: String
    package let prepare: String
    package let prepared: String
    package let addToDraft: String
    package let unavailable: String
    package let close: String

    /// - Input: selected interface language.
    /// - Output: labels for explicit preview and Add, never automatic insertion or sending.
    /// - What: all ten display locales distinguish user-approved draft edit from send.
    /// - Dependencies: AppLanguage.
    package static func localized(_ language: AppLanguage) -> Self {
        switch language {
        case .english:
            .init(title: "Local guide for draft", description: "Choose one stored version. Preview it, then copy the literal text or explicitly add it to the current draft. Nothing is sent.", prepare: "Prepare literal reference", prepared: "Prepared reference — nothing sent", addToDraft: "Add to current draft", unavailable: "The chat or reference changed. Close and reopen the chooser.", close: "Close")
        case .russian:
            .init(title: "Локальная справка для черновика", description: "Выберите одну сохранённую редакцию. Просмотрите её, затем скопируйте текст или явно добавьте его в текущий черновик. Ничего не отправляется.", prepare: "Подготовить текст справки", prepared: "Справка подготовлена — ничего не отправлено", addToDraft: "Добавить в текущий черновик", unavailable: "Чат или справка изменились. Закройте и снова откройте выбор.", close: "Закрыть")
        case .spanish:
            .init(title: "Guía local para el borrador", description: "Elija una versión guardada. Revísela y luego copie el texto literal o añádalo explícitamente al borrador actual. No se envía nada.", prepare: "Preparar referencia literal", prepared: "Referencia preparada; no se ha enviado nada", addToDraft: "Añadir al borrador actual", unavailable: "El chat o la referencia cambió. Cierre y vuelva a abrir el selector.", close: "Cerrar")
        case .french:
            .init(title: "Guide local pour le brouillon", description: "Choisissez une version conservée. Consultez-la, puis copiez le texte littéral ou ajoutez-le explicitement au brouillon actuel. Rien n’est envoyé.", prepare: "Préparer la référence littérale", prepared: "Référence préparée, rien n’a été envoyé", addToDraft: "Ajouter au brouillon actuel", unavailable: "Le chat ou la référence a changé. Fermez puis rouvrez le sélecteur.", close: "Fermer")
        case .german:
            .init(title: "Lokaler Leitfaden für Entwurf", description: "Wählen und prüfen Sie eine gespeicherte Ausgabe. Kopieren Sie den Text oder fügen Sie ihn ausdrücklich zum aktuellen Entwurf hinzu. Nichts wird gesendet.", prepare: "Wörtliche Referenz vorbereiten", prepared: "Referenz vorbereitet – nichts gesendet", addToDraft: "Zum aktuellen Entwurf hinzufügen", unavailable: "Chat oder Referenz wurde geändert. Auswahl schließen und erneut öffnen.", close: "Schließen")
        case .chineseSimplified:
            .init(title: "草稿的本地指南", description: "选择并预览一个已保存版本，然后复制原文或明确将其添加到当前草稿。不会发送任何内容。", prepare: "准备原文参考", prepared: "参考已准备，未发送任何内容", addToDraft: "添加到当前草稿", unavailable: "聊天或参考已更改，请关闭后重新打开选择器。", close: "关闭")
        case .japanese:
            .init(title: "下書き用ローカルガイド", description: "保存済みの版を一つ選んで確認し、原文をコピーするか現在の下書きに明示的に追加してください。送信は行われません。", prepare: "原文の参照を準備", prepared: "参照を準備済み、未送信", addToDraft: "現在の下書きに追加", unavailable: "チャットまたは参照が変更されました。選択画面を閉じて開き直してください。", close: "閉じる")
        case .korean:
            .init(title: "초안용 로컬 가이드", description: "저장된 판본 하나를 선택하여 확인한 후 원문을 복사하거나 현재 초안에 명시적으로 추가하세요. 전송되지 않습니다.", prepare: "원문 참고 자료 준비", prepared: "참고 자료 준비 완료, 전송되지 않음", addToDraft: "현재 초안에 추가", unavailable: "채팅 또는 참고 자료가 변경되었습니다. 선택기를 닫았다가 다시 여세요.", close: "닫기")
        case .portuguese:
            .init(title: "Guia local para o rascunho", description: "Escolha e reveja uma versão guardada. Copie o texto literal ou adicione-o explicitamente ao rascunho atual. Nada é enviado.", prepare: "Preparar referência literal", prepared: "Referência preparada, nada foi enviado", addToDraft: "Adicionar ao rascunho atual", unavailable: "O chat ou a referência mudou. Feche e reabra o seletor.", close: "Fechar")
        case .arabic:
            .init(title: "دليل محلي للمسودة", description: "اختر إصدارًا محفوظًا وراجعه، ثم انسخ النص الحرفي أو أضفه صراحةً إلى المسودة الحالية. لن يُرسل شيء.", prepare: "تجهيز المرجع الحرفي", prepared: "تم تجهيز المرجع ولم يُرسل شيء", addToDraft: "إضافة إلى المسودة الحالية", unavailable: "تغيرت المحادثة أو المرجع. أغلق أداة الاختيار وأعد فتحها.", close: "إغلاق")
        }
    }
}
