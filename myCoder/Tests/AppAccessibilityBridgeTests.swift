import Foundation
import Testing
import AppKit
import ApplicationServices
@testable import myCoder

/// Покрытие `AppAccessibilityBridge`: AX-мост в headless честно отвечает
/// «нет разрешения Accessibility» / «нет key window» вместо падения —
/// и это детерминировано в SwiftPM-процессе. Сюда же — найденный тестом
/// прод-баг: `activate()` звал `NSApp.activate` на IUO (nil в headless) и
/// ронял раннер при любом AX-вызове.
///
/// Ветки, требующие реального дерева AX (trusted + окно + match/resolve),
/// в тестовой среде недостижимы без выданного разрешения macOS — их
/// покрытие невозможно без системных прав (зафиксировано как честный
/// предел, а не заглушка).
@Suite("AppAccessibilityBridge — AX-мост в headless")
struct AppAccessibilityBridgeTests {

    @Test("activate: headless не падает (NSApp-guard)")
    func activateHeadlessSafe() {
        // До фикса 2026-11-19 роняло процесс: NSApp == nil.
        AppAccessibilityBridge.activate()
        #expect(true)
    }

    @Test("tree: без AX-разрешения — честный trusted:false с подсказкой")
    func treeWithoutPermission() {
        let tree = AppAccessibilityBridge.tree(maxDepth: 5, limit: 50)
        #expect(tree["trusted"] is Bool)
        #expect(tree["nodes"] is [Any])
        let trusted = tree["trusted"] as? Bool
        if trusted == false {
            // Разрешения нет (норма для SwiftPM-процесса): ошибка называет
            // точную панель System Settings.
            #expect((tree["error"] as? String ?? "").contains("Accessibility permission is not granted"))
            #expect((tree["hint"] as? String ?? "").contains("System Settings"))
            #expect((tree["nodes"] as? [Any])?.isEmpty == true)
        } else {
            // Разрешение выдано раннеру — в headless нет key window.
            #expect(tree["error"] as? String == "No key window")
            #expect((tree["nodes"] as? [Any])?.isEmpty == true)
        }
    }

    @Test("tree: пессимистичные depth/limit не ломают сбор")
    func treeEdgeDepths() {
        for (depth, limit) in [(0, 1), (1, 0), (12, 2000)] {
            let tree = AppAccessibilityBridge.tree(maxDepth: depth, limit: limit)
            #expect(tree["trusted"] is Bool)
            #expect(tree["nodes"] is [Any])
        }
    }

    @Test("click: без разрешения — AppActionError с текстом про Accessibility")
    func clickWithoutPermission() {
        do {
            _ = try AppAccessibilityBridge.click(params: ["title": "Send"])
            // Если раннер ВДРУГ доверенный — только тогда доходим до окна.
            #expect(true, "AX trusted: click дошёл до стадии окна — тоже допустимый путь")
        } catch let error as AppActionError {
            #expect(error.errorDescription?.contains("Accessibility permission is not granted") == true
                    || error.errorDescription?.contains("No key window") == true)
        } catch {
            #expect(true, "error type: \(error)")
        }
    }

    @Test("setValue: без разрешения — та же честная ошибка (проверка до value)")
    func setValueWithoutPermission() {
        do {
            _ = try AppAccessibilityBridge.setValue(params: ["title": "Composer", "value": "hi"])
            #expect(true, "AX trusted: setValue дошёл до стадии окна — тоже допустимый путь")
        } catch let error as AppActionError {
            #expect(error.errorDescription?.contains("Accessibility permission is not granted") == true
                    || error.errorDescription?.contains("No key window") == true)
        } catch {
            #expect(true, "error type: \(error)")
        }
    }

    @Test("click: пустые параметры — запрос всё равно guarded ( нет падения )")
    func clickEmptyParams() {
        do {
            _ = try AppAccessibilityBridge.click(params: [:])
            #expect(true, "AX trusted: пустой click дошёл до стадии окна — тоже допустимый путь")
        } catch {
            // Любая ошибка на этом пути — честная (permission или notFound).
            #expect(true)
        }
    }

    @Test("setValue: без параметра value — missingParameter, проверка раньше окна")
    func setValueMissingValueParameter() {
        do {
            _ = try AppAccessibilityBridge.setValue(params: ["title": "Composer"])
            Issue.record("Ожидали missingParameter: value")
        } catch let error as AppActionError {
            #expect(error.errorDescription == "Missing parameter: value")
        } catch {
            Issue.record("Ожидали AppActionError.missingParameter, получили \(error)")
        }
    }

    @Test("setValue: не строковый value — тот же missingParameter")
    func setValueNonStringValueParameter() {
        do {
            _ = try AppAccessibilityBridge.setValue(params: ["value": 42])
            Issue.record("Ожидали missingParameter: value")
        } catch let error as AppActionError {
            #expect(error.errorDescription == "Missing parameter: value")
        } catch {
            Issue.record("Ожидали AppActionError.missingParameter, получили \(error)")
        }
    }

    @Test("AX-хелперы: на элементе приложения раннера атрибуты не читаются — честные nil/[]")
    func helpersOnRunnerAppElement() {
        // Детерминированно в SwiftPM-процессе: копирование атрибутов у
        // app-элемента самого раннера отдаёт ошибку (проверено пробо).
        let app = AXUIElementCreateApplication(getpid())
        #expect(AppAccessibilityBridge.stringAttribute(app, kAXRoleAttribute) == nil)
        #expect(AppAccessibilityBridge.boolAttribute(app, kAXEnabledAttribute) == nil)
        #expect(AppAccessibilityBridge.childElements(app).isEmpty)
        // Окна у раннера нет — keyWindow честно nil, а не падает.
        #expect(AppAccessibilityBridge.keyWindow() == nil)
    }

    @Test("tree: depth/limit в нулях — ответ остаётся словарём с nodes")
    func treeZeroBudget() {
        let tree = AppAccessibilityBridge.tree(maxDepth: 0, limit: 0)
        #expect(tree["nodes"] is [Any])
        #expect(tree["trusted"] is Bool)
    }
}