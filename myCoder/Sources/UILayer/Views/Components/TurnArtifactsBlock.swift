import SwiftUI
import AppKit

import MyCoderCore
import MyCoderServices
/// Результаты хода под ответом (книга, п. 7.4): созданные/изменённые файлы
/// с кнопками «Открыть», «Показать в Finder», «Сохранить как…», а для HTML —
/// «Открыть в браузере». Недоступный файл показан неактивным с пояснением.
package struct TurnArtifactsBlock: View {
    package let parts: [MessagePartContent]
    package let projectRoot: String
    private let fixture: TurnArtifactsMountFixture?

    package init(parts: [MessagePartContent], projectRoot: String, fixture: TurnArtifactsMountFixture? = nil) {
        self.parts = parts
        self.projectRoot = projectRoot
        self.fixture = fixture
    }

    package var body: some View {
        // Один разбор частей на проход (раньше считался дважды). Корень нужен,
        // чтобы пути из shell проверялись на диске, а абсолютные пути внутри
        // проекта не дублировали относительные.
        let artifacts = TurnArtifactsLogic.artifacts(from: parts, projectRoot: projectRoot)
        let labels = ReportedFilePathLabels.labels(
            for: artifacts.map(\.path), projectRoot: projectRoot, preferRelativePaths: true)
        if !artifacts.isEmpty {
            DisclosureGroup {
                let notice = L.t("File availability does not verify edits, a commit or publication.")
                Text(notice)
                    .interfaceFont(size: 10)
                    .foregroundColor(Color.mimo.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(ReportedFileMountWitness(fixture: fixture, component: .notice(notice)))
                ForEach(artifacts, id: \.path) { artifact in
                    // External moves do not change the message. Refresh only
                    // visible rows without re-parsing the entire turn.
                    TimelineView(.periodic(from: .now, by: 3)) { _ in
                        row(artifact, displayPath: labels[artifact.path] ?? "…")
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(L.t("Reported files"))
                    Text("\(artifacts.count)")
                }
                .interfaceFont(size: 11, weight: .semibold)
                .foregroundColor(Color.mimo.textSecondary)
            }
            .disclosureGroupStyle(ReportedFilesDisclosureStyle(count: artifacts.count, fixture: fixture))
            .padding(.top, 4)
        }
    }

    /// - Input: артефакт (исходный путь для действий) и безопасная подпись.
    /// - Output: строка с именем файла и доступными действиями.
    /// - What: доступный файл можно открыть/сохранить; недоступность
    ///   сама по себе не доказывает удаление.
    /// - Dependencies: `TurnArtifactsLogic`, `ChatFileOpenLogic`,
    ///   `SheetModalSupport`.
    private func row(_ artifact: TurnArtifact, displayPath: String) -> some View {
        let exists = TurnArtifactActionLogic.availableURL(for: artifact, projectRoot: projectRoot) != nil
        return HStack(spacing: 6) {
            Image(systemName: exists ? "doc.text" : "doc.questionmark")
                .interfaceFont(size: 10)
                .foregroundColor(exists ? Color.mimo.brand : Color.mimo.textMuted)
            Text(verbatim: displayPath)
                .interfaceFont(size: 11, design: .monospaced)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(Text(verbatim: displayPath))
                .foregroundColor(exists ? Color.mimo.textPrimary : Color.mimo.textMuted)
            Spacer(minLength: 0)
            if exists {
                action("folder", L.t("Show in Finder"), artifact: artifact) { url in
                    ChatFileOpenLogic.revealInFinder(fileURL: url)
                }
                action("square.and.arrow.up", L.t("Save as…"), artifact: artifact) { url in
                    Task { await saveAs(url) }
                }
                if TurnArtifactsLogic.opensInBrowser(artifact.path) {
                    action("safari", L.t("Open in browser"), artifact: artifact) { url in
                        ChatFileOpenLogic.openInSystemBrowser(fileURL: url)
                    }
                }
                action("arrow.up.right.square", L.t("Open"), artifact: artifact) { url in
                    ChatFileOpenLogic.open(fileURL: url, applicationURL: nil)
                }
            } else {
                let title = L.t("File unavailable")
                Text(title)
                    .interfaceFont(size: 10)
                    .foregroundColor(Color.mimo.textMuted)
                    .modifier(ReportedFileMountWitness(fixture: fixture,
                                                       component: .unavailable(path: artifact.path, title: title)))
            }
        }
        .modifier(ReportedFileMountWitness(fixture: fixture, component: .row(artifact.path)))
    }

    /// - Input: иконка, подсказка, результат хода и действие.
    /// - Output: кнопка, которая проверяет файл при нажатии.
    /// - What: не передаёт файловому действию исчезнувший или заменённый папкой результат.
    /// - Dependencies: `HandCursorButtonStyle`, `TurnArtifactActionLogic.perform`.
    private func action(_ icon: String, _ help: String, artifact: TurnArtifact,
                        perform: @escaping (URL) -> Void) -> some View {
        Button {
            TurnArtifactActionLogic.perform(artifact, projectRoot: projectRoot, action: perform)
        } label: {
            Image(systemName: icon).interfaceFont(size: 10)
        }
        .modifier(ReportedFileActionButtonStyle(fixture: fixture,
                                                component: .action(path: artifact.path, title: help)))
        .accessibilityLabel(Text(help))
        .help(help)
    }

    /// - Input: URL существующего файла.
    /// - Output: нет; копия в выбранное место через панель сохранения.
    /// - What: сохраняет только выбранную копию; после диалога повторно
    ///   проверяет исходный файл, ошибка записи уходит в лог.
    /// - Dependencies: `SheetModalSupport.panel`, `NSSavePanel`, `TurnArtifactActionLogic.saveCopy`.
    private func saveAs(_ url: URL) async {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = url.lastPathComponent
        panel.canCreateDirectories = true
        guard await SheetModalSupport.panel(panel) == .OK, let destination = panel.url else { return }
        do {
            try TurnArtifactActionLogic.saveCopy(from: url, to: destination)
        } catch {
            AppLog.append("save as \(url.path) → \(destination.path) failed: \(error)")
        }
    }
}
