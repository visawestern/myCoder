import Foundation
import Testing
import MyCoderStorageTestSupport

struct TestDatabaseScratchTests {
    @Test("Concurrent aliases get one scratch home per normalized project")
    func concurrentHomesAreStableAndSeparate() async throws {
        let dir = try TestDatabaseScratch.directory("parallel-homes")
        defer { TestDatabaseScratch.cleanup(dir) }
        let left = dir.appendingPathComponent("left").path
        let right = dir.appendingPathComponent("right").path

        let homes = await withTaskGroup(of: (Int, URL).self, returning: [Int: Set<URL>].self) { group in
            for index in 0..<64 {
                group.addTask {
                    let lane = index % 2
                    let path = lane == 0 ? left : right
                    let spelling = index % 4 < 2 ? path : path + "/./child/.."
                    return (lane, TestDatabaseScratch.home(forProjectPath: spelling))
                }
            }
            var results: [Int: Set<URL>] = [:]
            for await (lane, home) in group {
                results[lane, default: []].insert(home)
            }
            return results
        }
        let leftHome = try #require(homes[0]?.first)
        let rightHome = try #require(homes[1]?.first)
        #expect(homes[0]?.count == 1)
        #expect(homes[1]?.count == 1)
        #expect(leftHome != rightHome)
        #expect(FileManager.default.fileExists(atPath: leftHome.path))
        #expect(FileManager.default.fileExists(atPath: rightHome.path))
        defer {
            TestDatabaseScratch.cleanup(leftHome)
            TestDatabaseScratch.cleanup(rightHome)
        }
        #expect(TestDatabaseScratch.home(forProjectPath: left) == leftHome)
        #expect(TestDatabaseScratch.home(forProjectPath: right) == rightHome)
    }
}
