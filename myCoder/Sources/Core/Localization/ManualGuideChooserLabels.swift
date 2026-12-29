/// Interface labels for a manual, read-only local reference preview. The
/// prepared source/author/license/body block itself remains literal data.
package struct ManualGuideChooserLabels {
    package let title: String
    package let description: String
    package let prepare: String
    package let prepared: String
    package let unavailable: String
    package let close: String

    /// - Input: selected interface language.
    /// - Output: labels for explicit preview only, never implied insertion or sending.
    /// - What: all ten supported display locales retain the same passive meaning.
    /// - Dependencies: AppLanguage.
    package static func localized(_ language: AppLanguage) -> Self {
        switch language {
        case .english:
            .init(title: "Local guide for draft", description: "Choose one stored version. Copy the prepared literal text yourself if needed; nothing is inserted or sent.", prepare: "Prepare literal reference", prepared: "Prepared reference — nothing sent", unavailable: "The chat or reference changed. Close and reopen the chooser.", close: "Close")
        case .russian:
            .init(title: "Локальная справка для черновика", description: "Выберите одну сохранённую редакцию. При необходимости скопируйте подготовленный текст вручную; ничего не вставляется и не отправляется.", prepare: "Подготовить текст справки", prepared: "Справка подготовлена — ничего не отправлено", unavailable: "Чат или справка изменились. Закройте и снова откройте выбор.", close: "Закрыть")
        case .spanish:
            .init(title: "Guía local para el borrador", description: "Elija una versión guardada. Copie el texto literal manualmente si lo necesita; no se inserta ni se envía nada.", prepare: "Preparar referencia literal", prepared: "Referencia preparada; no se ha enviado nada", unavailable: "El chat o la referencia cambió. Cierre y vuelva a abrir el selector.", close: "Cerrar")
        case .french:
            .init(title: "Guide local pour le brouillon", description: "Choisissez une version conservée. Copiez le texte littéral manuellement si nécessaire ; rien n’est inséré ni envoyé.", prepare: "Préparer la référence littérale", prepared: "Référence préparée, rien n’a été envoyé", unavailable: "Le chat ou la référence a changé. Fermez puis rouvrez le sélecteur.", close: "Fermer")
        case .german:
            .init(title: "Lokaler Leitfaden für Entwurf", description: "Wählen Sie eine gespeicherte Ausgabe. Kopieren Sie den vorbereiteten Text bei Bedarf selbst; nichts wird eingefügt oder gesendet.", prepare: "Wörtliche Referenz vorbereiten", prepared: "Referenz vorbereitet – nichts gesendet", unavailable: "Chat oder Referenz wurde geändert. Auswahl schließen und erneut öffnen.", close: "Schließen")
        case .chineseSimplified:
            .init(title: "草稿的本地指南", description: "选择一个已保存版本。如需使用请自行复制准备好的原文；不会自动插入或发送。", prepare: "准备原文参考", prepared: "参考已准备，未发送任何内容", unavailable: "聊天或参考已更改，请关闭后重新打开选择器。", close: "关闭")
        case .japanese:
            .init(title: "下書き用ローカルガイド", description: "保存済みの版を一つ選びます。必要なら準備した原文を手動でコピーしてください。挿入や送信は行われません。", prepare: "原文の参照を準備", prepared: "参照を準備済み、未送信", unavailable: "チャットまたは参照が変更されました。選択画面を閉じて開き直してください。", close: "閉じる")
        case .korean:
            .init(title: "초안용 로컬 가이드", description: "저장된 판본 하나를 선택하세요. 필요하면 준비된 원문을 직접 복사하세요. 자동 삽입이나 전송은 없습니다.", prepare: "원문 참고 자료 준비", prepared: "참고 자료 준비 완료, 전송되지 않음", unavailable: "채팅 또는 참고 자료가 변경되었습니다. 선택기를 닫았다가 다시 여세요.", close: "닫기")
        case .portuguese:
            .init(title: "Guia local para o rascunho", description: "Escolha uma versão guardada. Copie manualmente o texto literal se necessário; nada é inserido ou enviado.", prepare: "Preparar referência literal", prepared: "Referência preparada, nada foi enviado", unavailable: "O chat ou a referência mudou. Feche e reabra o seletor.", close: "Fechar")
        case .arabic:
            .init(title: "دليل محلي للمسودة", description: "اختر إصدارًا محفوظًا واحدًا. انسخ النص الحرفي المجهز بنفسك عند الحاجة؛ لا يُدرج أو يُرسل شيء تلقائيًا.", prepare: "تجهيز المرجع الحرفي", prepared: "تم تجهيز المرجع ولم يُرسل شيء", unavailable: "تغيرت المحادثة أو المرجع. أغلق أداة الاختيار وأعد فتحها.", close: "إغلاق")
        }
    }
}
