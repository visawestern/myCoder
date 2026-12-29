/// Separate localized labels for personal, inert library notes.
package struct PersonalSkillNotesLabels {
    package let title: String
    package let description: String
    package let remove: String
    package let stale: String
    package let copy: String
    package let copied: String

    /// - Input: selected UI language.
    /// - Output: complete local-note shelf and confirmation copy.
    /// - What: distinguishes user notes from read-only reviewed guides.
    /// - Dependencies: AppLanguage.
    package static func localized(_ language: AppLanguage) -> Self {
        switch language {
        case .english: return .init(title: "Personal notes",
            description: "Private local text. Reviewed guides stay read-only; these notes are not sent to the model.",
            remove: "Delete this personal note?", stale: "This note changed. Close the editor and reopen it.",
            copy: "Save personal copy", copied: "Personal copy saved")
        case .russian: return .init(title: "Личные заметки",
            description: "Локальный личный текст. Проверенные справки доступны только для чтения; эти заметки не отправляются модели.",
            remove: "Удалить эту личную заметку?", stale: "Заметка изменилась. Закройте редактор и откройте её снова.",
            copy: "Сохранить личную копию", copied: "Личная копия сохранена")
        case .spanish: return .init(title: "Notas personales",
            description: "Texto privado local. Las guías revisadas son de solo lectura; estas notas no se envían al modelo.",
            remove: "¿Eliminar esta nota personal?", stale: "La nota cambió. Cierre el editor y ábrala de nuevo.",
            copy: "Guardar copia personal", copied: "Copia personal guardada")
        case .french: return .init(title: "Notes personnelles",
            description: "Texte privé local. Les guides vérifiés sont en lecture seule ; ces notes ne sont pas envoyées au modèle.",
            remove: "Supprimer cette note personnelle ?", stale: "La note a changé. Fermez l’éditeur et rouvrez-la.",
            copy: "Enregistrer une copie personnelle", copied: "Copie personnelle enregistrée")
        case .german: return .init(title: "Persönliche Notizen",
            description: "Privater lokaler Text. Geprüfte Leitfäden sind schreibgeschützt; diese Notizen werden nicht an das Modell gesendet.",
            remove: "Diese persönliche Notiz löschen?", stale: "Die Notiz wurde geändert. Schließen und öffnen Sie den Editor erneut.",
            copy: "Persönliche Kopie speichern", copied: "Persönliche Kopie gespeichert")
        case .chineseSimplified: return .init(title: "个人笔记",
            description: "本地私人文本。已审查的指南为只读；这些笔记不会发送给模型。",
            remove: "删除这条个人笔记？", stale: "笔记已更改。请关闭编辑器后重新打开。",
            copy: "保存为个人副本", copied: "个人副本已保存")
        case .japanese: return .init(title: "個人メモ",
            description: "ローカルの個人用テキストです。レビュー済みガイドは読み取り専用で、メモはモデルに送信されません。",
            remove: "この個人メモを削除しますか？", stale: "メモが変更されました。エディタを閉じて開き直してください。",
            copy: "個人用コピーを保存", copied: "個人用コピーを保存しました")
        case .korean: return .init(title: "개인 메모",
            description: "로컬 개인 텍스트입니다. 검토된 가이드는 읽기 전용이며 메모는 모델에 전송되지 않습니다.",
            remove: "이 개인 메모를 삭제할까요?", stale: "메모가 변경되었습니다. 편집기를 닫고 다시 여세요.",
            copy: "개인 사본 저장", copied: "개인 사본을 저장했습니다")
        case .portuguese: return .init(title: "Notas pessoais",
            description: "Texto privado local. Os guias revisados são somente leitura; estas notas não são enviadas ao modelo.",
            remove: "Excluir esta nota pessoal?", stale: "A nota mudou. Feche o editor e abra-a novamente.",
            copy: "Salvar cópia pessoal", copied: "Cópia pessoal salva")
        case .arabic: return .init(title: "ملاحظات شخصية",
            description: "نص محلي خاص. الأدلة المراجعة للقراءة فقط؛ لا تُرسل هذه الملاحظات إلى النموذج.",
            remove: "هل تريد حذف هذه الملاحظة الشخصية؟", stale: "تغيّرت الملاحظة. أغلق المحرر ثم أعد فتحها.",
            copy: "حفظ نسخة شخصية", copied: "تم حفظ النسخة الشخصية")
        }
    }
}
