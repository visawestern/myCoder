import Foundation

import MyCoderCore
import MyCoderStorage
/// Discovery of the real model list from a vendor's web UI (plan Раздел 13 п.4).
package enum WebModelDiscovery {
    /// A provider can refresh its model list when it has a non-empty dropdown selector.
    /// - Input: `config` — WebProviderConfig
    /// - Output: Bool
    /// - What: A provider can refresh its model list when it has a non-empty dropdown selector.
    /// - Dependencies: `WebProviderConfig`, `WebProviderCatalog.loadBundled`
    package static func canRefresh(_ config: WebProviderConfig) -> Bool {
        (try? WebProviderCatalog.loadBundled().selectors(for: config.vendor.id))?.modelDropdown.isEmpty == false
    }

    /// Read the vendor's model dropdown via the browser bridge and return the
    /// real parsed models. Returns nil if the dropdown isn't found, is empty,
    /// or throws — never silently successful with stale data.
    /// - Input: `bridge` — BrowserAutomationBridge, `dropdownSelector` — String, `vendor` — WebChatVendor, `includeAllModels` — Bool, `internalComplete` — (([DirectChatMessage]) async throws -> String)?
    /// - Output: [WebProviderModel]?
    /// - What: Read the vendor's model dropdown via the browser bridge and return the real parsed models. Returns nil if the dropdown isn't found, is empty, or throws — never silently successful with stale data.
    /// - Dependencies: `BrowserAutomationBridge`, `WebChatVendor`, `DirectChatMessage`, `WebProviderModel`, `WebProviderCatalog.loadBundled`, `New`
    package static func discover(using bridge: BrowserAutomationBridge,
                        dropdownSelector: String,
                        vendor: WebChatVendor,
                        includeAllModels: Bool = false,
                        internalComplete: (([DirectChatMessage]) async throws -> String)? = nil) async -> [WebProviderModel]? {
        // Resolve vendor-specific selectors from the catalog.
        let catalogEntry = try? WebProviderCatalog.loadBundled().selectors(for: vendor.id)
        let modelItemSelector = catalogEntry?.modelItem ?? "div.model-item"
        let fallbackItemSelector = "[role='option'], [class*='model'], [class*='option'], li[class*='model']"

        // Audit 2026-09-08 (ChatGPT): the 2026 UI has NO model switcher — the
        // broad `button[aria-haspopup='listbox']` fallback matches an unrelated
        // composer button, whose menu yields only UI chrome. When the specific
        // switcher is absent but the Reasoning pill is present, skip the wild
        // goose chase and go straight to the mode fallback.
        if vendor == .chatgpt,
           (try? await bridge.exists(selector: "button[data-testid*='model-switcher']")) != true {
            if let pillModels = await chatGPTModeFallback(using: bridge, vendor: vendor) {
                return pillModels
            }
        }

        do {
            // Wait for the model button to be present (up to 10s).
            var modelBtnFound = false
            for _ in 0..<20 {
                if (try? await bridge.exists(selector: dropdownSelector)) ?? false {
                    modelBtnFound = true
                    break
                }
                await bridge.wait(ms: 500)
            }

            // Fallback: if selector not found, try clicking a catalog-defined
            // New Chat label to enter chat mode.
            if !modelBtnFound {
                // First try catalog-specific newChatSelector (e.g. ".new-chat")
                if let newChatSel = catalogEntry?.newChatSelector,
                   (try? await bridge.exists(selector: newChatSel)) == true {
                    try? await bridge.click(selector: newChatSel)
                    await bridge.wait(ms: 2000)
                    for _ in 0..<25 {
                        if (try? await bridge.exists(selector: dropdownSelector)) == true {
                            modelBtnFound = true
                            break
                        }
                        await bridge.wait(ms: 300)
                    }
                }
                // Then try text-based new chat buttons
                if !modelBtnFound {
                    let newChatTexts = catalogEntry?.newChatTexts ?? ["New Chat", "Новый чат", "新对话"]
                    var clicked = false
                    for text in newChatTexts {
                        if (try? await bridge.clickByText(selector: "button, a, div", text: text)) == true {
                            clicked = true
                            break
                        }
                    }
                    if !clicked, (try? await bridge.exists(selector: "[class*='new-chat']")) == true {
                        try? await bridge.click(selector: "[class*='new-chat']")
                        clicked = true
                    }
                    if !clicked, (try? await bridge.exists(selector: "[data-testid*='new']")) == true {
                        try? await bridge.click(selector: "[data-testid*='new']")
                        clicked = true
                    }
                    if clicked {
                        await bridge.wait(ms: 2000)
                        for _ in 0..<25 {
                            if (try? await bridge.exists(selector: dropdownSelector)) == true {
                                modelBtnFound = true
                                break
                            }
                            await bridge.wait(ms: 300)
                        }
                    }
                }
            }

            // Modern web UIs may expose the model switcher as an accessible
            // button with no stable test id. Use the visible vendor label as a
            // bounded fallback, never a generic "button" discovery result.
            if !modelBtnFound {
                let vendorLabels: [String]
                switch vendor {
                case .chatgpt: vendorLabels = ["ChatGPT"]
                case .kimi: vendorLabels = ["Kimi"]
                case .qwen: vendorLabels = ["Qwen"]
                case .claude: vendorLabels = ["Claude"]
                case .custom: vendorLabels = []
                }
                for label in vendorLabels {
                    if (try? await bridge.clickByText(selector: "button, [role='button']", text: label)) == true {
                        await bridge.wait(ms: 500)
                        modelBtnFound = true
                        break
                    }
                }
            }

            guard modelBtnFound else {
                AppLog.append("[discover] \(vendor.rawValue): model button NOT found → fallback")
                // Универсальный путь: разметка сайта могла измениться.
                // Внутренняя модель читает снимок DOM и возвращает названия,
                // которые затем проходят строгую проверку.
                if let discovered = await WebModelLLMDiscovery.discover(
                    using: bridge, vendor: vendor, complete: internalComplete) {
                    return discovered
                }
                return await chatGPTModeFallback(using: bridge, vendor: vendor)
            }

            // Open the vendor dropdown and inspect structured visible leaf nodes.
            AppLog.append("[discover] \(vendor.rawValue): clicking dropdown '\(dropdownSelector)'")
            try await bridge.click(selector: dropdownSelector)
            try? await bridge.waitForSelector(selector: modelItemSelector, timeout: 5000)

            let candidateSelectors = [modelItemSelector,
                                      "[role='option']",
                                      "[role='menuitem']",
                                      "[class*='model-item']"]
            var candidates: [WebModelDOMItem] = []
            for selector in candidateSelectors {
                candidates.append(contentsOf: (try? await bridge.readModelCandidates(modelItemSelector: selector)) ?? [])
            }
            // Some vendors render secondary model columns without the vendor's
            // model-item class/role. Scan only visible menu surfaces as a bounded
            // fallback; strict vendor validation still rejects headings/efforts.
            candidates.append(contentsOf: (try? await bridge.readVisibleModelCandidates()) ?? [])
            let validNames = validatedNames(candidates, vendor: vendor)
            AppLog.append("[discover] \(vendor.rawValue): candidates=\(candidates.count) valid=\(validNames.count) \(validNames.prefix(6))")
            if validNames.isEmpty {
                // A login wall (ChatGPT 2026: the "model switcher" slot opens a
                // Sign-in CTA on a logged-out page) produces candidates that
                // are all UI chrome. Detect and report honestly instead of
                // feeding a misleading "model list failed" or sidebar noise.
                if await isLoginWall(using: bridge) {
                    AppLog.append("[discover] \(vendor.rawValue): login wall detected")
                    return []
                }

                // Text fallback is still strict; it cannot bypass the vendor
                // validator.
                let text = try await bridge.readText(selector: dropdownSelector)
                AppLog.append("[discover] \(vendor.rawValue): DOM candidates empty; text fallback=\(text.prefix(80))")
                let parsed = WebModelListParser.parse(dropdownText: text, vendor: vendor)
                if !parsed.isEmpty {
                    let limited = vendor == .chatgpt && !includeAllModels ? Array(parsed.prefix(1)) : parsed
                    return limited.map { liveModel($0) }
                }

                let universalText = try await bridge.readText(selector: fallbackItemSelector)
                let universalParsed = WebModelListParser.parse(dropdownText: universalText, vendor: vendor)
                if universalParsed.isEmpty {
                    // Последний запасной путь: DOM внутренней моделью. Это
                    // покрывает и 2026-UI ChatGPT без списка моделей, и
                    // сайты, у которых сменились классы/роли меню.
                    if let discovered = await WebModelLLMDiscovery.discover(
                        using: bridge, vendor: vendor, complete: internalComplete) {
                        return discovered
                    }
                    return await chatGPTModeFallback(using: bridge, vendor: vendor)
                }
                let capped = vendor == .chatgpt && !includeAllModels ? Array(universalParsed.prefix(1)) : universalParsed
                return capped.map { WebProviderModel(name: $0) }
            }

            let limited = vendor == .chatgpt && !includeAllModels ? Array(validNames.prefix(1)) : validNames
            return limited.map { liveModel($0) }
        } catch {
            if let discovered = await WebModelLLMDiscovery.discover(
                using: bridge, vendor: vendor, complete: internalComplete) {
                return discovered
            }
            return await chatGPTModeFallback(using: bridge, vendor: vendor)
        }
    }

    /// Detects a vendor login wall (the embedded page shows Sign-in CTAs).
    /// Live evidence (ChatGPT 2026-09-06): a logged-out chatgpt.com still
    /// renders a composer, but the body carries "Войдите в систему" CTAs and
    /// the "model switcher" opens a Sign-in overlay — discovery then scraped
    /// login chrome as "model candidates". The login marker alone is decisive.
    /// - Input: `bridge` — BrowserAutomationBridge
    /// - Output: Bool
    /// - What: Detects a vendor login wall (the embedded page shows Sign-in CTAs). Live evidence (ChatGPT 2026-09-06): a logged-out chatgpt.com still renders a composer, but the body carries "Войдите в систему" CTAs and the "model switcher" opens a Sign-in overlay — discovery then scraped login chrome as "model candidates". The login marker alone is decisive.
    /// - Dependencies: `BrowserAutomationBridge`
    package static func isLoginWall(using bridge: BrowserAutomationBridge) async -> Bool {
        let text = ((try? await bridge.pageText()) ?? "").lowercased()
        let loginMarkers = [
            "войдите в систему", "зарегистрироваться бесплатно", "войти в систему",
            "log in to continue", "sign up free", "create an account",
            "continue with google", "войти через google"
        ]
        return loginMarkers.contains { text.contains($0) }
    }

    /// True when the model's menu item carries a tier/plan gate ("Upgrade" /
    /// "Pro or Max" / "Требуется тариф") — clicking such items navigates the
    /// page to an upsell screen instead of selecting a model (live Claude
    /// evidence 2026-09-06: /upgrade?from=model_selector killed the session).
    /// - Input: `bridge` — BrowserAutomationBridge, `modelItemSelector` — String, `label` — String
    /// - Output: Bool
    /// - What: True when the model's menu item carries a tier/plan gate ("Upgrade" / "Pro or Max" / "Требуется тариф") — clicking such items navigates the page to an upsell screen instead of selecting a model (live Claude evidence 2026-09-06: /upgrade?from=model_selector killed the session).
    /// - Dependencies: `BrowserAutomationBridge`
    package static func menuItemIsUpgradeGated(using bridge: BrowserAutomationBridge,
                                       modelItemSelector: String,
                                       label: String) async -> Bool {
        guard let items = try? await bridge.readModelCandidates(modelItemSelector: modelItemSelector) else {
            return false
        }
        let gateMarkers = [
            "upgrade", "требуется обновление тарифа", "требуется тариф",
            "нужен pro", "перейдите на", "unlock", "разблокировать"
        ]
        for item in items where item.label.trimmingCharacters(in: .whitespaces) == label {
            let full = item.displayFullText.lowercased()
            return gateMarkers.contains { full.contains($0) }
        }
        return false
    }

    /// The 2026 ChatGPT web UI (free accounts) has NO model switcher at all:
    /// one automatic model plus a Reasoning on/off composer pill
    /// ("Размышление"/"Thinking", aria-pressed). When a site redesign removes
    /// the dropdown, the provider is still perfectly usable — the honest
    /// representation is the mode presets the UI actually exposes, instead
    /// of reporting a discovery failure for a page that has nothing to find.
    /// - Input: `bridge` — BrowserAutomationBridge, `vendor` — WebChatVendor
    /// - Output: [WebProviderModel]?
    /// - What: The 2026 ChatGPT web UI (free accounts) has NO model switcher at all: one automatic model plus a Reasoning on/off composer pill ("Размышление"/"Thinking", aria-pressed). When a site redesign removes the dropdown, the provider is still perfectly usable — the honest representation is the mode presets the UI actually exposes, instead of reporting a discovery failure for a page that has nothing to find.
    /// - Dependencies: `BrowserAutomationBridge`, `WebChatVendor`, `WebProviderModel`, `ChatGPT`, `Auto`, `Reasoning`
    private static func chatGPTModeFallback(using bridge: BrowserAutomationBridge,
                                            vendor: WebChatVendor) async -> [WebProviderModel]? {
        guard vendor == .chatgpt else { return nil }
        // Read the composer reasoning pill if present ("Размышление"/"Thinking").
        let pillText = (try? await bridge.readText(selector: "button.__composer-pill")) ?? ""
        let hasReasoningPill = !pillText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasReasoningPill else { return nil }
        return [
            WebProviderModel(name: "ChatGPT Auto (Reasoning)",
                             description: "Automatic 2026 model with the Reasoning composer toggle",
                             availableEfforts: [.low, .high],
                             discoveryStatus: .active,
                             isLiveDiscovered: true,
                             isSelectable: true,
                             discoveryMessage: "Detected the Reasoning composer pill; no manual model switcher on this account tier."),
            WebProviderModel(name: "ChatGPT Auto (Instant)",
                             description: "Automatic 2026 model without reasoning",
                             availableEfforts: [],
                             discoveryStatus: .active,
                             isLiveDiscovered: true,
                             isSelectable: true,
                             discoveryMessage: "Composer auto mode without the Reasoning pill.")
        ]
    }

    /// - Input: `name` — имя модели.
    /// - Output: модель с активным discovery-статусом.
    /// - What: помечает модель найденной в живом списке.
    /// - Dependencies: `WebProviderModel`.
    private static func liveModel(_ name: String) -> WebProviderModel {
        WebProviderModel(name: name,
                         discoveryStatus: .active,
                         isLiveDiscovered: true)
    }

    /// - Input: DOM-кандидаты и вендор.
    /// - Output: уникальные нормализованные имена видимых/выбираемых листьев.
    /// - What: фильтрует по видимости/выбору/disabled/leaf и дедуплицирует.
    /// - Dependencies: `WebModelDOMItem`, `WebModelListParser.normalize`.
    private static func validatedNames(_ candidates: [WebModelDOMItem], vendor: WebChatVendor) -> [String] {
        var seen = Set<String>()
        return candidates.compactMap { candidate in
            guard candidate.isVisible, candidate.isSelectable, !candidate.isDisabled, candidate.isLeaf,
                  let name = WebModelListParser.normalize(candidate.label, vendor: vendor) else { return nil }
            let key = name.lowercased()
            guard seen.insert(key).inserted else { return nil }
            return name
        }
    }

    /// Discover every model exposed through nested/secondary model menus.
    /// The page remains the source of truth; the bounded depth prevents a broken
    /// menu from producing an infinite browser loop.
    /// - Input: `bridge` — BrowserAutomationBridge, `dropdownSelector` — String, `vendor` — WebChatVendor, `maxExpansionDepth` — Int
    /// - Output: [WebProviderModel]?
    /// - What: Discover every model exposed through nested/secondary model menus. The page remains the source of truth; the bounded depth prevents a broken menu from producing an infinite browser loop.
    /// - Dependencies: `BrowserAutomationBridge`, `WebChatVendor`, `WebProviderModel`, `Expand`, `More`, `Show`
    package static func discoverAllModels(using bridge: BrowserAutomationBridge,
                                  dropdownSelector: String,
                                  vendor: WebChatVendor,
                                  maxExpansionDepth: Int = 12) async -> [WebProviderModel]? {
        let initial = await discover(using: bridge, dropdownSelector: dropdownSelector,
                                     vendor: vendor, includeAllModels: true) ?? []
        var names = initial.map(\.name)
        var seen = Set(names.map { $0.lowercased() })
        let expandLabels = [
            "Expand more models", "Expand models", "Expand more", "More models",
            "Show more models", "Show all models", "View all models",
            "Ещё модели", "Показать ещё", "Больше моделей", "更多模型", "展开更多模型", "展开更多"
        ]
        let expansionSelector = "button, a, [role='button'], [role='menuitem']"
        let catalogEntry = try? WebProviderCatalog.loadBundled().selectors(for: vendor.id)
        let itemSelector = catalogEntry?.modelItem ?? "[role='option'], [class*='model'], [class*='option']"
        let candidateSelectors = [itemSelector, "[role='option']", "[role='menuitem']", "[class*='model-item']"]
        var attemptedStates = Set<String>()

        for _ in 0..<maxExpansionDepth {
            var progressed = false
            for label in expandLabels {
                let beforeFingerprint = (try? await bridge.responseFingerprint(selector: itemSelector)) ?? ""
                let stateKey = "\(beforeFingerprint)|\(label.lowercased())"
                guard attemptedStates.insert(stateKey).inserted else { continue }
                guard (try? await bridge.clickVisibleTextExact(selector: expansionSelector, text: label)) == true else { continue }
                await bridge.wait(ms: 350)

                var candidates: [WebModelDOMItem] = []
                for selector in candidateSelectors {
                    candidates.append(contentsOf: (try? await bridge.readModelCandidates(modelItemSelector: selector)) ?? [])
                }
                candidates.append(contentsOf: (try? await bridge.readVisibleModelCandidates()) ?? [])
                let discovered = validatedNames(candidates, vendor: vendor)
                var added = false
                for name in discovered where seen.insert(name.lowercased()).inserted {
                    names.append(name)
                    added = true
                }
                let afterFingerprint = (try? await bridge.responseFingerprint(selector: itemSelector)) ?? ""
                if added || afterFingerprint != beforeFingerprint {
                    progressed = true
                    break
                }
            }
            guard progressed else { break }
        }

        guard !names.isEmpty else { return nil }
        return names.map { liveModel($0) }
    }

    /// Probe effort after selecting each live model. A model with no visible
    /// thinking control receives an empty capability list, which the UI uses to
    /// hide its custom effort selector rather than inventing a global setting.
    /// - Input: `bridge` — BrowserAutomationBridge, `dropdownSelector` — String, `vendor` — WebChatVendor, `models` — [WebProviderModel], `effortDropdownSelector` — String?
    /// - Output: [WebProviderModel]
    /// - What: Probe effort after selecting each live model. A model with no visible thinking control receives an empty capability list, which the UI uses to hide its custom effort selector rather than inventing a global setting.
    /// - Dependencies: `BrowserAutomationBridge`, `WebChatVendor`, `WebProviderModel`, `WebProviderCatalog.loadBundled`, `AppLog.append`, `Upgrade`
    package static func discoverModelCapabilities(using bridge: BrowserAutomationBridge,
                                          dropdownSelector: String,
                                          vendor: WebChatVendor,
                                          models: [WebProviderModel],
                                          effortDropdownSelector: String?) async -> [WebProviderModel] {
        guard !models.isEmpty else { return [] }
        let catalogEntry = try? WebProviderCatalog.loadBundled().selectors(for: vendor.id)
        let itemSelector = catalogEntry?.modelItem ?? "[role='option'], [class*='model'], [class*='option']"
        let effortSelector = effortDropdownSelector ?? catalogEntry?.effortDropdown
        var result: [WebProviderModel] = []

        for model in models {
            // Re-open the model menu for every probe because selecting a model
            // normally closes it. If a site virtualizes the list, the current
            // visible menu still provides the empirical answer for this model.
            _ = try? await bridge.click(selector: dropdownSelector)
            await bridge.wait(ms: 250)
            // Audit 2026-09-06 (Claude live): clicking a TIER-GATED item
            // ("Opus 5 | Pro | Upgrade") navigates the page AWAY to
            // /upgrade?from=model_selector and kills the chat session.
            // Probe only items the account can actually select; gated models
            // keep their discovered name with empty capabilities.
            if await menuItemIsUpgradeGated(using: bridge, modelItemSelector: itemSelector, label: model.name) {
                AppLog.append("[capabilities] \(vendor.rawValue): '\(model.name)' is tier-gated (Upgrade) — probing skipped")
                result.append(WebProviderModel(name: model.name,
                                               description: model.description,
                                               availableModes: model.availableModes,
                                               availableEfforts: [],
                                               parameterProfile: model.parameterProfile,
                                               supportsImageGeneration: model.supportsImageGeneration,
                                               supportsDeepResearch: model.supportsDeepResearch,
                                               supportsWebDev: model.supportsWebDev,
                                               discoveryStatus: .notDetected,
                                               isLiveDiscovered: model.isLiveDiscovered,
                                               isSelectable: false,
                                               discoveryMessage: "Requires a higher plan (Upgrade); not selectable on this account."))
                continue
            }
            var selected = (try? await bridge.clickVisibleTextExact(selector: itemSelector, text: model.name)) == true
            if !selected {
                for selector in ["[role='option']", "[role='menuitem']", "[class*='model-item']"] {
                    if (try? await bridge.clickVisibleTextExact(selector: selector, text: model.name)) == true {
                        selected = true
                        break
                    }
                }
            }
            guard selected else {
                // Selection failed (e.g., text mismatch), but model was discovered.
                // Keep it selectable with empty capabilities rather than marking inactive.
                result.append(WebProviderModel(name: model.name,
                                               description: model.description,
                                               availableModes: model.availableModes,
                                               availableEfforts: [],
                                               parameterProfile: model.parameterProfile,
                                               supportsImageGeneration: model.supportsImageGeneration,
                                               supportsDeepResearch: model.supportsDeepResearch,
                                               supportsWebDev: model.supportsWebDev,
                                               discoveryStatus: .notDetected,
                                               isLiveDiscovered: model.isLiveDiscovered,
                                               isSelectable: true,
                                               discoveryMessage: "Could not verify capabilities; model selectable but not probed."))
                continue
            }
            await bridge.wait(ms: 350)
            let effortProbe: [WebEffort]?
            if let effortSelector {
                effortProbe = await discoverEffort(using: bridge,
                                                   effortDropdownSelector: effortSelector,
                                                   vendor: vendor)
            } else {
                effortProbe = nil
            }
            let efforts = effortProbe ?? []
            let effortStatus: WebDiscoveryStatus = {
                guard effortSelector != nil else { return .unsupported }
                guard effortProbe != nil else { return .notDetected }
                return efforts.isEmpty ? .unsupported : .active
            }()
            let parameterProfile = await discoverParameterProfile(using: bridge)
            let existingParameters = ModelParameterResolver.parameters(for: model.name)
            if !existingParameters.isCustomized && parameterProfile.values.isCustomized {
                ModelCallParametersStore.set(parameterProfile.values, for: model.name)
            }
            result.append(WebProviderModel(name: model.name,
                                           description: model.description,
                                           availableModes: model.availableModes,
                                           availableEfforts: efforts,
                                           parameterProfile: parameterProfile,
                                           supportsImageGeneration: model.supportsImageGeneration,
                                           supportsDeepResearch: model.supportsDeepResearch,
                                           supportsWebDev: model.supportsWebDev,
                                           discoveryStatus: effortStatus,
                                           isLiveDiscovered: true,
                                           discoveryMessage: {
                                               switch effortStatus {
                                               case .unsupported: return "This model has no visible effort control."
                                               case .notDetected: return "The effort control was expected but could not be read."
                                               default: return nil
                                               }
                                           }()))
        }
        return result
    }

    /// Probe the currently selected model's visible parameter controls. This is
    /// intentionally descriptive: a vendor may expose only some controls, so
    /// absent values remain nil and are never treated as defaults.
    /// - Input: `bridge` — BrowserAutomationBridge
    /// - Output: WebModelParameterProfile
    /// - What: Probe the currently selected model's visible parameter controls. This is intentionally descriptive: a vendor may expose only some controls, so absent values remain nil and are never treated as defaults.
    /// - Dependencies: `BrowserAutomationBridge`, `WebModelParameterProfile`, `Boolean`, `Number.isNaN`, `Number`, `JSON.stringify`
    package static func discoverParameterProfile(using bridge: BrowserAutomationBridge) async -> WebModelParameterProfile {
        let script = """
        (function() {
          const visible = (el) => {
            const s = getComputedStyle(el), r = el.getBoundingClientRect();
            return s.display !== 'none' && s.visibility !== 'hidden' && r.width > 0 && r.height > 0;
          };
          const nodes = Array.from(document.querySelectorAll('input, textarea, select, button, [role=button]')).filter(visible);
          const relevant = nodes.filter(el => {
            const t = ((el.getAttribute('aria-label') || '') + ' ' + (el.getAttribute('name') || '') + ' ' + (el.id || '') + ' ' + (el.innerText || '')).toLowerCase();
            return /(temperature|max.?tokens?|top.?p|system.?prompt|parameter|reasoning|thinking|effort)/.test(t);
          });
          const keys = relevant.map(el => el.getAttribute('name') || el.id || el.getAttribute('aria-label') || el.tagName.toLowerCase()).filter(Boolean);
          const labels = relevant.map(el => (el.getAttribute('aria-label') || el.innerText || el.getAttribute('name') || '').trim()).filter(Boolean);
          const numberValue = (pattern) => {
            const el = relevant.find(e => pattern.test(((e.getAttribute('name') || '') + ' ' + (e.getAttribute('aria-label') || '') + ' ' + (e.id || '')).toLowerCase()));
            const value = el && (el.value || el.getAttribute('value'));
            return value && value !== '' && !Number.isNaN(Number(value)) ? Number(value) : null;
          };
          return JSON.stringify({keys: Array.from(new Set(keys)), labels: Array.from(new Set(labels)), temperature: numberValue(/temperature/), maxTokens: numberValue(/max.?tokens?/), topP: numberValue(/top.?p/) });
        })();
        """
        guard let raw = try? await bridge.evaluateJS(script) as? String,
              let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return WebModelParameterProfile()
        }
        let keys = object["keys"] as? [String] ?? []
        let labels = object["labels"] as? [String] ?? []
        let temperature = object["temperature"] as? Double
        let maxTokens = (object["maxTokens"] as? NSNumber).map { $0.intValue }
        let topP = object["topP"] as? Double
        return WebModelParameterProfile(
            availableKeys: keys,
            labels: labels,
            values: ModelCallParameters(temperature: temperature, maxTokens: maxTokens, topP: topP)
        )
    }

}
