import Foundation

// Продолжение MimoServeModels.swift (файл разделён по лимиту 600 строк):
// legacy sync, конфиг Serve и маппинг в модели приложения.

// MARK: - Sync Request (legacy)

package struct SyncStartRequest: Codable {
    package let prompt: String
    package var files: [String]? = nil
    package init(prompt: String, files: [String]? = nil) {
        self.prompt = prompt
        self.files = files
    }
}

// MARK: - Sync Response (legacy)

package struct SyncStartResponse: Decodable {
    package let session: MimoSessionResponse?
    package let success: Bool
    
    package init(success: Bool) {
        self.session = nil
        self.success = success
    }
    
    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        
        if let session = try container.decodeIfPresent(MimoSessionResponse.self, forKey: .session) {
            self.session = session
            self.success = true
        } else if let id = try container.decodeIfPresent(String.self, forKey: .id) {
            let title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
            let slug = try container.decodeIfPresent(String.self, forKey: .slug) ?? ""
            let projectID = try container.decodeIfPresent(String.self, forKey: .projectID) ?? ""
            let directory = try container.decodeIfPresent(String.self, forKey: .directory) ?? ""
            let version = try container.decodeIfPresent(String.self, forKey: .version) ?? "1.0"
            let time = try container.decodeIfPresent(MimoTimeRange.self, forKey: .time) ?? MimoTimeRange(created: 0, updated: 0)
            let summary = try container.decodeIfPresent(MimoSessionSummary.self, forKey: .summary)
            let project = try container.decodeIfPresent(MimoProjectRef.self, forKey: .project)
            let parentID = try container.decodeIfPresent(String.self, forKey: .parentID)
            
            self.session = MimoSessionResponse(
                id: id, slug: slug, projectID: projectID, directory: directory,
                title: title, version: version, summary: summary, time: time,
                project: project, parentID: parentID
            )
            self.success = true
        } else {
            self.session = nil
            self.success = true
        }
    }
    
    private enum CodingKeys: String, CodingKey {
        case session, id, title, slug, projectID, directory, version, time, summary, project, parentID
    }
}

// MARK: - Config Response

package struct MimoConfigResponse: Codable, Sendable {
    package let providers: [MimoProviderResponse]?
    package let model: String?
    package let theme: String?
    package let permission: MimoPermissionConfig?
    package init(providers: [MimoProviderResponse]? = nil, model: String? = nil, theme: String? = nil, permission: MimoPermissionConfig? = nil) {
        self.providers = providers
        self.model = model
        self.theme = theme
        self.permission = permission
    }
}

package struct MimoPermissionConfig: Codable, Sendable, Equatable {
    package let edit: String?
    package let bash: String?
    package let webfetch: String?
    package let external_directory: String?

    package var asDictionary: [String: String] {
        var dict: [String: String] = [:]
        if let edit { dict["edit"] = edit }
        if let bash { dict["bash"] = bash }
        if let webfetch { dict["webfetch"] = webfetch }
        if let external_directory { dict["external_directory"] = external_directory }
        return dict
    }
    package init(edit: String? = nil, bash: String? = nil, webfetch: String? = nil, external_directory: String? = nil) {
        self.edit = edit
        self.bash = bash
        self.webfetch = webfetch
        self.external_directory = external_directory
    }
}

// MARK: - Mapping Extensions

extension MimoSessionResponse {
    /// - Input: ответ Serve о сессии.
    /// - Output: `ChatSession` приложения.
    /// - What: перенос полей и времени (секунды → Date).
    /// - Dependencies: `ChatSession`.
    package func toChatSession() -> ChatSession {
        ChatSession(
            id: id,
            title: title,
            createdAt: Date(timeIntervalSince1970: TimeInterval(time.created)),
            updatedAt: Date(timeIntervalSince1970: TimeInterval(time.updated)),
            directory: directory,
            branch: nil,
            gitSummary: summary
        )
    }

    /// - Input: ответ Serve о сессии.
    /// - Output: `Project` с именем по последней папке пути.
    /// - What: проект из каталога сессии.
    /// - Dependencies: `Project`.
    package func toProject() -> Project {
        let name = (directory as NSString).lastPathComponent
        return Project(id: id, name: name, path: directory)
    }
}
