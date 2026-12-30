#if DEBUG
import CryptoKit
import Foundation
import Testing
import MyCoderCore
import MyCoderServices

/// A deliberately mismatched local UI language and human language. Literal
/// user, owner and file snippets have different witnesses to prevent a test
/// from accidentally finding one copy where another should have arrived.
enum CanonicalGuidanceLanguageScenario: CaseIterable, Equatable, Sendable {
    case english, russian, thai, architecture

    var uiLanguage: AppLanguage {
        switch self {
        case .english: .russian
        case .russian: .english
        case .thai: .german
        case .architecture: .russian
        }
    }

    // Keep the positive architecture example distinct from the separately
    // known legacy classifier bug that interprets "fix" inside Fixture.swift.
    var sourceName: String { self == .architecture ? "Sample.swift" : "Fixture.swift" }

    var prompt: String {
        let lead: String
        switch self {
        case .english: lead = "Brainstorm ideas about Fixture.swift"
        case .russian: lead = "Давай обсудим идеи о Fixture.swift"
        case .thai: lead = "ระดมความคิดเรื่องไอเดีย Fixture.swift"
        case .architecture: lead = "Create a new SaaS for \(sourceName)"
        }
        return lead + "\n```swift\nlet userSample = \"USER_e\u{0301}_ไทย_русский\"\n```\n"
            + "{\"user\":\"USER_e\u{0301}\",\"number\": 7,\"label\":\"ไทย / русский\"}"
    }

    var expectedProfile: TaskGuidanceProfile { self == .architecture ? .projectArchitecture : .brainstorm }

    var expectedCards: [TaskGuidanceCardID] { self == .architecture ? [.requirements] : [] }

    var ownerRules: String {
        "Keep example data exact.\nlet ownerExample = \"OWNER_e\u{0301}_ไทย_русский\"\n"
            + "{\"owner\":\"OWNER_e\u{0301}\",\"spaces\":\"a  b\",\"label\":\"ไทย / русский\"}"
    }

    var sourceLines: [String] {
        ["let original = \"SOURCE_e\u{0301}_ไทย_русский\"",
         "let data = #\"{\"source\":\"SOURCE_e\u{0301}\",\"number\":17}\"#"]
    }

    /// The source exists only in the already registered private project.
    /// Its actual bytes are materialized by the production point compiler.
    func sourceRecord(in projectRoot: String) throws -> FileIndexRecord {
        let project = URL(fileURLWithPath: projectRoot, isDirectory: true).resolvingSymlinksInPath()
        let fixture = project.deletingLastPathComponent()
        try #require(project.lastPathComponent == "project"
            && fixture.lastPathComponent.hasPrefix("mycoder-ordinary-partial-fixture-")
            && fixture.deletingLastPathComponent().resolvingSymlinksInPath()
                == FileManager.default.temporaryDirectory.resolvingSymlinksInPath())
        let file = project.appendingPathComponent(sourceName)
        try #require(!FileManager.default.fileExists(atPath: file.path))
        let source = Data((sourceLines.joined(separator: "\n") + "\n").utf8)
        try source.write(to: file, options: .atomic)
        let digest = SHA256.hash(data: source).map { String(format: "%02x", $0) }.joined()
        return .init(path: sourceName, hash: digest, size: source.count,
                     lastModified: 0, language: "swift", searchableText: String(decoding: source, as: UTF8.self))
    }

    /// The actual plan must have the same canonical prefix as an equivalent
    /// English request while retaining its own exact authored-hash receipt.
    func expectation(plan: TaskGuidanceCardPlan.Plan, mode: AgentMode, projectRoot: String,
                     point: Bool) throws -> CanonicalGuidanceWireExpectation {
        let referencePrompt = self == .architecture ? "Create a new SaaS" : "Brainstorm ideas"
        let reference = TaskGuidanceCardPlan.prepare(latestHumanPrompt: referencePrompt, mode: mode,
            taskOwner: plan.receipt.taskOwner, context: plan.receipt.stageContext)
        try #require(reference.receipt.recommendation.recommendedProfile == expectedProfile)
        try #require(plan.receipt.recommendation.recommendedProfile == expectedProfile)
        #expect(Data(plan.renderedText.utf8) == Data(reference.renderedText.utf8))
        #expect(reference.receipt.selectedCards == expectedCards)
        #expect(plan.receipt.selectedCards == expectedCards)
        return .init(canonicalPrefix: reference.renderedText, ownerRules: ownerRules,
                     rawPrompt: prompt, projectRoot: projectRoot, point: point,
                     sourceLines: point ? sourceLines : [])
    }
}

/// Inspect the actual decoded physical request, not a separately rendered
/// prompt. A frozen date is used by the existing mounted test fixture.
struct CanonicalGuidanceWireExpectation: Sendable {
    let canonicalPrefix: String
    let ownerRules: String
    let rawPrompt: String
    let projectRoot: String
    let point: Bool
    let sourceLines: [String]

    func verify(system: String, user: String, audit: String) throws {
        let exactDirectory = String(decoding: try JSONValue.string(projectRoot).encoded(), as: UTF8.self)
        // The real mandatory contract scope guard precedes the exact owner
        // data. Check the entire fixed English prefix, not a substring match.
        let scopeGuard = "Apply these rules within this turn's tool catalog and higher-priority constraints. Preserve all prohibitions and other applicable clauses. An unavailable-tool request is inactive: report the limitation, don't attempt or simulate it."
        let expected = canonicalPrefix + "\n\nOwner rules (scoped to this contract):\n" + scopeGuard + "\n\n" + ownerRules
            + "\n\nWorking directory (JSON string): " + exactDirectory + "\nGit repository: no\nDate: 1970-01-01"
        #expect(Data(system.utf8).starts(with: Data(expected.utf8)))
        #expect(system.contains(TaskGuidanceProfileSelection.responseLanguageInvariant))
        #expect(system.components(separatedBy: ownerRules).count == 2)
        #expect(!system.contains("USER_e"))
        if point {
            #expect(Data(user.utf8).suffix(Data(("## Request\n" + rawPrompt).utf8).count)
                == Data(("## Request\n" + rawPrompt).utf8))
            #expect(!user.contains("## Запрос\n"))
            #expect(audit.hasPrefix("## System instruction\n"))
            for (index, line) in sourceLines.enumerated() {
                let rendered = "\(index + 1) | " + line
                #expect(Data(user.utf8).range(of: Data(rendered.utf8)) != nil)
            }
        } else {
            #expect(Data(user.utf8) == Data(rawPrompt.utf8))
        }
        #expect(user.components(separatedBy: rawPrompt).count == 2)
        #expect(!user.contains("OWNER_e"))
    }
}
#endif
