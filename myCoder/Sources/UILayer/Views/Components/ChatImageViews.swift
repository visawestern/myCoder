import SwiftUI
import AppKit

package struct TappableChatImage: View {
    package let image: ClipboardImage
    package var maxWidth: CGFloat = 300
    package var maxHeight: CGFloat = 200
    package var fillThumbnail: Bool = false
    package var thumbnailSize: CGFloat = 80
    /// Точный размер плитки коллажа (C5). Когда задан, картинка заполняет
    /// его целиком (`scaledToFill` + `clipped`), а не вписывается по максимуму.
    package var fixedSize: CGSize? = nil

    /// Сервисы окна; без них (вью вне окна приложения) — кэш на один показ.
    @Environment(AppEnvironment.self) private var environment: AppEnvironment?
    @State private var previewImage: ClipboardImage?

    package var body: some View {
        Group {
            if let nsImage = (environment?.base64Images ?? ChatBase64ImageCache()).image(forBase64: image.base64) {
                Button {
                    previewImage = image
                } label: {
                    Image(nsImage: nsImage)
                        .resizable()
                        .scaledToFill()
                        .frame(
                            width: fixedSize?.width ?? (fillThumbnail ? thumbnailSize : nil),
                            height: fixedSize?.height ?? (fillThumbnail ? thumbnailSize : nil)
                        )
                        .frame(
                            maxWidth: fixedSize?.width ?? (fillThumbnail ? thumbnailSize : maxWidth),
                            maxHeight: fixedSize?.height ?? (fillThumbnail ? thumbnailSize : maxHeight)
                        )
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.mimo.border.opacity(0.6), lineWidth: 1)
                        )
                }
                .buttonStyle(HandCursorButtonStyle())
                .help(L.t(AppLocalizationKey.locViewImage))
            }
        }
        .sheet(item: $previewImage) { img in
            SentImagePreviewSheet(image: img)
        }
    }
}

package struct SentImagePreviewSheet: View {
    package let image: ClipboardImage
    @Environment(\.dismiss) private var dismiss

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
                    Button(action: { dismiss() }) {
                        Image(systemName: "xmark.circle.fill")
                            .interfaceFont(size: 18)
                            .foregroundColor(Color.mimo.textMuted)
                    }
                    .buttonStyle(HandCursorButtonStyle())
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                ScrollView {
                    Image(nsImage: nsImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 720)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .padding(.horizontal, 16)
                }

                Button(action: { dismiss() }) {
                    Text(L.t(AppLocalizationKey.locClose))
                        .interfaceFont(size: 12, weight: .medium)
                        .foregroundColor(.white)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 8)
                        .background(Color.mimo.brand)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(HandCursorButtonStyle())
                .padding(.bottom, 16)
            }
            .frame(width: 760, height: 620)
            .background(Color.mimo.background)
        } else {
            VStack(spacing: 12) {
                Text(L.t(AppLocalizationKey.locCannotPreviewImage))
                    .foregroundColor(Color.mimo.textMuted)
                Button(L.t(AppLocalizationKey.locClose)) { dismiss() }
                    .buttonStyle(HandCursorButtonStyle())
                    .foregroundColor(Color.mimo.brand)
            }
            .frame(width: 300, height: 200)
            .background(Color.mimo.background)
        }
    }
}

package struct ComposerAttachmentPreview: View {
    @ObservedObject package var store: MessageAttachmentStore

    private var hasAttachments: Bool {
        !store.attachedImages.isEmpty || !store.attachedFiles.isEmpty
    }

    package var body: some View {
        if hasAttachments || store.lastImportError != nil {
            VStack(spacing: 0) {
                ImagePreviewStrip(attachedImages: store.imagesBinding)
                AttachedFilesStrip(attachedFiles: store.filesBinding)
                AttachmentImportErrorBanner(store: store)
            }
        }
    }
}
