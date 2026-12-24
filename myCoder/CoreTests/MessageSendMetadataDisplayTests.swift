import Foundation
import Testing
@testable import MyCoderCore

@Suite("Send metadata display provenance")
struct MessageSendMetadataDisplayTests {
    @Test("Metadata time is explicit UTC and never substituted for a missing or invalid date")
    func timestampIsUTC() {
        let first = MessageSendMetadataDisplay(sentAt: Date(timeIntervalSince1970: 1_704_067_200))
        let later = MessageSendMetadataDisplay(sentAt: Date(timeIntervalSince1970: 1_704_067_220))
        #expect(first.utcTime == "2024-01-01T00:00:00Z")
        #expect(later.utcTime == "2024-01-01T00:00:20Z")
        for seconds in [300_000_000_000.0, -70_000_000_000.0, Double.infinity] {
            let invalid = MessageSendMetadataDisplay(sentAt: Date(timeIntervalSince1970: seconds))
            #expect(invalid.utcTime == nil)
            #expect(invalid.timeLabel(language: .english) == "Send metadata time not recorded")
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
        for language in AppLanguage.allCases {
            let code = String(try #require(language.localeIdentifier.split(separator: "_").first))
            let (title, absent) = try #require(expected[code])
            #expect(seen.insert(code).inserted)
            #expect(recorded.timeLabel(language: language) == title + ": 2024-01-01T00:00:00Z")
            #expect(unknown.timeLabel(language: language) == absent)
            #expect(notices.insert(MessageSendMetadataDisplay.sourceNotice(language: language)).inserted)
        }
        #expect(seen == Set(expected.keys))
        #expect(notices.count == 10)
        #expect(MessageSendMetadataDisplay.sourceNotice(language: .english)
            == "These are recorded send parameters, not independent proof of who produced or verified the result.")
        #expect(MessageSendMetadataDisplay.sourceNotice(language: .russian)
            == "Это записанные параметры отправки, а не независимое доказательство того, кто создал или проверил результат.")
    }
}
