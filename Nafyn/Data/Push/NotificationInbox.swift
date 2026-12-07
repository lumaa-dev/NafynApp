// Made by Lumaa

import Foundation
import UserNotifications
import Safyn

/// The signed-in user's notifications inbox (`Notifications` in Safyn): its unread count, which is both the badge on
/// the toolbar's notifications button and the app icon's badge, and marking notifications read or unread.
///
/// The server keeps every push it sends in the inbox and gives the icon badge with each push; this keeps the badge
/// right in between (reading here, or from another device, which the server also reports with a silent badge push).
@MainActor
@Observable
final class NotificationInbox {
	static let shared = NotificationInbox()

	/// `UserDefaults` key of "Mark notifications as read when I open them" (on unless turned off).
	static let autoReadKey = "notificationsAutoRead"

	/// Unread notifications of the signed-in user.
	private(set) var unread = 0

	private weak var server: NafynServer?

	private init() {}

	/// Binds the inbox to the signed-in server and refreshes the count. Called alongside the other `configure(server:)`s.
	func configure(server: NafynServer) {
		self.server = server
		Task { await self.refresh() }
	}

	/// Signed out: nothing unread any more, on the icon either.
	func signOut() {
		self.server = nil
		self.set(unread: 0)
	}

	/// Asks the server for the unread count. Silent on failure: it is background traffic, the next refresh tries again.
	func refresh() async {
		guard let server = self.server, server.authToken != nil else { return }
		guard let result = try? await server.send(Notifications.unreadCount) as UnreadNotificationCount else { return }
		self.set(unread: result.unread)
		await self.removeReadFromNotificationCenter()
	}

	/// What was read elsewhere (the web, another device) no longer waits in Notification Center: every delivered
	/// notification that is the copy of an inbox row, and is not unread any more, is taken out.
	func removeReadFromNotificationCenter() async {
		guard let server = self.server else { return }
		let center = UNUserNotificationCenter.current()
		let delivered = await center.deliveredNotifications()
		let copies: [(identifier: String, notificationId: String)] = delivered.compactMap { notification in
			guard let payload = notification.request.content.userInfo["nafyn"] as? [String: Any],
				  let id = payload["notificationId"] as? String, !id.isEmpty else { return nil }
			return (notification.request.identifier, id)
		}
		guard !copies.isEmpty else { return }
		// the unread ones (the shade holds a few dozen at most; 200 is a page's cap)
		guard let page = try? await server.send(Notifications.list(filter: .unread, page: 1, limit: 200)) as InboxNotificationPage else { return }
		let unread = Set(page.items.map(\.id))
		let stale = copies.filter { !unread.contains($0.notificationId) }.map(\.identifier)
		if !stale.isEmpty { center.removeDeliveredNotifications(withIdentifiers: stale) }
	}

	/// The unread count from an answer that carries it (a list page, a mark).
	func set(unread: Int) {
		self.unread = max(0, unread)
		UNUserNotificationCenter.current().setBadgeCount(self.unread) { _ in }
	}

	/// Marks notifications read (or unread). Throws so the screen can show the failure.
	func mark(_ ids: [String], read: Bool) async throws {
		guard let server = self.server, !ids.isEmpty else { return }
		let result: MarkNotificationsResponse = try await server.send(Notifications.mark(ids: ids, read: read))
		self.set(unread: result.unread)
	}

	/// Marks every notification created up to `upTo` read: what the screen showed when it was opened.
	func markAllRead(upTo: Date) async throws {
		guard let server = self.server else { return }
		let result: MarkNotificationsResponse = try await server.send(Notifications.markAll(upTo: upTo))
		self.set(unread: result.unread)
	}

	/// A push was opened: the notification it is the copy of is read.
	func pushOpened(notificationId: String) {
		Task { try? await self.mark([notificationId], read: true) }
	}
}
