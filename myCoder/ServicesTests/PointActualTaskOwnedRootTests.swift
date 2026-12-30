import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Actual point metadata physical root ownership")
struct PointActualTaskOwnedRootTests {
    @Test("Replacing the saved root or any ancestor with a symlink cannot redirect the project manifest read")
    func manifestCannotCrossRootSymlink() throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let foreign = scratch.appendingPathComponent("Foreign")
        let project = scratch.appendingPathComponent("OriginalOwner")
        let ancestor = scratch.appendingPathComponent("OwnerParent")
        let nested = ancestor.appendingPathComponent("Project")
        let otherNested = foreign.appendingPathComponent("Project")
        try fm.createDirectory(at: otherNested, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: scratch) }
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        let manifest = Data("// swift-tools-version: 6.0\nimport PackageDescription\n".utf8)
        for root in [foreign, project, nested, otherNested] {
            try manifest.write(to: root.appendingPathComponent("Package.swift"))
        }
        let record = FileIndexRecord(path: "Package.swift", hash: "synthetic", size: 1,
                                     lastModified: 0, language: "swift")
        let prompt = "Fix Swift cursor pagination"
        #expect(PointActualTaskMetadata.observedStack(projectRoot: project.path, records: [record], prompt: prompt) == "Swift")
        #expect(PointActualTaskMetadata.observedStack(projectRoot: nested.path, records: [record], prompt: prompt) == "Swift")

        try fm.moveItem(at: project, to: scratch.appendingPathComponent("RetainedOriginal"))
        try fm.createSymbolicLink(at: project, withDestinationURL: foreign)
        #expect(PointActualTaskMetadata.observedStack(projectRoot: project.path, records: [record], prompt: prompt) == nil)

        try fm.moveItem(at: ancestor, to: scratch.appendingPathComponent("RetainedParent"))
        try fm.createSymbolicLink(at: ancestor, withDestinationURL: foreign)
        #expect(PointActualTaskMetadata.observedStack(projectRoot: nested.path, records: [record], prompt: prompt) == nil)
    }
}
