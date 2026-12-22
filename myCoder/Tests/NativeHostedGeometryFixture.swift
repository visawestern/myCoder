import Darwin
import Foundation
import Testing

/// Preflight only for the immutable geometry presentation. The generalized
/// mounted host still requires Foundation's effective temp to be inside the
/// fixture, as AppState-dependent tests use that temp for application data.
@MainActor
enum NativeHostedGeometryFixture {
    static func requireOwnedRoot() throws -> URL {
        let env = ProcessInfo.processInfo.environment
        for (key, value) in [
            "MIMO_TEST_MODE": "1", "MYCODER_QA_NATIVE_HOSTED_VISUAL_GEOMETRY": "1",
            "GITHUB_ACTIONS": "true", "GITHUB_EVENT_NAME": "push",
            "GITHUB_REF": "refs/heads/main", "RUNNER_OS": "macOS", "RUNNER_ENVIRONMENT": "github-hosted",
        ] {
            try #require(env[key] == value, "Geometry needs the dedicated GitHub-hosted main workflow")
        }
        let revision = try #require(env["MYCODER_QA_HOSTED_GEOMETRY_REVISION"])
        try #require(revision.range(of: #"^[a-f0-9]{40}$"#, options: .regularExpression) != nil)

        let uid = getuid()
        try #require(uid != 0 && geteuid() == uid)
        let login = try #require(getpwuid(uid))
        let namePointer = try #require(login.pointee.pw_name)
        let homePointer = try #require(login.pointee.pw_dir)
        let name = String(cString: namePointer)
        let home = try existingRealDirectory(String(cString: homePointer))
        try #require(env["MYCODER_QA_ISOLATED_ACCOUNT"] == name)
        let homes: [String?] = [env["MYCODER_QA_ISOLATED_HOME"], env["HOME"], NSHomeDirectory(),
                                FileManager.default.homeDirectoryForCurrentUser.path]
        for path in homes {
            let confirmed = try existingRealDirectory(path)
            try #require(confirmed.path == home.path, "A home alias is not an isolated runner account")
        }
        if let fixedHome = env["CFFIXED_USER_HOME"] {
            let confirmed = try existingRealDirectory(fixedHome)
            try #require(confirmed.path == home.path)
        }

        let root = try existingRealDirectory(env["MYCODER_QA_FIXTURE_ROOT"])
        // Foundation can represent the actual system temp as "/tmp" even
        // when the launcher used "/private/tmp". Match the trusted directory
        // by identity, not spelling; the fixture must still be its direct child.
        try #require(sameDirectory(root.deletingLastPathComponent().path, "/private/tmp"),
                     "Geometry fixture must be an immediate child of the system temp")
        try #require(root.lastPathComponent.hasPrefix("mycoder-mounted-"))
        let work = try existingRealDirectory(env["MYCODER_TEST_TMP"])
        let shellTemp = try existingRealDirectory(env["TMPDIR"])
        try #require(work.path == shellTemp.path && work.deletingLastPathComponent().path == root.path)
        try #require(work.lastPathComponent == "tmp")
        for folder in [root, work] {
            let attributes = try FileManager.default.attributesOfItem(atPath: folder.path)
            try #require((attributes[.ownerAccountID] as? NSNumber)?.uint32Value == uid)
            try #require((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        }
        return root
    }

    private static func sameDirectory(_ lhs: String, _ rhs: String) -> Bool {
        var left = stat()
        var right = stat()
        guard fstatat(AT_FDCWD, lhs, &left, 0) == 0,
              fstatat(AT_FDCWD, rhs, &right, 0) == 0,
              left.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              right.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { return false }
        return left.st_dev == right.st_dev && left.st_ino == right.st_ino
    }

    private static func existingRealDirectory(_ path: String?) throws -> URL {
        let rawPath = try #require(path)
        try #require(rawPath.hasPrefix("/"))
        let path = URL(fileURLWithPath: rawPath, isDirectory: true).standardizedFileURL
        let resolved = path.resolvingSymlinksInPath()
        try #require(path.path == resolved.path, "The geometry fixture cannot follow a symlink")
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path.path, isDirectory: &isDirectory)
        try #require(exists && isDirectory.boolValue)
        return path
    }
}
