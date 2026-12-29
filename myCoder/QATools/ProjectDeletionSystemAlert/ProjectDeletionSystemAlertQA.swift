import AppKit
import Darwin
import Foundation
import SwiftUI
import MyCoderCore
import MyCoderServices
@testable import MyCoderStorage
@testable import MyCoderUI

/// Separate user-opened QA process. The ordinary app is not linked as an
/// entry point and this optional debug target has no app-state setup.
@MainActor
fileprivate final class SystemAlertScenario {
    private(set) var cleanupOK = false

    fileprivate enum Stage: String {
        case waiting, noA, escapeB, yesB, passed, failed

        var instruction: String {
            switch self {
            case .waiting: "Нажмите «Начать». Затем выполните три шага в системных диалогах."
            case .noA: "1/3. Проект first/MyApp: нажмите «Нет»."
            case .escapeB: "2/3. Проект second/MyApp: нажмите клавишу Esc."
            case .yesB: "3/3. Проект second/MyApp: нажмите «Да». Это только вымышленный проект."
            case .passed: "PASS — настоящие системные диалоги, отмена и подтверждение проверены."
            case .failed: "FAIL — проверка не подтверждена. Пользовательские данные не затронуты."
            }
        }
    }

    @MainActor @Observable
    fileprivate final class Fixture {
        let database: DatabaseManager
        let home: URL
        let scratchIsOwned: @MainActor () -> Bool
        var stage: Stage = .waiting
        var started = false
        var finished = false
        var admission = ProjectDeletionAdmission()
        var decisions: [String] = []
        var escapeObserved = false
        var confirmed: [ProjectNamespaceTransfer.DeletionTarget] = []
        var outcomes: [ProjectDeletionOutcomeLogic.Outcome] = []
        private var expected: ProjectNamespaceTransfer.DeletionTarget?

        init(database: DatabaseManager, home: URL, scratchIsOwned: @escaping @MainActor () -> Bool) {
            self.database = database
            self.home = home
            self.scratchIsOwned = scratchIsOwned
        }

        var binding: Binding<ProjectDeletionAdmission> {
            Binding(get: { self.admission }, set: { self.admission = $0 })
        }

        func request(_ entry: ProjectRegistryEntry, stage: Stage) throws
            -> ProjectDeletionAdmission.Presentation {
            try qaCheck(admission.pending == nil && scratchIsOwned())
            self.stage = stage
            decisions = []
            escapeObserved = false
            let value = try admission.request(entry, database: database, homeDirectory: home)
            let presentation = try qaUnwrap(value, "Synthetic confirmation presentation")
            expected = presentation.target
            return presentation
        }

        /// Records only the production admission decision from this exact alert.
        func chosen(_ decision: ProjectDeletionAdmission.Decision) {
            switch decision {
            case .no: decisions.append("no")
            case .dismiss: decisions.append("dismiss")
            case .yes: decisions.append("yes")
            }
        }

        /// Even an accidental Yes in the first two steps cannot mutate storage.
        func confirm(_ target: ProjectNamespaceTransfer.DeletionTarget) {
            confirmed.append(target)
            guard stage == .yesB, target == expected, outcomes.isEmpty, scratchIsOwned() else { return }
            outcomes.append(ProjectDeletionExecutor.execute(target: target, database: database))
        }
    }

    @MainActor
    private struct Anchor: View {
        let fixture: Fixture

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                Text(verbatim: "myCoder · R02 — тестовые данные")
                    .font(.system(size: 22, weight: .bold))
                Text(verbatim: "Это отдельная проверка: ни один ваш настоящий проект, файл или чат не используется.")
                Text(verbatim: fixture.stage.instruction)
                    .font(.system(size: 17, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if fixture.stage == .waiting {
                    Button {
                        guard !fixture.started else { return }
                        fixture.started = true
                        qaLog("R02_SYSTEM_ALERT start pressed by the visible anchor")
                    } label: {
                        Text(verbatim: "НАЧАТЬ ПРОВЕРКУ")
                            .font(.system(size: 20, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 58)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(fixture.started)
                }
                if fixture.stage == .passed || fixture.stage == .failed {
                    Button("Закрыть проверку") { fixture.finished = true }
                }
                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(width: 620, height: 310, alignment: .topLeading)
            // Exactly the production SwiftUI alert modifier, not a custom
            // substitute for the dialog and not an NSAlert constructed by a test.
            .projectDeletionAlert(
                presentation: fixture.admission.pending, language: .russian,
                admission: fixture.binding, onConfirmed: fixture.confirm,
                onDecision: fixture.chosen
            )
        }
    }

    @MainActor
    private final class Mount {
        let application: NSApplication
        let window: NSWindow
        let priorWindows: Set<ObjectIdentifier>
        let priorPolicy: NSApplication.ActivationPolicy
        private(set) var activeAlert: NSWindow?

        init(fixture: Fixture) throws {
            let app = NSApplication.shared
            let previousWindows = Set(app.windows.map(ObjectIdentifier.init))
            let previousPolicy = app.activationPolicy()
            var installed = false
            defer {
                if !installed, app.activationPolicy() != previousPolicy {
                    _ = app.setActivationPolicy(previousPolicy)
                }
            }
            try qaCheck(!NSScreen.screens.isEmpty, "No interactive Mac screen")
            let allowed = previousPolicy == .regular || app.setActivationPolicy(.regular)
            try qaCheck(allowed && app.activationPolicy() == .regular, "Test process could not acquire its own visible AppKit window")
            let content = NSHostingView(rootView: Anchor(fixture: fixture))
            let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 310),
                                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            self.application = app
            self.priorWindows = previousWindows
            self.priorPolicy = previousPolicy
            self.window = host
            window.title = "myCoder — R02: только синтетическая проверка"
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.contentView = content
            window.center()
            window.makeKeyAndOrderFront(nil)
            application.activate()
            installed = true
        }

        /// Only the current process's new native windows may be inspected.
        /// Neither a hidden host nor a previously existing window is proof.
        func observeVisibleAlert() -> NSWindow? {
            // A positive receipt must be this host's attached/child system
            // window, or the test process's newly created modal window.
            let attached = [window.attachedSheet].compactMap { $0 } + (window.childWindows ?? [])
            let modal = application.modalWindow.map { [$0] } ?? []
            var seen = Set<ObjectIdentifier>()
            let owned = (attached + modal).filter { candidate in
                let identity = ObjectIdentifier(candidate)
                let knownChild = attached.contains { $0 === candidate } || candidate.parent === window
                let currentModal = application.modalWindow === candidate
                    && (application.keyWindow === candidate || application.keyWindow === window)
                return candidate !== window && !priorWindows.contains(identity)
                    && (knownChild || currentModal) && seen.insert(identity).inserted
            }
            guard owned.count == 1, let candidate = owned.first else { return nil }
            activeAlert = candidate
            guard application.isActive, candidate.isVisible, candidate.alphaValue > 0,
                  candidate.occlusionState.contains(.visible),
                  candidate.isKeyWindow || window.isKeyWindow,
                  NSScreen.screens.contains(where: { $0.frame.intersects(candidate.frame) })
            else { return nil }
            return candidate
        }

        func clearAlertReceipt() { activeAlert = nil }

        /// Test-process-local Escape only. No global event or input monitoring.
        func isOurAlertEvent(_ event: NSEvent) -> Bool {
            guard let alert = activeAlert, alert.isVisible else { return false }
            return event.window === alert
                || (event.window === window && window.attachedSheet === alert)
        }

        func cancelOwnedAlert() {
            // End only this host's own sheet or exact observed native alert.
            if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) }
            if let alert = activeAlert, alert.isVisible, application.modalWindow === alert {
                application.stopModal(withCode: .cancel)
                alert.orderOut(nil)
            }
            activeAlert = nil
        }

        func close() {
            cancelOwnedAlert()
            window.orderOut(nil)
            window.contentView = nil
            window.close()
            if application.activationPolicy() != priorPolicy {
                _ = application.setActivationPolicy(priorPolicy)
            }
        }
    }

    func run() async throws {
        let environment = ProcessInfo.processInfo.environment
        // This second guard fails before creating any window even if somebody
        // invokes the test directly outside its opt-in suite.
        try qaCheck(environment["MIMO_TEST_MODE"] == "1"
                     && environment["MYCODER_NATIVE_PROJECT_DELETION_VISIBLE"] == "1")
        try qaCheck(TestRunDetector.isRunningTests)
        let tmp = try qaUnwrap(environment["MYCODER_TEST_TMP"], "Explicit scratch")
        let scratch = URL(fileURLWithPath: tmp, isDirectory: true)
        // Use filesystem canonical identity, not Foundation's /tmp alias spelling.
        // AppLog validates matching explicit TMPDIR, private owner/mode and allowed system parent.
        try qaCheck(scratch.path.hasPrefix("/private/tmp/"))
        let canonicalScratch = canonicalPath(scratch.path)
        try qaCheck(canonicalScratch == scratch.path)
        let log = try qaUnwrap(AppLog.scopedTestLogDestination, "Private test log")
        try qaCheck(log.path.hasPrefix(scratch.path + "/"))

        let base = scratch.appendingPathComponent("r02-visible-system-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let identity = try directoryIdentity(base)
        let home = base.appendingPathComponent("app-data")
        let aPath = base.appendingPathComponent("first/MyApp")
        let bPath = base.appendingPathComponent("second/MyApp")
        defer {
            if (try? directoryIdentity(base)) == identity {
                for path in [aPath, bPath] {
                    ProjectDatabaseManager.evictProject(projectPath: path.path, homeDirectory: home)
                }
                do {
                    try FileManager.default.removeItem(at: base)
                    cleanupOK = true
                } catch {
                    qaLog("R02_SYSTEM_ALERT FAIL synthetic cleanup: \(error)")
                }
            } else {
                qaLog("R02_SYSTEM_ALERT FAIL synthetic fixture identity changed; no deletion attempted")
            }
        }

        let dbURL = ProjectDatabaseManager.currentDatabaseURL(homeDirectory: home)
        try FileManager.default.createDirectory(at: dbURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = DatabaseManager(preparingAt: dbURL)
        try qaCheck(!database.isInMemory)
        let a = try seed(aPath, session: "chat-A", database: database, home: home)
        let b = try seed(bPath, session: "chat-B", database: database, home: home)
        let fixture = Fixture(database: database, home: home) {
            (try? self.directoryIdentity(base)) == identity
        }
        let mount = try Mount(fixture: fixture)
        defer { mount.close() }

        // This matches only the Escape key in the exact observed test alert.
        // Never captures characters, coordinates, events in another app or
        // user data; the event is returned unchanged.
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak fixture, weak mount] event in
            MainActor.assumeIsolated {
                if event.keyCode == 53, let fixture, mount?.isOurAlertEvent(event) == true {
                    fixture.escapeObserved = true
                }
            }
            return event
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        try qaCheck(monitor != nil, "Could not establish local Escape receipt")
        let deadline = ContinuousClock.now + .seconds(80)
        qaLog("R02_SYSTEM_ALERT waiting: only synthetic window; choose Start, No, Esc, Yes")

        do {
            try await wait("Start button", mount: mount, deadline: deadline) { fixture.started }
            try checkUnchanged(fixture, entries: [a, b])

            _ = try fixture.request(a, stage: .noA)
            let noAlert = try await actualAlert(mount: mount, fixture: fixture, deadline: deadline)
            try await dismissed(noAlert, mount: mount, fixture: fixture, deadline: deadline)
            try qaCheck(fixture.decisions == ["no"] && !fixture.escapeObserved)
            try qaCheck(fixture.confirmed.isEmpty && fixture.outcomes.isEmpty)
            try checkUnchanged(fixture, entries: [a, b])
            qaLog("R02_SYSTEM_ALERT PASS stage=no actual native alert and exact cancel decision")

            _ = try fixture.request(b, stage: .escapeB)
            let escapeAlert = try await actualAlert(mount: mount, fixture: fixture, deadline: deadline)
            try await dismissed(escapeAlert, mount: mount, fixture: fixture, deadline: deadline)
            try qaCheck(fixture.escapeObserved, "Use Esc in the second system dialog")
            try qaCheck(fixture.decisions == ["no"] || fixture.decisions == ["dismiss"])
            try qaCheck(fixture.confirmed.isEmpty && fixture.outcomes.isEmpty)
            try checkUnchanged(fixture, entries: [a, b])
            qaLog("R02_SYSTEM_ALERT PASS stage=escape actual native alert and local Escape")

            let selected = try fixture.request(b, stage: .yesB)
            let yesAlert = try await actualAlert(mount: mount, fixture: fixture, deadline: deadline)
            try await dismissed(yesAlert, mount: mount, fixture: fixture, deadline: deadline)
            try qaCheck(fixture.decisions == ["yes"] && !fixture.escapeObserved)
            try qaCheck(fixture.confirmed == [selected.target] && fixture.outcomes == [.completed])
            try qaCheck(try database.getAllProjects().map(\.id) == [a.id])
            try qaCheck(try ProjectAutoBackupLogic.listDeletedBackups(homeDirectory: home).count == 1)
            try qaCheck(ProjectDatabaseManager.hasExistingDatabase(projectPath: a.path, homeDirectory: home))
            try qaCheck(!ProjectDatabaseManager.hasExistingDatabase(projectPath: b.path, homeDirectory: home))
            try checkPreserved(fixture, entries: [(a, "chat-A"), (b, "chat-B")])
            fixture.stage = .passed
            qaLog("R02_SYSTEM_ALERT PASS stage=yes actual native alert, selected synthetic registry only")
            // A persistent result instead of a flashing test window. The
            // user may close it early; the extra display time is bounded.
            let resultDeadline = min(deadline, ContinuousClock.now + .seconds(5))
            while !fixture.finished && mount.window.isVisible && ContinuousClock.now < resultDeadline {
                try await Task.sleep(for: .milliseconds(50))
            }
        } catch {
            let failedStage = fixture.stage.rawValue
            fixture.stage = .failed
            qaLog("R02_SYSTEM_ALERT FAIL stage=\(failedStage)")
            // Retire only the owned alert, then keep the result in the
            // existing anchor for five seconds or until the user closes it.
            mount.cancelOwnedAlert()
            let resultDeadline = ContinuousClock.now + .seconds(5)
            while !fixture.finished && mount.window.isVisible && ContinuousClock.now < resultDeadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            throw error
        }
    }

    private struct DirectoryIdentity: Equatable {
        let device: UInt64
        let inode: UInt64
    }

    private func canonicalPath(_ path: String) -> String? {
        path.withCString { source in
            guard let resolved = realpath(source, nil) else { return nil }
            defer { free(resolved) }
            return String(cString: resolved)
        }
    }

    private func directoryIdentity(_ path: URL) throws -> DirectoryIdentity {
        let values = try FileManager.default.attributesOfItem(atPath: path.path)
        try qaCheck(values[.type] as? FileAttributeType == .typeDirectory)
        let resolved = canonicalPath(path.path)
        try qaCheck(resolved == path.path)
        return DirectoryIdentity(device: try qaUnwrap((values[.systemNumber] as? NSNumber)?.uint64Value, "Scratch device"),
                                 inode: try qaUnwrap((values[.systemFileNumber] as? NSNumber)?.uint64Value, "Scratch inode"))
    }

    private func seed(_ path: URL, session: String, database: DatabaseManager, home: URL) throws -> ProjectRegistryEntry {
        let hidden = path.appendingPathComponent(".mycoder")
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        try Data(session.utf8).write(to: hidden.appendingPathComponent("hidden-file"))
        try Data(session.utf8).write(to: path.appendingPathComponent("ordinary-file"))
        let entry = ProjectRegistryEntry(path: path.path)
        try database.insertProject(id: entry.id, name: entry.name, path: entry.path)
        try database.insertSession(id: session, projectId: entry.id, title: "Fixture", directory: entry.path)
        try database.insertMessage(id: session + "-message", sessionId: session, role: "user", content: session)
        _ = try ProjectDatabaseManager.manager(forProjectPath: path.path, homeDirectory: home)
        return entry
    }

    private func checkUnchanged(_ fixture: Fixture, entries: [ProjectRegistryEntry]) throws {
        try qaCheck(Set(try fixture.database.getAllProjects().map(\.id)) == Set(entries.map(\.id)))
        try qaCheck(try ProjectAutoBackupLogic.listDeletedBackups(homeDirectory: fixture.home).isEmpty)
        for entry in entries {
            try qaCheck(ProjectDatabaseManager.hasExistingDatabase(projectPath: entry.path, homeDirectory: fixture.home))
        }
        try checkPreserved(fixture, entries: [(entries[0], "chat-A"), (entries[1], "chat-B")])
    }

    private func checkPreserved(_ fixture: Fixture, entries: [(ProjectRegistryEntry, String)]) throws {
        for (entry, value) in entries {
            try qaCheck(try fixture.database.getSessionsByProject(projectId: entry.id).map(\.id) == [value])
            try qaCheck(try fixture.database.getMessagesBySession(sessionId: value).map(\.content) == [value])
            for name in ["ordinary-file", ".mycoder/hidden-file"] {
                let url = URL(fileURLWithPath: entry.path).appendingPathComponent(name)
                try qaCheck(try Data(contentsOf: url) == Data(value.utf8))
            }
        }
    }

    private func actualAlert(mount: Mount, fixture: Fixture, deadline: ContinuousClock.Instant) async throws -> NSWindow {
        while ContinuousClock.now < deadline && mount.window.isVisible {
            try qaCheck(fixture.admission.pending != nil, "Alert action before positive native presentation")
            if let alert = mount.observeVisibleAlert() {
                qaLog("R02_SYSTEM_ALERT visible stage=\(fixture.stage.rawValue)")
                return alert
            }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw QAFailure("The actual system alert never became visible")
    }

    private func dismissed(_ alert: NSWindow, mount: Mount, fixture: Fixture,
                           deadline: ContinuousClock.Instant) async throws {
        try await wait("Native system window dismissed", mount: mount, deadline: deadline) {
            fixture.admission.pending == nil && !alert.isVisible
        }
        mount.clearAlertReceipt()
    }

    private func wait(_ explanation: String, mount: Mount, deadline: ContinuousClock.Instant,
                      until condition: () -> Bool) async throws {
        while ContinuousClock.now < deadline && mount.window.isVisible {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try qaCheck(condition(), explanation)
    }
}

private struct QAFailure: LocalizedError {
    let detail: String
    init(_ detail: String) { self.detail = detail }
    var errorDescription: String? { detail }
}

@MainActor
private func qaCheck(_ condition: @autoclosure () throws -> Bool, _ reason: String = "Acceptance assertion",
                     file: StaticString = #fileID, line: UInt = #line) throws {
    guard try condition() else { throw QAFailure("\(reason) at \(file):\(line)") }
}

@MainActor
private func qaUnwrap<T>(_ value: @autoclosure () throws -> T?, _ reason: String) throws -> T {
    guard let value = try value() else { throw QAFailure(reason) }
    return value
}

/// Only call after TestRunDetector and the private test log gate succeed.
private func qaLog(_ line: String) {
    fputs(line + "\n", stderr)
    AppLog.append(line)
}

@MainActor
private final class R02QADelegate: NSObject, NSApplicationDelegate {
    private var started = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !started else { return }
        started = true
        let scenario = SystemAlertScenario()
        Task { @MainActor in
            do {
                try await scenario.run()
                try qaCheck(scenario.cleanupOK, "Synthetic fixture cleanup not proved")
                qaLog("R02_QA_RESULT PASS: native No, Escape, Yes; selected synthetic data only")
            } catch {
                qaLog("R02_QA_RESULT FAIL: \(error.localizedDescription)")
            }
            NSApplication.shared.terminate(nil)
        }
    }

    /// The scenario observes closing its own anchor, logs a result, and
    /// terminates this QA process. Never exit prematurely on a modal transition.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
private struct R02SystemAlertQAApp {
    @MainActor
    static func main() {
        let args = CommandLine.arguments
        // Deliberately no automatic startup mode or default scratch/home.
        guard args.filter({ $0 == "--r02-system-alert-qa" }).count == 1,
              args.filter({ $0 == "--scratch" }).count == 1,
              let index = args.firstIndex(of: "--scratch"), index + 1 < args.count
        else {
            fputs("R02_QA_RESULT FAIL: explicit QA launch flag and scratch required\n", stderr)
            return
        }
        let path = args[index + 1]
        let canonical = path.withCString { source -> String? in
            guard let resolved = realpath(source, nil) else { return nil }
            defer { free(resolved) }
            return String(cString: resolved)
        }
        guard path.hasPrefix("/private/tmp/"), canonical == path else {
            fputs("R02_QA_RESULT FAIL: scratch must be a canonical private /tmp child\n", stderr)
            return
        }
        // LaunchServices does not guarantee inheritance of the shell's TMPDIR.
        // These values affect this disposable QA process only.
        setenv("MIMO_TEST_MODE", "1", 1)
        setenv("MYCODER_NATIVE_PROJECT_DELETION_VISIBLE", "1", 1)
        setenv("MYCODER_TEST_TMP", path, 1)
        setenv("TMPDIR", path + "/", 1)
        guard TestRunDetector.isRunningTests,
              let log = AppLog.scopedTestLogDestination,
              log.path.hasPrefix(path + "/") else {
            fputs("R02_QA_RESULT FAIL: scratch owner/mode/log gate refused\n", stderr)
            return
        }
        qaLog("R02_QA bootstrap complete; isolated system alert process")
        let app = NSApplication.shared
        // LaunchServices establishes regular activation after app startup.
        // Mount verifies the actual regular policy and screen before presenting.
        qaLog("R02_QA initial AppKit activation policy \(app.activationPolicy().rawValue)")
        let delegate = R02QADelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
