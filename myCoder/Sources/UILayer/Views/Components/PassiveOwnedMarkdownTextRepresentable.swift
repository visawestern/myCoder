import SwiftUI
import AppKit

/// An opt-in rendering adapter for exact lazy visits only. The existing
/// selectable direct NSTextView remains the default path; callers supply the
/// same native make/update/measure configuration, not a second Markdown parser.
@MainActor
struct PassiveOwnedMarkdownTextRepresentable: NSViewRepresentable {
    let visit: PassiveLazyOwnedTextPublication.Visit
    let receipt: PassiveTextPoolRowReceipt
    let makeLeaf: (FileOpenMenuCoordinator) -> PathClickTextView
    let updateLeaf: (PathClickTextView, FileOpenMenuCoordinator) -> Void
    let measureLeaf: (ProposedViewSize, PathClickTextView) -> CGSize?
    let makeMenuCoordinator: () -> FileOpenMenuCoordinator

    /// - Input: common menu factory.
    /// - Output: one coordinator for the lifetime of the shell.
    /// - What: preserve localized file link actions across leaf replacement.
    /// - Dependencies: FileOpenMenuCoordinator.
    func makeCoordinator() -> FileOpenMenuCoordinator { makeMenuCoordinator() }

    /// - Input: actual SwiftUI mount and exact lazy row offer.
    /// - Output: stable owned shell, with a native leaf only when admitted.
    /// - What: supplies no direct native fallback for a stale lazy visit.
    /// - Dependencies: original common selectable-text renderer and visual authority.
    func makeNSView(context: Context) -> PassiveOwnedMarkdownTextHost {
        let host = PassiveOwnedMarkdownTextHost(frame: .zero)
        bind(host, coordinator: context.coordinator)
        return host
    }

    /// - Input: actual SwiftUI update of existing shell.
    /// - Output: update or recreate only a currently admitted exact row.
    /// - What: cached excluded rows cannot silently reacquire native content.
    /// - Dependencies: current publication membership and original renderer.
    func updateNSView(_ host: PassiveOwnedMarkdownTextHost, context: Context) {
        bind(host, coordinator: context.coordinator)
    }

    /// - Input: current layout proposal and actual stable shell.
    /// - Output: same native measured size or cached size of a retired shell.
    /// - What: measurement never recreates a stale or retired native child.
    /// - Dependencies: previous genuine measurement and actual leaf.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView host: PassiveOwnedMarkdownTextHost,
                      context: Context) -> CGSize? {
        guard visit.admitsCurrentRow, let child = host.child else { return host.retiredMeasuredSize }
        let size = measureLeaf(proposal, child)
        if let size { host.recordMeasuredSize(size) }
        return size
    }

    /// - Input: genuine SwiftUI dismantle of the stable shell.
    /// - Output: actual return of any remaining privately owned child.
    /// - What: an already retired shell cannot return its old child twice.
    /// - Dependencies: shell-owned child lifecycle.
    static func dismantleNSView(_ host: PassiveOwnedMarkdownTextHost, coordinator: FileOpenMenuCoordinator) {
        host.dismantleOwnedContent()
    }

    /// - Input: existing native shell and actual menu coordinator.
    /// - Output: admitted native leaf update only.
    /// - What: common native rendering keeps all selection/cursor/menu behavior.
    /// - Dependencies: exact current lazy visit and original native renderer.
    private func bind(_ host: PassiveOwnedMarkdownTextHost, coordinator: FileOpenMenuCoordinator) {
        _ = host.bind(visit: visit, receipt: receipt, make: { makeLeaf(coordinator) },
                      update: { updateLeaf($0, coordinator) })
    }
}

/// The ordinary renderer still mounts a direct native NSTextView. The SwiftUI
/// parent resolves its rendering environment for either native lifetime.
@MainActor
struct DirectSelectableMarkdownText: NSViewRepresentable {
    let renderer: SelectableMarkdownTextView
    @Environment(\.passiveInlineNativeTextVisit) private var inlineVisit

    init(renderer: SelectableMarkdownTextView) { self.renderer = renderer }

    /// The menu and optional inline membership share the actual representable
    /// lifecycle; neither one owns the native leaf or another scene.
    @MainActor
    final class Coordinator {
        let menu: FileOpenMenuCoordinator
        private weak var membership: PassiveInlineNativeTextMembership?

        init(menu: FileOpenMenuCoordinator) { self.menu = menu }

        /// - Input: the current explicit inline row offer (or ordinary nil).
        /// - Output: weak registration of this actual direct native leaf.
        /// - What: never suppress text or route it into canonical owned shells.
        /// - Dependencies: the same native coordinator, exact preview key.
        func record(_ leaf: PathClickTextView, visit: PassiveInlineNativeTextMembership.Visit?) {
            let next = visit?.authority
            if membership !== next || next == nil { membership?.unregister(leaf) }
            membership = next
            if let visit { next?.register(leaf, visit: visit) }
        }

        /// - Input: real representable teardown. - Output: retire this registration.
        /// - What: no removal command or artificial native return.
        /// - Dependencies: the genuine direct native lifecycle.
        func unregister(_ leaf: PathClickTextView) {
            membership?.unregister(leaf)
            membership = nil
        }
    }

    /// - Input: renderer menu factory.
    /// - Output: local coordinator.
    /// - What: preserve localized file actions.
    /// - Dependencies: common selectable renderer.
    func makeCoordinator() -> Coordinator { Coordinator(menu: renderer.makeCoordinator()) }

    /// - Input: host coordinator.
    /// - Output: a direct selectable leaf.
    /// - What: preserve the original AppKit hierarchy outside lazy history.
    /// - Dependencies: renderer and text pool.
    func makeNSView(context: Context) -> PathClickTextView {
        let leaf = renderer.makeLeaf(context.coordinator.menu)
        context.coordinator.record(leaf, visit: inlineVisit)
        return leaf
    }

    /// - Input: existing native text view.
    /// - Output: updated content and selection.
    /// - What: apply the common markdown renderer.
    /// - Dependencies: shared renderer, local coordinator.
    func updateNSView(_ view: PathClickTextView, context: Context) {
        renderer.updateLeaf(view, context.coordinator.menu)
        context.coordinator.record(view, visit: inlineVisit)
    }

    /// - Input: proposal and live native text.
    /// - Output: original TextKit measurement.
    /// - What: preserve the original layout and width fallback.
    /// - Dependencies: selectable renderer.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PathClickTextView, context: Context) -> CGSize? {
        renderer.measureLeaf(proposal, nsView)
    }

    /// - Input: real SwiftUI dismantle.
    /// - Output: ordinary return to the pool.
    /// - What: keep direct native views on the existing teardown path.
    /// - Dependencies: renderer and originating lease.
    static func dismantleNSView(_ view: PathClickTextView, coordinator: Coordinator) {
        SelectableMarkdownTextView.dismantleNSView(view, coordinator: coordinator.menu)
        coordinator.unregister(view)
    }
}
