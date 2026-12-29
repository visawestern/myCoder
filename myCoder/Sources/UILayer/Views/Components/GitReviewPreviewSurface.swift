import Foundation
import SwiftUI
import MyCoderCore

/// The exact presentation identity also distinguishes two requests for the same path.
struct GitReviewPreviewIdentity: Hashable {
    let requestID: UUID
    let pathBytes: [UInt8]
    init(requestID: UUID, path: String) {
        self.requestID = requestID
        pathBytes = Array(path.utf8)
    }
}

/// The actual review controls. Their only positive output is an explicit draft.
@MainActor
struct GitReviewPreviewSurface: View {
    let path: String
    let requestID: UUID?
    let title: String
    let closeTitle: String
    let askTitle: String
    let isCurrent: @MainActor () -> Bool
    let close: @MainActor () -> Void
    let prepareDraft: @MainActor (String) -> Void
    let load: @Sendable (String) throws -> String
    #if DEBUG
    var mountedFixture: (@MainActor (Bool, PrimitiveButtonStyleConfiguration) -> Void)? = nil
    #endif

    init(path: String, requestID: UUID?, title: String, closeTitle: String, askTitle: String,
         isCurrent: @escaping @MainActor () -> Bool, close: @escaping @MainActor () -> Void,
         prepareDraft: @escaping @MainActor (String) -> Void,
         load: @escaping @Sendable (String) throws -> String) {
        self.path = path
        self.requestID = requestID
        self.title = title
        self.closeTitle = closeTitle
        self.askTitle = askTitle
        self.isCurrent = isCurrent
        self.close = close
        self.prepareDraft = prepareDraft
        self.load = load
    }

    private var owner: GitReviewPreviewIdentity? {
        requestID.map { GitReviewPreviewIdentity(requestID: $0, path: path) }
    }

    private struct Preview {
        let owner: GitReviewPreviewIdentity
        let text: String
        let failed: Bool
    }
    @State private var preview: Preview?

    /// - Input: the currently retained preview and exact current owner.
    /// - Output: only the result still belonging to this review request.
    /// - What: never display or submit a prior workspace result during reuse.
    /// - Dependencies: byte-exact path and caller's existing request receipt.
    private var displayedPreview: Preview? {
        guard let preview, let owner, preview.owner == owner, isCurrent() else {
            return nil
        }
        return preview
    }

    /// - Input: current nonfailed preview.
    /// - Output: the original review-only instruction; not a submitted model message.
    /// - What: no draft exists before the existing explicit button action.
    /// - Dependencies: displayedPreview.
    private var reviewDraft: String? {
        guard let preview = displayedPreview, !preview.failed else { return nil }
        return "Review the following Git changes. Identify regressions with file and line references. Do not edit or publish anything.\n\n" + preview.text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            Text(verbatim: path).foregroundStyle(.secondary)
            ScrollView {
                if let preview = displayedPreview {
                    Text(verbatim: preview.text).font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                } else { ProgressView() }
            }
            HStack {
                Button(closeTitle, action: close)
                Spacer()
                askButton
            }
        }
        .padding(20)
        .frame(width: 650, height: 480)
        .task(id: owner) {
            preview = nil
            guard let owner, isCurrent() else { return }
            let directory = path
            let loader = load
            do {
                let text = try await Task.detached(priority: .userInitiated) {
                    try loader(directory)
                }.value
                guard !Task.isCancelled, isCurrent() else { return }
                preview = Preview(owner: owner, text: text, failed: false)
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                preview = Preview(owner: owner, text: SecretRedactor.redact(error.localizedDescription), failed: true)
            }
        }
    }

    /// - Input: the real review action and current preview readiness.
    /// - Output: unchanged production Button; isolated test observes that same Button.
    /// - What: evaluate owner again at explicit selection, even for a captured stale configuration.
    /// - Dependencies: reviewDraft and the caller's draft-only closure.
    @ViewBuilder private var askButton: some View {
        let available = reviewDraft != nil
        let button = Button(askTitle) {
            guard let draft = reviewDraft else { return }
            prepareDraft(draft)
        }.disabled(!available)
        #if DEBUG
        if let mountedFixture, TestRunDetector.isRunningTests,
           ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1",
           ProcessInfo.processInfo.environment["MYCODER_NATIVE_GIT_REVIEW_FIXTURE"] == "1" {
            button.buttonStyle(GitReviewFixtureCaptureStyle(available: available, capture: mountedFixture))
                .id(available)
        } else { button }
        #else
        button
        #endif
    }
}

#if DEBUG
@MainActor
private struct GitReviewFixtureCaptureStyle: PrimitiveButtonStyle {
    let available: Bool
    let capture: @MainActor (Bool, Configuration) -> Void
    /// - Input: actual opt-in synthetic Button configuration.
    /// - Output: unchanged label and a deferred action observation.
    /// - What: records the existing control without firing it.
    /// - Dependencies: PrimitiveButtonStyle.Configuration.
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onAppear { capture(available, configuration) }
    }
}
#endif
