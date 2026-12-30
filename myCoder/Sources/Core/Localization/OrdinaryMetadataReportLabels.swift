/// Local display copy for passive ordinary-mode metadata; never model instructions.
package enum OrdinaryMetadataReportLabels {
    /// - Input: existing selected UI locale.
    /// - Output: localized entry title and explicit not-sent status.
    /// - What: display copy only; no response-language or profile mutation.
    /// - Dependencies: AppLanguage.
    package static func localized(_ language: AppLanguage) -> (title: String, notSent: String) {
        switch language {
        case .english: ("Local guide suggestions", "Metadata only; not sent to the model")
        case .russian: ("Локальные рекомендации", "Только метаданные; не отправлены модели")
        case .spanish: ("Sugerencias locales", "Solo metadatos; no enviados al modelo")
        case .french: ("Suggestions locales", "Métadonnées uniquement, non envoyées au modèle")
        case .german: ("Lokale Empfehlungen", "Nur Metadaten; nicht an das Modell gesendet")
        case .chineseSimplified: ("本地指南建议", "仅元数据；未发送给模型")
        case .japanese: ("ローカルガイド候補", "メタデータのみ。モデルには未送信")
        case .korean: ("로컬 가이드 제안", "메타데이터만 사용; 모델로 전송하지 않음")
        case .portuguese: ("Sugestões locais", "Apenas metadados; não enviados ao modelo")
        case .arabic: ("اقتراحات الدليل المحلي", "بيانات وصفية فقط؛ لم تُرسل إلى النموذج")
        }
    }
}
