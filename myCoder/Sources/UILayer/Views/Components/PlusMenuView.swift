import SwiftUI

package struct PlusMenuView: View {
    @Binding package var messageText: String
    @Binding package var showFilePicker: Bool
    @Binding package var isPresented: Bool
    package var showPhotoPicker: Binding<Bool>? = nil
    package var canUseTools: Bool = true

    private var visibleItems: [PlusMenuItem] {
        PlusMenuCapabilityLogic.visibleItems(PlusMenuItem.allCases, canUseTools: canUseTools)
    }
    
    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(visibleItems, id: \.self) { item in
                Button(action: {
                    isPresented = false
                    if item == .addAttachment {
                        showFilePicker = true
                    } else if item == .addPhoto {
                        showPhotoPicker?.wrappedValue = true
                    } else if let prefix = item.prefix {
                        messageText = prefix
                    }
                }) {
                    HStack(spacing: 10) {
                        Image(systemName: item.icon)
                            .interfaceFont(size: 12)
                            .frame(width: 16)
                        Text(localizedLabel(for: item))
                            .interfaceFont(size: 13)
                    }
                    .foregroundColor(Color.mimo.textPrimary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HandCursorButtonStyle())
            }
            if !canUseTools {
                Text(L.t(AppLocalizationKey.locToolsUnavailableForThisModel))
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.textMuted)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        }
        .padding(.vertical, 4)
        .frame(width: 200)
        .background(Color.mimo.surface)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.mimo.border, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .shadow(color: Color.mimo.shadow, radius: 8, x: 0, y: 4)
    }

    /// Localized labels (user report 2026-10-30: the "+" menu stayed English
    /// while the interface language was Russian).
    /// - Input: `item` — PlusMenuItem
    /// - Output: String
    /// - What: Localized labels (user report 2026-10-30: the "+" menu stayed English while the interface language was Russian).
    /// - Dependencies: `PlusMenuItem`, `AppLocalizationKey.locAddAttachment`, `AppLocalizationKey.locAddPhoto`, `AppLocalizationKey.locInsertMention`, `AppLocalizationKey.locInsertCommand`, `AppLocalizationKey.locInsertSession`
    private func localizedLabel(for item: PlusMenuItem) -> String {
        switch item {
        case .addAttachment: return L.t(AppLocalizationKey.locAddAttachment)
        case .addPhoto: return L.t(AppLocalizationKey.locAddPhoto)
        case .insertMention: return L.t(AppLocalizationKey.locInsertMention)
        case .insertCommand: return L.t(AppLocalizationKey.locInsertCommand)
        case .insertSession: return L.t(AppLocalizationKey.locInsertSession)
        }
    }
}
