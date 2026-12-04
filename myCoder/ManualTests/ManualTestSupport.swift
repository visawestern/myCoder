import Foundation

/// Repository root for manual tests. ManualTests lives at
/// `myCoder/ManualTests`, so walking up until `Package.swift` is found keeps
/// path lookups correct after the split from `myCoder/Tests`.
enum ManualRepoRoot {
    static let url: URL = {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let fm = FileManager.default
        while dir.path != "/" {
            if fm.fileExists(atPath: dir.appendingPathComponent("Package.swift").path) {
                return dir
            }
            dir = dir.deletingLastPathComponent()
        }
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }()
}
