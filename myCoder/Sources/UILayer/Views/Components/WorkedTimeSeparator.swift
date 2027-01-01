import SwiftUI
import AppKit

package struct WorkedTimeSeparator: View {
    package let label: String
    package var appearance: PassiveRenderAppearance? = nil
    
    package var body: some View {
        HStack(spacing: 12) {
            Rectangle()
                .fill(appearance?.color(\.border) ?? Color.mimo.border)
                .frame(height: 1)
            Text(label)
                .interfaceFont(size: 11)
                .foregroundColor(appearance?.color(\.textMuted) ?? Color.mimo.textMuted)
            Rectangle()
                .fill(appearance?.color(\.border) ?? Color.mimo.border)
                .frame(height: 1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }
}
