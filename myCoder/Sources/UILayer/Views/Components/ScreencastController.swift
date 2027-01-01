import SwiftUI
import AppKit

/// Транслирует содержимое вкладки браузера в кадры для мини-каста.
/// Снимки снимаются через CDP (Page.captureScreenshot) у того же моста,
/// который обслуживает чат — то есть каст всегда показывает именно ту
/// вкладку, в которой идёт разговор.
///
/// Неудачный снимок больше не глотается молча: раньше `try?` прятал любую
/// ошибку движка, и каст оставался пустым без единого следа ни на экране,
/// ни в логе (owner report 2026-12-15: «вроде работает, но не работает»).
/// Теперь причина видна в `failure` (её показывает каст) и пишется в лог
/// приложения, а частота опроса при ошибках снижается.
@MainActor
package final class ScreencastController: ObservableObject {

    @Published package private(set) var frame: CGImage?
    /// CSS-размер viewport для кадра. Картинка в физических пикселях (Retina),
    /// а ввод принимается в CSS-пикселях — без этого размеры расходятся.
    @Published package private(set) var viewportSize: CGSize?
    @Published package private(set) var isActive = false
    /// Почему последний снимок не удался; nil, пока кадры приходят.
    @Published package private(set) var failure: String?
    /// Input admission is independent of screenshot recovery.
    @Published package private(set) var inputBlocked = false
    private var inputFeedbackGeneration: UUID? = UUID()
    /// Capture this before enqueueing input; a stopped cast has no receipt.
    package var inputReceipt: UUID? { inputFeedbackGeneration }

    package typealias CaptureFrame = @MainActor (AntiBrowserAutomationBridge) async throws -> (data: Data, cssSize: CGSize?)
    private let bridge: AntiBrowserAutomationBridge
    private let captureFrame: CaptureFrame
    private var task: Task<Void, Never>?
    /// Сколько снимков подряд не удалось (0 после успешного кадра).
    private var consecutiveFailures = 0
    /// Текст последней ошибки, записанной в лог (nil — ошибок нет).
    private var lastLoggedFailure: String?

    package init(bridge: AntiBrowserAutomationBridge,
                 captureFrame: @escaping CaptureFrame = { try await $0.screenshotFrame() }) {
        self.bridge = bridge
        self.captureFrame = captureFrame
    }

    /// - Input: нет.
    /// - Output: нет; запускает цикл снимков, если он ещё не идёт.
    /// - What: ~3 кадра/с, пока снимки удаются; при ошибках пауза растёт
    ///   (`WebBrowserCastLogic.frameDelayNanoseconds`), ошибка публикуется
    ///   в `failure` и пишется в лог.
    /// - Dependencies: `AntiBrowserAutomationBridge.screenshotFrame`,
    ///   `WebBrowserCastLogic`.
    package func start() {
        guard task == nil else { return }
        if inputFeedbackGeneration == nil { inputFeedbackGeneration = UUID() }
        isActive = true
        let bridge = bridge
        let captureFrame = captureFrame
        // `self` is looked up weakly on every frame: holding it for the whole
        // loop kept the controller (and its bridge) alive forever when the
        // view went away without `stop()`, so `deinit` never cancelled the
        // loop (audit 2026-12-11, F57).
        task = Task { [weak self] in
            while !Task.isCancelled {
                let outcome = await ScreencastController.capture(bridge, using: captureFrame)
                // No strong `self` across the sleep: the controller may go
                // away between frames, and its `deinit` cancels this loop.
                guard !Task.isCancelled, let failures = self?.apply(outcome) else { return }
                let delay = WebBrowserCastLogic.frameDelayNanoseconds(consecutiveFailures: failures)
                try? await Task.sleep(nanoseconds: delay)
            }
        }
    }

    /// - Input: нет.
    /// - Output: нет; останавливает цикл снимков.
    /// - What: отмена задачи опроса; последний кадр остаётся на экране.
    /// - Dependencies: нет.
    package func stop() {
        inputFeedbackGeneration = nil
        if inputBlocked { inputBlocked = false }
        task?.cancel()
        task = nil
        isActive = false
        failure = nil
        consecutiveFailures = 0
    }

    /// - Input: receipt captured before enqueue, operation and whether success proves an actual action.
    /// - Output: a scoped status for checked active-tab refusal only.
    /// - What: reports the bridge's specific refusal without clearing it on frame recovery
    ///   or subpixel-only scroll; ignores feedback after the controller is stopped.
    /// - Dependencies: active input bridge error (AntiBrowserBridge, 21).
    package func performInput(receipt: UUID, clearOnSuccess: Bool = true,
        _ operation: @MainActor () async throws -> Void) async {
        guard receipt == inputFeedbackGeneration, !Task.isCancelled else { return }
        do {
            try await operation()
            guard receipt == inputFeedbackGeneration, !Task.isCancelled else { return }
            if clearOnSuccess, inputBlocked { inputBlocked = false }
        } catch {
            guard receipt == inputFeedbackGeneration, !Task.isCancelled else { return }
            let failure = error as NSError
            guard failure.domain == "AntiBrowserBridge", failure.code == 21 else { return }
            if !inputBlocked { inputBlocked = true }
        }
    }

    /// - Input: мост вкладки и принадлежавший контроллеру источник кадров.
    /// - Output: картинка с CSS-размером или ошибка снимка.
    /// - What: один снимок и его декодирование; кадр, который не открывается
    ///   как картинка, тоже ошибка, а не тихий пропуск.
    /// - Dependencies: `screenshotFrame`, `NSImage`.
    private static func capture(_ bridge: AntiBrowserAutomationBridge, using captureFrame: CaptureFrame) async
        -> Result<(image: CGImage, cssSize: CGSize?), Error> {
        do {
            let shot = try await captureFrame(bridge)
            guard let image = NSImage(data: shot.data)?
                .cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                return .failure(ScreencastFrameError(byteCount: shot.data.count))
            }
            return .success((image, shot.cssSize))
        } catch {
            return .failure(error)
        }
    }

    /// - Input: итог снимка.
    /// - Output: длина текущей серии неудач (0 после кадра).
    /// - What: кадр публикуется и стирает ошибку; ошибка публикуется и
    ///   пишется в лог с троттлингом, восстановление тоже отмечается в логе.
    /// - Dependencies: `WebBrowserCastLogic.shouldLogFailure`, `AppLog`.
    private func apply(_ outcome: Result<(image: CGImage, cssSize: CGSize?), Error>) -> Int {
        switch outcome {
        case .success(let shot):
            frame = shot.image
            viewportSize = shot.cssSize
            failure = nil
            if lastLoggedFailure != nil {
                AppLog.append("cast[\(bridge.tabKey)]: frames are back after \(consecutiveFailures) failed screenshots")
                lastLoggedFailure = nil
            }
            consecutiveFailures = 0
        case .failure(let error):
            consecutiveFailures += 1
            let text = error.localizedDescription
            failure = text
            if WebBrowserCastLogic.shouldLogFailure(lastLogged: lastLoggedFailure,
                                                    current: text,
                                                    consecutiveFailures: consecutiveFailures) {
                AppLog.append("cast[\(bridge.tabKey)]: screenshot failed (\(consecutiveFailures) in a row): \(text)")
                lastLoggedFailure = text
            }
        }
        return consecutiveFailures
    }

    deinit {
        task?.cancel()
    }
}

/// Движок вернул данные снимка, которые не декодируются как картинка.
package struct ScreencastFrameError: LocalizedError, Equatable {
    /// Размер присланных данных: 0 значит пустой ответ.
    package let byteCount: Int

    package var errorDescription: String? {
        L.t(AppLocalizationKey.locChromecastBadFrame, String(byteCount))
    }
}
