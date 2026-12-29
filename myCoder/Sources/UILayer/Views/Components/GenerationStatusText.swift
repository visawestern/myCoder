import SwiftUI

/// Временный статус рядом с «Генерация...» (owner 2026-12-15): ошибка
/// запроса и ближайший повтор, ожидание одобрения. Пусто — ничего не видно.
/// Отдельная вью, чтобы перерисовывалась только она, а не вся лента чата.
/// Кнопка «Повторить сейчас» (книга, п. 1.2) прерывает паузу перед следующей
/// попыткой и не ждёт её конца.
package struct GenerationStatusText: View {
    @ObservedObject private var store: GenerationLogStore
    package let sessionID: String?

    private let appearance: PassiveRenderAppearance?
    private let fixture: GenerationStatusMountedFixture?
    private let makeRetryAction: @MainActor () -> (@MainActor () -> Void)?

    /// - Input: Isolated signal, log and explicit synthetic action.
    /// - Output: A detached status row for measuring layout and console fixtures.
    /// - What: This initializer does not obtain an active turn or provider.
    /// - Dependencies: RetryNowSignal, GenerationLogStore.
    package init(sessionID: String?, retrySignal: RetryNowSignal, store: GenerationLogStore,
                 appearance: PassiveRenderAppearance? = nil,
                 fixture: GenerationStatusMountedFixture? = nil,
                 onRetry: (@MainActor (UUID) -> Void)? = nil) {
        self._store = ObservedObject(wrappedValue: store)
        self.sessionID = sessionID
        self.appearance = appearance
        self.fixture = fixture
        self.makeRetryAction = {
            guard let onRetry, let waitID = retrySignal.requestableWaitID else { return nil }
            return { onRetry(waitID) }
        }
    }

    /// - Input: Rendered chat visit and originating turn center, plus live visible scope.
    /// - Output: A status row whose retry action is bound to this visit and exact attempt.
    /// - What: Observe the signal in this small row, not in the whole chat feed.
    /// - Dependencies: TurnPhaseCenter.retryPresentation, TurnPhaseCenter.requestRetry.
    package init(sessionID: String?, visitID: UUID, retryCenter: TurnPhaseCenter, store: GenerationLogStore,
                 appearance: PassiveRenderAppearance? = nil,
                 fixture: GenerationStatusMountedFixture? = nil,
                 currentScope: @escaping @MainActor () -> (sessionID: String?, visitID: UUID)) {
        self._store = ObservedObject(wrappedValue: store)
        self.sessionID = sessionID
        self.appearance = appearance
        self.fixture = fixture
        self.makeRetryAction = {
            guard let presentation = retryCenter.retryPresentation(for: sessionID, visitID: visitID),
                  let waitID = presentation.signal.requestableWaitID else { return nil }
            return {
                let current = currentScope()
                _ = retryCenter.requestRetry(presentation, waitID: waitID,
                                         visibleSessionID: current.sessionID, visibleVisitID: current.visitID)
            }
        }
    }

    package var currentStatus: String? {
        sessionID.flatMap { store.status(sessionID: $0) }
    }

    package var body: some View {
        if let status = currentStatus {
            HStack(spacing: 6) {
                Text(status)
                    .interfaceFont(size: 12)
                    // Warning is a static design token, not a ThemePalette key.
                    .foregroundColor(appearance == nil ? Color.mimo.warning : Color(red: 0.95, green: 0.55, blue: 0.25))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(status)
                    .accessibilityIdentifier("chatGenerationStatus")
                    .modifier(GenerationStatusFixtureGeometry(fixture: fixture, region: .status(status)))
                if let action = makeRetryAction() {
                    Button(action: action) {
                        Image(systemName: "arrow.clockwise")
                            .interfaceFont(size: 13, weight: .semibold)
                            .foregroundColor(appearance?.color(\.brand) ?? Color.mimo.brand)
                            .frame(width: 28, height: 28)
                            .background((appearance?.color(\.brand) ?? Color.mimo.brand).opacity(0.12), in: Circle())
                            .contentShape(Circle())
                    }
                    .modifier(GenerationStatusFixtureButton(fixture: fixture))
                    .fixedSize()
                    .layoutPriority(2)
                    .help(appearance?.text("Retry now") ?? L.t("Retry now"))
                    .accessibilityLabel(appearance?.text("Retry now") ?? L.t("Retry now"))
                    .accessibilityIdentifier("chatRetryNowButton")
                    .modifier(GenerationStatusFixtureGeometry(fixture: fixture, region: .retry))
                }
            }
        }
    }
}

/// Подпись «Генерация…» из единого состояния хода (книга, п. 4.3): фаза
/// (`requesting…`, `streaming…`, `running grep…`, `waiting for approval…`)
/// вместо набора флагов; у терминальных фаз — прежняя строка.
package struct GenerationPhaseText: View {
    /// Сервисы окна; фазы — `@Observable`, смена фазы перерисует подпись.
    /// Без окна приложения фаз нет — показывается прежняя строка.
    @Environment(AppEnvironment.self) private var environment: AppEnvironment?
    package let sessionID: String?

    private var center: TurnPhaseCenter? { environment?.turnPhases }

    package init(sessionID: String?) {
        self.sessionID = sessionID
    }

    package var body: some View {
        if center?.phase(for: sessionID) == nil {
            // Фазы ещё нет (другой маршрут) — прежняя строка.
            Text(L.t(AppLocalizationKey.statusBarGenerating))
                .interfaceFont(size: 12)
                .foregroundColor(Color.mimo.brand)
                .lineLimit(1)
                .accessibilityIdentifier("chatGenerationPhase")
        } else if let label = center?.label(for: sessionID) {
            Text(label)
                .interfaceFont(size: 12)
                .foregroundColor(Color.mimo.brand)
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityIdentifier("chatGenerationPhase")
        }
        // Терминальная фаза: индикатор уже скрывается флагом стриминга,
        // старая строка «Генерация…» рядом с ошибкой не нужна.
    }
}

/// Limit the indicator to the proposed chat column, including its insets.
struct GenerationRowLayout: Layout {
    /// - Input: Parent width, one status row and layout cache.
    /// - Output: Width and measured height.
    /// - What: Measure wrapping at the same width used for placement.
    /// - Dependencies: SwiftUI Layout.
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let row = subviews.first else { return .zero }
        guard let width = proposal.width, width.isFinite else { return row.sizeThatFits(.unspecified) }
        let limit = max(0, width * 0.7)
        let size = row.sizeThatFits(ProposedViewSize(width: limit, height: nil))
        return CGSize(width: limit, height: size.height)
    }

    /// - Input: Measured region and the status row.
    /// - Output: Row at the leading edge.
    /// - What: Preserve the parent chat alignment at any window width.
    /// - Dependencies: SwiftUI Layout.
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}
