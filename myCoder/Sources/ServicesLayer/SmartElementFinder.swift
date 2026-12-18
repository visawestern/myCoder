import Foundation


import MyCoderCore
import MyCoderStorage
/// Smart element finder that classifies web UI elements by their function.
///
/// When catalog selectors fail (e.g., after a website update), this module
/// scans the DOM and identifies elements by analyzing CSS classes, aria attributes,
/// SVG icons, DOM position, and element type.
///
/// ## Usage
/// ```swift
/// let result = await SmartElementFinder.findElement(
///     bridge: bridge,
///     description: "send button",
///     context: "https://www.kimi.com/"
/// )
/// if let result = result {
///     try await bridge.click(selector: result.selector)
/// }
/// ```
///
/// ## Classification Algorithm
/// 1. Scan all interactive elements (button, a, input, textarea, div[role])
/// 2. For each element, extract: classes, aria-label, data-*, text, position
/// 3. Score each ElementType based on keyword matching
/// 4. Return the highest-confidence match above threshold (0.5)
///
/// ## Fallback Chain
/// 1. Exact CSS selector from catalog
/// 2. Smart classification by keywords
/// 3. Position-based heuristics (send button in bottom-right, etc.)
/// 4. SVG icon analysis
/// 5. Manual user intervention (captcha, login)
package enum SmartElementFinder {

    /// Minimum confidence threshold for element matching
    package static let confidenceThreshold: Float = 0.7

    /// Maximum number of elements to scan
    package static let maxScanElements = 500

    // MARK: - Public API

    /// Find an element by natural language description.
    ///
    /// - Parameters:
    ///   - bridge: Browser automation bridge for DOM access
    ///   - description: Natural language description ("send button", "model selector")
    ///   - context: Current page URL or context string
    /// - Returns: Best matching element with confidence score, or nil if nothing found
    ///
    /// ## Flow
    /// 1. `analyzeDOM()` → get all interactive elements
    /// 2. `classifyAll()` → classify each element
    /// 3. `rankByDescription()` → rank by description match
    /// 4. Return best match above threshold
    /// - Input: мост автоматизации браузера, описание элемента обычными словами,
    ///   контекст страницы (сейчас не используется).
    /// - Output: лучший элемент с оценкой выше `confidenceThreshold` или nil.
    /// - What: запасной поиск, когда селекторы каталога перестали находить элемент.
    /// - Dependencies: `analyzeDOM(bridge:)`, `scoreElement(_:against:)`.
    public static func findElement(
        bridge: BrowserAutomationBridge,
        description: String,
        context: String = ""
    ) async -> SmartElementResult? {
        let analysis = await analyzeDOM(bridge: bridge)
        let descriptionLower = description.lowercased()

        var candidates: [(ElementInfo, Float)] = []

        for element in analysis.allInteractive {
            let score = scoreElement(element, against: descriptionLower)
            if score > confidenceThreshold {
                candidates.append((element, score))
            }
        }

        // Sort by confidence descending
        candidates.sort { $0.1 > $1.1 }

        guard let best = candidates.first else { return nil }

        return SmartElementResult(
            selector: best.0.selector,
            confidence: best.1,
            method: "smart-classify",
            elementType: best.0.elementType,
            text: best.0.text.isEmpty ? nil : best.0.text,
            ariaLabel: best.0.ariaLabel.isEmpty ? nil : best.0.ariaLabel,
            classes: best.0.classes,
            tagName: best.0.tagName,
            isVisible: best.0.isVisible,
            isEnabled: best.0.isEnabled,
            position: best.0.position
        )
    }

    /// Analyze the DOM and classify all interactive elements.
    ///
    /// - Parameter bridge: Browser automation bridge
    /// - Returns: DOM analysis with all interactive elements classified
    ///
    /// ## JavaScript Execution
    /// Scans for: button, a, input, textarea, [role="button"], [role="textbox"],
    /// [contenteditable], [tabindex]
    /// - Input: мост автоматизации браузера.
    /// - Output: интерактивные элементы страницы с типом и уверенностью, разложенные по
    ///   группам; при сбое скрипта или разбора JSON — пустой анализ.
    /// - What: один скрипт собирает до `maxScanElements` элементов с селектором,
    ///   атрибутами и позицией.
    /// - Dependencies: `BrowserAutomationBridge.evaluateJS`, `classifyElement`,
    ///   `computeConfidence`.
    public static func analyzeDOM(bridge: BrowserAutomationBridge) async -> DOMAnalysis {
        let js = """
        (function(){
            var selectors = [
                'button', 'a[href]', 'input', 'textarea',
                '[role="button"]', '[role="textbox"]', '[role="combobox"]',
                '[role="option"]', '[role="menuitem"]',
                '[contenteditable="true"]', '[tabindex]'
            ];
            var elements = [];
            var seen = new Set();

            selectors.forEach(function(sel) {
                document.querySelectorAll(sel).forEach(function(el) {
                    if (seen.has(el) || elements.length >= \(maxScanElements)) return;
                    seen.add(el);

                    var rect = el.getBoundingClientRect();
                    var style = window.getComputedStyle(el);
                    var visible = style.display !== 'none'
                               && style.visibility !== 'hidden'
                               && style.opacity !== '0'
                               && rect.width > 0
                               && rect.height > 0;

                    var classes = (el.className && typeof el.className === 'string')
                        ? el.className.split(/\\s+/).filter(function(c){ return c.length > 0; })
                        : [];

                    var info = {
                        selector: buildSelector(el),
                        tagName: el.tagName.toLowerCase(),
                        text: (el.innerText || el.textContent || '').trim().substring(0, 100),
                        ariaLabel: el.getAttribute('aria-label') || '',
                        classes: classes,
                        isVisible: visible,
                        isEnabled: !el.disabled && el.getAttribute('aria-disabled') !== 'true',
                        position: visible ? {
                            x: Math.round(rect.x),
                            y: Math.round(rect.y),
                            width: Math.round(rect.width),
                            height: Math.round(rect.height)
                        } : null,
                        dataTestId: el.getAttribute('data-testid') || '',
                        dataTest: el.getAttribute('data-test') || '',
                        placeholder: el.getAttribute('placeholder') || '',
                        inputType: el.getAttribute('type') || '',
                        href: el.getAttribute('href') || '',
                        contentEditable: el.getAttribute('contenteditable') || '',
                        role: el.getAttribute('role') || '',
                        ariaHasPopup: el.getAttribute('aria-haspopup') || '',
                        ariaExpanded: el.getAttribute('aria-expanded') || '',
                        svgName: getSvgName(el)
                    };
                    elements.push(info);
                });
            });

            function buildSelector(el) {
                if (el.id) return '#' + el.id;
                var path = [];
                while (el && el.nodeType === 1) {
                    var selector = el.tagName.toLowerCase();
                    if (el.id) { selector = '#' + el.id; path.unshift(selector); break; }
                    if (el.className && typeof el.className === 'string' && el.className.trim()) {
                        var classes = el.className.trim().split(/\\s+/);
                        if (classes.length <= 2) {
                            selector += '.' + classes.join('.');
                        } else {
                            selector += '.' + classes[0];
                        }
                    }
                    var parent = el.parentElement;
                    if (parent) {
                        var siblings = Array.from(parent.children).filter(function(c){
                            return c.tagName === el.tagName;
                        });
                        if (siblings.length > 1) {
                            var index = siblings.indexOf(el) + 1;
                            selector += ':nth-of-type(' + index + ')';
                        }
                    }
                    path.unshift(selector);
                    el = el.parentElement;
                    if (path.length >= 4) break;
                }
                return path.join(' > ');
            }

            function getSvgName(el) {
                var svg = el.querySelector('svg');
                if (!svg) {
                    var parent = el.parentElement;
                    if (parent && parent.tagName === 'svg') svg = parent;
                }
                if (!svg) return '';
                return svg.getAttribute('name') || svg.getAttribute('data-name') || '';
            }

            return JSON.stringify(elements);
        })();
        """
        guard let json = (try? await bridge.evaluateJS(js)) as? String,
              let data = json.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return DOMAnalysis(buttons: [], inputs: [], dropdowns: [], links: [], allInteractive: [])
        }

        let elements: [ElementInfo] = raw.compactMap { dict in
            guard let selector = dict["selector"] as? String,
                  let tagName = dict["tagName"] as? String else { return nil }

            let text = dict["text"] as? String ?? ""
            let ariaLabel = dict["ariaLabel"] as? String ?? ""
            let classes = dict["classes"] as? [String] ?? []
            let isVisible = dict["isVisible"] as? Bool ?? false
            let isEnabled = dict["isEnabled"] as? Bool ?? false

            var position: ElementPosition?
            if let posDict = dict["position"] as? [String: Any],
               let x = posDict["x"] as? Double,
               let y = posDict["y"] as? Double,
               let w = posDict["width"] as? Double,
               let h = posDict["height"] as? Double {
                position = ElementPosition(x: x, y: y, width: w, height: h)
            }

            let elementType = classifyElement(
                tagName: tagName,
                classes: classes,
                ariaLabel: ariaLabel,
                text: text,
                role: dict["role"] as? String ?? "",
                ariaHasPopup: dict["ariaHasPopup"] as? String ?? "",
                inputType: dict["inputType"] as? String ?? "",
                placeholder: dict["placeholder"] as? String ?? "",
                contentEditable: dict["contentEditable"] as? String ?? "",
                svgName: dict["svgName"] as? String ?? "",
                dataTestId: dict["dataTestId"] as? String ?? "",
                position: position
            )

            let confidence = computeConfidence(
                elementType: elementType,
                tagName: tagName,
                classes: classes,
                ariaLabel: ariaLabel,
                text: text,
                svgName: dict["svgName"] as? String ?? ""
            )

            return ElementInfo(
                selector: selector,
                tagName: tagName,
                text: text,
                ariaLabel: ariaLabel,
                classes: classes,
                isVisible: isVisible,
                isEnabled: isEnabled,
                position: position,
                elementType: elementType,
                confidence: confidence
            )
        }

        let buttons = elements.filter { $0.elementType == .sendButton || $0.tagName == "button" }
        let inputs = elements.filter { $0.elementType == .input }
        let dropdowns = elements.filter { $0.elementType == .modelDropdown || $0.elementType == .effortToggle }
        let links = elements.filter { $0.tagName == "a" }

        return DOMAnalysis(
            buttons: buttons,
            inputs: inputs,
            dropdowns: dropdowns,
            links: links,
            allInteractive: elements
        )
    }

    // MARK: - Classification

    /// Classify an element by its attributes
    /// - Input: тег, классы, aria-атрибуты, текст, роль, тип поля, иконка, test-id и
    ///   позиция элемента.
    /// - Output: тип элемента с наибольшей оценкой или `.unknown`.
    /// - What: оценивает каждый известный тип и выбирает лучший.
    /// - Dependencies: `scoreClassification`.
    package static func classifyElement(
        tagName: String,
        classes: [String],
        ariaLabel: String,
        text: String,
        role: String,
        ariaHasPopup: String,
        inputType: String,
        placeholder: String,
        contentEditable: String,
        svgName: String,
        dataTestId: String,
        position: ElementPosition?
    ) -> ElementType {
        let classesStr = classes.joined(separator: " ").lowercased()
        let ariaLabelLower = ariaLabel.lowercased()
        let textLower = text.lowercased()
        let dataTestIdLower = dataTestId.lowercased()

        // Score each type
        var scores: [(ElementType, Float)] = []

        for type in ElementType.allCases where type != .unknown {
            let score = scoreClassification(
                type: type,
                tagName: tagName,
                classesStr: classesStr,
                ariaLabelLower: ariaLabelLower,
                textLower: textLower,
                role: role,
                ariaHasPopup: ariaHasPopup,
                inputType: inputType,
                placeholder: placeholder,
                contentEditable: contentEditable,
                svgName: svgName,
                dataTestIdLower: dataTestIdLower,
                position: position
            )
            if score > 0 {
                scores.append((type, score))
            }
        }

        scores.sort { $0.1 > $1.1 }
        return scores.first?.0 ?? .unknown
    }
}
