import SwiftUI
import AppKit

import MyCoderCore
/// Результаты хода под ответом (книга, п. 7.4): созданные/изменённые файлы
/// с кнопками «Открыть», «Показать в Finder», «Сохранить как…», а для HTML —
/// «Открыть в браузере». Удалённый файл показан неактивным с пояснением.
package struct TurnArtifactsBlock: View {
    package let parts: [MessagePartContent]
    package let projectRoot: String

    package init(parts: [MessagePartContent], projectRoot: String) {
        self.parts = parts
        self.projectRoot = projectRoot
    }

    private var artifacts: [TurnArtifact] {
        TurnArtifactsLogic.artifacts(from: parts)
    }

    package var body: some View {
        if !artifacts.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(L.t("Turn results"))
                    .interfaceFont(size: 10, weight: .semibold)
                    .foregroundColor(Color.mimo.textMuted)
                ForEach(artifacts, id: \.path) { artifact in
                    row(artifact)
                }
            }
            .padding(.top, 4)
        }
    }

    /// - Input: артефакт (путь из аргументов вызова).
    /// - Output: строка с именем файла и доступными действиями.
    /// - What: существующий файл открывается/сохраняется, удалённый честно
    ///   помечен неактивным.
    /// - Dependencies: `TurnArtifactsLogic`, `NSWorkspace`, `NSSavePanel`.
    private func row(_ artifact: TurnArtifact) -> some View {
        let url = TurnArtifactsLogic.url(for: artifact.path, projectRoot: projectRoot)
        let exists = TurnArtifactsLogic.exists(path: artifact.path, projectRoot: projectRoot)
        return HStack(spacing: 6) {
            Image(systemName: exists ? "doc.text" : "doc.questionmark")
                .interfaceFont(size: 10)
                .foregroundColor(exists ? Color.mimo.brand : Color.mimo.textMuted)
            Text(artifact.path)
                .interfaceFont(size: 11, design: .monospaced)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundColor(exists ? Color.mimo.textPrimary : Color.mimo.textMuted)
            Spacer(minLength: 0)
            if exists {
                action("folder", L.t("Show in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                action("square.and.arrow.up", L.t("Save as…")) { saveAs(url) }
                if TurnArtifactsLogic.opensInBrowser(artifact.path) {
                    action("safari", L.t("Open in browser")) { NSWorkspace.shared.open(url) }
                }
                action("arrow.up.right.square", L.t("Open")) { NSWorkspace.shared.open(url) }
            } else {
                Text(L.t("file no longer exists"))
                    .interfaceFont(size: 10)
                    .foregroundColor(Color.mimo.textMuted)
            }
        }
    }

    /// - Input: иконка, подсказка и действие.
    /// - Output: маленькая кнопка-иконка.
    /// - What: единый стиль действий блока.
    /// - Dependencies: `HandCursorButtonStyle`.
    private func action(_ icon: String, _ help: String,
                        perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: icon).interfaceFont(size: 10)
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(help)
    }

    /// - Input: URL существующего файла.
    /// - Output: нет; копия в выбранное место через панель сохранения.
    /// - What: «Сохранить как…» для артефакта хода.
    /// - Dependencies: `NSSavePanel`, `FileManager`.
    private func saveAs(_ url: URL) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = url.lastPathComponent
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        try? FileManager.default.removeItem(at: destination)
        try? FileManager.default.copyItem(at: url, to: destination)
    }
}
