import Foundation
import Testing
@testable import MyCoderStorage

struct ProjectIntegrityAlertScopeTests {
    @Test func staleOfferDoesNotInvokeRestoreAfterReturningToSameProject() throws {
        let oldSelection = UUID()
        let sameProjectNewSelection = UUID()
        let home = URL(fileURLWithPath: "/fixtures/owner-a")
        let offer = ProjectIntegrityAlert(
            projectPath: "/fixtures/owner-a/Same", homeDirectory: home, selection: oldSelection, message: "fixture"
        )
        var calls = 0
        func record(_ path: String, _ home: URL) throws -> URL? {
            calls += 1
            return home
        }
        #expect(!offer.isCurrent(sameProjectNewSelection))
        let stale = try offer.restoreIfCurrent(sameProjectNewSelection, using: record)
        #expect(stale == nil)
        #expect(calls == 0)
    }

    @Test func currentOfferKeepsPathAndOwnerFromProbe() throws {
        let token = UUID()
        let home = URL(fileURLWithPath: "/fixtures/owner-a")
        let path = "/fixtures/owner-a/Same name 100%"
        let offer = ProjectIntegrityAlert(
            projectPath: path, homeDirectory: home, selection: token, message: "fixture"
        )
        var calls = 0
        func record(_ actualPath: String, _ actualHome: URL) throws -> URL? {
            calls += 1
            #expect(actualPath == path)
            #expect(actualHome == home)
            return actualHome.appendingPathComponent("backup.db")
        }
        #expect(offer.isCurrent(token))
        #expect(calls == 0)
        let chosen = try offer.restoreIfCurrent(token, using: record)
        #expect(chosen == home.appendingPathComponent("backup.db"))
        #expect(calls == 1)
    }
}
