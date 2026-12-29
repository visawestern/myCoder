import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderStorage
@testable import MyCoderUI

/// The system alert's concrete action views, mounted in an invisible native
/// host. This exercises their real SwiftUI action configuration, not OS-level
/// input, NSAlert presentation, a full settings screen or the user's database.
@MainActor
@Suite("Mounted project removal alert controls", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
                     && ProcessInfo.processInfo.environment["MYCODER_NATIVE_PROJECT_DELETION"] == "1"))
struct NativeProjectDeletionAlertControlsTests {
    fileprivate enum Action: Hashable { case no, yes }
    fileprivate struct ControlKey: Hashable {
        let visit: UUID
        let action: Action
    }

    @MainActor @Observable
    fileprivate final class Fixture {
        var admission = ProjectDeletionAdmission()
        var language = AppLanguage.english
        var visit = UUID()
        let database: DatabaseManager
        let home: URL
        var confirmed: [ProjectNamespaceTransfer.DeletionTarget] = []
        var outcomes: [ProjectDeletionOutcomeLogic.Outcome] = []
        @ObservationIgnored var buttons: [ControlKey: PrimitiveButtonStyleConfiguration] = [:]
        @ObservationIgnored var messageSizes: [UUID: CGSize] = [:]

        init(database: DatabaseManager, home: URL) {
            self.database = database
            self.home = home
        }

        var binding: Binding<ProjectDeletionAdmission> {
            Binding(get: { self.admission }, set: { self.admission = $0 })
        }

        var controls: ProjectDeletionAlertControls? {
            admission.pending.map {
                ProjectDeletionAlertControls(
                    presentation: $0, language: language, admission: binding,
                    onConfirmed: { [weak self] target in
                        guard let self else { return }
                        self.confirmed.append(target)
                        self.outcomes.append(ProjectDeletionExecutor.execute(target: target, database: self.database))
                    }
                )
            }
        }

        func request(_ entry: ProjectRegistryEntry, language: AppLanguage) throws {
            self.language = language
            let value = try admission.request(entry, database: database, homeDirectory: home)
            try #require(value != nil)
            visit = UUID()
        }
    }

