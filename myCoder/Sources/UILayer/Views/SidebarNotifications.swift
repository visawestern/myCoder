import SwiftUI
import AppKit
package struct SidebarFooterView: View {
    @EnvironmentObject package var appState: AppState
    
    package var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color.orange.opacity(0.9), Color.orange.opacity(0.65)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 28, height: 28)
                Text(appState.userInitials)
                    .interfaceFont(size: 11, weight: .semibold)
                    .foregroundColor(.white)
            }
            
            Text(appState.userDisplayName)
                .interfaceFont(size: 12, weight: .medium)
                .foregroundColor(Color.mimo.textPrimary)
                .lineLimit(1)
            
            Spacer()
            
            NotificationBellButton(service: appState.notificationService, isPresented: $appState.showNotifications)

            Button(action: { appState.openSettings() }) {
                Image(systemName: "gearshape")
                    .interfaceFont(size: 14)
                    .foregroundColor(Color.mimo.textSecondary)
            }
            .buttonStyle(HandCursorButtonStyle())
            .help(L.t("Settings"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.mimo.backgroundAlt)
        .overlay(
            Rectangle()
                .fill(Color.mimo.border)
                .frame(height: 1),
            alignment: .top
        )
    }
}

/// The production bell, directly observing the shared service rather than
/// relying on an unrelated AppState redraw. Presentation belongs to its host.
@MainActor
struct NotificationBellButton: View {
    @ObservedObject var service: NotificationService
    @Binding var isPresented: Bool
    var controlReceipt: MountedControlReceiptPort? = nil

    init(service: NotificationService, isPresented: Binding<Bool>, controlReceipt: MountedControlReceiptPort? = nil) {
        self.service = service
        _isPresented = isPresented
        self.controlReceipt = controlReceipt
    }

    var body: some View {
        let count = service.unreadCount
        Button(action: { isPresented = true }) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "bell")
                    .interfaceFont(size: 14)
                    .foregroundColor(Color.mimo.textSecondary)
                if count > 0 {
                    Text("\(count)")
                        .interfaceFont(size: 9, weight: .bold)
                        .foregroundColor(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.mimo.error)
                        .clipShape(Capsule())
                        .mountedControlReceipt("notifications.badge", text: String(count), port: controlReceipt)
                        .offset(x: 6, y: -6)
                }
            }
        }
        .mountedControlButtonStyle("notifications.bell", port: controlReceipt)
        .help(L.t("Notifications (%d unread)", count))
        .accessibilityIdentifier("notifications.bell")
        .accessibilityValue(Text(String(count)))
    }
}

package struct NotificationsSheet: View {
    @EnvironmentObject package var appState: AppState
    @Binding private var isPresented: Bool
    private let outsideOwner: NotificationOutsideClickOwner

    package init(isPresented: Binding<Bool>, outsideOwner: NotificationOutsideClickOwner) {
        _isPresented = isPresented
        self.outsideOwner = outsideOwner
    }

    package var body: some View {
        NotificationsSheetContent(service: appState.notificationService, isPresented: $isPresented,
                                  outsideOwner: outsideOwner) { notification in
            NotificationRow(notification: notification)
                .environmentObject(appState)
                .environment(appState.environment)
                .environment(appState.uiServices)
        }
    }
}

/// The actual sheet's presentation and read lifecycle, independent of the
/// application/router. Only routing of action-bearing rows is delegated.
@MainActor
struct NotificationsSheetContent<Row: View>: View {
    @ObservedObject var service: NotificationService
    @Binding var isPresented: Bool
    let outsideOwner: NotificationOutsideClickOwner
    var controlReceipt: MountedControlReceiptPort? = nil
    let row: (AppNotification) -> Row
    @State private var showsArchive = false

    init(service: NotificationService, isPresented: Binding<Bool>, outsideOwner: NotificationOutsideClickOwner,
         controlReceipt: MountedControlReceiptPort? = nil, @ViewBuilder row: @escaping (AppNotification) -> Row) {
        self.service = service
        _isPresented = isPresented
        self.outsideOwner = outsideOwner
        self.controlReceipt = controlReceipt
        self.row = row
    }

