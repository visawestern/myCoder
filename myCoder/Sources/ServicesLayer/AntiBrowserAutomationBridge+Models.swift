import Foundation

import MyCoderCore
import MyCoderStorage

/// Чтение списка моделей со страницы веб-провайдера. Вынесено из
/// `AntiBrowserAutomationBridge.swift`, чтобы основной файл моста остался
/// в пределах 600 строк после добавления восстановления вкладки и токена.
extension AntiBrowserAutomationBridge {
    /// - Input: CSS-селектор пункта списка моделей.
    /// - Output: непустые тексты всех найденных пунктов.
    /// - What: читает подписи моделей каталожным селектором.
    /// - Dependencies: `evaluate`, `WebJSString`.
    package func readModelItems(modelItemSelector: String) async throws -> [String] {
        let script = """
        (() => [...document.querySelectorAll(\(WebJSString.encode(modelItemSelector)))]
          .map(e => (e.innerText || '').trim()).filter(t => t.length > 0))()
        """
        return (try await evaluate(script) as? [String]) ?? []
    }

    /// - Input: CSS-селектор пункта списка моделей.
    /// - Output: кандидаты с видимостью/доступностью для разбора каталога.
    /// - What: снимок пунктов по селектору с геометрией и флагами.
    /// - Dependencies: `evaluate`, `WebJSString`, `WebModelDOMItem`.
    package func readModelCandidates(modelItemSelector: String) async throws -> [WebModelDOMItem] {
        let script = """
        (() => [...document.querySelectorAll(\(WebJSString.encode(modelItemSelector)))].map(e => {
          const r = e.getBoundingClientRect();
          return {
            label: (e.innerText || '').trim().split('\\n')[0],
            fullText: (e.innerText || '').trim(),
            identity: e.id || e.className || e.tagName,
            isVisible: r.width > 0 && r.height > 0,
            isSelectable: !e.disabled,
            isDisabled: !!e.disabled,
            isLeaf: e.children.length === 0,
            sourceSelector: \(WebJSString.encode(modelItemSelector)),
          };
        }))()
        """
        guard let items = try await evaluate(script) as? [[String: Any]] else { return [] }
        return items.compactMap { d in
            guard let label = d["label"] as? String else { return nil }
            return WebModelDOMItem(
                label: label,
                identity: d["identity"] as? String ?? "",
                isVisible: d["isVisible"] as? Bool ?? false,
                isSelectable: d["isSelectable"] as? Bool ?? true,
                isDisabled: d["isDisabled"] as? Bool ?? false,
                isLeaf: d["isLeaf"] as? Bool ?? true,
                sourceSelector: d["sourceSelector"] as? String ?? modelItemSelector,
                fullText: d["fullText"] as? String)
        }
    }

    /// - Input: нет.
    /// - Output: видимые пункты открытых меню/диалогов (без сайдбара).
    /// - What: запасной поиск моделей, когда селекторы каталога устарели.
    /// - Dependencies: `evaluate`, `WebModelDOMItem`.
    package func readVisibleModelCandidates() async throws -> [WebModelDOMItem] {
        let script = """
        (() => {
          const sels = ["[role='option']", "[role='menuitem']",
                        "[class*='model-item']", "[class*='model-option']"];
          const out = [];
          for (const s of sels) {
            for (const e of document.querySelectorAll(s)) {
              const r = e.getBoundingClientRect();
              if (r.width <= 0 || r.height <= 0) continue;
              const inSurface = !!e.closest('[data-state="open"],[role="dialog"],'
                + '[class*="popover"],[class*="picker"],[class*="menu"]');
              const inSidebar = !!e.closest('[class*="sidebar"],[id*="sidebar"]');
              if (inSidebar && !inSurface) continue;
              out.push({
                label: (e.innerText || '').trim().split('\\n')[0],
                fullText: (e.innerText || '').trim(),
                identity: e.id || e.className || e.tagName,
                isVisible: true,
                isSelectable: !e.disabled,
                isDisabled: !!e.disabled,
                isLeaf: e.children.length === 0,
                sourceSelector: s,
              });
            }
          }
          return out;
        })()
        """
        guard let items = try await evaluate(script) as? [[String: Any]] else { return [] }
        return items.compactMap { d in
            guard let label = d["label"] as? String else { return nil }
            return WebModelDOMItem(
                label: label,
                identity: d["identity"] as? String ?? "",
                isVisible: true,
                isSelectable: d["isSelectable"] as? Bool ?? true,
                isDisabled: d["isDisabled"] as? Bool ?? false,
                isLeaf: d["isLeaf"] as? Bool ?? true,
                sourceSelector: d["sourceSelector"] as? String ?? "",
                fullText: d["fullText"] as? String)
        }
    }
}
