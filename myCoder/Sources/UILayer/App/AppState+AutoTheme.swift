extension AppState {
    package var appTheme: AppTheme {
        get { themeController.theme }
        set { themeController.setTheme(newValue) }
    }

    package var appThemeMode: AppThemeMode {
        get { themeController.mode }
        set { themeController.setMode(newValue) }
    }

    /// - Input: the fixed theme selected in this window.
    /// - Output: process appearance in manual mode.
    /// - What: updates the same palette owner for every window.
    /// - Dependencies: themeController.
    package func selectAppTheme(_ theme: AppTheme) {
        themeController.selectTheme(theme)
    }

    /// - Input: none.
    /// - Output: automatic process appearance for the current local time.
    /// - What: activates the process timer, independent of the active window.
    /// - Dependencies: themeController.
    package func selectAutomaticTheme() {
        themeController.setMode(.automatic)
    }
}
