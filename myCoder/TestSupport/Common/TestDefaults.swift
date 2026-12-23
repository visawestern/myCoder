import Foundation

/// A `UserDefaults` suite owned by one test (book item 6.3).
///
/// Every instance gets a unique domain `com.mycoder.tests.<label>.<UUID>` and
/// removes its persistent domain when it is released, so test runs no longer
/// leave `~/Library/Preferences/com.mycoder.tests.*.plist` behind. Because it
/// IS a `UserDefaults`, it goes straight into `AppState(defaults:)` and every
/// store that takes defaults; the domain then lives exactly as long as the
/// object that uses it.
///
/// Three layers of cleanup:
/// 1. `withTestDefaults { … }` — removes the domain when the scope ends
///    (deterministic; use it when the test reopens the suite by name);
/// 2. `deinit` — removes the domain when the last owner releases it;
/// 3. an exit sweep — removes the domains of instances that were still alive
///    when the test process exits (an `AppState` kept alive by a task).
package final class TestDefaults: UserDefaults {
    /// Prefix of every domain the fixture creates; `scripts/clean-test-defaults.sh`
    /// lists the same prefix.
    package static let domainPrefix = "com.mycoder.tests."

    /// The full domain (suite) name of this instance.
    package let suiteName: String

    /// Create a fresh, empty suite.
    ///
    /// - Input: `label` — short test name that makes the domain readable.
    /// - Output: a new defaults object backed by a unique domain.
    /// - What: builds the unique name and registers it for the exit sweep.
    /// - Dependencies: `UserDefaults(suiteName:)`, `TestDefaultsRegistry`.
    package init(_ label: String) {
        let name = TestDefaults.domainPrefix + TestDefaults.domainSafe(label)
            + "." + UUID().uuidString
        suiteName = name
        // `init?(suiteName:)` returns nil only for the app's own bundle id or
        // NSGlobalDomain; a `com.mycoder.tests.` name is never one of those.
        super.init(suiteName: name)!
        TestDefaultsRegistry.register(name)
    }

    // Keep room in a 255-byte filename for the prefix, UUID and plist suffix.
    private static let maximumLabelLength = 128

    /// Label reduced to characters that are safe in a domain / plist name.
    ///
    /// - Input: `label` — free text, often `#function` (`name(arg:)`).
    /// - Output: up to 128 ASCII characters, with every character outside
    ///   `A–Z a–z 0–9 - _` replaced by `-`; `suite` for an empty label.
    /// - What: keeps `~/Library/Preferences/<domain>.plist` a plain file name.
    /// - Dependencies: none.
    package static func domainSafe(_ label: String) -> String {
        let safe = String(label.prefix(maximumLabelLength).map { character -> Character in
            character.isASCII && (character.isLetter || character.isNumber
                || character == "-" || character == "_") ? character : "-"
        })
        return safe.isEmpty ? "suite" : safe
    }

    deinit {
        TestDefaultsRegistry.release(suiteName)
    }

    /// Clear this suite now, but preserve its owner for final cleanup.
    ///
    /// - Input: none.
    /// - Output: none; this domain is no longer live for the current scope.
    /// - What: clears now; deinit or exit still cleans any later write through
    ///   a retained fixture.
    /// - Dependencies: `TestDefaultsRegistry.clear`.
    package func removeDomain() {
        TestDefaultsRegistry.clear(suiteName)
    }

    /// Whether a domain still holds any value in this process.
    ///
    /// - Input: `name` — full domain name.
    /// - Output: `true` when the domain has at least one stored key.
    /// - What: guard tests check that a released suite left nothing behind.
    /// - Dependencies: `UserDefaults.persistentDomain(forName:)`.
    package static func domainHasData(_ name: String) -> Bool {
        !(UserDefaults.standard.persistentDomain(forName: name) ?? [:]).isEmpty
    }

    /// Domains created by the fixture and not removed yet.
    package static var liveSuiteNames: Set<String> {
        TestDefaultsRegistry.liveSuiteNames
    }
}

