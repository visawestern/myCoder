import Darwin
import Foundation
import Testing

/// Shared gate for opt-in mounted UI fixtures. A temporary HOME alias does
/// not isolate macOS preferences from the actual login account.
@MainActor
enum NativeMountedQATestHost {
    @discardableResult
    static func requireIsolated() throws -> URL {
        let environment = ProcessInfo.processInfo.environment
        try #require(environment["MIMO_TEST_MODE"] == "1")
        let uid = getuid()
        try #require(uid != 0 && geteuid() == uid, "Use a dedicated non-root macOS test account")
        let login = try #require(getpwuid(uid), "The current macOS account must be resolvable")
        let namePointer = try #require(login.pointee.pw_name)
        let homePointer = try #require(login.pointee.pw_dir)
        let loginName = String(cString: namePointer)
        let loginHome = String(cString: homePointer)
        try #require(environment["MYCODER_QA_ISOLATED_ACCOUNT"] == loginName, "Use the dedicated QA login")

        let expected = try existingDirectory(environment["MYCODER_QA_ISOLATED_HOME"], "QA home")
        let homes: [String?] = [loginHome, environment["HOME"], NSHomeDirectory(),
                                FileManager.default.homeDirectoryForCurrentUser.path]
        for home in homes {
            let directory = try existingDirectory(home, "effective home")
            try #require(directory.path == expected.path, "An effective home differs from the dedicated account")
        }
        if let fixed = environment["CFFIXED_USER_HOME"] {
            let directory = try existingDirectory(fixed, "Foundation home")
            try #require(directory.path == expected.path, "Foundation has a different home override")
        }

        let privateTmp = try existingDirectory("/private/tmp", "system temp root")
        let fixture = try existingDirectory(environment["MYCODER_QA_FIXTURE_ROOT"], "QA fixture root")
        try #require(fixture.path.hasPrefix(privateTmp.path + "/"), "Use a dedicated child of /private/tmp")
        let temps: [String?] = [environment["TMPDIR"], FileManager.default.temporaryDirectory.path]
        for temp in temps {
            let directory = try existingDirectory(temp, "effective temp")
            try #require(directory.path.hasPrefix(fixture.path + "/"), "Temporary files must stay in the fixture")
        }
        return fixture
    }

    private static func existingDirectory(_ rawPath: String?, _ label: String) throws -> URL {
        let path = try #require(rawPath, "\(label) is required")
        try #require(path.hasPrefix("/"), "\(label) must be absolute")
        let directory = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory)
        try #require(exists && isDirectory.boolValue, "\(label) must be an existing directory")
        return directory
    }
}
