import Foundation

/// Русские строки панелей, которые раньше писали текст прямо во вьюхе:
/// удалённый myCoder, отчёт об откате, терминал, картинки в чате, меню
/// скриншотов. Подключены в `LocalizationRuntime.t` после словаря маршрутизации;
/// ключи, уже переведённые в `AppLocalization`, сюда не дублируются.
extension LocalizationRuntime {
    package static let panelsRussian: [String: String] = [
        "Remote myCoder": "Удалённый myCoder",
        "Token": "Токен",
        "Session key": "Ключ сессии",
        "Action (e.g. app.sidebar.toggle)": "Действие (например app.sidebar.toggle)",
        "Parameters JSON": "Параметры JSON",
        "Run": "Выполнить",
        "Screenshot": "Скриншот",
        "The remote window screenshot will appear here": "Скриншот удалённого окна появится здесь",
        "Not connected": "Не подключено",
        "Connected: %@": "Подключено: %@",
        "State refreshed": "Состояние обновлено",
        "Parameters must be a JSON object": "Параметры должны быть JSON-объектом",
        "Done: %@": "Выполнено: %@",
        "Remote window screenshot received (%d bytes)": "Скриншот удалённого окна получен (%d байт)",
        "Error: %@": "Ошибка: %@",
        "Before": "До",
        "After": "После",
        "(empty)": "(пусто)",
        "(no output)": "(нет вывода)",
        "[image: %@]": "[картинка: %@]",
        "Context was not collected.": "Контекст не собран.",
        "Screenshots": "Скриншоты",
        "Save screenshot": "Сохранить скриншот",
        "Open screenshots folder": "Открыть папку скриншотов",
        "Copy image": "Скопировать картинку",
        "Copy path": "Скопировать путь",
        "Open with…": "Открыть с помощью…",
        "Could not open the image": "Не удалось открыть картинку",
        "Connect myCoder": "Подключить myCoder"
    ]
}
