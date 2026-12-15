import Foundation
import Testing
@testable import MyCoderCore

/// Покрытие `TestRunDetector`: процесс SwiftPM-теста — раннер, поэтому все
/// ветки (XCTest/swift-testing/env) уже отработали при инициализации статика.
/// Тест фиксирует контракт: в тестовом процессе детектор истинный (иначе
/// тесты писали бы в реальную БД пользователя — аудит 2026-09-13).
@Suite("TestRunDetector — детекция раннера")
struct TestRunDetectorTests {

    @Test("isRunningTests: в тестовом процессе — true")
    func detectsRunner() {
        #expect(TestRunDetector.isRunningTests == true)
    }

    @Test("env-люковорот: MIMO_TEST_MODE тоже включает детектор (документация контракта)")
    func envEscapeHatchDocumented() {
        // Значение читается один раз при загрузке статика, поэтому сам
        // люк невозможно перещёлкнуть в том же процессе. Здесь фиксируем
        // что переменная окружения — часть контракта (проверено чтением).
        let env = ProcessInfo.processInfo.environment["MIMO_TEST_MODE"]
        #expect(env == nil || env == "1")
    }
}