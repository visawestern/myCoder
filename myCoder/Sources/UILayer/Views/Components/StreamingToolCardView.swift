import SwiftUI

/// Предпросмотр входящего вызова. Только постоянный спойлер инструмента
/// сможет сообщить об исполнении после проверки аргументов и разрешений.
struct StreamingToolCardView: View {
    let card: StreamingToolCard
    @State private var expanded = false
    private let receivedAt = Date()

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if !card.preview.isEmpty {
                Text(verbatim: card.preview)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
            }
        } label: {
            Group {
                if card.truncatedByLimit {
                    Text(verbatim: card.truncatedHeadline)
                } else {
                    TimelineView(.periodic(from: receivedAt, by: 1)) { tick in
                        Text(verbatim: card.displayHeadline(after: tick.date.timeIntervalSince(receivedAt)))
                    }
                }
            }
            .interfaceFont(size: 12)
            .monospacedDigit()
            .foregroundColor(card.truncatedByLimit ? Color.mimo.warning : Color.mimo.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(card.preview.isEmpty)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.mimo.brand.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityIdentifier("streamingToolCard")
    }
}
