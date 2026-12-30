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

    /// - Input: one generated assembly-stage line and the view language.
    /// - Output: localized label, preserving any literal detail suffix.
    /// - What: translate an exact host label only, never user material or diagnostics.
    /// - Dependencies: AppLanguage.
    package static func stage(_ value: String, language: AppLanguage) -> String {
        guard language != .russian else { return value }
        if let separator = value.range(of: " · ") {
            let title = String(value[..<separator.lowerBound])
            if progressKeys.contains(title) { return stageLabel(title, language) + value[separator.lowerBound...] }
        }
        let projectPrefix = "Фиксирую запрос, историю чата и границы проекта: "
        if value.hasPrefix(projectPrefix) {
            return stageLabel(projectPrefix, language) + value.dropFirst(projectPrefix.count)
        }
        if let finished = completedStage(value, language: language) { return finished }
        return progressKeys.contains(value) ? stageLabel(value, language) : value
    }

    /// - Input: an exact generated stage title.
    /// - Output: localized title, or the original unknown text.
    /// - What: presentation only; saved title and journal identity remain unchanged.
    /// - Dependencies: AppLanguage.
    package static func stageTitle(_ value: String, language: AppLanguage) -> String {
        stageTitleKeys.contains(value) ? stageLabel(value, language) : value
    }

    private static let progressKeys: Set<String> = [
        "Внутренняя модель выбирает файлы и символы", "Читаю индекс проекта",
        "Загружаю память проекта и историю задачи", "Строю граф кода: символы и связи",
        "Подбираю скиллы под запрос", "Проверяю связи и зависимости изменяемого кода",
        "Читаю выбранные файлы и собираю контекст",
        "Фиксирую запрос и историю чата (проект не открыт)", "Контекст собран без источников"
    ]
    private static let stageTitleKeys: Set<String> = [
        "Запрос и история", "Планировщик запроса", "Индекс проекта", "Память проекта", "Граф кода",
        "Скиллы", "Связи и зависимости", "Чтение файлов", "Состояние задачи", "Системная инструкция", "Итоговый пакет"
    ]

    /// - Input: possible generated completion line.
    /// - Output: localized known counts/flags, or nil for unknown diagnostics.
    /// - What: translate only the fixed completion grammar and valid exact counts.
    /// - Dependencies: AppLanguage.
    private static func completedStage(_ value: String, language: AppLanguage) -> String? {
        let prefix = "Контекст собран: "
        guard value.hasPrefix(prefix) else { return nil }
        var translated: [String] = []
        for fact in value.dropFirst(prefix.count).components(separatedBy: ", ") {
            if ["граф: да", "связи: да"].contains(fact) {
                translated.append(stageLabel(fact, language))
                continue
            }
            let pieces = fact.components(separatedBy: ": ")
            guard pieces.count == 2, let n = Int(pieces[1]), n >= 0,
                  String(n) == pieces[1], ["файлов", "память"].contains(pieces[0]) else { return nil }
            let key = pieces[0] == "файлов" ? "Файлы" : "Память"
            translated.append(label(key, language) + ": " + pieces[1])
        }
        return stageLabel(prefix, language) + translated.joined(separator: ", ")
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
        localized(key, table: labels, language: language)
    }

    /// - Input: one generated stage label key.
    /// - Output: stage-specific localized text or the original key.
    /// - What: keep stage vocabulary separate from arbitrary saved summaries.
    /// - Dependencies: AppLanguage.
    private static func stageLabel(_ key: String, _ language: AppLanguage) -> String {
        localized(key, table: stageLabels, language: language)
    }

    /// - Input: an exact localization key, its own vocabulary and language.
    /// - Output: localized value or original key.
    /// - What: use only the supplied vocabulary, never a global replacement.
    /// - Dependencies: AppLanguage.
    private static func localized(_ key: String, table: [String: Labels], language: AppLanguage) -> String {
        guard let values = table[key] else { return key }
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
    private static let stageLabels: [String: Labels] = [
        "Внутренняя модель выбирает файлы и символы": ("Internal model selecting files and symbols", "El modelo interno selecciona archivos y símbolos", "Le modèle interne sélectionne les fichiers et symboles", "Internes Modell wählt Dateien und Symbole aus", "内部模型正在选择文件和符号", "内部モデルがファイルとシンボルを選択中", "내부 모델이 파일 및 심볼 선택 중", "Modelo interno a selecionar ficheiros e símbolos", "يختار النموذج الداخلي الملفات والرموز"),
        "Читаю индекс проекта": ("Reading project index", "Leyendo el índice del proyecto", "Lecture de l’index du projet", "Projektindex wird gelesen", "正在读取项目索引", "プロジェクトのインデックスを読み込み中", "프로젝트 인덱스 읽는 중", "A ler o índice do projeto", "قراءة فهرس المشروع"),
        "Загружаю память проекта и историю задачи": ("Loading project memory and task history", "Cargando la memoria del proyecto y el historial de la tarea", "Chargement de la mémoire du projet et de l’historique de la tâche", "Projektspeicher und Aufgabenverlauf werden geladen", "正在加载项目记忆和任务历史", "プロジェクトのメモリとタスク履歴を読み込み中", "프로젝트 메모리 및 작업 기록을 불러오는 중", "A carregar a memória do projeto e o histórico da tarefa", "تحميل ذاكرة المشروع وسجل المهمة"),
        "Строю граф кода: символы и связи": ("Building code graph: symbols and relationships", "Construyendo el grafo de código: símbolos y relaciones", "Construction du graphe de code : symboles et relations", "Codegraph wird aufgebaut: Symbole und Beziehungen", "正在构建代码图：符号和关系", "コードグラフを構築中：シンボルと関係", "코드 그래프 구축 중: 심볼과 관계", "A construir o grafo de código: símbolos e relações", "بناء الرسم البياني للكود: الرموز والعلاقات"),
        "Подбираю скиллы под запрос": ("Selecting skills for the request", "Seleccionando habilidades para la solicitud", "Sélection des compétences pour la requête", "Passende Fähigkeiten werden ausgewählt", "正在为请求选择技能", "要求に合ったスキルを選択中", "요청에 맞는 스킬 선택 중", "A selecionar competências para o pedido", "اختيار المهارات المناسبة للطلب"),
        "Проверяю связи и зависимости изменяемого кода": ("Checking relationships and dependencies of the affected code", "Comprobando relaciones y dependencias del código afectado", "Vérification des relations et dépendances du code concerné", "Beziehungen und Abhängigkeiten des betroffenen Codes werden geprüft", "正在检查相关代码的关系与依赖", "対象コードの関係と依存関係を確認中", "관련 코드의 관계 및 종속성 확인 중", "A verificar as relações e dependências do código afetado", "التحقق من علاقات وتبعيات الكود المعني"),
        "Читаю выбранные файлы и собираю контекст": ("Reading selected files and assembling context", "Leyendo archivos seleccionados y preparando el contexto", "Lecture des fichiers sélectionnés et assemblage du contexte", "Ausgewählte Dateien werden gelesen und der Kontext wird aufgebaut", "正在读取选定文件并构建上下文", "選択したファイルを読み込み、コンテキストを構築中", "선택한 파일을 읽고 컨텍스트 구성 중", "A ler os ficheiros selecionados e a montar o contexto", "قراءة الملفات المحددة وتجميع السياق"),
        "Запрос и история": ("Request and history", "Solicitud e historial", "Requête et historique", "Anfrage und Verlauf", "请求和历史", "リクエストと履歴", "요청 및 기록", "Pedido e histórico", "الطلب والسجل"),
        "Планировщик запроса": ("Request planner", "Planificador de solicitudes", "Planificateur de requête", "Anfrageplaner", "请求规划器", "リクエストプランナー", "요청 플래너", "Planeador de pedidos", "مخطط الطلب"),
        "Индекс проекта": ("Project index", "Índice del proyecto", "Index du projet", "Projektindex", "项目索引", "プロジェクトのインデックス", "프로젝트 인덱스", "Índice do projeto", "فهرس المشروع"),
        "Память проекта": ("Project memory", "Memoria del proyecto", "Mémoire du projet", "Projektspeicher", "项目记忆", "プロジェクトのメモリ", "프로젝트 메모리", "Memória do projeto", "ذاكرة المشروع"),
        "Граф кода": ("Code graph", "Grafo de código", "Graphe de code", "Codegraph", "代码图", "コードグラフ", "코드 그래프", "Grafo de código", "الرسم البياني للكود"),
        "Скиллы": ("Skills", "Habilidades", "Compétences", "Fähigkeiten", "技能", "スキル", "스킬", "Competências", "المهارات"),
        "Связи и зависимости": ("Relationships and dependencies", "Relaciones y dependencias", "Relations et dépendances", "Beziehungen und Abhängigkeiten", "关系和依赖", "関係と依存関係", "관계 및 종속성", "Relações e dependências", "العلاقات والتبعيات"),
        "Чтение файлов": ("Reading files", "Lectura de archivos", "Lecture de fichiers", "Dateien lesen", "读取文件", "ファイルの読み込み", "파일 읽기", "Leitura de ficheiros", "قراءة الملفات"),
        "Состояние задачи": ("Task state", "Estado de la tarea", "État de la tâche", "Aufgabenstatus", "任务状态", "タスクの状態", "작업 상태", "Estado da tarefa", "حالة المهمة"),
        "Системная инструкция": ("System instruction", "Instrucción del sistema", "Instruction système", "Systemanweisung", "系统指令", "システム指示", "시스템 지침", "Instrução do sistema", "تعليمات النظام"),
        "Итоговый пакет": ("Final package", "Paquete final", "Paquet final", "Endgültiges Paket", "最终上下文包", "最終パッケージ", "최종 패키지", "Pacote final", "الحزمة النهائية"),
        "Фиксирую запрос и историю чата (проект не открыт)": ("Recording request and chat history (no project open)", "Registrando la solicitud y el historial (sin proyecto abierto)", "Enregistrement de la requête et de l’historique (aucun projet ouvert)", "Anfrage und Chatverlauf werden erfasst (kein Projekt geöffnet)", "正在记录请求和聊天历史（未打开项目）", "リクエストとチャット履歴を記録中（プロジェクト未選択）", "요청 및 채팅 기록을 저장 중 (열린 프로젝트 없음)", "A registar o pedido e o histórico (sem projeto aberto)", "تسجيل الطلب وسجل المحادثة (لا يوجد مشروع مفتوح)"),
        "Фиксирую запрос, историю чата и границы проекта: ": ("Recording request, chat history and project scope: ", "Registrando la solicitud, el historial y el alcance del proyecto: ", "Enregistrement de la requête, de l’historique et du périmètre du projet : ", "Anfrage, Chatverlauf und Projektbereich werden erfasst: ", "正在记录请求、聊天历史和项目范围：", "リクエスト、チャット履歴、プロジェクト範囲を記録中：", "요청, 채팅 기록 및 프로젝트 범위를 저장 중: ", "A registar o pedido, o histórico e o âmbito do projeto: ", "تسجيل الطلب وسجل المحادثة ونطاق المشروع: "),
        "Контекст собран: ": ("Context assembled: ", "Contexto preparado: ", "Contexte assemblé : ", "Kontext zusammengestellt: ", "上下文已构建：", "コンテキスト構築完了：", "컨텍스트 구성 완료: ", "Contexto montado: ", "تم تجميع السياق: "),
        "Контекст собран без источников": ("Context assembled without sources", "Contexto preparado sin fuentes", "Contexte assemblé sans sources", "Kontext ohne Quellen zusammengestellt", "已构建上下文，未包含来源", "情報源なしでコンテキストを構築", "출처 없이 컨텍스트 구성 완료", "Contexto montado sem fontes", "تم تجميع السياق دون مصادر"),
        "граф: да": ("Graph: yes", "Grafo: sí", "Graphe : oui", "Graph: ja", "代码图：是", "グラフ：あり", "그래프: 있음", "Grafo: sim", "الرسم البياني: نعم"),
        "связи: да": ("Relationships: yes", "Relaciones: sí", "Relations : oui", "Beziehungen: ja", "关系：是", "関係：あり", "관계: 있음", "Relações: sim", "العلاقات: نعم"),
    ]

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
