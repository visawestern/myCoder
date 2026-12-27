import Foundation

/// Read-only fact of one owned context collection entry. Not a request or
/// provider receipt and not evidence that subsequent stages completed.
package struct RecordedContextCollectionFact: Codable, Hashable, Sendable {
    package let modeRaw: String
    package let enteredPointCollection: Bool
    package let observedAt: Date

    /// - Input: effective mode used by the existing collection decision, its branch and timestamp.
    /// - Output: immutable observation for the user message's saved metadata.
    /// - What: never supplies a request, executable intent or default for absent history.
    /// - Dependencies: ContextMode and Date.
    package init(mode: ContextMode, enteredPointCollection: Bool, observedAt: Date) {
        modeRaw = mode.rawValue
        self.enteredPointCollection = enteredPointCollection
        self.observedAt = observedAt
    }
}

/// Explicit local display of a stored observation. The mode can be unknown
/// on a record from a different version; no current setting is consulted.
package struct RecordedContextCollectionLabels: Equatable {
    package let details: String
    package let limitation: String

    /// - Input: already stored observation and explicit interface language.
    /// - Output: recorded mode, branch and UTC time plus the proof limitation.
    /// - What: no inference of mode from the current session or of execution from entry.
    /// - Dependencies: existing mode labels and exact recorded-time formatting.
    package init(fact: RecordedContextCollectionFact, language: AppLanguage) {
        let copy = Self.copy(language)
        let mode: String
        switch ContextMode(rawValue: fact.modeRaw) {
        case .normal: mode = AppLocalization.string(.locContextModeNormal, language: language)
        case .pointContext: mode = AppLocalization.string(.locPointContext, language: language)
        case .orchestrator: mode = AppLocalization.string(.locContextModeOrchestrator, language: language)
        case nil: mode = copy.unknownMode
        }
        let time = MessageSendMetadataDisplay(sentAt: fact.observedAt).utcTime
            ?? AppLocalization.string(.locSendParameterNotRecorded, language: language)
        details = "\(copy.heading): \(mode) · \(fact.enteredPointCollection ? copy.entered : copy.notEntered) · \(time) (UTC)"
        limitation = copy.limitation
    }

    /// - Input: explicit supported display language.
    /// - Output: literal labels for collection entry, not execution status.
    /// - What: distinguishes a skipped branch from absent historical fields.
    /// - Dependencies: complete AppLanguage switch.
    private static func copy(_ language: AppLanguage) ->
        (heading: String, entered: String, notEntered: String, unknownMode: String, limitation: String) {
        switch language {
        case .english:
            ("Recorded mode at collection entry", "Point collection entered", "Point collection not entered", "Unknown recorded mode",
             "This is only the observed collection decision. No shift ID, retry attempt, provider call or result is established.")
        case .russian:
            ("Записанный режим при входе в сбор контекста", "Вход в точечный сбор", "Без входа в точечный сбор", "Записанный режим неизвестен",
             "Это только наблюдение решения о сборе. ID смены, попытка повтора, вызов поставщика и результат не подтверждены.")
        case .spanish:
            ("Modo registrado al iniciar la recopilación", "Se entró en la recopilación puntual", "No se entró en la recopilación puntual", "Modo registrado desconocido",
             "Solo se observó la decisión de recopilar. No constan el ID de fase, el intento, la llamada al proveedor ni el resultado.")
        case .french:
            ("Mode enregistré au début de la collecte", "Collecte ciblée engagée", "Collecte ciblée non engagée", "Mode enregistré inconnu",
             "Seule la décision de collecte a été observée. Ni identifiant de phase, ni tentative, ni appel du fournisseur, ni résultat établis.")
        case .german:
            ("Erfasster Modus beim Beginn der Sammlung", "Gezielte Sammlung begonnen", "Gezielte Sammlung nicht begonnen", "Unbekannter erfasster Modus",
             "Nur die Sammlungsentscheidung wurde beobachtet. Phasen-ID, Versuch, Anbieteraufruf und Ergebnis sind nicht belegt.")
        case .chineseSimplified:
            ("收集入口记录的模式", "进入定点上下文收集", "未进入定点上下文收集", "记录的模式未知",
             "这里只记录收集决策，不证明阶段 ID、重试、供应商调用或结果。")
        case .japanese:
            ("収集開始時に記録されたモード", "対象コンテキストの収集に進んだ", "対象コンテキストの収集に進まなかった", "記録されたモードは不明",
             "観測されたのは収集の判断のみ。フェーズ ID、再試行、プロバイダー呼び出し、結果は確認されていません。")
        case .korean:
            ("수집 시작 시 기록된 모드", "지점 컨텍스트 수집 진입", "지점 컨텍스트 수집 미진입", "기록된 모드를 알 수 없음",
             "수집 결정만 관찰했습니다. 단계 ID, 재시도, 제공자 호출 또는 결과는 확인되지 않았습니다.")
        case .portuguese:
            ("Modo registado no início da recolha", "Recolha pontual iniciada", "Recolha pontual não iniciada", "Modo registado desconhecido",
             "Só se observou a decisão de recolha. Não estão comprovados o ID da fase, a tentativa, a chamada ao fornecedor nem o resultado.")
        case .arabic:
            ("الوضع المسجل عند بدء الجمع", "تم الدخول في جمع السياق المحدد", "لم يتم الدخول في جمع السياق المحدد", "الوضع المسجل غير معروف",
             "هذه ملاحظة لقرار الجمع فقط. لم يثبت معرّف المرحلة أو المحاولة أو استدعاء المزوّد أو النتيجة.")
        }
    }
}
