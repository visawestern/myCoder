import SwiftUI

/// Цвет роли в панели маршрутизации, карточке и схеме цепочки (S12).
extension ModelRole {
    /// - Input: роль. - Output: цвет иконки роли.
    /// - What: у каждой роли свой цвет, чтобы цепочку было видно с первого взгляда.
    /// - Dependencies: `Color.mimo`.
    package var tint: Color {
        switch self {
        case .dispatch: return Color.mimo.cyan
        case .planning: return Color.mimo.violet
        case .research: return Color.mimo.link
        case .execution: return Color.mimo.brand
        case .review: return Color.mimo.success
        case .correction: return Color.mimo.warning
        case .compaction: return Color.mimo.textSecondary
        case .vision: return Color.mimo.mint
        case .finalResponse: return Color.mimo.error
        case .toolCall: return Color.mimo.cyan
        }
    }
}

/// Иконка роли в цветном скруглённом квадрате.
package struct RoutingRoleIcon: View {
    package let role: ModelRole
    package var size: CGFloat = 18

    package var body: some View {
        Image(systemName: role.symbolName)
            .interfaceFont(size: size * 0.55, weight: .semibold)
            .foregroundColor(role.tint)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.28).fill(role.tint.opacity(0.16)))
    }
}

/// Значок «i»: по нажатию открывает карточку-пояснение темы (S12).
/// Карточка строится только при открытии, панель остаётся компактной.
package struct RoutingInfoButton: View {
    package let topic: ModelRoutingInfoTopic
    package var chainRoles: [ModelRole] = []
    @State private var isOpen = false

    package var body: some View {
        Button {
            isOpen.toggle()
        } label: {
            Image(systemName: "info.circle")
                .interfaceFont(size: 11)
                .foregroundColor(isOpen ? Color.mimo.brand : Color.mimo.textMuted)
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(L.t("What is this?"))
        .popover(isPresented: $isOpen, arrowEdge: .trailing) {
            RoutingInfoCard(topic: topic, chainRoles: chainRoles)
        }
    }
}

/// Карточка-пояснение: крупная иконка, заголовок, строки с иконками и,
/// для цепочки, схема шагов сверху вниз со стрелками.
package struct RoutingInfoCard: View {
    package let topic: ModelRoutingInfoTopic
    package var chainRoles: [ModelRole] = []

    package var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            ForEach(topic.lines, id: \.self) { line in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: line.symbol)
                        .interfaceFont(size: 11)
                        .foregroundColor(accent)
                        .frame(width: 16)
                    Text(L.t(line.text))
                        .interfaceFont(size: 11)
                        .foregroundColor(Color.mimo.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if topic == .chain {
                RoutingChainDiagram(roles: chainRoles)
            }
        }
        .padding(14)
        .frame(width: 290, alignment: .leading)
        .background(Color.mimo.background)
    }

    private var accent: Color {
        if case .role(let role) = topic { return role.tint }
        return Color.mimo.brand
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: topic.symbol)
                .interfaceFont(size: 16, weight: .semibold)
                .foregroundColor(.white)
                .frame(width: 32, height: 32)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(LinearGradient(colors: [accent, accent.opacity(0.65)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                )
            Text(L.t(topic.title))
                .interfaceFont(size: 13, weight: .semibold)
                .foregroundColor(Color.mimo.textPrimary)
        }
    }
}

/// Схема цепочки хода: узел роли (иконка, имя, одна строка) и стрелка вниз.
package struct RoutingChainDiagram: View {
    package let roles: [ModelRole]

    package var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(roles.enumerated()), id: \.offset) { index, role in
                HStack(alignment: .top, spacing: 8) {
                    RoutingRoleIcon(role: role, size: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L.t(role.displayName))
                            .interfaceFont(size: 11, weight: .semibold)
                            .foregroundColor(Color.mimo.textPrimary)
                        Text(L.t(ModelRoutingInfoTopic.roleLines(role)[0].text))
                            .interfaceFont(size: 10)
                            .foregroundColor(Color.mimo.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if index < roles.count - 1 {
                    Image(systemName: "arrow.down")
                        .interfaceFont(size: 9, weight: .semibold)
                        .foregroundColor(Color.mimo.textMuted)
                        .frame(width: 22)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.mimo.surface))
    }
}

/// Строка цепочки в самой панели: иконки ролей со стрелками в одну линию.
package struct RoutingChainStrip: View {
    package let roles: [ModelRole]

    package var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(roles.enumerated()), id: \.offset) { index, role in
                RoutingRoleIcon(role: role, size: 18)
                    .help(L.t(role.displayName))
                if index < roles.count - 1 {
                    Image(systemName: "chevron.right")
                        .interfaceFont(size: 7, weight: .semibold)
                        .foregroundColor(Color.mimo.textMuted)
                }
            }
        }
    }
}
