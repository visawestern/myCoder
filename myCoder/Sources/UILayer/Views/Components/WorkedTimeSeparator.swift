import SwiftUI
import AppKit

package struct WorkedTimeSeparator: View {
    package let label: String
    
    package var body: some View {
        HStack(spacing: 12) {
            Rectangle()
                .fill(Color.mimo.border)
                .frame(height: 1)
            Text(label)
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textMuted)
            Rectangle()
                .fill(Color.mimo.border)
                .frame(height: 1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }
}
