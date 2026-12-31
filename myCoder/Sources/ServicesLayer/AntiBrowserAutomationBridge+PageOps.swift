import Foundation
import MyCoderCore
import MyCoderStorage

/// Fractional wheel motion for one immutable bridge key and configuration.
struct BrowserScrollRemainder {
    let generation = UUID()
    var x = 0.0
    var y = 0.0
}

/// Страничные операции и прямые действия моста AntiBrowser: проверки
/// элементов, текст и адрес страницы, cookies, снимки, остановка генерации и
/// управление кастом. Вынесено из основного файла моста (потолок 600 строк);
/// ходят через `page`/`post`, которые поэтому видны в модуле.
extension AntiBrowserAutomationBridge {

    /// - Input: CSS-селектор.
    /// - Output: true, если элемент есть и виден.
    /// - What: проверка без ожидания.
    /// - Dependencies: `evaluate`.
    package func exists(selector: String) async throws -> Bool {
        let script = """
        (() => { const el = document.querySelector(\(WebJSString.encode(selector))); return !!el && el.getClientRects().length > 0; })()
        """
        return (try await evaluate(script) as? Bool) ?? false
    }

    /// - Input: нет.
    /// - Output: видимый текст страницы или пустая строка.
    /// - What: `/page/text`.
    /// - Dependencies: `page`.
    package func pageText() async throws -> String {
        let result = try await page("text")
        return (result["text"] as? String) ?? ""
    }

    /// - Input: нет.
    /// - Output: текущий адрес вкладки или пустая строка.
    /// - What: `/page/state`.
    /// - Dependencies: `page`.
    package func currentURL() async throws -> String {
        let result = try await page("state")
        return (result["url"] as? String) ?? ""
    }

    /// - Input: нет.
    /// - Output: cookies вкладки; неполные записи пропускаются.
    /// - What: `/cookies/get` по ключу вкладки.
    /// - Dependencies: `post`, `BrowserCookie`.
    package func cookies() async throws -> [BrowserCookie] {
        let result = try await post("/cookies/get", ["tab_key": tabKey])
        guard let cookies = result["cookies"] as? [[String: Any]] else { return [] }
        return cookies.compactMap { c in
            guard let name = c["name"] as? String,
                  let value = c["value"] as? String else { return nil }
            return BrowserCookie(
                name: name,
                value: value,
                domain: c["domain"] as? String ?? "",
                path: c["path"] as? String ?? "/",
                expiresEpoch: c["expires"] as? Double,
                httpOnly: c["httpOnly"] as? Bool ?? false,
                secure: c["secure"] as? Bool ?? false)
        }
    }

    /// - Input: cookies для установки.
    /// - Output: нет.
    /// - What: `/cookies/set` по ключу вкладки.
    /// - Dependencies: `post`.
    package func setCookies(_ cookies: [BrowserCookie]) async throws {
        let list = cookies.map { c -> [String: Any] in
            var d: [String: Any] = [
                "name": c.name,
                "value": c.value,
                "domain": c.domain,
                "path": c.path,
                "httpOnly": c.httpOnly,
                "secure": c.secure,
            ]
            if let expires = c.expiresEpoch { d["expires"] = expires }
            return d
        }
        _ = try await post("/cookies/set", ["tab_key": tabKey, "cookies": list])
    }

    /// - Input: пары ключ-значение.
    /// - Output: нет.
    /// - What: записывает localStorage текущей страницы.
    /// - Dependencies: `page`.
    package func setLocalStorage(_ values: [String: String]) async throws {
        _ = try await page("local-storage", ["values": values])
    }

    /// - Input: селектор (не используется: движок снимает всю вкладку).
    /// - Output: PNG всего кадра.
    /// - What: требование протокола моста; обрезку делает вызывающий.
    /// - Dependencies: `screenshotFrame`.
    package func screenshot(selector: String?) async throws -> Data {
        // Движок отдаёт только кадр всей вкладки; обрезку по элементу делает
        // вызывающий. Раньше здесь вычислялся прямоугольник элемента и
        // результат выбрасывался — лишний запрос без пользы.
        try await screenshotFrame().data
    }

