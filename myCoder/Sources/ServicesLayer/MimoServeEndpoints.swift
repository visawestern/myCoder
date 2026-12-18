import Foundation

import MyCoderCore
import MyCoderStorage


package enum MimoEndpoint {
    case health
    case projectCurrent
    case sessions
    case sessionStatus(String)
    case configProviders
    case fileContent(String)
    case fileStatus(String)
    case syncStart
    case syncReplay
    case syncHistory
    case vcsDiff(directory: String?, mode: VcsDiffMode)
    case globalConfig
    case createSession
    case sessionMessages(String)
    case sessionMessagesPage(String, limit: Int)
    case sessionPrompt(String)
    case sessionAbort(String)
    case questionReply(String)

    package var path: String {
        switch self {
        case .health:
            return "/global/health"
        case .projectCurrent:
            return "/project/current"
        case .sessions:
            return "/experimental/session"
        case .sessionStatus(let id):
            return "/session/status/\(id)"
        case .configProviders:
            return "/config/providers"
        case .fileContent:
            return "/file/content"
        case .fileStatus:
            return "/file/status"
        case .syncStart:
            return "/sync/start"
        case .syncReplay:
            return "/sync/replay"
        case .syncHistory:
            return "/sync/history"
        case .vcsDiff:
            return "/vcs/diff"
        case .globalConfig:
            return "/global/config"
        case .createSession:
            return "/session"
        case .sessionMessages(let id):
            return "/session/\(id)/message"
        case .sessionMessagesPage(let id, _):
            return "/session/\(id)/message"
        case .sessionPrompt(let id):
            return "/session/\(id)/message"
        case .sessionAbort(let id):
            return "/session/\(id)/abort"
        case .questionReply(let requestID):
            return "/question/\(requestID)/reply"
        }
    }

    package var method: String {
        switch self {
        case .syncStart, .createSession, .sessionPrompt, .sessionAbort, .questionReply:
            return "POST"
        default:
            return "GET"
        }
    }

    /// - Input: нет.
    /// - Output: query-параметры endpoint-а или nil.
    /// - What: для fileContent/fileStatus добавляет path, для vcsDiff - mode и directory.
    /// - Dependencies: нет.
    package func queryItems() -> [URLQueryItem]? {
        switch self {
        case .fileContent(let path):
            return [URLQueryItem(name: "path", value: path)]
        case .fileStatus(let path):
            return [URLQueryItem(name: "path", value: path)]
        case .vcsDiff(let directory, let mode):
            var items = [URLQueryItem(name: "mode", value: mode.rawValue)]
            if let directory, !directory.isEmpty {
                items.append(URLQueryItem(name: "directory", value: directory))
            }
            return items
        case .sessionMessagesPage(_, let limit):
            return [URLQueryItem(name: "limit", value: String(limit))]
        default:
            return nil
        }
    }
}

package enum VcsDiffMode: String, Sendable {
    case git
    case branch
}
