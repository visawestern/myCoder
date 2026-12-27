import SwiftUI
import MyCoderCore
import MyCoderServices

/// Optional inspection of the same wire events shown in raw-answer mode.
/// Counts and cost are per event, not synthesized totals or estimated savings.
struct ProviderCacheUsageDetails: View {
    let reports: [CapturedProviderCacheUsage]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L.t("Provider cache report (recent captured events)"))
                .fontWeight(.semibold)
            if reports.isEmpty {
                Text(L.t("No usable provider usage recorded"))
            }
            ForEach(reports, id: \.eventNumber) { report in
                let unknown = L.t("Not reported")
                let responseID = report.responseID.map { RawDiagnosticRedaction.redact($0) } ?? unknown
                Text(L.t("Event %@ · Response ID: %@", String(report.eventNumber), responseID))
                Text(L.t("Read from cache: %@ · Input: %@ · Reported cost (USD): %@",
                         report.usage.cacheReadTokens.map { String($0) } ?? unknown,
                         report.usage.promptTokens.map { String($0) } ?? unknown,
                         report.usage.costUSD.map { String($0) } ?? unknown))
            }
        }
        .interfaceFont(size: 11)
        .foregroundColor(Color.mimo.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
