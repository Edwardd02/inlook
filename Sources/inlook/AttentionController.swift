import AppKit
import UserNotifications
import Network
import Observation
import MyMailCore

@MainActor @Observable
final class AttentionController: NSObject, UNUserNotificationCenterDelegate {
    var dockEnabled = UserDefaults.standard.object(forKey: "dockUnread") as? Bool ?? true
    /// On unless the user turned it off; the system permission is requested at first launch.
    var notificationsEnabled = UserDefaults.standard.object(forKey: "newMailNotifications") as? Bool ?? true
    var permissionDescription = L10n.tr("只显示账号和新邮件数量，不显示邮件内容。")
    var error: String?
    var requestingPermission = false
    private var allowed = false
    private var service: MailService?
    private var delivery: Task<Void, Never>?
    private var recovery: Task<Void, Never>?
    private var monitor: NWPathMonitor?
    private var observers: [NSObjectProtocol] = []
    private var sleeping = false
    private var lastPathAvailable: Bool?
    private var unread = 0
    var open: ((String, MailNotificationTarget?) -> Void)?

    func start(service: MailService) async {
        guard self.service == nil else { return }
        self.service = service
        UNUserNotificationCenter.current().delegate = self
        await refreshPermission()
        // Not awaited: the system dialog must not hold up syncing.
        Task { [weak self] in await self?.requestInitialPermission() }
        delivery = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { break }
                guard let self else { return }
                await self.deliver()
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.sleep() }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.wake() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.refreshPermission() }
        })
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            Task { @MainActor in self?.networkChanged(available) }
        }
        monitor.start(queue: DispatchQueue(label: "inlook.networkAvailability"))
        self.monitor = monitor
    }

    func updateBadge(_ count: Int) {
        unread = count
        NSApp?.dockTile.badgeLabel = dockEnabled && count > 0 ? String(count) : nil
    }
    func setDock(_ enabled: Bool) {
        dockEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "dockUnread")
        updateBadge(unread)
    }
    func setNotifications(_ enabled: Bool) async {
        guard !requestingPermission else { return }
        requestingPermission = true
        defer { requestingPermission = false }
        notificationsEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "newMailNotifications")
        let center = UNUserNotificationCenter.current()
        if enabled, await center.notificationSettings().authorizationStatus == .notDetermined {
            do { _ = try await center.requestAuthorization(options: [.alert, .sound]) }
            catch { self.error = L10n.tr("无法请求通知权限，请在系统设置中检查。") }
        }
        await refreshPermission()
        if !enabled { center.removeAllPendingNotificationRequests(); center.removeAllDeliveredNotifications() }
    }
    /// Asks once while the switch is on and the system has never been asked; a denial is never re-asked.
    private func requestInitialPermission() async {
        guard notificationsEnabled, !requestingPermission else { return }
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
        requestingPermission = true
        defer { requestingPermission = false }
        do { _ = try await center.requestAuthorization(options: [.alert, .sound]) }
        catch { self.error = L10n.tr("无法请求通知权限，请在系统设置中检查。") }
        await refreshPermission()
    }
    func refreshPermission() async {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        allowed = status == .authorized || status == .provisional
        switch status {
        case .denied: permissionDescription = L10n.tr("系统已关闭通知；可在系统设置中允许。收信和 Dock 未读数不受影响。")
        case .authorized, .provisional: permissionDescription = notificationsEnabled ? L10n.tr("只显示账号和新邮件数量，不显示邮件内容。") : L10n.tr("系统权限已允许，应用内提醒已关闭。")
        default: permissionDescription = notificationsEnabled ? L10n.tr("尚未获得系统通知权限；可在系统设置中允许。") : L10n.tr("开启后才请求系统权限；通知只显示账号和新邮件数量。")
        }
        do { try await service?.setNotificationDelivery(notificationsEnabled && allowed) }
        catch { self.error = L10n.tr("无法保存提醒设置，请检查本机存储后重试。") }
    }
    func openSystemSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
    }
    private func deliver() async {
        guard notificationsEnabled, allowed, !sleeping, let service else { return }
        do {
            for batch in try await service.takeNotifications() {
                guard notificationsEnabled, allowed, !sleeping else { break }
                let content = UNMutableNotificationContent()
                content.title = "inlook"
                content.body = L10n.tr("\(batch.accountName) · \(batch.count) 封新邮件")
                content.sound = .default
                content.threadIdentifier = batch.accountID
                content.userInfo = ["accountID": batch.accountID]
                if let target = batch.message, let data = try? JSONEncoder().encode(target) {
                    content.userInfo["target"] = data
                }
                let request = UNNotificationRequest(identifier: "mail.\(batch.accountID).\(UUID().uuidString)", content: content, trigger: nil)
                try await UNUserNotificationCenter.current().add(request)
            }
        } catch { self.error = L10n.tr("新邮件提醒未能提交，邮件仍可正常阅读。") }
    }
    func reconcileAccounts(_ ids: Set<String>) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().filter { !ids.contains($0.content.userInfo["accountID"] as? String ?? "") }.map(\.identifier)
        let delivered = await center.deliveredNotifications().filter { !ids.contains($0.request.content.userInfo["accountID"] as? String ?? "") }.map { $0.request.identifier }
        center.removePendingNotificationRequests(withIdentifiers: pending)
        center.removeDeliveredNotifications(withIdentifiers: delivered)
    }
    private func sleep() {
        sleeping = true
        let previous = recovery
        recovery = Task { await previous?.value; await service?.suspendReception() }
    }
    private func wake() { sleeping = false; recover() }
    private func networkChanged(_ available: Bool) {
        let previous = lastPathAvailable
        lastPathAvailable = available
        if available, previous == false, !sleeping { recover() }
    }
    private func recover() {
        let previous = recovery
        recovery = Task {
            await previous?.value
            guard !sleeping else { return }
            await service?.suspendReception()
            guard !sleeping else { return }
            await service?.resumeReception()
        }
    }
    func stop() async {
        delivery?.cancel(); monitor?.cancel()
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        await recovery?.value
        await service?.stopReception()
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let account = info["accountID"] as? String ?? ""
        let target = (info["target"] as? Data).flatMap { try? JSONDecoder().decode(MailNotificationTarget.self, from: $0) }
        Task { @MainActor [weak self] in self?.open?(account, target) }
        completionHandler()
    }
}