    /// Скриншот + CSS-размер viewport. Картинка приходит в физических
    /// пикселях (Retina 2×), а /act/click принимает CSS-пиксели — касту нужен
    /// этот размер, иначе клики уходят мимо элементов.
    /// - Input: нет
    /// - Output: (data: Data, cssSize: CGSize?)
    /// - What: Скриншот + CSS-размер viewport. Картинка приходит в физических пикселях (Retina 2×), а /act/click принимает CSS-пиксели — касту нужен этот размер, иначе клики уходят мимо элементов.
    /// - Dependencies: `CGSize`
    package func screenshotFrame() async throws -> (data: Data, cssSize: CGSize?) {
        let result = try await page("screenshot")
        guard let base64 = result["data"] as? String,
              let data = Data(base64Encoded: base64) else {
            throw error(20, "Скриншот не удался")
        }
        var cssSize: CGSize?
        if let width = result["css_width"] as? Double,
           let height = result["css_height"] as? Double,
           width > 0, height > 0 {
            cssSize = CGSize(width: width, height: height)
        }
        return (data, cssSize)
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: кликает видимую кнопку остановки, если она есть, затем жмёт Escape.
    /// - Dependencies: `evaluate`, `post`.
    package func stopGeneration() async throws {
        let script = """
        (() => {
          const sels = ['[data-testid="stop-button"]',
                        'button[aria-label*="stop" i]',
                        'button[aria-label*="остановить" i]',
                        'button[class*="stop"]'];
          for (const s of sels) {
            const b = [...document.querySelectorAll(s)].find(el => el.getClientRects().length > 0);
            if (b) {
              const r = b.getBoundingClientRect();
              return {x: r.left + r.width / 2, y: r.top + r.height / 2};
            }
          }
          return null;
        })()
        """
        try await withBrowserInput { input in
            if let point = try await input.evaluate(script) as? [String: Any],
               let x = point["x"] as? Double,
               let y = point["y"] as? Double {
                try await input.send("/act/click", ["x": x, "y": y])
                try await Task.sleep(nanoseconds: 150_000_000)
            }
            try await input.send("/act/key", ["key": "Escape"])
        }
    }

    /// - Input: пауза в миллисекундах.
    /// - Output: нет.
    /// - What: ожидание без ошибки при отмене задачи.
    /// - Dependencies: `Task.sleep`.
    package func wait(ms: Int) async {
        try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
    }

    /// - Input: текст скрипта JavaScript.
    /// - Output: результат скрипта.
    /// - What: имя из протокола моста для `evaluate`.
    /// - Dependencies: `evaluate`.
    package func evaluateJS(_ script: String) async throws -> Any? {
        try await evaluate(script)
    }

    /// - Input: байты картинки и её MIME-тип.
    /// - Output: true, если на странице нашлось видимое поле ввода.
    /// - What: вставляет файл в поле ввода событием paste.
    /// - Dependencies: `evaluate`, `WebJSString`.
    package func attachImageToComposer(data: Data, mime: String) async throws -> Bool {
        let b64 = data.base64EncodedString()
        let script = """
        (async () => {
          const bytes = Uint8Array.from(atob(\(WebJSString.encode(b64))), c => c.charCodeAt(0));
          const file = new File([bytes], 'attachment.png', {type: \(WebJSString.encode(mime))});
          const dt = new DataTransfer();
          dt.items.add(file);
          const targets = [...document.querySelectorAll('div[contenteditable="true"], textarea')]
            .filter(el => el.getClientRects().length > 0);
          if (!targets.length) return false;
          const target = targets[0];
          target.focus();
          target.dispatchEvent(new ClipboardEvent('paste', {clipboardData: dt, bubbles: true, cancelable: true}));
          return true;
        })()
        """
        return (try await evaluate(script) as? Bool) ?? false
    }

    // MARK: - Управление кастом (дополнительно к протоколу)

    /// - Input: координаты в CSS-пикселях.
    /// - Output: нет.
    /// - What: клик каста в точку через `/act/click`.
    /// - Dependencies: `post`.
    package func clickAt(x: Double, y: Double) async throws {
        try await activeInput("/act/click", ["x": x, "y": y])
    }

    /// - Input: CSS-pixel deltas, possibly fractional from a trackpad.
    /// - Output: sends whole signed pixels only, or rejects invalid values.
    /// - What: retains subpixel motion for this bridge without a REST call.
    /// - Dependencies: activeInput, scrollRemainder.
    package func scrollBy(dx: Double, dy: Double) async throws {
        try Task.checkCancellation()
        guard dx != 0 || dy != 0 else { return }
        let connection = browserConnection
        try await withBrowserInput(connection: connection) { input in
            let (wholeX, wholeY, generation) = try withBrowserConnection { current in
                try Task.checkCancellation()
                guard current == connection, !isRetiredForScroll else { throw CancellationError() }
                return try scrollRemainder.withLock { remainder in
                    let x = try scrollAxis(remainder.x + dx)
                    let y = try scrollAxis(remainder.y + dy)
                    remainder.x = x.remaining
                    remainder.y = y.remaining
                    return (x.whole, y.whole, remainder.generation)
                }
            }
            guard wholeX != 0 || wholeY != 0 else { return }
            do {
                try await input.send("/act/scroll", ["dx": wholeX, "dy": wholeY]) {
                    guard self.scrollRemainder.withLock({ $0.generation == generation }) else {
                        throw CancellationError()
                    }
                }
            } catch {
                // A failed or retired action is not replayed, nor can it
                // discard the next connection's wheel state.
                resetScrollRemainder(ifCurrent: generation)
                throw error
            }
        }
    }

    /// - Input: optional generation of the failed action.
    /// - Output: resets the matching bridge's wheel residue only.
    /// - What: old failed requests cannot clear a new configuration's motion.
    /// - Dependencies: scrollRemainder.
    func resetScrollRemainder(ifCurrent generation: UUID? = nil) {
        scrollRemainder.withLock { remainder in
            if let generation, generation != remainder.generation { return }
            remainder = BrowserScrollRemainder()
        }
    }

    /// - Input: signed total wheel motion for an axis.
    /// - Output: a JSON integer within Int32 and the unspent fraction.
    /// - What: truncates toward zero; corrects only floating-point noise
    ///   within four ULPs of a nonzero integer.
    /// - Dependencies: Double, Int32.
    private func scrollAxis(_ total: Double) throws -> (whole: Int, remaining: Double) {
        guard total.isFinite else { throw error(23, "Browser scroll delta must be finite") }
        let nearest = total.rounded(.toNearestOrAwayFromZero)
        let isIntegral = abs(nearest) >= 1 && abs(nearest - total) <= 4 * total.ulp
        let value = isIntegral ? nearest : total.rounded(.towardZero)
        guard let whole = Int32(exactly: value) else {
            throw error(23, "Browser scroll delta exceeds the supported integer range")
        }
        return (Int(whole), isIntegral ? 0 : total - value)
    }

    /// - Input: текст и координаты поля.
    /// - Output: нет.
    /// - What: клик в точку, пауза 200 мс и ввод текста.
    /// - Dependencies: `post`.
    package func typeTextAt(_ text: String, x: Double, y: Double) async throws {
        try await withBrowserInput { input in
            try await input.send("/act/click", ["x": x, "y": y])
            try await Task.sleep(nanoseconds: 200_000_000)
            try await input.send("/act/type", ["text": text])
        }
    }
}
