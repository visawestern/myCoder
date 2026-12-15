import Testing
import Foundation
import SwiftUI
@testable import myCoder
import MyCoderTestSupport

/// Owner directive 2026-12-07: the theme menu starts with "Auto" — Sci-Fi
/// Light from 10:00 to 18:00, Dark at all other times, re-checked every
/// minute by the app itself.
@Suite("Auto theme — Sci-Fi Light by day, Dark otherwise")
struct AutoThemeLogicTests {

    @Test("hour boundaries: 10:00–18:00 light, everything else dark")
    func hourBoundaries() {
        #expect(AutoThemeLogic.theme(forHour: 0) == .dark)
        #expect(AutoThemeLogic.theme(forHour: 9) == .dark)
        #expect(AutoThemeLogic.theme(forHour: 10) == .lightGlass)
        #expect(AutoThemeLogic.theme(forHour: 13) == .lightGlass)
        #expect(AutoThemeLogic.theme(forHour: 17) == .lightGlass)
        #expect(AutoThemeLogic.theme(forHour: 18) == .dark)
        #expect(AutoThemeLogic.theme(forHour: 23) == .dark)
    }

    @Test("date-based choice uses the local calendar hour")
    func dateBasedChoice() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        func date(hour: Int) -> Date {
            calendar.date(from: DateComponents(
                year: 2026, month: 12, day: 7, hour: hour, minute: 30))!
        }
        #expect(AutoThemeLogic.theme(at: date(hour: 9), calendar: calendar) == .dark)
        #expect(AutoThemeLogic.theme(at: date(hour: 10), calendar: calendar) == .lightGlass)
        #expect(AutoThemeLogic.theme(at: date(hour: 18), calendar: calendar) == .dark)
    }

    @Test("out-of-range hours fall back to dark, never crash")
    func outOfRangeHours() {
        #expect(AutoThemeLogic.theme(forHour: -1) == .dark)
        #expect(AutoThemeLogic.theme(forHour: 24) == .dark)
        #expect(AutoThemeLogic.theme(forHour: 100) == .dark)
    }

    @Test("запуск синхронизирует палитру: didSet в init не срабатывает")
    func launchSyncsPalette() throws {
        // Реальный баг (2026-12-08): applyAutoTheme в init менял appTheme,
        // но didSet при инициализации не вызывается — палитра оставалась
        // вчерашней до следующей границы 10:00/18:00. Глобальную палитру
        // тестом не дёргаем (гонки между сьютами) — проверяем проводку.
        let autoTheme = try RepoRoot.sourceText("myCoder/Sources/UILayer/App/AppState+AutoTheme.swift")
        #expect(autoTheme.contains("Color.mimo.appThemeNow"))
        let appState = try RepoRoot.sourceText("myCoder/Sources/UILayer/App/AppState.swift")
        #expect(appState.contains("Color.mimo.setTheme(appTheme)"))
    }

    @Test("theme mode raw values round-trip for UserDefaults storage")
    func modeRawValues() {
        #expect(AppThemeMode(rawValue: "automatic") == .automatic)
        #expect(AppThemeMode(rawValue: "manual") == .manual)
        #expect(AppThemeMode(rawValue: "bogus") == nil)
        #expect(AppThemeMode.automatic.rawValue == "automatic")
    }
}
