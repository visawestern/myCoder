import Foundation

/// How the app theme is chosen (owner directive 2026-12-07).
///
/// - Input: none (stored preference).
/// - Output: the active mode.
/// - What: `.manual` keeps the user-picked theme; `.automatic` lets the app
///   switch between Sci-Fi Light and Dark by time of day (see
///   `AutoThemeLogic`). The raw value is persisted in UserDefaults
///   (`com.mycoder.themeMode`).
/// - Dependencies: none.
package enum AppThemeMode: String, CaseIterable {
    case manual
    case automatic
}

/// Pure day/night choice for the automatic theme (owner directive
/// 2026-12-07): «Sci-Fi Light» from 10:00 inclusive to 18:00 exclusive,
/// Dark at all other times.
package enum AutoThemeLogic {

    /// First hour (inclusive) that renders the light theme.
    package static let lightStartHour = 10
    /// First hour (exclusive) that renders the dark theme again.
    package static let lightEndHour = 18

    /// Theme for one hour of the day.
    ///
    /// - Input: hour of day in the user's local calendar (0–23 expected).
    /// - Output: `lightGlass` for 10..<18, `dark` otherwise.
    /// - What: out-of-range hours fall back to dark instead of trapping;
    ///   the app re-checks every minute, so a bad value self-corrects.
    /// - Dependencies: `AppTheme`.
    package static func theme(forHour hour: Int) -> AppTheme {
        (lightStartHour..<lightEndHour).contains(hour) ? .lightGlass : .dark
    }

    /// Theme for a moment in time.
    ///
    /// - Input: date and the calendar whose hour is authoritative.
    /// - Output: the day/night theme for that moment.
    /// - What: extracts the local hour component and delegates to
    ///   `theme(forHour:)`.
    /// - Dependencies: `Calendar`.
    package static func theme(at date: Date, calendar: Calendar = .current) -> AppTheme {
        theme(forHour: calendar.component(.hour, from: date))
    }
}
