import Foundation
import MyCoderCore
import MyCoderStorage

/// Scope of the destructive action in the project storage alert.
package enum ProjectDeleteConfirmation {
    /// - Input: The presented entry and the registry currently owned by the settings window.
    /// - Output: True only for one exact entry that still names the same path.
    /// - What: Refuse deleting from a stale confirmation after a project is removed or relinked.
    /// - Dependencies: ProjectRegistryEntry.
    package static func isCurrentTarget(_ entry: ProjectRegistryEntry, in registry: [ProjectRegistryEntry]) -> Bool {
        let matching = registry.filter { $0.id.utf8.elementsEqual(entry.id.utf8) }
        return matching.count == 1 && matching[0].path.utf8.elementsEqual(entry.path.utf8)
    }

    /// - Input: The selected project path and the active app language.
    /// - Output: The target and the data affected by confirmation.
    /// - What: Identify the project even when two folders share the same name.
    /// - Dependencies: AppLanguage.
    package static func deletionDescription(projectPath: String, language: AppLanguage) -> String {
        let warning = switch language {
        case .russian:
            "Запись проекта, его индекс файлов, граф кода, чек-лист и снимки будут удалены из базы myCoder. Сохранённые чаты и все файлы проекта на диске останутся."
        case .english:
            "The project entry, file index, code graph, checklist and snapshots will be removed from the myCoder database. Saved chats and all project files on disk will be kept."
        case .spanish:
            "Se eliminarán el registro del proyecto, su índice de archivos, el grafo de código, la lista de tareas y las instantáneas de la base de datos de myCoder. Se conservarán los chats guardados y todos los archivos del proyecto en el disco."
        case .french:
            "L’entrée du projet, l’index des fichiers, le graphe de code, la liste de tâches et les instantanés seront supprimés de la base myCoder. Les discussions enregistrées et tous les fichiers du projet resteront sur le disque."
        case .german:
            "Der Projekteintrag, der Dateiindex, der Codegraph, die Checkliste und die Snapshots werden aus der myCoder-Datenbank entfernt. Gespeicherte Chats und alle Projektdateien auf dem Datenträger bleiben erhalten."
        case .chineseSimplified:
            "将从 myCoder 数据库中移除项目条目、文件索引、代码图、检查清单和快照。已保存的聊天和磁盘上的所有项目文件都会保留。"
        case .japanese:
            "プロジェクトの登録情報、ファイル索引、コードグラフ、チェックリスト、スナップショットを myCoder のデータベースから削除します。保存済みのチャットとディスク上のすべてのプロジェクトファイルは保持されます。"
        case .korean:
            "myCoder 데이터베이스에서 프로젝트 항목, 파일 색인, 코드 그래프, 체크리스트 및 스냅샷이 삭제됩니다. 저장된 채팅과 디스크의 모든 프로젝트 파일은 유지됩니다."
        case .portuguese:
            "O registro do projeto, o índice de arquivos, o grafo de código, a lista de tarefas e os instantâneos serão removidos do banco de dados do myCoder. As conversas salvas e todos os arquivos do projeto serão mantidos no disco."
        case .arabic:
            "ستُزال خانة المشروع وفهرس الملفات ومخطط الشفرة وقائمة التحقق واللقطات من قاعدة myCoder. ستبقى المحادثات المحفوظة وجميع ملفات المشروع على القرص."
        }
        return projectPath + "\n\n" + warning
    }
}

/// A UI confirmation belongs to one presentation, even when a project is
/// reopened at the same path. A No, dismissal or consumed Yes revokes it.
package struct ProjectDeletionAdmission {
    package struct Presentation: Equatable {
        fileprivate let id: UUID
        package let target: ProjectNamespaceTransfer.DeletionTarget
    }

    package enum Decision { case yes, no, dismiss }

    package private(set) var pending: Presentation?

    package init() {}

    /// - Input: Exact displayed entry and configured application database.
    /// - Output: Fresh presentation, or nil if another alert is already pending.
    /// - What: Capture the immutable database target before displaying the alert, without writes.
    /// - Dependencies: ProjectNamespaceTransfer.
    @discardableResult
    package mutating func request(
        _ entry: ProjectRegistryEntry, database: DatabaseManager, homeDirectory: URL
    ) throws -> Presentation? {
        guard pending == nil else { return nil }
        let target = try ProjectNamespaceTransfer.captureDeletionTarget(
            id: entry.id, path: entry.path, database: database, homeDirectory: homeDirectory
        )
        let presentation = Presentation(id: UUID(), target: target)
        pending = presentation
        return presentation
    }

    /// - Input: Presentation captured by the actual alert callback.
    /// - Output: True only for the original still-pending presentation.
    /// - What: Reject stale callbacks even across A → B → A.
    /// - Dependencies: Presentation.
    package func isCurrent(_ presentation: Presentation) -> Bool {
        pending?.id == presentation.id
    }

    /// - Input: Presentation shown by the alert and explicit button or dismissal.
    /// - Output: Immutable target exactly once for Yes; nil for every other action.
    /// - What: Consume only the current presentation and never authorize No or a stale callback.
    /// - Dependencies: isCurrent.
    @discardableResult
    package mutating func resolve(
        _ presentation: Presentation, decision: Decision
    ) -> ProjectNamespaceTransfer.DeletionTarget? {
        guard isCurrent(presentation) else { return nil }
        let target = pending?.target
        pending = nil
        if case .yes = decision { return target }
        return nil
    }
}