    private struct CaptureStyle: PrimitiveButtonStyle {
        let fixture: Fixture
        let key: ControlKey

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .onAppear { fixture.buttons[key] = configuration }
                .onDisappear { fixture.buttons[key] = nil }
        }
    }

    private struct Sample: View {
        let fixture: Fixture

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                if let controls = fixture.controls {
                    let visit = fixture.visit
                    Text(verbatim: ProjectDeletionAlertControls.title(language: controls.language))
                    controls.messageText.fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: {
                            fixture.messageSizes[visit] = $0
                        }
                        .onDisappear { fixture.messageSizes[visit] = nil }
                    HStack {
                        controls.noButton().buttonStyle(CaptureStyle(
                            fixture: fixture, key: .init(visit: visit, action: .no)))
                        controls.yesButton().buttonStyle(CaptureStyle(
                            fixture: fixture, key: .init(visit: visit, action: .yes)))
                    }
                    .id(visit)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(width: 620, height: 400, alignment: .topLeading)
        }
    }

    private final class HiddenWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @MainActor
    private final class Mount {
        let window: HiddenWindow
        let host: NSView

        init(_ sample: Sample) throws {
            _ = NSApplication.shared
            let screens = NSScreen.screens.map(\.frame)
            try #require(!screens.isEmpty)
            let frame = NSRect(x: (screens.map(\.minX).min() ?? 0) - 20_000,
                               y: (screens.map(\.minY).min() ?? 0) - 20_000,
                               width: 620, height: 400)
            host = NSHostingView(rootView: sample)
            host.frame = NSRect(origin: .zero, size: frame.size)
            window = HiddenWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.alphaValue = 0
            window.animationBehavior = .none
            window.contentView = host
            window.setFrameOrigin(frame.origin)
            guard screens.allSatisfy({ !$0.intersects(window.frame) }) else {
                close()
                throw CancellationError()
            }
            window.orderBack(nil)
            guard window.alphaValue == 0, !window.isKeyWindow, !window.isMainWindow,
                  screens.allSatisfy({ !$0.intersects(window.frame) }) else {
                close()
                throw CancellationError()
            }
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }

    @Test("The actual No, dismiss and Yes controls consume only one immutable presentation")
    func mountedConfirmation() async throws {
        try #require(TestRunDetector.isRunningTests)
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("r02-mounted-alert-\(UUID())")
        let home = base.appendingPathComponent("app-data")
        let aPath = base.appendingPathComponent("first/MyApp")
        let bPath = base.appendingPathComponent("second/MyApp")
        let dbURL = ProjectDatabaseManager.currentDatabaseURL(homeDirectory: home)
        try FileManager.default.createDirectory(at: dbURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = DatabaseManager(preparingAt: dbURL)
        let fixture = Fixture(database: database, home: home)
        defer {
            for url in [aPath, bPath] {
                ProjectDatabaseManager.evictProject(projectPath: url.path, homeDirectory: home)
            }
            try? FileManager.default.removeItem(at: base)
        }
        let a = try insert(aPath, session: "chat-A", database: database, home: home)
        let b = try insert(bPath, session: "chat-B", database: database, home: home)

        // Use the same concrete Button<Text> factories as the real .alert.
        try fixture.request(a, language: .english)
        let mount = try Mount(Sample(fixture: fixture))
        defer { mount.close(); fixture.buttons.removeAll() }
        let first = try await mountedButtons(fixture, mount: mount)
        let firstA = try #require(fixture.admission.pending)
        let firstBinding = ProjectDeletionAlertControls.isPresented(firstA, admission: fixture.binding)
        #expect(firstBinding.wrappedValue)
        try checkText(fixture, entry: a)
        first.no.trigger()
        #expect(!firstBinding.wrappedValue)
        #expect(fixture.confirmed.isEmpty)
        try checkNoDeletion(fixture, entries: [a, b])

        try fixture.request(b, language: .russian)
        let second = try await mountedButtons(fixture, mount: mount)
        let shownB = try #require(fixture.admission.pending)
        let secondBinding = ProjectDeletionAlertControls.isPresented(shownB, admission: fixture.binding)
        try checkText(fixture, entry: b)
        first.yes.trigger()
        firstBinding.wrappedValue = false
        #expect(secondBinding.wrappedValue)
        #expect(fixture.confirmed.isEmpty)
        secondBinding.wrappedValue = false // The actual alert dismissal binding.
        second.yes.trigger()
        #expect(!secondBinding.wrappedValue)
        #expect(fixture.confirmed.isEmpty)
        try checkNoDeletion(fixture, entries: [a, b])

        try fixture.request(a, language: .english)
        let current = try await mountedButtons(fixture, mount: mount)
        let currentA = try #require(fixture.admission.pending)
        let currentBinding = ProjectDeletionAlertControls.isPresented(currentA, admission: fixture.binding)
        first.yes.trigger(); second.no.trigger()
        firstBinding.wrappedValue = false; secondBinding.wrappedValue = false
        #expect(currentBinding.wrappedValue)
        #expect(fixture.confirmed.isEmpty)
        // Only the new mounted Yes can dispatch the selected synthetic owner.
        current.yes.trigger()
        current.yes.trigger()
        #expect(!currentBinding.wrappedValue)
        #expect(fixture.confirmed == [currentA.target])
        #expect(fixture.outcomes == [.completed])
        #expect(try database.getAllProjects().map(\.id) == [b.id])
        #expect(try ProjectAutoBackupLogic.listDeletedBackups(homeDirectory: home).count == 1)
        #expect(!ProjectDatabaseManager.hasExistingDatabase(projectPath: a.path, homeDirectory: home))
        #expect(ProjectDatabaseManager.hasExistingDatabase(projectPath: b.path, homeDirectory: home))
        for (entry, session) in [(a,"chat-A"), (b,"chat-B")] {
            #expect(try database.getSessionsByProject(projectId: entry.id).map(\.id) == [session])
            #expect(try database.getMessagesBySession(sessionId: session).map(\.content) == [session])
            let hidden = URL(fileURLWithPath: entry.path).appendingPathComponent(".mycoder/user-file")
            #expect(try Data(contentsOf: hidden) == Data(session.utf8))
        }
        #expect(mount.window.alphaValue == 0 && !mount.window.isKeyWindow && !mount.window.isMainWindow)
    }

    /// All ten explicit UI languages are checked through the same production
    /// lookup and warning text, rather than changing the current app language.
    @Test("The project removal confirmation has localized title, exact path, warning and Yes/No")
    func localizedContent() throws {
        try #require(TestRunDetector.isRunningTests)
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("r02-alert-locales-\(UUID())")
        let home = base.appendingPathComponent("app-data")
        let path = base.appendingPathComponent("nested/MyApp")
        let dbURL = ProjectDatabaseManager.currentDatabaseURL(homeDirectory: home)
        try FileManager.default.createDirectory(at: dbURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = DatabaseManager(preparingAt: dbURL)
        defer {
            ProjectDatabaseManager.evictProject(projectPath: path.path, homeDirectory: home)
            try? FileManager.default.removeItem(at: base)
        }
        let entry = try insert(path, session: "fixture-chat", database: database, home: home)
        let fixture = Fixture(database: database, home: home)
        let expected: [(AppLanguage, String, String, String, String)] = [
            (.english,"Remove project from myCoder?","No","Yes","Saved chats and all project files on disk will be kept."),
            (.russian,"Удалить проект из myCoder?","Нет","Да","Сохранённые чаты и все файлы проекта на диске останутся."),
            (.spanish,"¿Quitar el proyecto de myCoder?","No","Sí","Se conservarán los chats guardados y todos los archivos del proyecto en el disco."),
            (.french,"Retirer le projet de myCoder ?","Non","Oui","Les discussions enregistrées et tous les fichiers du projet resteront sur le disque."),
            (.german,"Projekt aus myCoder entfernen?","Nein","Ja","Gespeicherte Chats und alle Projektdateien auf dem Datenträger bleiben erhalten."),
            (.chineseSimplified,"从 myCoder 中移除项目？","否","是","已保存的聊天和磁盘上的所有项目文件都会保留。"),
            (.japanese,"myCoder からプロジェクトを削除しますか？","いいえ","はい","保存済みのチャットとディスク上のすべてのプロジェクトファイルは保持されます。"),
            (.korean,"myCoder에서 프로젝트를 제거하시겠습니까?","아니요","예","저장된 채팅과 디스크의 모든 프로젝트 파일은 유지됩니다."),
            (.portuguese,"Remover o projeto do myCoder?","Não","Sim","As conversas salvas e todos os arquivos do projeto serão mantidos no disco."),
            (.arabic,"هل تريد إزالة المشروع من myCoder؟","لا","نعم","ستبقى المحادثات المحفوظة وجميع ملفات المشروع على القرص.")
        ]
        #expect(expected.count == AppLanguage.allCases.count)
        for (language, title, no, yes, preserved) in expected {
            try fixture.request(entry, language: language)
            let controls = try #require(fixture.controls)
            #expect(ProjectDeletionAlertControls.title(language: language) == title)
            #expect(controls.noTitle == no)
            #expect(controls.yesTitle == yes)
            #expect(controls.message.hasPrefix(entry.path + "\n\n"))
            #expect(controls.message.hasSuffix(preserved))
            #expect(controls.message.contains("myCoder"))
            let pending = try #require(fixture.admission.pending)
            ProjectDeletionAlertControls.isPresented(pending, admission: fixture.binding).wrappedValue = false
        }
        #expect(fixture.confirmed.isEmpty)
        try checkNoDeletion(fixture, entries: [entry])
    }

    private func checkText(_ fixture: Fixture, entry: ProjectRegistryEntry) throws {
        let controls = try #require(fixture.controls)
        #expect(controls.message.hasPrefix(entry.path + "\n\n"))
        if fixture.language == .english {
            #expect(controls.message.hasSuffix("Saved chats and all project files on disk will be kept."))
            #expect(controls.noTitle == "No" && controls.yesTitle == "Yes")
        } else {
            #expect(controls.message.hasSuffix("Сохранённые чаты и все файлы проекта на диске останутся."))
            #expect(controls.noTitle == "Нет" && controls.yesTitle == "Да")
        }
    }

    private func checkNoDeletion(_ fixture: Fixture, entries: [ProjectRegistryEntry]) throws {
        #expect(Set(try fixture.database.getAllProjects().map(\.id)) == Set(entries.map(\.id)))
        #expect(try ProjectAutoBackupLogic.listDeletedBackups(homeDirectory: fixture.home).isEmpty)
        for entry in entries {
            #expect(ProjectDatabaseManager.hasExistingDatabase(projectPath: entry.path, homeDirectory: fixture.home))
        }
    }

    private func insert(_ path: URL, session: String, database: DatabaseManager, home: URL) throws -> ProjectRegistryEntry {
        let hidden = path.appendingPathComponent(".mycoder")
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        try Data(session.utf8).write(to: hidden.appendingPathComponent("user-file"))
        let entry = ProjectRegistryEntry(path: path.path)
        try database.insertProject(id: entry.id, name: entry.name, path: entry.path)
        try database.insertSession(id: session, projectId: entry.id, title: "Fixture", directory: entry.path)
        try database.insertMessage(id: session + "-message", sessionId: session, role: "user", content: session)
        _ = try ProjectDatabaseManager.manager(forProjectPath: entry.path, homeDirectory: home)
        return entry
    }

    private func mountedButtons(_ fixture: Fixture, mount: Mount) async throws
        -> (no: PrimitiveButtonStyleConfiguration, yes: PrimitiveButtonStyleConfiguration) {
        let visit = fixture.visit
        let noKey = ControlKey(visit: visit, action: .no)
        let yesKey = ControlKey(visit: visit, action: .yes)
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if let no = fixture.buttons[noKey], let yes = fixture.buttons[yesKey],
               let size = fixture.messageSizes[visit], size.width > 1 && size.height > 1,
               mount.host.window === mount.window {
                #expect(no.role == .cancel)
                #expect(yes.role == .destructive)
                return (no,yes)
            }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        let no = try #require(fixture.buttons[noKey], "Actual No control not mounted")
        let yes = try #require(fixture.buttons[yesKey], "Actual Yes control not mounted")
        let size = try #require(fixture.messageSizes[visit], "Actual native message missing")
        try #require(size.width > 1 && size.height > 1 && mount.host.window === mount.window)
        #expect(no.role == .cancel)
        #expect(yes.role == .destructive)
        return (no,yes)
    }
}
