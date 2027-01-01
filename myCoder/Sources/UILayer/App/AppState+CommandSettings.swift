import Foundation

extension AppState {
    /// - Input: this window's explicit application database.
    /// - Output: an inert owner-bound disabled command adapter.
    /// - What: every operation uses the current app DB generation; retained old adapters fail.
    /// - Dependencies: OwnedCommandDisabledStateStore.
    var commandDisabledState: OwnedCommandDisabledStateStore {
        .init(database: databaseBridge.db)
    }

    /// - Input: a retained command settings owner.
    /// - Output: genuine available commands, or only built-ins when custom state is unavailable.
    /// - What: no global preferences or foreign database fallback.
    /// - Dependencies: AgentResourcesLoader, SlashCommandRegistry.
    func availableSlashCommands(state: OwnedCommandDisabledStateStore) -> [SlashCommand] {
        do {
            let entries = try AgentResourcesLoader.loadCommands(homeDirectory: registryHomeDirectory, state: state)
            return SlashCommandRegistry.allCommands(custom: entries)
        } catch {
            AppLog.reportFailure("Load owned command settings", error: error)
            return SlashCommandRegistry.builtInCommands
        }
    }
}