/// Scoped fixture: a fresh suite whose domain is removed when `body` returns
/// or throws.
///
/// - Input: `label` — short test name; `body` — the test code.
/// - Output: whatever `body` returns.
/// - What: creates a `TestDefaults`, runs `body`, removes the domain in
///   `defer`, so the cleanup does not depend on when the object is released.
/// - Dependencies: `TestDefaults`.
package func withTestDefaults<Value>(
    _ label: String,
    _ body: (TestDefaults) throws -> Value
) rethrows -> Value {
    let defaults = TestDefaults(label)
    defer { defaults.removeDomain() }
    return try body(defaults)
}

/// Async variant of `withTestDefaults(_:_:)`.
///
/// - Input: `label` — short test name; `isolation` — the caller's actor; `body` — the async test code.
/// - Output: whatever `body` returns.
/// - What: keeps the scope and its non-Sendable test values on the caller's actor across suspension,
///   then clears the domain on return, throw or cancellation.
/// - Dependencies: `TestDefaults`.
package func withTestDefaults<Value>(
    _ label: String,
    isolation: isolated (any Actor)? = #isolation,
    _ body: (TestDefaults) async throws -> Value
) async rethrows -> Value {
    let defaults = TestDefaults(label)
    defer { defaults.removeDomain() }
    return try await body(defaults)
}

/// Process-wide list of live test suites and the exit sweep over it.
enum TestDefaultsRegistry {
    private enum Phase {
        case live
        case cleared
    }

    /// Keep both live and cleared suites while their fixture is still owned.
    private static let phases = SendableBox<[String: Phase]>([:])

    /// - Input: none.
    /// - Output: names whose test scope has not cleared them.
    /// - What: reports live domains without exposing retained cleared domains.
    /// - Dependencies: `phases`.
    static var liveSuiteNames: Set<String> {
        Set(phases.value.compactMap { name, phase in phase == .live ? name : nil })
    }

    /// Installs the exit sweep once, on first use.
    private static let exitSweepInstalled: Bool = {
        let status = atexit { TestDefaultsRegistry.sweep() }
        return status == 0
    }()

    /// Remember a new domain.
    ///
    /// - Input: `name` — full domain name.
    /// - Output: none.
    /// - What: adds the name to the live set and makes sure the exit sweep
    ///   is installed.
    /// - Dependencies: `atexit`.
    static func register(_ name: String) {
        // The runner removes empty cfprefsd files after this process exits.
        if let directory = ProcessInfo.processInfo.environment["MYCODER_DEFAULTS_MANIFEST"],
           !directory.isEmpty {
            let path = URL(fileURLWithPath: directory).appendingPathComponent(name).path
            guard FileManager.default.createFile(atPath: path, contents: nil) else {
                fatalError("Could not register test defaults for cleanup")
            }
        }
        precondition(exitSweepInstalled, "atexit refused the test-defaults sweep")
        phases.mutate { $0[name] = .live }
    }

    /// - Input: full domain name.
    /// - Output: none.
    /// - What: delete the domain without losing final cleanup responsibility.
    /// - Dependencies: `UserDefaults.standard`, `phases`.
    static func clear(_ name: String) {
        let isOwned = phases.update { state in
            guard state[name] != nil else { return false }
            state[name] = .cleared
            return true
        }
        if isOwned {
            UserDefaults.standard.removePersistentDomain(forName: name)
        }
    }

    /// Remove a domain and forget it (idempotent).
    ///
    /// - Input: `name` — full domain name.
    /// - Output: none.
    /// - What: forgets ownership and deletes the persistent domain, even if
    ///   it had already been cleared and later written through a retained fixture.
    /// - Dependencies: `UserDefaults.standard`.
    static func release(_ name: String) {
        let wasOwned = phases.update { $0.removeValue(forKey: name) != nil }
        if wasOwned {
            UserDefaults.standard.removePersistentDomain(forName: name)
            #if os(macOS)
            CFPreferencesAppSynchronize(name as CFString)
            #endif
        }
    }

    /// Remove every domain still alive (process exit).
    ///
    /// - Input: none.
    /// - Output: none.
    /// - What: covers fixtures held past their test (an `AppState` retained
    ///   by a background task), so none of them outlives the test process.
    /// - Dependencies: `release(_:)`.
    static func sweep() {
        for name in phases.value.keys {
            release(name)
        }
    }
}
