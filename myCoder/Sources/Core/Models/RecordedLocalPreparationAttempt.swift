import Foundation

/// One local assistant preparation observation. It does not identify a
/// physical provider request, context shift or completed response.
package struct RecordedLocalPreparationAttempt: Codable, Hashable, Sendable {
    package enum Kind: String, Codable, Hashable, Sendable {
        case initial, busyRetry
    }

    package let ordinal: Int
    package let kind: Kind
    package let observedAt: Date
    /// Independently observed sends within this preparation. An old row or
    /// missing wire observation cannot produce an inferred API attempt.
    package private(set) var apiAttempts: [RecordedAPIAttempt]?

    /// - Input: actual existing local preparation ordinal, type and time.
    /// - Output: bounded observation or nil; no guessed attempt identity.
    /// - What: #1 is initial; #2…4 are possible busy-session preparations.
    /// - Dependencies: Date and the current passive evidence limit.
    package init?(ordinal: Int, kind: Kind, observedAt: Date) {
        guard (kind == .initial ? ordinal == 1 : (2...4).contains(ordinal)),
              (-62_135_596_800.0...253_402_300_799.0).contains(observedAt.timeIntervalSince1970) else { return nil }
        self.ordinal = ordinal
        self.kind = kind
        self.observedAt = observedAt
    }

    private enum CodingKeys: String, CodingKey {
        case ordinal, kind, observedAt, apiAttempts
    }

    /// - Input: validated recent wire observations for this exact local attempt.
    /// - Output: updated copy or the original evidence if the new list is invalid.
    /// - What: keep preparation ordinals separate from actual HTTP dispatches.
    /// - Dependencies: RecordedAPIAttempt and its bounded evidence rules.
    package func recording(_ entries: [RecordedAPIAttempt]) -> Self {
        guard RecordedAPIAttempt.valid(entries) else { return self }
        var result = self
        result.apiAttempts = entries
        return result
    }

    package init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let ordinal = try values.decode(Int.self, forKey: .ordinal)
        let kind = try values.decode(Kind.self, forKey: .kind)
        let observed = try values.decode(Date.self, forKey: .observedAt)
        guard let valid = Self(ordinal: ordinal, kind: kind, observedAt: observed) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Invalid recorded local preparation observation"))
        }
        self = valid
        if values.contains(.apiAttempts) {
            do {
                var list = try values.nestedUnkeyedContainer(forKey: .apiAttempts)
                var entries: [RecordedAPIAttempt] = []
                while !list.isAtEnd {
                    guard entries.count < RecordedAPIAttempt.historyLimit else { return }
                    entries.append(try list.decode(RecordedAPIAttempt.self))
                }
                if RecordedAPIAttempt.valid(entries) { apiAttempts = entries }
            } catch {
                // Damaged optional telemetry cannot invalidate the local preparation.
                apiAttempts = nil
            }
        }
    }
}

/// Bounded ordered observations on the same saved physical assistant row.
/// Missing earlier observations remain missing; neither a default first try
/// nor a later successful response reconstructs an unrecorded attempt.
package struct RecordedLocalPreparationAttempts: Codable, Hashable, Sendable {
    package let observations: [RecordedLocalPreparationAttempt]

    /// - Input: the actually observed, already bounded preparation list.
    /// - Output: valid preserved order or nil.
    /// - What: rejects duplicate/reordered evidence and never fills gaps.
    /// - Dependencies: immutable attempt fields.
    package init?(_ observations: [RecordedLocalPreparationAttempt]) {
        guard (1...4).contains(observations.count),
              zip(observations, observations.dropFirst()).allSatisfy({ $0.ordinal < $1.ordinal }) else { return nil }
        self.observations = observations
    }

    /// - Input: one freshly observed later local preparation.
    /// - Output: appended valid evidence, or original unchanged.
    /// - What: duplicates and invalid order cannot rewrite previous observations.
    /// - Dependencies: bounded list initializer.
    package func appending(_ attempt: RecordedLocalPreparationAttempt) -> Self {
        Self(observations + [attempt]) ?? self
    }

    package init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var observations: [RecordedLocalPreparationAttempt] = []
        while !container.isAtEnd {
            guard observations.count < 4 else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                    debugDescription: "Oversized recorded local preparation sequence"))
            }
            observations.append(try container.decode(RecordedLocalPreparationAttempt.self))
        }
        guard let valid = Self(observations) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Invalid recorded local preparation sequence"))
        }
        self = valid
    }

    /// - Input: the already validated bounded observations and encoder.
    /// - Output: the recorded unkeyed list only.
    /// - What: serialize no turn lease, owner, request or inferred attempt.
    /// - Dependencies: Codable and exact observation fields.
    package func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        for attempt in observations { try container.encode(attempt) }
    }
}

