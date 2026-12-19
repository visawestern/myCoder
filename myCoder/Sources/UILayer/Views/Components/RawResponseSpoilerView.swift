import SwiftUI
import MyCoderServices

/// Debug-спойлер «Сырой ответ»: показывает сырые ответы сервера (SSE
/// payload'ы / JSON-тела) в порядке их прихода. Никогда не виден, пока
/// пользователь его не раскроет (user request 2026-10-30).
package struct RawResponseSpoilerView: View {
    package let rawEvents: [String]

    @State private var isExpanded: Bool

    /// Ключ выбора пользователя: префикс первого события стабилен при
    /// дописывании событий в конец потока.
    private var spoilerKey: String {
        "raw-\(rawEvents.first?.prefix(64).hashValue ?? 0)"
    }

    package init(rawEvents: [String]) {
        let rawEvents = rawEvents.map(RawDiagnosticRedaction.redact)
        self.rawEvents = rawEvents
        let key = "raw-\(rawEvents.first?.prefix(64).hashValue ?? 0)"
        _isExpanded = State(initialValue: ChatSpoilerStore.shared.isExpanded(
            spoilerID: key,
            isActiveDefault: false
        ))
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: {
                let newValue = !isExpanded
                ChatSpoilerStore.shared.setExpanded(newValue, spoilerID: spoilerKey)
                withAnimation(.easeInOut(duration: 0.2)) { isExpanded = newValue }
            }) {
                HStack(spacing: 5) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .interfaceFont(size: 10, weight: .semibold)
                    Text(L.t(AppLocalizationKey.locRawResponseEvents, rawEvents.count)
                        + SpoilerHeaderPreviewLogic.headerSuffix(
                            isExpanded: isExpanded,
                            preview: rawEvents.first.flatMap(SpoilerHeaderPreviewLogic.firstLine)))
                        .interfaceFont(size: 11, weight: .medium)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                    Spacer(minLength: 0)
                }
                .foregroundColor(Color.mimo.textMuted)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(rawEvents.enumerated()), id: \.offset) { index, event in
                            Text("#\(index + 1) \(event)")
                                .interfaceFont(size: 10)
                                .foregroundColor(Color.mimo.textSecondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(8)
                }
                .frame(maxHeight: 180)
                .background(Color.mimo.subtleFill)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.mimo.border, lineWidth: 1)
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
