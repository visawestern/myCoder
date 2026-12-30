/// Localized request inspector copy independent of the language of stored data.
package enum PointCopy: CaseIterable {
    case latestCheck, anyCheck, checkPassed, checkFailed, inconclusiveCheck, noCheck
    case requestCard
    case input
    case notes
    case timeline
    case verification
    case record
    case save
    case details
    case request
    case statement
    case assistantRow
    case usageUnknown
    case journalIncomplete
    case interrupted
    case requirement
    case constraint
    case decision
    case wait
    case observed
    case failed
    case withdrawn
    case unknown
    case unverified
    case selected
    case unchanged
    case changed
    case added
    case missing
    case omitted
    case preparationTime
    case preparationOmissions
    case source
    case author
    case captured
    case current
    case local
    case files
    case see
    case waiting
    case issue
    case retained
    case model
    case hint
    case summary
    case memory
    case attachment
    case instructions
    case graph
    case dependencies
    case rules
    case data
    case recheck
    case goal
    case queryPlan
    case questions
    case terminals
    case criteria
    case readings
    case diagnostics
    case useGuide
    case relatedGuides
    case excludedGuide
    case includedGuide
    case matchingGuide
    case localOnly
    case stackUnknown

    package var text: String { localized(LocalizationRuntime.currentLanguage) }

    /// - Input: the interface language.
    /// - Output: the label in the current language.
    /// - What: select copy independently of the language of the chat or model.
    /// - Dependencies: AppLanguage.
    package func localized(_ language: AppLanguage) -> String {
        let index = switch language {
        case .english: 0
        case .russian: 1
        case .spanish: 2
        case .french: 3
        case .german: 4
        case .chineseSimplified: 5
        case .japanese: 6
        case .korean: 7
        case .portuguese: 8
        case .arabic: 9
        }
        return strings[index]
    }

    private var strings: [String] {
        switch self {
        case .latestCheck:
            ["Last recorded check", "Последняя запись проверки", "Última comprobación", "Dernier contrôle", "Letzte Prüfung", "最近检查", "直近の確認", "마지막 확인", "Última verificação", "آخر فحص"]
        case .anyCheck:
            ["All", "Все", "Todas", "Tous", "Alle", "全部", "すべて", "모두", "Todas", "الكل"]
        case .checkPassed:
            ["Passed", "Пройдена", "Superada", "Réussi", "Bestanden", "通过", "合格", "통과", "Aprovada", "ناجح"]
        case .checkFailed:
            ["Failed", "Не пройдена", "Fallida", "Échec", "Fehlgeschlagen", "失败", "不合格", "실패", "Falhou", "فشل"]
        case .inconclusiveCheck:
            ["Inconclusive", "Нет однозначного результата", "No concluyente", "Non concluant", "Unklar", "无定论", "判定不能", "불확실", "Inconclusiva", "غير حاسم"]
        case .noCheck:
            ["No checks recorded", "Проверок нет", "Sin registros", "Aucun contrôle", "Keine Prüfung", "无检查记录", "記録なし", "기록 없음", "Sem registros", "لا توجد فحوص"]
        case .requestCard:
            ["Request context", "Контекст запроса", "Contexto de solicitud", "Contexte de la demande", "Anfragekontext", "请求上下文", "リクエストの内容", "요청 컨텍스트", "Contexto do pedido", "سياق الطلب"]
        case .input:
            ["Request", "Запрос", "Solicitud", "Demande", "Anfrage", "请求", "リクエスト", "요청", "Pedido", "الطلب"]
        case .notes:
            ["Task memory", "Память задачи", "Memoria", "Mémoire", "Aufgabenspeicher", "任务记忆", "タスクメモ", "작업 메모", "Memória", "ذاكرة المهمة"]
        case .timeline:
            ["Timeline", "Хронология", "Cronología", "Chronologie", "Zeitverlauf", "时间线", "時系列", "시간순", "Cronologia", "التسلسل الزمني"]
        case .verification:
            ["Review", "Проверка", "Revisión", "Vérification", "Prüfung", "核验", "検証", "검토", "Verificação", "المراجعة"]
        case .record:
            ["Add a note", "Добавить запись", "Añadir nota", "Ajouter une note", "Notiz erstellen", "添加记录", "記録を追加", "기록 추가", "Adicionar nota", "إضافة ملاحظة"]
        case .save:
            ["Save note", "Сохранить запись", "Guardar nota", "Enregistrer", "Notiz speichern", "保存记录", "記録を保存", "기록 저장", "Guardar nota", "حفظ الملاحظة"]
        case .details:
            ["Observation and source", "Наблюдение и источник", "Observación y fuente", "Observation et source", "Beobachtung und Quelle", "观察结果和来源", "観察結果と出典", "관찰 및 출처", "Observação e fonte", "الملاحظة والمصدر"]
        case .request:
            ["User request", "Просьба пользователя", "Petición del usuario", "Demande de l’utilisateur", "Nutzeranfrage", "用户请求", "ユーザーの依頼", "사용자 요청", "Pedido do utilizador", "طلب المستخدم"]
        case .statement:
            ["Model response · unverified", "Ответ модели · не проверен", "Respuesta sin verificar", "Réponse non vérifiée", "Ungeprüfte Modellantwort", "模型回复 · 未验证", "モデルの回答・未検証", "모델 답변 · 미확인", "Resposta por verificar", "رد النموذج غير مثبت"]
        case .assistantRow:
            ["Assistant row ID", "ID строки ассистента", "ID de fila del asistente", "ID de ligne de l’assistant", "Assistenten-Zeilen-ID", "助手记录行 ID", "アシスタント行 ID", "어시스턴트 행 ID", "ID da linha do assistente", "معرّف صف المساعد"]
        case .journalIncomplete:
            ["File records may be incomplete for this request", "Записи о файлах для этого запроса могут быть неполными", "Los registros de archivos de esta solicitud pueden estar incompletos", "Les enregistrements de fichiers de cette demande peuvent être incomplets", "Die Dateiaufzeichnungen für diese Anfrage können unvollständig sein", "此请求的文件记录可能不完整", "このリクエストのファイル記録は不完全な可能性があります", "이 요청의 파일 기록이 불완전할 수 있습니다", "Os registos de ficheiros deste pedido podem estar incompletos", "قد تكون سجلات الملفات لهذا الطلب غير مكتملة"]
        case .usageUnknown:
            ["No usable provider usage recorded", "Нет пригодных записанных данных провайдера", "No hay datos de uso válidos del proveedor", "Aucune donnée d’utilisation exploitable du fournisseur", "Keine verwertbaren Anbieter-Nutzungsdaten", "没有可用的提供商用量记录", "利用可能なプロバイダー使用量の記録なし", "사용 가능한 공급자 사용량 기록 없음", "Sem dados de utilização válidos do fornecedor", "لا توجد بيانات استخدام مسجلة صالحة من المزوّد"]
        case .interrupted:
            ["Interrupted reply", "Прерванный ответ", "Respuesta interrumpida", "Réponse interrompue", "Unterbrochene Antwort", "回复中断", "中断された回答", "중단된 답변", "Resposta interrompida", "رد متقطع"]
        case .requirement:
            ["Requirement", "Требование", "Requisito", "Exigence", "Anforderung", "要求", "要件", "요구 사항", "Requisito", "متطلب"]
        case .constraint:
            ["Constraint", "Ограничение", "Restricción", "Contrainte", "Vorgabe", "限制", "制約", "제약", "Restrição", "قيد"]
        case .decision:
            ["Accepted decision", "Принятое решение", "Decisión aceptada", "Décision acceptée", "Beschluss", "已采纳的决定", "採用された決定", "승인된 결정", "Decisão aceite", "قرار معتمد"]
        case .wait:
            ["Waiting · reason", "Ожидание · причина", "Espera · motivo", "Attente · motif", "Wartezeit · Grund", "等待原因", "待機の理由", "대기 사유", "Espera · motivo", "سبب الانتظار"]
        case .observed:
            ["Verified by user", "Проверено пользователем", "Verificado por el usuario", "Vérifié par l’utilisateur", "Vom Nutzer bestätigt", "用户已核实", "ユーザーが確認済み", "사용자가 확인함", "Verificado pelo utilizador", "أكّده المستخدم"]
        case .failed:
            ["User check failed", "Проверка пользователя не прошла", "Error en la verificación del usuario", "Échec constaté par l’utilisateur", "Nutzerprüfung fehlgeschlagen", "用户验证失败", "ユーザー確認で不合格", "사용자 확인 실패", "Verificação falhou", "فشل تحقق المستخدم"]
        case .withdrawn:
            ["Withdrawn", "Отозвано", "Retirado", "Retiré", "Zurückgezogen", "已撤销", "撤回済み", "철회됨", "Retirado", "تم سحبه"]
        case .unknown:
            ["Not recorded", "Нет данных", "Sin datos", "Non renseigné", "Nicht erfasst", "无记录", "記録なし", "기록 없음", "Sem registo", "غير مسجّل"]
        case .unverified:
            ["Insufficient evidence", "Недостаточно данных", "Evidencia insuficiente", "Preuves insuffisantes", "Belege fehlen", "证据不足", "証拠不足", "근거 부족", "Provas insuficientes", "أدلة غير كافية"]
        case .selected:
            ["Selected materials", "Выбранные материалы", "Materiales seleccionados", "Éléments retenus", "Ausgewählte Inhalte", "所选资料", "選択した資料", "선택 자료", "Materiais selecionados", "المواد المختارة"]
        case .unchanged:
            ["Unchanged", "Без изменений", "Sin cambios", "Inchangé", "Unverändert", "无更改", "変更なし", "변경 없음", "Sem alterações", "دون تغيير"]
        case .changed:
            ["Updated", "Обновлено", "Actualizado", "Modifié", "Aktualisiert", "已更新", "更新済み", "업데이트됨", "Atualizado", "تم تحديثه"]
        case .added:
            ["New", "Новое", "Nuevo", "Nouveau", "Neu", "新增", "新規", "신규", "Novo", "جديد"]
        case .missing:
            ["No longer included", "Больше не входит", "Ya no incluido", "Écarté", "Nicht mehr enthalten", "已移除", "対象外", "제외됨", "Já não incluído", "لم يعد مدرجًا"]
        case .omitted:
            ["Omitted", "Пропущено", "Omitidos", "Omis", "Ausgelassen", "已省略", "省略", "생략됨", "Omitidos", "محذوف"]
        case .preparationTime:
            ["Local preparation observation (UTC)", "Записанное наблюдение локальной подготовки (UTC)", "Observación de la preparación local (UTC)", "Observation de la préparation locale (UTC)", "Beobachtung der lokalen Vorbereitung (UTC)", "本地准备观察记录（UTC）", "ローカル準備の観測時刻（UTC）", "로컬 준비 관찰 기록(UTC)", "Observação da preparação local (UTC)", "ملاحظة التحضير المحلي (UTC)"]
        case .preparationOmissions:
            ["Recorded omissions during preparation (not total materials)", "Пропуски, записанные при подготовке (не общее число материалов)", "Omisiones registradas en la preparación (no es el total de materiales)", "Omissions enregistrées lors de la préparation (pas le total des éléments)", "Bei der Vorbereitung erfasste Auslassungen (nicht die Gesamtzahl der Materialien)", "准备阶段记录的省略项（并非材料总数）", "準備時に記録された省略数（全資料数ではない）", "준비 중 기록된 누락 수(전체 자료 수 아님)", "Omissões registadas na preparação (não o total de materiais)", "الاستبعادات المسجلة أثناء التحضير (ليست إجمالي المواد)"]
        case .source:
            ["Source", "Источник", "Fuente", "Source", "Quelle", "来源", "出典", "출처", "Fonte", "المصدر"]
        case .author:
            ["Executor unknown", "Исполнитель не установлен", "Ejecutor desconocido", "Exécutant inconnu", "Ausführender unbekannt", "执行者未知", "実行者不明", "실행자 미상", "Executor desconhecido", "المنفذ غير معروف"]
        case .captured:
            ["Recorded", "Записано", "Registrado", "Enregistré", "Erfasst", "已记录", "記録日時", "기록됨", "Registado", "مسجّل"]
        case .current:
            ["Selected during local request preparation", "Выбрано при локальной подготовке запроса", "Seleccionado durante la preparación local de la solicitud", "Sélectionné lors de la préparation locale de la demande", "Bei der lokalen Anfragevorbereitung ausgewählt", "本地请求准备期间选取", "ローカルリクエスト準備時に選択", "로컬 요청 준비 중 선택됨", "Selecionado durante a preparação local do pedido", "تم الاختيار أثناء التحضير المحلي للطلب"]
        case .local:
            ["Local user", "Пользователь", "Usuario local", "Utilisateur local", "Lokaler Nutzer", "本地用户", "ローカルユーザー", "로컬 사용자", "Utilizador local", "المستخدم المحلي"]
        case .files:
            ["File changes", "Изменения файлов", "Cambios en archivos", "Fichiers modifiés", "Dateiänderungen", "文件变更", "変更ファイル", "파일 변경", "Alterações nos ficheiros", "تعديلات الملفات"]
        case .see:
            ["View source", "К источнику", "Ver fuente", "Voir la source", "Quelle anzeigen", "查看来源", "出典を見る", "출처 보기", "Ver fonte", "عرض المصدر"]
        case .waiting:
            ["Time between records", "Интервал между записями", "Intervalo entre registros", "Intervalle entre relevés", "Abstand zwischen Einträgen", "记录间隔", "記録の間隔", "기록 간 간격", "Intervalo entre registos", "المدة بين السجلات"]
        case .issue:
            ["Could not save this note", "Не удалось сохранить запись", "No se pudo guardar", "Enregistrement impossible", "Speichern fehlgeschlagen", "无法保存", "保存できませんでした", "저장 실패", "Falha ao guardar", "تعذّر الحفظ"]
        case .retained:
            ["Decisions, constraints and checks can inform later requests in this chat. Record only what you verified.", "Решения, ограничения и проверки могут войти в следующие запросы чата. Указывайте только проверенные наблюдения.", "Las decisiones, restricciones y comprobaciones pueden usarse en próximas solicitudes. Anota solo observaciones verificadas.", "Les décisions, contraintes et contrôles pourront servir aux demandes suivantes. Notez les observations vérifiées.", "Beschlüsse, Vorgaben und Prüfungen können in spätere Anfragen einfließen. Nur geprüfte Beobachtungen festhalten.", "决定、限制和核验结果可能用于本聊天的后续请求。请仅记录已核实的观察结果。", "決定、制約、検証結果はこのチャットの次の依頼に使われます。確認した内容のみ記録してください。", "결정, 제약 및 확인 내용은 이후 요청에 포함될 수 있습니다. 검증한 사실만 기록하세요.", "Decisões, restrições e verificações podem entrar nos próximos pedidos. Registe apenas observações verificadas.", "قد تُستخدم القرارات والقيود ونتائج الفحص في الطلبات التالية. سجّل ملاحظاتك المؤكدة فقط."]
        case .model:
            ["Configured model", "Выбранная модель", "Modelo configurado", "Modèle configuré", "Gewähltes Modell", "配置的模型", "設定モデル", "설정된 모델", "Modelo configurado", "النموذج المحدد"]
        case .hint:
            ["One line, up to 320 characters. Leave out secrets.", "Одна строка до 320 символов. Без секретов.", "Una línea de hasta 320 caracteres sin secretos.", "Une ligne de 320 caractères maximum, sans secrets.", "Eine Zeile mit bis zu 320 Zeichen, ohne Geheimnisse.", "限一行，最多 320 个字符，不含敏感信息。", "1 行 320 文字以内。機密情報は入力しないでください。", "민감한 정보 없이 한 줄로 최대 320자.", "Uma linha até 320 caracteres, sem segredos.", "سطر واحد حتى 320 حرفًا دون أسرار."]
        case .summary:
            ["Task state", "Состояние задачи", "Estado de la tarea", "État de la tâche", "Aufgabenstand", "任务状态", "タスクの状態", "작업 상태", "Estado da tarefa", "حالة المهمة"]
        case .memory:
            ["Project memory", "Память проекта", "Memoria del proyecto", "Mémoire du projet", "Projektspeicher", "项目记忆", "プロジェクトのメモ", "프로젝트 메모", "Memória do projeto", "ذاكرة المشروع"]
        case .attachment:
            ["Attached files", "Приложенные файлы", "Archivos adjuntos", "Pièces jointes", "Anhänge", "附件", "添付ファイル", "첨부 파일", "Ficheiros anexos", "المرفقات"]
        case .instructions:
            ["Task instructions", "Инструкции задачи", "Instrucciones", "Instructions", "Anweisungen", "任务说明", "タスクの指示", "작업 지침", "Instruções", "تعليمات المهمة"]
        case .graph:
            ["Code graph", "Граф кода", "Grafo de código", "Graphe du code", "Codegraph", "代码图", "コードグラフ", "코드 그래프", "Grafo do código", "رسم الشفرة"]
        case .dependencies:
            ["Dependencies", "Зависимости", "Dependencias", "Dépendances", "Abhängigkeiten", "依赖项", "依存関係", "종속 항목", "Dependências", "التبعيات"]
        case .rules:
            ["Project rules", "Правила проекта", "Reglas del proyecto", "Règles du projet", "Projektregeln", "项目规则", "プロジェクトルール", "프로젝트 규칙", "Regras do projeto", "قواعد المشروع"]
        case .data:
            ["Details", "Сведения", "Detalles", "Détails", "Details", "详情", "詳細", "세부 정보", "Detalhes", "تفاصيل"]
        case .goal:
            ["Current goal", "Текущая цель", "Objetivo actual", "Objectif actuel", "Aktuelles Ziel", "当前目标", "現在の目標", "현재 목표", "Objetivo atual", "الهدف الحالي"]
        case .queryPlan:
            ["Query plan", "План запроса", "Plan de consulta", "Plan de requête", "Abfrageplan", "查询计划", "クエリ計画", "쿼리 계획", "Plano de consulta", "خطة الاستعلام"]
        case .questions:
            ["Planner questions", "Вопросы внутренней модели", "Preguntas del planificador", "Questions du planificateur", "Fragen des Planers", "规划器问题", "プランナーの質問", "계획 도구 질문", "Perguntas do planeador", "أسئلة المخطط"]
        case .terminals:
            ["Background terminals", "Фоновые терминалы", "Terminales en segundo plano", "Terminaux en arrière-plan", "Hintergrundterminals", "后台终端", "バックグラウンド端末", "백그라운드 터미널", "Terminais em segundo plano", "الطرفيات الخلفية"]
        case .criteria:
            ["Acceptance criteria", "Критерии приёмки", "Criterios de aceptación", "Critères d’acceptation", "Abnahmekriterien", "验收标准", "受け入れ基準", "인수 기준", "Critérios de aceitação", "معايير القبول"]
        case .readings:
            ["File reads", "Чтение файлов", "Lectura de archivos", "Lecture de fichiers", "Gelesene Dateien", "文件读取", "ファイル読み取り", "파일 읽기", "Leitura de ficheiros", "قراءة الملفات"]
        case .useGuide:
            ["Use local guide", "Включить справку", "Usar guía local", "Utiliser le guide local", "Lokale Hilfe nutzen", "使用本地指南", "ローカルガイドを使用", "로컬 가이드 사용", "Usar guia local", "استخدام الدليل المحلي"]
        case .relatedGuides:
            ["Related guides", "Подходящие руководства", "Guías relacionadas", "Guides associés", "Passende Anleitungen", "相关指南", "関連ガイド", "관련 가이드", "Guias relacionados", "أدلة ذات صلة"]
        case .excludedGuide:
            ["Excluded by user", "Исключено пользователем", "Excluida por el usuario", "Exclu par l’utilisateur", "Vom Nutzer ausgeschlossen", "用户已排除", "ユーザーが除外", "사용자가 제외함", "Excluído pelo utilizador", "استبعده المستخدم"]
        case .includedGuide:
            ["Editorial note in prepared input", "Редакционная заметка в подготовленном запросе", "Nota editorial en la entrada preparada", "Note éditoriale dans la requête préparée", "Redaktioneller Hinweis in der vorbereiteten Eingabe", "预备输入中的编辑说明", "準備済み入力の編集メモ", "준비된 입력의 편집 메모", "Nota editorial na entrada preparada", "ملاحظة تحريرية في الإدخال المُعدّ"]
        case .matchingGuide:
            ["Task and stack match", "Совпали задача и стек", "Coinciden tarea y tecnología", "Tâche et pile correspondantes", "Aufgabe und Stack stimmen überein", "任务和技术栈匹配", "タスクと技術が一致", "작업 및 기술 일치", "Tarefa e tecnologia correspondem", "تطابق المهمة والتقنية"]
        case .localOnly:
            ["Local suggestion only", "Только локальная подсказка", "Solo sugerencia local", "Suggestion locale uniquement", "Nur lokaler Vorschlag", "仅本地建议", "ローカル候補のみ", "로컬 제안만", "Apenas sugestão local", "اقتراح محلي فقط"]
        case .stackUnknown:
            ["Compatibility unverified", "Совместимость не проверена", "Compatibilidad sin verificar", "Compatibilité non vérifiée", "Kompatibilität ungeprüft", "兼容性未验证", "互換性未確認", "호환성 미확인", "Compatibilidade por verificar", "لم يتم التحقق من التوافق"]
        case .diagnostics:
            ["LSP diagnostics", "Диагностика LSP", "Diagnósticos LSP", "Diagnostics LSP", "LSP-Diagnose", "LSP 诊断", "LSP 診断", "LSP 진단", "Diagnóstico LSP", "تشخيص LSP"]
        case .recheck:
            ["Check again", "Проверить снова", "Comprobar de nuevo", "Revérifier", "Erneut prüfen", "重新检查", "再確認", "다시 확인", "Verificar novamente", "إعادة الفحص"]
        }
    }

    /// - Input: typed observation kind.
    /// - Output: localized source or action.
    /// - What: keep independent human observations separate from model text.
    /// - Dependencies: PointTaskEvent.
    package static func event(_ kind: PointTaskEvent.Kind, language: AppLanguage = LocalizationRuntime.currentLanguage) -> String {
        switch kind {
        case .request: request.localized(language)
        case .statement: statement.localized(language)
        case .interrupted: interrupted.localized(language)
        case .requirement: requirement.localized(language)
        case .constraint: constraint.localized(language)
        case .decision: decision.localized(language)
        case .wait: wait.localized(language)
        case .observed: observed.localized(language)
        case .failed: failed.localized(language)
        case .withdrawn: withdrawn.localized(language)
        }
    }

    /// - Input: section title from the compiler.
    /// - Output: localized titles for known sections and the original name for files.
    /// - What: never translate user-supplied paths or inline material.
    /// - Dependencies: ContextSection.
    package static func title(_ name: String, language: AppLanguage = LocalizationRuntime.currentLanguage) -> String {
        switch name {
        case "Состояние задачи": summary.localized(language)
        case "Память проекта": memory.localized(language)
        case "Приложенные файлы": attachment.localized(language)
        case "Инструкции задачи": instructions.localized(language)
        case "Правила проекта": rules.localized(language)
        case "План запроса": queryPlan.localized(language)
        case "Вопросы внутренней модели": questions.localized(language)
        case "Фоновые терминалы": terminals.localized(language)
        case "Критерии приёмки": criteria.localized(language)
        case "Чтение файлов": readings.localized(language)
        case "Диагностика LSP (источник: языковой сервер)": diagnostics.localized(language)
        case ContextSection.codeGraphTitle: graph.localized(language)
        case ContextSection.impactTitle: dependencies.localized(language)
        case let file where file.hasSuffix(" — зависимость"):
            String(file.dropLast(" — зависимость".count)) + " · " + dependencies.localized(language)
        default: name
        }
    }
}
