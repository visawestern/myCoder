/// Local display copy for passive ordinary-mode metadata; never model instructions.
package enum OrdinaryMetadataReportLabels {
    /// - Input: existing selected UI locale.
    /// - Output: localized entry title and explicit not-sent status.
    /// - What: display copy only; no response-language or profile mutation.
    /// - Dependencies: AppLanguage.
    package static func localized(_ language: AppLanguage) -> (title: String, notSent: String) {
        switch language {
        case .english: ("Prepared local guide suggestions", "Metadata only; not sent to the model")
        case .russian: ("Локальные рекомендации при подготовке", "Только метаданные; не отправлены модели")
        case .spanish: ("Sugerencias locales preparadas", "Solo metadatos; no enviados al modelo")
        case .french: ("Suggestions locales préparées", "Métadonnées uniquement, non envoyées au modèle")
        case .german: ("Vorbereitete lokale Empfehlungen", "Nur Metadaten; nicht an das Modell gesendet")
        case .chineseSimplified: ("准备时的本地指南建议", "仅元数据；未发送给模型")
        case .japanese: ("準備時のローカルガイド候補", "メタデータのみ。モデルには未送信")
        case .korean: ("준비된 로컬 가이드 제안", "메타데이터만 사용; 모델로 전송하지 않음")
        case .portuguese: ("Sugestões locais preparadas", "Apenas metadados; não enviados ao modelo")
        case .arabic: ("اقتراحات الدليل المحلي المُعدّة", "بيانات وصفية فقط؛ لم تُرسل إلى النموذج")
        }
    }
}