    var body: some View {
        let items = showsArchive ? service.archivedNotifications : service.sortedNotifications
        VStack(spacing: 0) {
            // Header
            HStack {
                let title = L.t(AppLocalizationKey.locNotifications1)
                Text(title)
                    .interfaceFont(size: 18, weight: .semibold)
                    .foregroundColor(Color.mimo.textPrimary)
                    .mountedControlReceipt("notifications.sheet.title", text: title, port: controlReceipt)
                Spacer()
                Button { showsArchive.toggle() } label: {
                    Label(L.t(AppLocalizationKey.locArchivedCount, service.archivedNotifications.count),
                          systemImage: showsArchive ? "archivebox.fill" : "archivebox")
                }
                .buttonStyle(HandCursorButtonStyle())
                .interfaceFont(size: 12)
                .foregroundColor(showsArchive ? Color.mimo.brand : Color.mimo.textSecondary)
                .accessibilityValue(Text(showsArchive ? L.t(AppLocalizationKey.locArchived) : L.t(AppLocalizationKey.locNotifications1)))
                Button(action: { isPresented = false }) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(Color.mimo.textMuted)
                }
                .mountedControlButtonStyle("notifications.sheet.close", port: controlReceipt)
                .accessibilityIdentifier("notifications.sheet.close")
            }
            .padding(20)
            
            Divider()
                .padding(.horizontal, 12)
            
            if items.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "bell.slash")
                        .interfaceFont(size: 32)
                        .foregroundColor(Color.mimo.textMuted.opacity(0.5))
                    Text(L.t(AppLocalizationKey.locNotifications))
                        .interfaceFont(size: 14)
                        .foregroundColor(Color.mimo.textSecondary)
                    Text(L.t(AppLocalizationKey.locTaskCompletionsAndSystemAlertsWillAppearHere))
                        .interfaceFont(size: 12)
                        .foregroundColor(Color.mimo.textMuted)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(items) { notification in
                            row(notification)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .onAppear { service.markAllAsRead() }
        .onChange(of: service.unreadCount) { _, count in
            if count > 0 && !showsArchive { service.markAllAsRead() }
        }
        .frame(width: 380, height: 400)
        .background(Color.mimo.background)
        .background {
            NotificationOutsideClickAttachment(owner: outsideOwner, isPresented: $isPresented)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

package struct NotificationRow: View {
    @EnvironmentObject package var appState: AppState
    @Environment(\.dismiss) private var dismiss
    package let notification: AppNotification

    package var body: some View {
        NotificationRowContent(notification: notification,
                               markRead: { appState.notificationService.markAsRead(notification.id) },
                               route: routeAction)
    }

    /// - Input: admitted action from the actual row.
    /// - Output: none.
    /// - What: routes the existing action and dismisses only successful chat navigation.
    /// - Dependencies: AppState navigation and NotificationActionRoutingLogic.
    private func routeAction(_ action: NotificationAction) {
        let sessionWasFound: Bool
        switch action {
        case .openSession(let sessionID):
            guard let session = appState.sessionForNavigation(id: sessionID) else {
                return
            }
            appState.selectSession(session)
            sessionWasFound = true
        case .openMessage(let sessionID, let messageID):
            // Open the chat AND ask the panel to scroll to the message that
            // raised the alert — opening at the newest message hid the card.
            guard let session = appState.sessionForNavigation(id: sessionID) else {
                return
            }
            appState.selectSession(session)
            appState.requestMessageFocus(sessionID: sessionID, messageID: messageID)
            sessionWasFound = true
        case .openSettings:
            appState.openSettings()
            sessionWasFound = false
        case .openGit:
            appState.showGoal = true
            sessionWasFound = false
        case .custom:
            sessionWasFound = false
        }
        if NotificationActionRoutingLogic.shouldDismissSheet(
            after: action,
            sessionWasFound: sessionWasFound
        ) {
            dismiss()
        }
    }
}

/// The production row's visible markup and admission throttle. Routing and
/// reading belong to the injected owner, not a global app state.
@MainActor
struct NotificationRowContent: View {
    let notification: AppNotification
    let markRead: @MainActor () -> Void
    let route: @MainActor (NotificationAction) -> Void
    var controlReceipt: MountedControlReceiptPort? = nil
    @State private var lastRoutedAt = Date.distantPast

    init(notification: AppNotification, markRead: @escaping @MainActor () -> Void,
         route: @escaping @MainActor (NotificationAction) -> Void, controlReceipt: MountedControlReceiptPort? = nil) {
        self.notification = notification
        self.markRead = markRead
        self.route = route
        self.controlReceipt = controlReceipt
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: notification.type.icon)
                .interfaceFont(size: 14)
                .foregroundColor(iconColor)
                .frame(width: 18)
                .padding(.top, 2)
            
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(notification.title)
                        .interfaceFont(size: 12, weight: .semibold)
                        .foregroundColor(notification.isRead ? Color.mimo.textMuted : Color.mimo.textPrimary)
                        .mountedControlReceipt("notifications.row.\(notification.id)", text: notification.title, port: controlReceipt)
                    Spacer()
                    if !notification.isRead {
                        Circle()
                            .fill(Color.mimo.brand)
                            .frame(width: 7, height: 7)
                    }
                    Text(timeAgo(notification.timestamp))
                        .interfaceFont(size: 10)
                        .foregroundColor(notification.isRead ? Color.mimo.textMuted.opacity(0.6) : Color.mimo.textMuted)
                }
                Text(notification.message)
                    .interfaceFont(size: 11)
                    .foregroundColor(notification.isRead ? Color.mimo.textMuted.opacity(0.6) : Color.mimo.textSecondary)
                    .lineLimit(2)
                
                if let action = notification.action {
                    Button(action: { handleAction(action) }) {
                        Text(actionLabel(action))
                            .interfaceFont(size: 11, weight: .medium)
                    }
                    .buttonStyle(HandCursorButtonStyle())
                    .foregroundColor(Color.mimo.brand)
                    .padding(.top, 2)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            markRead()
            // Tapping the alert body is the same intent as its action button:
            // open the chat (and the exact tool call, when anchored).
            if let action = notification.action {
                handleAction(action)
            }
        }
        .background(
            notification.isRead
                ? Color.clear
                : Color.mimo.brand.opacity(0.04)
        )
        
        Divider()
            .padding(.leading, 42)
    }
    
    private var iconColor: Color {
        let color: Color
        switch notification.type {
        case .info: color = Color.mimo.brand
        case .success: color = Color.mimo.success
        case .warning: color = Color.mimo.warning
        case .error: color = Color.mimo.error
        }
        return notification.isRead ? color.opacity(0.4) : color
    }
    
    /// - Input: `date`.
    /// - Output: «just now», «Nm ago», «Nh ago» или «Nd ago».
    /// - What: форматирует интервал от текущего времени.
    /// - Dependencies: `Date`.
    private func timeAgo(_ date: Date) -> String {
        let interval = Date().timeIntervalSince(date)
        if interval < 60 { return "just now" }
        if interval < 3600 { return "\(Int(interval / 60))m ago" }
        if interval < 86400 { return "\(Int(interval / 3600))h ago" }
        return "\(Int(interval / 86400))d ago"
    }
    
    /// - Input: `action`.
    /// - Output: подпись действия уведомления.
    /// - What: маппит действие на английский текст.
    /// - Dependencies: `NotificationAction`.
    private func actionLabel(_ action: NotificationAction) -> String {
        switch action {
        case .openSession: return "Open Session"
        case .openMessage: return "Open tool call"
        case .openSettings: return "Open Settings"
        case .openGit: return "View Changes"
        case .custom(let id): return id
        }
    }
    
    /// - Input: `action`.
    /// - Output: нет.
    /// - What: троттлит маршрутизацию 0.3 с, помечает элемент прочитанным и выполняет действие.
    /// - Dependencies: `lastRoutedAt`, `NotificationAction`.
    private func handleAction(_ action: NotificationAction) {
        let now = Date()
        guard now.timeIntervalSince(lastRoutedAt) > 0.3 else { return }
        lastRoutedAt = now
        // Child buttons do not reliably propagate the row tap gesture.
        markRead()
        route(action)
    }
}
