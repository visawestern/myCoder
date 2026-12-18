import SwiftUI

/// Временная шкала стартового сплеша (чистая функция времени).
///
/// - 0…0.9 с — «ток» бежит по дорожкам буквы m;
/// - контактные площадки загораются, когда ток до них доходит;
/// - 0.9…1.2 с — появляется надпись myCoder;
/// - 1.5 с — экран растворяется за `fadeDuration`.
package enum SplashTimeline {
    package static let traceDuration: TimeInterval = 0.9
    package static let wordmarkStart: TimeInterval = 0.9
    package static let wordmarkDuration: TimeInterval = 0.3
    package static let visibleDuration: TimeInterval = 1.5
    package static let fadeDuration: TimeInterval = 0.35
    /// Доля пути, на которой ток доходит до каждой площадки
    /// (левая, средняя, правая нога, выход-курсор).
    package static let padThresholds: [Double] = [0.18, 0.52, 0.84, 1.0]

    package struct State: Equatable {
        package var trace: Double
        package var padsLit: Int
        package var wordmark: Double
        package var opacity: Double

        package init(trace: Double, padsLit: Int, wordmark: Double, opacity: Double) {
            self.trace = trace
            self.padsLit = padsLit
            self.wordmark = wordmark
            self.opacity = opacity
        }
    }

    /// - Input: секунды с момента показа.
    /// - Output: состояние кадра.
    /// - What: ease-out для тока, линейные появление надписи и растворение.
    /// - Dependencies: нет.
    package static func state(at time: TimeInterval) -> State {
        let t = max(0, time)
        let linear = min(1, t / traceDuration)
        let trace = 1 - pow(1 - linear, 3)
        let padsLit = padThresholds.filter { trace >= $0 - 0.0001 }.count
        let wordmark = min(1, max(0, (t - wordmarkStart) / wordmarkDuration))
        let opacity = t <= visibleDuration ? 1 : max(0, 1 - (t - visibleDuration) / fadeDuration)
        return State(trace: trace, padsLit: padsLit, wordmark: wordmark, opacity: opacity)
    }

    package static var totalDuration: TimeInterval { visibleDuration + fadeDuration }

    /// Сплеш не показывается под тестами и при `MYCODER_NO_SPLASH=1`
    /// (живые прогоны снимают скриншот сразу после запуска).
    /// - Input: `environment` — [String: String], `runningTests` — Bool
    /// - Output: Bool
    /// - What: Сплеш не показывается под тестами и при `MYCODER_NO_SPLASH=1` (живые прогоны снимают скриншот сразу после запуска).
    /// - Dependencies: `ProcessInfo.processInfo`, `TestRunDetector.isRunningTests`, `MYCODER_NO_SPLASH`
    package static func isEnabled(environment: [String: String] = ProcessInfo.processInfo.environment,
                          runningTests: Bool = TestRunDetector.isRunningTests) -> Bool {
        !runningTests && environment["MYCODER_NO_SPLASH"] != "1"
    }
}

/// Геометрия знака «m из дорожек печатной платы» в координатах 1024×1024
/// (та же, что в `myCoder/Resources/brand/mycoder-app-tile.svg`).
package enum PCBMarkGeometry {
    package static let viewBox = CGRect(x: 240, y: 330, width: 620, height: 470)
    package static let pads: [CGPoint] = [CGPoint(x: 300, y: 740), CGPoint(x: 460, y: 740),
                                  CGPoint(x: 620, y: 740), CGPoint(x: 800, y: 560)]
    package static let peaks: [CGPoint] = [CGPoint(x: 380, y: 390), CGPoint(x: 540, y: 390)]

    /// Дорожки одним путём в порядке «пробега тока»: левая нога вверх,
    /// первая вершина, средняя нога вниз; вторая вершина, правая нога;
    /// ответвление-курсор.
    /// - Input: нет
    /// - Output: Path
    /// - What: Дорожки одним путём в порядке «пробега тока»: левая нога вверх, первая вершина, средняя нога вниз; вторая вершина, правая нога; ответвление-курсор.
    /// - Dependencies: `Path`, `CGPoint`
    package static func tracePath() -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 300, y: 740))
        path.addLine(to: CGPoint(x: 300, y: 470))
        path.addLine(to: CGPoint(x: 380, y: 390))
        path.addLine(to: CGPoint(x: 460, y: 470))
        path.addLine(to: CGPoint(x: 460, y: 740))
        path.move(to: CGPoint(x: 460, y: 470))
        path.addLine(to: CGPoint(x: 540, y: 390))
        path.addLine(to: CGPoint(x: 620, y: 470))
        path.addLine(to: CGPoint(x: 620, y: 740))
        path.move(to: CGPoint(x: 620, y: 600))
        path.addLine(to: CGPoint(x: 700, y: 600))
        path.addLine(to: CGPoint(x: 740, y: 560))
        path.addLine(to: CGPoint(x: 800, y: 560))
        return path
    }

    /// Масштаб и сдвиг, вписывающие `viewBox` в прямоугольник по центру.
    /// - Input: `rect` — CGRect
    /// - Output: CGAffineTransform
    /// - What: Масштаб и сдвиг, вписывающие `viewBox` в прямоугольник по центру.
    /// - Dependencies: `CGRect`, `CGAffineTransform`
    package static func transform(fitting rect: CGRect) -> CGAffineTransform {
        let scale = min(rect.width / viewBox.width, rect.height / viewBox.height)
        let dx = rect.midX - viewBox.midX * scale
        let dy = rect.midY - viewBox.midY * scale
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: dx, ty: dy)
    }
}

