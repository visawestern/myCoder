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

    /// Сервисы окна; без них кэш привязан к этому экземпляру вью.
    @Environment(AppEnvironment.self) private var environment: AppEnvironment?
    @State private var localCache = ChatBase64ImageCache()
    @State private var previewImage: ClipboardImage?

    package var body: some View {
        let tileWidth = fixedSize?.width ?? (fillThumbnail ? thumbnailSize : nil)
        let tileHeight = fixedSize?.height ?? (fillThumbnail ? thumbnailSize : nil)
        EmbeddedChatThumbnail(
            payload: image.base64, cache: environment?.base64Images ?? localCache,
            tileWidth: tileWidth, tileHeight: tileHeight, maxWidth: maxWidth, maxHeight: maxHeight,
            borderColor: { Color.mimo.border }, helpText: { L.t(AppLocalizationKey.locViewImage) },
            onPreview: { previewImage = image }
        )
        .sheet(item: $previewImage) { img in
            SentImagePreviewSheet(image: img)
        }
    }
}

/// The production thumbnail's actual asynchronous decode and painted label.
/// Its caller supplies presentation and cache dependencies. In particular,
/// this leaf never constructs AppEnvironment or reads the global app theme.
package struct EmbeddedChatThumbnail: View {
    package let payload: String
    package let cache: ChatBase64ImageCache
    package let tileWidth: CGFloat?
    package let tileHeight: CGFloat?
    package let maxWidth: CGFloat
    package let maxHeight: CGFloat
    package let borderColor: () -> Color
    package let helpText: () -> String
    package let onPreview: () -> Void

    @State private var thumbnail: ThumbnailResult?

    package init(payload: String, cache: ChatBase64ImageCache,
                 tileWidth: CGFloat?, tileHeight: CGFloat?, maxWidth: CGFloat, maxHeight: CGFloat,
                 borderColor: @escaping () -> Color, helpText: @escaping () -> String,
                 onPreview: @escaping () -> Void) {
        self.payload = payload
        self.cache = cache
        self.tileWidth = tileWidth
        self.tileHeight = tileHeight
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.borderColor = borderColor
        self.helpText = helpText
        self.onPreview = onPreview
    }

    private struct ThumbnailRequest: Equatable {
        // ClipboardImage UUID can change when a message part rebuilds with
        // identical bytes. Use the payload and window cache identity instead.
        let payload: String
        let cacheID: ObjectIdentifier
    }

    private struct ThumbnailResult {
        let request: ThumbnailRequest
        let image: NSImage?
    }

    package var body: some View {
        let request = ThumbnailRequest(payload: payload, cacheID: ObjectIdentifier(cache))
        ZStack {
            if let thumbnail, thumbnail.request == request {
                if let nsImage = thumbnail.image {
                    Button(action: onPreview) {
                        Image(nsImage: nsImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: tileWidth, height: tileHeight)
                            .frame(maxWidth: tileWidth ?? maxWidth, maxHeight: tileHeight ?? maxHeight)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(borderColor().opacity(0.6), lineWidth: 1)
                            )
                    }
                    .buttonStyle(HandCursorButtonStyle())
                    .help(helpText())
                }
            } else if !request.payload.isEmpty {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: tileWidth ?? maxWidth, height: tileHeight ?? maxHeight)
                    .accessibilityHidden(true)
            }
        }
        .task(id: request) { @MainActor in
            guard !request.payload.isEmpty, thumbnail?.request != request, !Task.isCancelled else { return }
            let loaded = await cache.image(forBase64: request.payload)
            guard !Task.isCancelled else { return }
            thumbnail = ThumbnailResult(request: request, image: loaded)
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
