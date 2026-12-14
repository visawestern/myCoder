import Foundation
import MyCoderCore
import MyCoderStorage

extension AntiBrowserAutomationBridge {
    /// - Input: CSS-селектор элемента.
    /// - Output: innerText первого matching элемента или "".
    /// - What: чтение текста первого элемента по селектору.
    /// - Dependencies: `evaluate`, `WebJSString`.
    package func readText(selector: String) async throws -> String {
        let script = """
        (() => { const el = document.querySelector(\(WebJSString.encode(selector))); return el ? el.innerText : ''; })()
        """
        return (try await evaluate(script) as? String) ?? ""
    }

    /// Last matching element (F-LLM-3): a bound remote chat accumulates
    /// answers; querySelector (first match) watched the OLDEST one forever,
    /// so a new answer was never observed and the turn timed out.
    /// - Input: CSS-селектор элементов.
    /// - Output: innerText последнего элемента или "".
    /// - What: чтение текста последнего matching элемента.
    /// - Dependencies: `evaluate`, `WebJSString`.
    package func readTextLast(selector: String) async throws -> String {
        let script = """
        (() => { const els = document.querySelectorAll(\(WebJSString.encode(selector))); const el = els[els.length - 1]; return el ? el.innerText : ''; })()
        """
        return (try await evaluate(script) as? String) ?? ""
    }

    /// - Input: CSS-селектор элемента.
    /// - Output: фингерпринт (длина разметки:число узлов) или "".
    /// - What: лёгкий DOM-отпечаток первого matching элемента.
    /// - Dependencies: `evaluate`, `WebJSString`.
    package func responseFingerprint(selector: String) async throws -> String {
        let script = """
        (() => {
          const el = document.querySelector(\(WebJSString.encode(selector)));
          if (!el) return '';
          const nodes = [...el.querySelectorAll('*')].length;
          return (el.innerHTML || '').length + ':' + nodes;
        })()
        """
        return (try await evaluate(script) as? String) ?? ""
    }

    /// Fingerprint of the LAST matching element (F-LLM-3), mirroring
    /// `readTextLast` so baseline/stability checks watch the newest answer.
    /// - Input: CSS-селектор элементов.
    /// - Output: фингерпринт последнего matching элемента или "".
    /// - What: лёгкий DOM-отпечаток последнего элемента.
    /// - Dependencies: `evaluate`, `WebJSString`.
    package func responseFingerprintLast(selector: String) async throws -> String {
        let script = """
        (() => {
          const els = document.querySelectorAll(\(WebJSString.encode(selector)));
          const el = els[els.length - 1];
          if (!el) return '';
          const nodes = [...el.querySelectorAll('*')].length;
          return (el.innerHTML || '').length + ':' + nodes;
        })()
        """
        return (try await evaluate(script) as? String) ?? ""
    }
}