private struct PCBTraceShape: Shape {
    /// Строит контур дорожек знака в заданном прямоугольнике.
    ///
    /// - Input: `rect` — область отрисовки.
    /// - Output: `Path`.
    /// - What: берёт путь из `PCBMarkGeometry.tracePath()` и вписывает его в `rect` через `transform(fitting:)`.
    /// - Dependencies: `PCBMarkGeometry`.
    package func path(in rect: CGRect) -> Path {
        PCBMarkGeometry.tracePath().applying(PCBMarkGeometry.transform(fitting: rect))
    }
}

/// Стартовый экран: ток пробегает по дорожкам знака, площадки загораются,
/// появляется надпись, и экран растворяется в приложение.
package struct SplashScreenView: View {
    package let onFinished: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()

    private static let cyan = Color(red: 0x6E / 255, green: 0xE7 / 255, blue: 0xF2 / 255)
    private static let mint = Color(red: 0x34 / 255, green: 0xD3 / 255, blue: 0x99 / 255)

    package var body: some View {
        TimelineView(.animation) { context in
            let elapsed = context.date.timeIntervalSince(start)
            // «Уменьшить движение»: сразу финальный кадр, затем растворение.
            let state = SplashTimeline.state(
                at: reduceMotion ? max(elapsed, SplashTimeline.wordmarkStart + 1) : elapsed)
            content(state)
                .opacity(state.opacity)
        }
        .ignoresSafeArea()
        .task {
            start = Date()
            try? await Task.sleep(nanoseconds: UInt64(SplashTimeline.totalDuration * 1_000_000_000))
            onFinished()
        }
        .accessibilityHidden(true)
    }

    /// Рисует один кадр стартового экрана.
    ///
    /// - Input: `state` — состояние таймлайна (прозрачность, прогресс трассы и др.).
    /// - Output: вид кадра.
    /// - What: фон — линейный градиент и радиальное свечение (растёт с `trace`);
    ///   дорожки — два штриха `trim(0, trace)` (размытый ореол + чёткий);
    ///   площадки загораются пружиной по `padsLit`, у выхода-курсора мятная
    ///   точка; вершины «m» вспыхивают на 30% и 62% пути; надпись и подпись
    ///   проявляются и всплывают по `wordmark`.
    /// - Dependencies: `SplashTimeline`, `PCBMarkGeometry`.
    @ViewBuilder
    private func content(_ state: SplashTimeline.State) -> some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.016, green: 0.078, blue: 0.059),
                                    Color(red: 0.024, green: 0.102, blue: 0.169)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [Self.cyan.opacity(0.14 * state.trace), .clear],
                           center: .center, startRadius: 0, endRadius: 420)

            VStack(spacing: 28) {
                GeometryReader { proxy in
                    let rect = CGRect(origin: .zero, size: proxy.size)
                    let transform = PCBMarkGeometry.transform(fitting: rect)
                    let scale = transform.a
                    ZStack {
                        PCBTraceShape()
                            .trim(from: 0, to: state.trace)
                            .stroke(Self.cyan, style: StrokeStyle(lineWidth: 46 * scale,
                                                                  lineCap: .round, lineJoin: .round))
                            .blur(radius: 16 * scale)
                            .opacity(0.75)
                        PCBTraceShape()
                            .trim(from: 0, to: state.trace)
                            .stroke(Self.cyan, style: StrokeStyle(lineWidth: 30 * scale,
                                                                  lineCap: .round, lineJoin: .round))
                        ForEach(Array(PCBMarkGeometry.pads.enumerated()), id: \.offset) { index, pad in
                            let lit = index < state.padsLit
                            let point = pad.applying(transform)
                            Circle()
                                .fill(Color(red: 0.024, green: 0.141, blue: 0.122))
                                .overlay(Circle().stroke(Self.cyan, lineWidth: 14 * scale))
                                .overlay(Circle().fill(Self.mint)
                                    .frame(width: 24 * scale, height: 24 * scale)
                                    .opacity(index == 3 && lit ? 1 : 0))
                                .frame(width: 60 * scale, height: 60 * scale)
                                .shadow(color: Self.cyan.opacity(lit ? 0.9 : 0), radius: 14 * scale)
                                .scaleEffect(lit ? 1 : 0.2)
                                .opacity(lit ? 1 : 0)
                                .position(point)
                                .animation(.spring(response: 0.28, dampingFraction: 0.55), value: lit)
                        }
                        ForEach(Array(PCBMarkGeometry.peaks.enumerated()), id: \.offset) { index, peak in
                            Circle()
                                .fill(Color(red: 0.925, green: 0.996, blue: 1.0))
                                .frame(width: 34 * scale, height: 34 * scale)
                                .opacity(state.trace > (index == 0 ? 0.3 : 0.62) ? 1 : 0)
                                .position(peak.applying(transform))
                        }
                    }
                }
                .frame(width: 260, height: 200)

                VStack(spacing: 6) {
                    Text(L.t(AppLocalizationKey.locMycoder))
                        .font(.system(size: 34, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                    Text(L.t("AI coding workspace"))
                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                        .foregroundColor(Self.cyan.opacity(0.8))
                }
                .opacity(state.wordmark)
                .offset(y: 10 * (1 - state.wordmark))
            }
        }
    }
}
