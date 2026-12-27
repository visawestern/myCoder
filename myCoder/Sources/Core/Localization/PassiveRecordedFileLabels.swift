/// Text for a historical content comparison. The commit is never presented as a push.
package struct PassiveRecordedFileLabels {
    package let source: String
    package let test: String
    package let documentation: String
    package let other: String
    package let changed: String
    package let created: String
    package let compare: String
    package let unavailable: String
    package let empty: String
    package let matched: String
    package let limits: String

}

extension PassiveRecordedFileLabels {
    package init(_ language: AppLanguage) {
        switch language {
        case .english:
            self.init(source: "Source", test: "Test", documentation: "Documentation", other: "File",
                      changed: "Local edit recorded", created: "Local creation recorded",
                      compare: "Compare with local HEAD", unavailable: "Could not verify the local commit.",
                      empty: "No exact changes from this chat matched.",
                      matched: "Same path and contents before and after",
                      limits: "Local Git commit. Author of the edit and publication are unknown.")
        case .russian:
            self.init(source: "Исходный код", test: "Тест", documentation: "Документация", other: "Файл",
                      changed: "Записано локальное изменение", created: "Записано локальное создание",
                      compare: "Сравнить с локальным HEAD", unavailable: "Не удалось проверить локальный коммит.",
                      empty: "Точных совпадений с изменениями этого чата нет.",
                      matched: "Совпали путь и содержимое до и после правки",
                      limits: "Локальный коммит Git. Автор правки и факт публикации неизвестны.")
        case .spanish:
            self.init(source: "Código fuente", test: "Prueba", documentation: "Documentación", other: "Archivo",
                      changed: "Edición local registrada", created: "Creación local registrada",
                      compare: "Comparar con HEAD local", unavailable: "No se pudo verificar el commit local.",
                      empty: "Ningún cambio de este chat coincide exactamente.",
                      matched: "Coinciden la ruta y el contenido antes y después",
                      limits: "Commit local de Git. Se desconocen el autor del cambio y la publicación.")
        case .french:
            self.init(source: "Source", test: "Test", documentation: "Documentation", other: "Fichier",
                      changed: "Modification locale enregistrée", created: "Création locale enregistrée",
                      compare: "Comparer au HEAD local", unavailable: "Vérification du commit local impossible.",
                      empty: "Aucune modification de cette conversation ne correspond exactement.",
                      matched: "Chemin et contenu identiques avant et après",
                      limits: "Commit Git local. Auteur de la modification et publication inconnus.")
        case .german:
            self.init(source: "Quellcode", test: "Test", documentation: "Dokumentation", other: "Datei",
                      changed: "Lokale Änderung erfasst", created: "Lokale Erstellung erfasst",
                      compare: "Mit lokalem HEAD vergleichen", unavailable: "Lokaler Commit konnte nicht geprüft werden.",
                      empty: "Keine exakte Übereinstimmung mit den Änderungen dieses Chats.",
                      matched: "Pfad und Inhalt vor und nach der Änderung stimmen überein",
                      limits: "Lokaler Git-Commit. Urheber der Änderung und Veröffentlichung sind unbekannt.")
        case .chineseSimplified:
            self.init(source: "源代码", test: "测试", documentation: "文档", other: "文件",
                      changed: "已记录本地修改", created: "已记录本地创建",
                      compare: "与本地 HEAD 比较", unavailable: "无法验证本地提交。",
                      empty: "此对话中没有完全匹配的更改。", matched: "路径和更改前后的内容均匹配",
                      limits: "本地 Git 提交。修改者和发布状态未知。")
        case .japanese:
            self.init(source: "ソース", test: "テスト", documentation: "文書", other: "ファイル",
                      changed: "ローカル変更の記録あり", created: "ローカル作成の記録あり",
                      compare: "ローカル HEAD と比較", unavailable: "ローカルコミットを確認できません。",
                      empty: "このチャットの変更と完全に一致するものはありません。", matched: "パスと変更前後の内容が一致",
                      limits: "ローカル Git コミット。変更者と公開状況は不明です。")
        case .korean:
            self.init(source: "소스 코드", test: "테스트", documentation: "문서", other: "파일",
                      changed: "로컬 변경 기록됨", created: "로컬 생성 기록됨",
                      compare: "로컬 HEAD와 비교", unavailable: "로컬 커밋을 확인할 수 없습니다.",
                      empty: "이 채팅의 변경 사항과 정확히 일치하는 항목이 없습니다.", matched: "경로와 변경 전후 내용 일치",
                      limits: "로컬 Git 커밋입니다. 변경한 사람과 게시 여부는 알 수 없습니다.")
        case .portuguese:
            self.init(source: "Código-fonte", test: "Teste", documentation: "Documentação", other: "Ficheiro",
                      changed: "Edição local registada", created: "Criação local registada",
                      compare: "Comparar com HEAD local", unavailable: "Não foi possível verificar o commit local.",
                      empty: "Nenhuma alteração desta conversa coincide exatamente.",
                      matched: "Caminho e conteúdo antes e depois coincidem",
                      limits: "Commit Git local. Autor da alteração e publicação desconhecidos.")
        case .arabic:
            self.init(source: "الشيفرة المصدرية", test: "اختبار", documentation: "وثائق", other: "ملف",
                      changed: "سُجّل تعديل محلي", created: "سُجّل إنشاء محلي",
                      compare: "مقارنة مع HEAD المحلي", unavailable: "تعذّر التحقق من التثبيت المحلي.",
                      empty: "لم يتطابق أي تعديل من هذه المحادثة تمامًا.", matched: "تطابق المسار والمحتوى قبل التغيير وبعده",
                      limits: "تثبيت Git محلي. لا يُعرف منفذ التعديل أو حالة النشر.")
        }
    }
}
