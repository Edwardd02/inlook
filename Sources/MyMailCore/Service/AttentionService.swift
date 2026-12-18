import Foundation

extension MailService {
    public func setPinned(_ id: Int64, _ pinned: Bool) async throws {
        guard let message = try await store.message(id: id) else { throw MailError.messageNotFound }
        try await store.setPinned(id, pinned, at: env.now())
        emit(.messagesChanged(message.summary.accountID))
    }
    public func setNotificationDelivery(_ enabled: Bool) async throws { try await store.setNotificationDelivery(enabled) }
    public func takeNotifications() async throws -> [MailNotificationBatch] { try await store.takeNotifications(now: env.now()) }
    public func notificationMessage(_ target: MailNotificationTarget) async throws -> MessageSummary? { try await store.notificationMessage(target) }
    public func suspendReception() async { await engine.suspendMonitoring() }
    public func resumeReception() async {
        await engine.resumeMonitoring()
        Task { await refreshAutomatically() }
    }
    public func stopReception() async {
        pollTask?.cancel()
        pollTask = nil
        await engine.shutdown()
    }
}