package struct RecordedLocalPreparationLabels {
    package let heading: String
    package let details: [String]
    package let limitation: String

    /// - Input: already recorded row evidence and explicit display language.
    /// - Output: only observed ordinals/types/time and an explicit unknown limit.
    /// - What: no physical call, shift, retry receipt, success or inferred history.
    /// - Dependencies: exact recorded UTC formatting.
    package init(attempts: RecordedLocalPreparationAttempts?, language: AppLanguage) {
        let text = Self.copy(language)
        heading = text.heading
        details = attempts?.observations.map { attempt in
            let label = attempt.kind == .initial ? text.initial : text.retry
            let time = MessageSendMetadataDisplay(sentAt: attempt.observedAt).utcTime
                ?? AppLocalization.string(.locSendParameterNotRecorded, language: language)
            return "\(label) #\(attempt.ordinal) · \(time) (UTC)"
        } ?? [text.unknown]
        limitation = text.limitation
    }

    /// - Input: explicit existing interface language.
    /// - Output: precise local-preparation and unknown-limit strings.
    /// - What: never relabel a local observation as a provider attempt.
    /// - Dependencies: complete supported AppLanguage switch.
    private static func copy(_ language: AppLanguage) ->
        (heading: String, initial: String, retry: String, unknown: String, limitation: String) {
        switch language {
        case .english:
            ("Recorded local preparations", "Initial preparation", "Busy-session retry preparation", "No local preparation observation recorded",
             "These are observed local preparations only. Physical provider attempts, shift IDs and results are not established.")
        case .russian:
            ("Записанная локальная подготовка", "Первичная подготовка", "Подготовка повтора занятой сессии", "Нет записанных наблюдений локальной подготовки",
             "Это только наблюдения локальной подготовки. Физические попытки провайдера, ID смен и результаты не подтверждены.")
        case .spanish:
            ("Preparaciones locales registradas", "Preparación inicial", "Preparación de reintento de sesión ocupada", "No consta una preparación local",
             "Solo son preparaciones locales observadas. No constan intentos del proveedor, ID de fase ni resultados.")
        case .french:
            ("Préparations locales enregistrées", "Préparation initiale", "Préparation de nouvelle tentative (session occupée)", "Aucune préparation locale enregistrée",
             "Seule la préparation locale a été observée. Ni tentative du fournisseur, ni identifiant de phase, ni résultat établis.")
        case .german:
            ("Erfasste lokale Vorbereitungen", "Erste Vorbereitung", "Vorbereitung einer Wiederholung bei belegter Sitzung", "Keine lokale Vorbereitung erfasst",
             "Nur lokale Vorbereitungen wurden beobachtet. Anbieterversuche, Phasen-IDs und Ergebnisse sind nicht belegt.")
        case .chineseSimplified:
            ("已记录的本地准备", "首次准备", "会话忙碌重试准备", "未记录本地准备",
             "仅记录本地准备，不证明供应商实际尝试、阶段 ID 或结果。")
        case .japanese:
            ("記録されたローカル準備", "初回準備", "ビジーセッション再試行の準備", "ローカル準備の記録なし",
             "ローカル準備の観測のみであり、プロバイダーの実際の試行、フェーズ ID、結果は確認されていません。")
        case .korean:
            ("기록된 로컬 준비", "첫 준비", "사용 중인 세션의 재시도 준비", "기록된 로컬 준비 없음",
             "관찰된 로컬 준비일 뿐입니다. 제공자의 실제 시도, 단계 ID 또는 결과는 확인되지 않았습니다.")
        case .portuguese:
            ("Preparações locais registadas", "Preparação inicial", "Preparação de nova tentativa de sessão ocupada", "Sem preparação local registada",
             "Só se observaram preparações locais. Não estão comprovadas tentativas do fornecedor, ID de fase ou resultados.")
        case .arabic:
            ("عمليات التحضير المحلي المسجلة", "التحضير الأولي", "تحضير إعادة المحاولة للجلسة المشغولة", "لا توجد ملاحظة تحضير محلي مسجلة",
             "هذه ملاحظات تحضير محلي فقط. لم تثبت محاولات المزوّد الفعلية أو معرفات المراحل أو النتائج.")
        }
    }
}
