import Foundation
import Testing
import AppKit
import ApplicationServices
@testable import myCoder

/// Проверяет ответы моста без активации приложения и обращения к macOS AX.
@MainActor
@Suite("AppAccessibilityBridge — AX-мост в headless")
struct AppAccessibilityBridgeTests {
    private func fixture(trusted: Bool = false) -> AppAccessibilityBridge {
        AppAccessibilityBridge(activateApplication: {}, isTrusted: { trusted })
    }

    @Test("activate: вызывает только адаптер выбранного моста")
    func activationIsInstanceScoped() {
        var activations: [String] = []
        let first = AppAccessibilityBridge(
            activateApplication: { activations.append("first") }, isTrusted: { false }
        )
        let second = AppAccessibilityBridge(
            activateApplication: { activations.append("second") }, isTrusted: { false }
        )
        first.activate()
        second.activate()
        first.activate()
        #expect(activations == ["first", "second", "first"])
    }

    @Test("tree: без AX-разрешения — честный trusted:false с подсказкой")
    func treeWithoutPermission() {
        let bridge = fixture()

        let tree = bridge.tree(maxDepth: 5, limit: 50)
        #expect(tree["trusted"] as? Bool == false)
        #expect(tree["nodes"] is [Any])
        // Разрешения нет (норма для SwiftPM-процесса): ошибка называет
        // точную панель System Settings.
        #expect((tree["error"] as? String ?? "").contains("Accessibility permission is not granted"))
        #expect((tree["hint"] as? String ?? "").contains("System Settings"))
        #expect((tree["nodes"] as? [Any])?.isEmpty == true)
    }

    @Test("tree: доверенный раннер без key window — честный No key window")
    func treeWithoutKeyWindow() {
        let bridge = fixture(trusted: true)

        let tree = bridge.tree(maxDepth: 5, limit: 50)
        #expect(tree["trusted"] as? Bool == true)
        #expect(tree["error"] as? String == "No key window")
        #expect((tree["nodes"] as? [Any])?.isEmpty == true)
    }

    @Test("tree: пессимистичные depth/limit не ломают сбор")
    func treeEdgeDepths() {
        let window = AXUIElementCreateApplication(getpid())
        let bridge = AppAccessibilityBridge(
            activateApplication: {}, isTrusted: { true }, keyWindowProvider: { window }
        )
        for (depth, limit) in [(0, 1), (1, 0), (12, 2000)] {
            let tree = bridge.tree(maxDepth: depth, limit: limit)
            #expect(tree["trusted"] is Bool)
            #expect(tree["nodes"] is [Any])
        }
    }

    @Test("click: без разрешения — AppActionError с текстом про Accessibility")
    func clickWithoutPermission() {
        let bridge = fixture()

        do {
            _ = try bridge.click(params: ["title": "Send"])
            Issue.record("Ожидали отказ без AX-разрешения")
        } catch let error as AppActionError {
            #expect(error.errorDescription?.contains("Accessibility permission is not granted") == true)
        } catch {
            Issue.record("Ожидали AppActionError, получили \(error)")
        }
    }

    @Test("setValue: без разрешения — та же честная ошибка (проверка до value)")
    func setValueWithoutPermission() {
        let bridge = fixture()

        do {
            _ = try bridge.setValue(params: ["title": "Composer", "value": "hi"])
            Issue.record("Ожидали отказ без AX-разрешения")
        } catch let error as AppActionError {
            #expect(error.errorDescription?.contains("Accessibility permission is not granted") == true)
        } catch {
            Issue.record("Ожидали AppActionError, получили \(error)")
        }
    }

    @Test("click: пустые параметры — запрос всё равно guarded ( нет падения )")
    func clickEmptyParams() {
        let bridge = fixture()

        do {
            _ = try bridge.click(params: [:])
            Issue.record("Ожидали отказ без AX-разрешения")
        } catch let error as AppActionError {
            #expect(error.errorDescription?.contains("Accessibility permission is not granted") == true)
        } catch {
            Issue.record("Ожидали AppActionError, получили \(error)")
        }
    }

    @Test("setValue: без параметра value — missingParameter, проверка раньше окна")
    func setValueMissingValueParameter() {
        let bridge = fixture()
        do {
            _ = try bridge.setValue(params: ["title": "Composer"])
            Issue.record("Ожидали missingParameter: value")
        } catch let error as AppActionError {
            #expect(error.errorDescription == "Missing parameter: value")
        } catch {
            Issue.record("Ожидали AppActionError.missingParameter, получили \(error)")
        }
    }

    @Test("setValue: не строковый value — тот же missingParameter")
    func setValueNonStringValueParameter() {
        let bridge = fixture()
        do {
            _ = try bridge.setValue(params: ["value": 42])
            Issue.record("Ожидали missingParameter: value")
        } catch let error as AppActionError {
            #expect(error.errorDescription == "Missing parameter: value")
        } catch {
            Issue.record("Ожидали AppActionError.missingParameter, получили \(error)")
        }
    }

    @Test("setValue: параметр проверяется до системного trust-guard")
    func setValueValidationPrecedesTrustGuard() {
        let bridge = AppAccessibilityBridge(activateApplication: {
            Issue.record("Недопустимая активация до проверки value")
        }, isTrusted: {
            Issue.record("Недопустимая проверка разрешения до проверки value")
            return false
        })

        for params in [["title": "Composer"], ["value": 42]] as [[String: Any]] {
            do {
                _ = try bridge.setValue(params: params)
                Issue.record("Ожидали missingParameter: value")
            } catch let error as AppActionError {
                #expect(error.errorDescription == "Missing parameter: value")
            } catch {
                Issue.record("Ожидали AppActionError.missingParameter, получили \(error)")
            }
        }
    }

    @Test("AX-хелперы: отсутствующие атрибуты дают nil/[]")
    func helpersWithoutAttributes() {
        let bridge = fixture()
        let app = AXUIElementCreateApplication(getpid())
        #expect(bridge.stringAttribute(app, kAXRoleAttribute) == nil)
        #expect(bridge.boolAttribute(app, kAXEnabledAttribute) == nil)
        #expect(bridge.childElements(app).isEmpty)
    }

    @Test("tree: depth/limit в нулях — ответ остаётся словарём с nodes")
    func treeZeroBudget() {
        let window = AXUIElementCreateApplication(getpid())
        let bridge = AppAccessibilityBridge(
            activateApplication: {}, isTrusted: { true }, keyWindowProvider: { window }
        )
        let tree = bridge.tree(maxDepth: 0, limit: 0)
        #expect((tree["nodes"] as? [Any])?.isEmpty == true)
        #expect(tree["trusted"] as? Bool == true)
        #expect(tree["count"] as? Int == 0)
    }
}
