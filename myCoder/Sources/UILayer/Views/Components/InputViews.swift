import SwiftUI
import AppKit

package struct AttachedFilesStrip: View {
    @Binding package var attachedFiles: [FileInfo]
    @State private var hoveredFileID: UUID?

    package var body: some View {
        VStack(spacing: 0) {
            if !attachedFiles.isEmpty {
                HStack {
                    Text(attachedFiles.count == 1 ? L.t(AppLocalizationKey.locFileAttached, attachedFiles.count) : L.t(AppLocalizationKey.locFilesAttached, attachedFiles.count))
                        .interfaceFont(size: 11, weight: .medium)
                        .foregroundColor(Color.mimo.textMuted)
                    Spacer()
                    Button(action: { attachedFiles.removeAll() }) {
                        Text(L.t(AppLocalizationKey.locClearAll))
                            .interfaceFont(size: 11)
                            .foregroundColor(Color.mimo.brand)
                    }
                    .buttonStyle(HandCursorButtonStyle())
                }
                .padding(.top, 8)
                .padding(.bottom, 4)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(attachedFiles) { file in
                            HStack(spacing: 6) {
                                Image(systemName: fileIcon(for: file))
                                    .interfaceFont(size: 12)
                                    .foregroundColor(Color.mimo.brand)

                                Text(file.name)
                                    .interfaceFont(size: 11)
                                    .foregroundColor(Color.mimo.textSecondary)
                                    .lineLimit(1)

                                if hoveredFileID == file.id, let path = file.path {
                                    Button(action: { revealInFinder(path) }) {
                                        Image(systemName: "folder")
                                            .interfaceFont(size: 10)
                                            .foregroundColor(Color.mimo.textMuted)
                                    }
                                    .buttonStyle(HandCursorButtonStyle())
                                    .help(L.t(AppLocalizationKey.locShowInFinder))
                                }

                                Button(action: {
                                    withAnimation(.easeInOut(duration: 0.15)) {
                                        attachedFiles.removeAll { $0.id == file.id }
                                    }
                                }) {
                                    Image(systemName: "xmark.circle.fill")
                                        .interfaceFont(size: 12)
                                        .foregroundColor(Color.mimo.textMuted)
                                }
                                .buttonStyle(HandCursorButtonStyle())
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.mimo.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(hoveredFileID == file.id ? Color.mimo.brand : Color.clear, lineWidth: 1)
                            )
                            .onHover { hovering in
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    hoveredFileID = hovering ? file.id : nil
                                }
                            }
                            .onTapGesture(count: 2) {
                                if let path = file.path {
                                    revealInFinder(path)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Divider()
            }
        }
        .background(attachedFiles.isEmpty ? Color.clear : Color.mimo.surface.opacity(0.5))
    }

    /// - Input: `file`.
    /// - Output: SF Symbol имени файла по типу.
    /// - What: маппит тип файла на иконку.
    /// - Dependencies: `FileInfo`.
    private func fileIcon(for file: FileInfo) -> String {
        switch file.type {
        case .swift, .python, .javascript, .typescript, .dart: return "chevron.left.forwardslash.chevron.right"
        case .json, .yaml: return "curlybraces"
        case .markdown: return "doc.richtext"
        case .html, .css: return "globe"
        case .unknown:
            let ext = (file.name as NSString).pathExtension.lowercased()
            if ClipboardPasteLogic.imageExtensions.contains(ext) { return "photo" }
            if ext == "pdf" { return "doc.fill" }
            return "doc"
        }
    }

    /// - Input: `path`.
    /// - Output: нет.
    /// - What: выделяет файл в Finder.
    /// - Dependencies: `ChatFileOpenLogic.selectFile`.
    private func revealInFinder(_ path: String) {
        ChatFileOpenLogic.selectFile(path)
    }
}

package struct ImagePreviewStrip: View {
    @Binding package var attachedImages: [ClipboardImage]
    @State private var hoveredImageID: UUID?
    @State private var previewImage: ClipboardImage?
    
    package var body: some View {
        VStack(spacing: 0) {
            if !attachedImages.isEmpty {
                HStack {
                    Text(attachedImages.count == 1 ? L.t(AppLocalizationKey.locPhotoAttached, attachedImages.count) : L.t(AppLocalizationKey.locPhotosAttached, attachedImages.count))
                        .interfaceFont(size: 11, weight: .medium)
                        .foregroundColor(Color.mimo.textMuted)
                    Spacer()
                    Button(action: { attachedImages.removeAll() }) {
                        Text(L.t(AppLocalizationKey.locClearAll))
                            .interfaceFont(size: 11)
                            .foregroundColor(Color.mimo.brand)
                    }
                    .buttonStyle(HandCursorButtonStyle())
                }
                .padding(.top, 8)
                .padding(.bottom, 4)
                
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(attachedImages) { img in
                            if let data = Data(base64Encoded: img.base64),
                               let nsImage = NSImage(data: data) {
                                ZStack(alignment: .topTrailing) {
                                    Image(nsImage: nsImage)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 80, height: 80)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8)
                                                .stroke(hoveredImageID == img.id ? Color.mimo.brand : Color.clear, lineWidth: 2)
                                        )
                                        .onHover { hovering in
                                            withAnimation(.easeInOut(duration: 0.15)) {
                                                hoveredImageID = hovering ? img.id : nil
                                            }
                                        }
                                        .onTapGesture {
                                            previewImage = img
                                        }
                                    
                                    Button(action: {
                                        withAnimation(.easeInOut(duration: 0.15)) {
                                            attachedImages.removeAll { $0.id == img.id }
                                        }
                                    }) {
                                        Image(systemName: "xmark.circle.fill")
                                            .interfaceFont(size: 14)
                                            .foregroundColor(.white)
                                            .shadow(color: .black.opacity(0.5), radius: 2)
                                    }
                                    .buttonStyle(HandCursorButtonStyle())
                                    .offset(x: 6, y: -6)
                                    .opacity(hoveredImageID == img.id ? 1 : 0.7)
                                }
                                .frame(width: 80, height: 80)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                
                Divider()
            }
        }
        .background(attachedImages.isEmpty ? Color.clear : Color.mimo.surface.opacity(0.5))
        .sheet(item: $previewImage) { img in
            ImagePreviewSheet(image: img, attachedImages: $attachedImages, onDismiss: { previewImage = nil })
        }
    }
}

package struct ImagePreviewSheet: View {
    package let image: ClipboardImage
    @Binding package var attachedImages: [ClipboardImage]
    package let onDismiss: () -> Void
    
    package var body: some View {
        if let data = Data(base64Encoded: image.base64),
           let nsImage = NSImage(data: data) {
            VStack(spacing: 16) {
                HStack {
                    Spacer()
                    Text(L.t(AppLocalizationKey.locImagePreview))
                        .interfaceFont(size: 14, weight: .medium)
                        .foregroundColor(Color.mimo.textPrimary)
                    Spacer()
                    Button(action: onDismiss) {
                        Image(systemName: "xmark.circle.fill")
                            .interfaceFont(size: 18)
                            .foregroundColor(Color.mimo.textMuted)
                    }
                    .buttonStyle(HandCursorButtonStyle())
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                
                Image(nsImage: nsImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 600, maxHeight: 500)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal, 16)
                
                HStack(spacing: 12) {
                    Button(action: {
                        if let idx = attachedImages.firstIndex(where: { $0.id == image.id }) {
                            attachedImages.remove(at: idx)
                        }
                        onDismiss()
                    }) {
                        HStack(spacing: 6) {
                            Image(systemName: "trash")
                                .interfaceFont(size: 12)
                            Text(L.t(AppLocalizationKey.locRemove))
                                .interfaceFont(size: 12)
                        }
                        .foregroundColor(.red)
                .padding(.vertical, 8)
                        .background(Color.red.opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(HandCursorButtonStyle())
                    
                    Button(action: onDismiss) {
                        Text(L.t(AppLocalizationKey.locKeep))
                            .interfaceFont(size: 12, weight: .medium)
                            .foregroundColor(.white)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 8)
                            .background(Color.mimo.brand)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(HandCursorButtonStyle())
                }
                .padding(.bottom, 16)
            }
            .frame(width: 640, height: 600)
            .background(Color.mimo.background)
        } else {
            VStack {
                Text(L.t(AppLocalizationKey.locCannotPreviewImage))
                    .foregroundColor(Color.mimo.textMuted)
                Button(L.t(AppLocalizationKey.locClose)) { onDismiss() }
                    .buttonStyle(HandCursorButtonStyle())
                    .foregroundColor(Color.mimo.brand)
            }
            .frame(width: 300, height: 200)
            .background(Color.mimo.background)
        }
    }
}

package struct CompactChatPromptField: View {
    @Binding package var text: String
    package let placeholder: String
    package var onSubmit: () -> Void
    package var focusRequest: Int = 0
    package var maxHeightOverride: CGFloat? = nil

    package var body: some View {
        CompactMessageTextField(
            text: $text,
            placeholder: placeholder,
            onSubmit: onSubmit,
            compactSingleLine: true,
            focusRequest: focusRequest,
            maxHeightOverride: maxHeightOverride
        )
    }
}

package struct WorkspaceDropdown: View {
    @EnvironmentObject package var appState: AppState
    @Binding package var isPresented: Bool
    @State private var searchText = ""
    
    package var filteredWorkspaces: [Workspace] {
        if searchText.isEmpty { return appState.workspaces }
        return appState.workspaces.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }
    
    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").interfaceFont(size: 12).foregroundColor(Color.mimo.textMuted)
                TextField(L.t(AppLocalizationKey.locSearchWorkspaces), text: $searchText).textFieldStyle(.plain).interfaceFont(size: 13)
            }.padding(8)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(filteredWorkspaces) { workspace in
                        Button(action: {
                            appState.selectWorkspace(workspace)
                            isPresented = false
                        }) {
                            HStack(spacing: 8) {
                                Image(systemName: "folder").interfaceFont(size: 12).foregroundColor(Color.mimo.textMuted)
                                Text(workspace.name).interfaceFont(size: 13).foregroundColor(Color.mimo.textPrimary)
                                Spacer()
                                if appState.selectedWorkspace?.id == workspace.id {
                                    Image(systemName: "checkmark").interfaceFont(size: 12).foregroundColor(Color.mimo.brand)
                                }
                            }.padding(.horizontal, 8).padding(.vertical, 6).contentShape(Rectangle())
                        }.buttonStyle(HandCursorButtonStyle())
                    }
                    Divider().padding(.vertical, 4)
                    Button(action: { openFolder() }) {
                        HStack(spacing: 8) {
                            Image(systemName: "folder.badge.plus").interfaceFont(size: 12).foregroundColor(Color.mimo.textMuted)
                            Text(L.t(AppLocalizationKey.locOpenFolder)).interfaceFont(size: 13).foregroundColor(Color.mimo.textPrimary)
                        }.padding(.horizontal, 8).padding(.vertical, 6).contentShape(Rectangle())
                    }.buttonStyle(HandCursorButtonStyle())
                    Button(action: {
                        isPresented = false
                        appState.showRemoteConnection = true
                    }) {
                        HStack(spacing: 8) {
                            Image(systemName: "cloud").interfaceFont(size: 12).foregroundColor(Color.mimo.textMuted)
                            Text(L.t(AppLocalizationKey.locRemoteConnection)).interfaceFont(size: 13).foregroundColor(Color.mimo.textPrimary)
                        }.padding(.horizontal, 8).padding(.vertical, 6).contentShape(Rectangle())
                    }.buttonStyle(HandCursorButtonStyle())
                    Button(action: {
                        isPresented = false
                        appState.showMyCoderRemote = true
                    }) {
                        HStack(spacing: 8) {
                            Image(systemName: "network").interfaceFont(size: 12).foregroundColor(Color.mimo.textMuted)
                            Text(L.t("Connect myCoder")).interfaceFont(size: 13).foregroundColor(Color.mimo.textPrimary)
                        }.padding(.horizontal, 8).padding(.vertical, 6).contentShape(Rectangle())
                    }.buttonStyle(HandCursorButtonStyle())
                }
            }
        }.frame(width: 280, height: 320)
        .background(Color.mimo.surface)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .shadow(color: .black.opacity(0.3), radius: 8, x: 0, y: 4)
    }
    
    /// - Input: нет.
    /// - Output: нет.
    /// - What: открывает панель выбора каталога и применяет выбор.
    /// - Dependencies: `NSOpenPanel`.
    private func openFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            guard appState.addWorkspace(path: url.path) != nil else { return }
            isPresented = false
        }
    }
}
