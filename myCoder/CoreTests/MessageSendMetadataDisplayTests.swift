import Foundation
import Testing
@testable import MyCoderCore

@Suite("Send metadata display provenance")
struct MessageSendMetadataDisplayTests {
    @Test("Metadata time is explicit UTC and never substituted for a missing or invalid date")
    func timestampIsUTC() {
        let first = MessageSendMetadataDisplay(sentAt: Date(timeIntervalSince1970: 1_704_067_200))
        let later = MessageSendMetadataDisplay(sentAt: Date(timeIntervalSince1970: 1_704_067_220))
        #expect(first.recordedDate == Date(timeIntervalSince1970: 1_704_067_200))
        #expect(first.utcTime == "2024-01-01T00:00:00Z")
        #expect(later.utcTime == "2024-01-01T00:00:20Z")
        for seconds in [300_000_000_000.0, -70_000_000_000.0, Double.infinity] {
            let invalid = MessageSendMetadataDisplay(sentAt: Date(timeIntervalSince1970: seconds))
            #expect(invalid.recordedDate == nil)
            #expect(invalid.utcTime == nil)
            #expect(invalid.timeLabel(language: .english) == "Send metadata time not recorded")
        }
    }

    @Test("Distinct recorded times within a second keep their UTC fractional precision")
    func sameSecondMetadataIsDistinct() throws {
        let inputs = [Date(timeIntervalSince1970: 1_704_067_200.125),
                      Date(timeIntervalSince1970: 1_704_067_200.875),
                      Date(timeIntervalSinceReferenceDate: 0.000125),
                      Date(timeIntervalSinceReferenceDate: 0.000875)]
        let encoded = try JSONEncoder().encode(inputs)
        let stored = try JSONDecoder().decode([Date].self, from: encoded)
        #expect(stored == inputs)
        let values = stored.map { MessageSendMetadataDisplay(sentAt: $0) }
        #expect(values.map(\.recordedDate) == stored.map { Optional($0) })
        let expected: [String?] = [
            "2024-01-01T00:00:00.125Z", "2024-01-01T00:00:00.875Z",
            "2001-01-01T00:00:00.000125Z", "2001-01-01T00:00:00.000875Z"
        ]
        #expect(values.map(\.utcTime) == expected)
        #expect(values[0].timeLabel(language: .russian)
            == "Время из метаданных отправки (UTC): 2024-01-01T00:00:00.125Z")
    }

    @Test("UTC formatting crosses the reference-second boundary without fabricated precision")
    func fractionalReferenceBoundary() {
        let inputs: [(Double, String)] = [
            (-1, "2000-12-31T23:59:59Z"),
            (-0.125, "2000-12-31T23:59:59.875Z"),
            (-0.00000025, "2000-12-31T23:59:59.99999975Z"),
            (0, "2001-01-01T00:00:00Z"),
            (0.00000025, "2001-01-01T00:00:00.00000025Z"),
            (1, "2001-01-01T00:00:01Z")
        ]
        for (seconds, expected) in inputs {
            let date = Date(timeIntervalSinceReferenceDate: seconds)
            let display = MessageSendMetadataDisplay(sentAt: date)
            #expect(display.recordedDate == date)
            #expect(display.utcTime == expected)
        }
    }

    @Test("Recorded zero and small values remain distinct from absent parameters")
    func numericParameterProvenance() throws {
        let en = AppLanguage.english
        let ru = AppLanguage.russian
        #expect(MessageSendMetadataDisplay.decimalParameter(0, language: en) == "0.0")
        #expect(MessageSendMetadataDisplay.decimalParameter(0.001, language: en) == "0.001")
        #expect(MessageSendMetadataDisplay.decimalParameter(0.867, language: en) == "0.867")
        #expect(MessageSendMetadataDisplay.decimalParameter(nil, language: en) == "Not recorded")
        #expect(MessageSendMetadataDisplay.decimalParameter(.infinity, language: en) == "Not recorded")
        #expect(MessageSendMetadataDisplay.decimalParameter(.nan, language: ru) == "Не записано")
        #expect(MessageSendMetadataDisplay.integerParameter(0, language: en) == "0")
        #expect(MessageSendMetadataDisplay.integerParameter(4096, language: en) == "4096")
        #expect(MessageSendMetadataDisplay.integerParameter(nil, language: ru) == "Не записано")
        let expected = [
            "en": "Not recorded", "ru": "Не записано", "es": "No registrado", "fr": "Non enregistré",
            "de": "Nicht erfasst", "zh": "未记录", "ja": "記録なし", "ko": "미기록",
            "pt": "Não registado", "ar": "غير مسجل",
        ]
        var seen = Set<String>()
        for language in AppLanguage.allCases {
            let code = String(try #require(language.localeIdentifier.split(separator: "_").first))
            let absent = try #require(expected[code])
            #expect(seen.insert(code).inserted)
            #expect(MessageSendMetadataDisplay.decimalParameter(nil, language: language) == absent)
            #expect(MessageSendMetadataDisplay.integerParameter(nil, language: language) == absent)
        }
        #expect(seen == Set(expected.keys))
    }

    @Test("Absent, recorded blank and literal textual parameters remain distinct")
    func textualParameterProvenance() throws {
        let expected: [(AppLanguage, String, String)] = [
            (.english, "Not recorded", "Recorded blank value"),
            (.russian, "Не записано", "Записано пустое значение"),
            (.spanish, "No registrado", "Valor vacío registrado"),
            (.french, "Non enregistré", "Valeur vide enregistrée"),
            (.german, "Nicht erfasst", "Leerer Wert erfasst"),
            (.chineseSimplified, "未记录", "已记录空白值"),
            (.japanese, "記録なし", "空白の値が記録されています"),
            (.korean, "미기록", "빈 값이 기록됨"),
            (.portuguese, "Não registado", "Valor vazio registado"),
            (.arabic, "غير مسجل", "تم تسجيل قيمة فارغة")
        ]
        #expect(expected.map { $0.0 } == AppLanguage.allCases)
        let blankValues = ["", " \t\n", "\u{00A0}", "\u{3000}\r"]
        let literalValues = [" fixture/Рrovider:% ", "fixture/model-e\u{0301}:β ", " \u{00E9} "]
        #expect(MessageSendMetadataDisplay.nonblankRecordedText(nil) == nil)
        for (language, absent, recordedBlank) in expected {
            #expect(MessageSendMetadataDisplay.recordedTextParameter(nil, language: language) == absent)
            #expect(absent != recordedBlank)
            for blank in blankValues {
                #expect(MessageSendMetadataDisplay.nonblankRecordedText(blank) == nil)
                #expect(MessageSendMetadataDisplay.recordedTextParameter(blank, language: language) == recordedBlank)
            }
            for literal in literalValues {
                let value = try #require(MessageSendMetadataDisplay.nonblankRecordedText(literal))
                #expect(value.utf8.elementsEqual(literal.utf8))
                let displayed = MessageSendMetadataDisplay.recordedTextParameter(literal, language: language)
                #expect(displayed.utf8.elementsEqual(literal.utf8))
            }
        }
    }

    @Test("UTC and unknown labels are retained for every supported locale")
    func exactLocalizedMetadataLabels() throws {
        // Independent fully expanded user-facing labels, not the resolver.
        let expected = [
            "en": ("Send metadata time (UTC)", "Send metadata time not recorded"),
            "ru": ("Время из метаданных отправки (UTC)", "Время отправки в метаданных не указано"),
            "es": ("Hora de los metadatos de envío (UTC)", "Hora de envío no registrada"),
            "fr": ("Heure des métadonnées d’envoi (UTC)", "Heure d’envoi non enregistrée"),
            "de": ("Zeit aus den Sendedaten (UTC)", "Sendezeit nicht erfasst"),
            "zh": ("发送元数据时间（UTC）", "发送元数据未记录时间"),
            "ja": ("送信メタデータの時刻（UTC）", "送信時刻の記録なし"),
            "ko": ("전송 메타데이터 시각 (UTC)", "전송 메타데이터 시각 미기록"),
            "pt": ("Hora dos metadados de envio (UTC)", "Hora de envio não registada"),
            "ar": ("وقت بيانات الإرسال (UTC)", "وقت الإرسال غير مسجل"),
        ]
        let recorded = MessageSendMetadataDisplay(sentAt: Date(timeIntervalSince1970: 1_704_067_200))
        let unknown = MessageSendMetadataDisplay(sentAt: Date(timeIntervalSince1970: 300_000_000_000))
        var seen = Set<String>()
        var notices = Set<String>()
        var historyNotices = Set<String>()
        for language in AppLanguage.allCases {
            let code = String(try #require(language.localeIdentifier.split(separator: "_").first))
            let (title, absent) = try #require(expected[code])
            #expect(seen.insert(code).inserted)
            #expect(recorded.timeLabel(language: language) == title + ": 2024-01-01T00:00:00Z")
            #expect(unknown.timeLabel(language: language) == absent)
            #expect(notices.insert(MessageSendMetadataDisplay.sourceNotice(language: language)).inserted)
            let historyNotice = MessageSendMetadataDisplay.requestHistoryNotice(language: language)
            #expect(!historyNotice.isEmpty && historyNotices.insert(historyNotice).inserted)
        }
        #expect(seen == Set(expected.keys))
        #expect(notices.count == 10 && historyNotices.count == 10)
        #expect(MessageSendMetadataDisplay.requestHistoryNotice(language: .english)
            == "The context mode, shift ID and retry attempt are not recorded in these send details.")
        #expect(MessageSendMetadataDisplay.requestHistoryNotice(language: .russian)
            == "Режим контекста, ID смены и номер попытки здесь не записаны.")
        #expect(MessageSendMetadataDisplay.sourceNotice(language: .english)
            == "These are recorded send parameters, not independent proof of who produced or verified the result.")
        #expect(MessageSendMetadataDisplay.sourceNotice(language: .russian)
            == "Это записанные параметры отправки, а не независимое доказательство того, кто создал или проверил результат.")
    }
}
