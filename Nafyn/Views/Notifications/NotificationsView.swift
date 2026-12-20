// Made by Lumaa

import SwiftUI
import Safyn

/// Every notification of the signed-in user, newest first: the pushes they were sent (requests, releases) and the
/// hand-written ones. Opened from the bell in the Library toolbar.
///
/// - Opening the screen reads what it shows (unless "Mark as read when opened" is off); the rows keep their unread
///   look for this visit so the person still sees what was new.
/// - Swipe a row to read / unread it; "Select" (DESIGN.md "Library") does it for several at once. Select mode
///   hides the tab bar and removes the toolbar items it makes unusable (the "+" of a new notification).
/// - A notification that leads somewhere (an album, a track, the requests) opens it, and is read.
struct NotificationsView: View {
	@Environment(\.server) private var server: NafynServer?

	@AppStorage(NotificationInbox.autoReadKey) private var autoRead = true

	@State private var filter: NotificationFilter = .all
	@State private var items: [InboxNotification] = []
	@State private var page = 0
	@State private var hasMore = true
	@State private var isLoading = false
	@State private var loadError: Error? = nil
	@State private var didLoad = false
	@State private var canCreate = false
	@State private var isComposing = false
	@State private var selection = BulkSelection()
	@State private var toast = ToastState()

	/// When the screen was opened: "mark as read when opened" stops there, so one arriving meanwhile stays unread.
	@State private var openedAt = Date()

	var body: some View {
		List {
			if !self.didLoad {
				SkeletonTrackRows()
			} else if self.items.isEmpty, let loadError {
				// DESIGN.md "Error messages": where the list should have been
				Text(loadError.localizedDescription)
					.font(DTFont.system(15))
					.foregroundStyle(DTColor.textPrimary.opacity(0.7))
					.listRowBackground(Color.clear)
			} else if self.items.isEmpty {
				Text(self.filter == .unread ? LocalizedStringKey("notifications-empty-unread") : LocalizedStringKey("notifications-empty"))
					.font(DTFont.system(17))
					.foregroundStyle(DTColor.textPrimary.opacity(0.7))
					.frame(maxWidth: .infinity, alignment: .center)
					.padding(.vertical, 40)
					.listRowBackground(Color.clear)
			} else {
				ForEach(self.items) { notification in
					self.row(notification)
						.onAppear {
							if notification.id == self.items.last?.id { Task { await self.loadNextPage() } }
						}
				}
			}
		}
		.listStyle(.insetGrouped)
		.scrollContentBackground(.hidden)
		.contentColumn()
		.background(DTColor.background.ignoresSafeArea())
		.animation(DTMotion.toolbar, value: self.items)
		.navigationTitle(String(localized: "notifications"))
		.bulkSelectionSubtitle(self.selection)
		// DESIGN.md "Select" buttons: no tab bar while selecting
		.toolbar(self.selection.isActive ? .hidden : .automatic, for: .tabBar)
		.toolbar {
			// what selecting makes unusable is removed from the toolbar, not disabled (DESIGN.md "Toolbars")
			if !self.selection.isActive {
				ToolbarItem(placement: .primaryAction) {
					Menu {
						Picker(String(localized: "notifications-filter"), selection: self.$filter) {
							Label(String(localized: "notifications-all"), systemImage: "tray.full")
								.tint(Color.primary)
								.tag(NotificationFilter.all)
							Label(String(localized: "notifications-unread"), systemImage: "envelope.badge")
								.tint(Color.primary)
								.tag(NotificationFilter.unread)
						}
						.tint(Color.primary)
					} label: {
						Label(String(localized: "notifications-filter"), systemImage: self.filter == .unread ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
							.labelStyle(.iconOnly)
					}
					.tint(Color.primary)
				}

				if self.canCreate {
					// filter and compose are unrelated: not one shared glass group
					ToolbarSpacer(.fixed, placement: .primaryAction)

					ToolbarItem(placement: .primaryAction) {
						Button {
							self.isComposing = true
						} label: {
							Label(String(localized: "new-notification"), systemImage: "square.and.pencil")
								.labelStyle(.iconOnly)
						}
						.tint(Color.primary)
					}
				}

				ToolbarSpacer(.fixed, placement: .primaryAction)
			}
		}
		.bulkSelectionToolbar(self.selection, allIds: self.items.map(\.id)) {
			Button {
				self.mark(Array(self.selection.ids), read: true)
				self.selection.end()
			} label: {
				Label(String(localized: "mark-read"), systemImage: "envelope.open")
			}
			.tint(Color.primary)

			Button {
				self.mark(Array(self.selection.ids), read: false)
				self.selection.end()
			} label: {
				Label(String(localized: "mark-unread"), systemImage: "envelope.badge")
			}
			.tint(Color.primary)
		}
		.toast(self.toast)
		.refreshable {
			await self.reload()
		}
		.task {
			guard !self.didLoad else { return }
			await self.reload()
			self.canCreate = await self.mayCreate()
			await self.readOnOpen()
		}
		.onChange(of: self.filter) {
			self.selection.end()
			Task { await self.reload() }
		}
		.sheet(isPresented: self.$isComposing) {
			NewNotificationSheet {
				// it may have been sent to oneself
				Task {
					await NotificationInbox.shared.refresh()
					await self.reload()
				}
			}
		}
	}

	// MARK: - Row

	@ViewBuilder
	private func row(_ notification: InboxNotification) -> some View {
		let isSelected = self.selection.contains(notification.id)

		Button {
			self.open(notification)
		} label: {
			NotificationRow(notification: notification)
		}
		.buttonStyle(.plain)
		// DESIGN.md "Library": a selected row has no check box, a highlight and an outline say it
		.listRowBackground(
			ZStack {
				Color(.secondarySystemGroupedBackground)

				RoundedRectangle(cornerRadius: 10)
					.fill(isSelected ? DTColor.textPrimary.opacity(0.15) : (notification.read ? Color.clear : DTColor.textPrimary.opacity(0.06)))
					.strokeBorder(isSelected ? DTColor.textPrimary : Color.clear, lineWidth: 2)
					.padding(.vertical, 2)
					.animation(DTMotion.toolbar, value: isSelected)
			}
		)
		.accessibilityAddTraits(self.selection.isActive && isSelected ? .isSelected : [])
		.swipeActions(edge: .leading, allowsFullSwipe: true) {
			if !self.selection.isActive {
				if notification.read {
					Button {
						self.mark([notification.id], read: false)
					} label: {
						Label(String(localized: "swipe-unread"), systemImage: "envelope.badge")
					}
					.tint(Color.blue)
				} else {
					Button {
						self.mark([notification.id], read: true)
					} label: {
						Label(String(localized: "swipe-read"), systemImage: "envelope.open")
					}
					.tint(Color.blue)
				}
			}
		}
		.contextMenu {
			if !self.selection.isActive {
				Button {
					self.mark([notification.id], read: !notification.read)
				} label: {
					Label(notification.read ? String(localized: "mark-unread") : String(localized: "mark-read"), systemImage: notification.read ? "envelope.badge" : "envelope.open")
				}
				.tint(Color.primary)
			}
		}
	}

	private func open(_ notification: InboxNotification) {
		if self.selection.isActive {
			self.selection.toggle(notification.id)
			return
		}
		guard let destination = Self.destination(of: notification) else { return }
		if !notification.read { self.mark([notification.id], read: true) }
		switch destination {
			case .requests:
				Navigator.shared.currentTab = .requests
			case .discover:
				Navigator.shared.currentTab = .home
				Navigator.shared.currentPath[.home] = []
			case .path(let path):
				Navigator.shared.send(to: path)
		}
	}

	private static func destination(of notification: InboxNotification) -> DeepLink? {
		// a featured track carries no link (an older app would not decode a new link type): it opens Discover
		if notification.isFeatured { return .discover }
		guard let link = notification.link else { return nil }
		switch link.type {
			case .requests: return .requests
			case .album: return link.id.map { .path(.album(id: $0)) }
			case .track: return link.id.map { .path(.track(id: $0)) }
		}
	}

	// MARK: - Loading

	private func reload() async {
		self.page = 0
		self.hasMore = true
		self.items = []
		await self.loadNextPage()
		self.didLoad = true
	}

	private func loadNextPage() async {
		guard let server, self.hasMore, !self.isLoading else { return }
		self.isLoading = true
		defer { self.isLoading = false }
		do {
			let result: InboxNotificationPage = try await server.send(Notifications.list(filter: self.filter, page: self.page + 1, limit: 50))
			let known = Set(self.items.map(\.id))
			self.items += result.items.filter { !known.contains($0.id) }
			self.page = result.page
			self.hasMore = result.hasMore
			self.loadError = nil
			NotificationInbox.shared.set(unread: result.unread)
		} catch {
			self.hasMore = false
			self.loadError = error
		}
	}

	private func mayCreate() async -> Bool {
		guard let server, let me = try? await server.send(User.me) as NafynUser else { return false }
		return me.permissions.has(.createNotifications)
	}

	/// "Mark as read when opened": what the screen showed is read on the server (the badge drops), the rows keep
	/// their look for this visit.
	private func readOnOpen() async {
		guard self.autoRead, self.items.contains(where: { !$0.read }) else { return }
		try? await NotificationInbox.shared.markAllRead(upTo: self.openedAt)
	}

	// MARK: - Read / unread

	private func mark(_ ids: [String], read: Bool) {
		let targets = Set(ids)
		let previous = self.items
		self.items = self.items.map { item in
			guard targets.contains(item.id), item.read != read else { return item }
			return InboxNotification(id: item.id, kind: item.kind, title: item.title, body: item.body, titleKey: item.titleKey, bodyKey: item.bodyKey, args: item.args, imageUrl: item.imageUrl, link: item.link, sender: item.sender, createdAt: item.createdAt, read: read, readAt: read ? Int64(Date().timeIntervalSince1970 * 1000) : nil)
		}
		Task {
			do {
				try await NotificationInbox.shared.mark(ids, read: read)
			} catch {
				self.items = previous
				self.toast.failure(error)
			}
		}
	}
}

/// One notification: an unread dot, the title (bold while unread) and body, when it arrived and - for a hand-written
/// one - who wrote it, and a picture when it has one (secondary: small, at the trailing edge).
private struct NotificationRow: View {
	let notification: InboxNotification

	var body: some View {
		HStack(alignment: .center, spacing: 12) {
			// unread is said by a shape and the weight of the title, never by colour alone
			Circle()
				.fill(DTColor.textPrimary)
				.frame(width: 9, height: 9)
				.opacity(self.notification.read ? 0 : 1)

			VStack(alignment: .leading, spacing: 3) {
				Text(self.title)
					.font(self.notification.read ? DTFont.serif(19) : DTFont.serif(19).bold())
					.foregroundStyle(DTColor.textPrimary)
					.multilineTextAlignment(.leading)

				Text(self.bodyText)
					.font(DTFont.system(15))
					.foregroundStyle(DTColor.textPrimary.opacity(0.85))
					.multilineTextAlignment(.leading)

				Text(self.meta)
					.font(DTFont.system(12))
					.foregroundStyle(DTColor.textPrimary.opacity(0.7))
			}
			.frame(maxWidth: .infinity, alignment: .leading)

			if let image = self.notification.imageUrl.flatMap(URL.init(string:)) {
				CoverImage(url: image, cornerRadius: 6)
					.frame(width: 44, height: 44)
					.accessibilityHidden(true)
			}
		}
		.padding(.vertical, 6)
		.contentShape(Rectangle())
		.accessibilityElement(children: .combine)
		.accessibilityLabel(self.notification.read ? "\(self.title), \(self.bodyText)" : "\(String(localized: "notification-unread")), \(self.title), \(self.bodyText)")
	}

	private var title: String {
		Self.localized(self.notification.titleKey, args: self.notification.args) ?? self.notification.title
	}

	private var bodyText: String {
		Self.localized(self.notification.bodyKey, args: self.notification.args) ?? self.notification.body
	}

	private var meta: String {
		let time = self.notification.createdDate.formatted(.relative(presentation: .named))
		guard self.notification.isCustom else { return time }
		if let sender = self.notification.sender {
			return "\(time) · \(String(localized: "notification-from \(sender.displayName ?? sender.username)"))"
		}
		return "\(time) · \(String(localized: "notification-from-deleted"))"
	}

	/// The `NAFYN_*` strings the app already ships for push alerts, filled with the notification's arguments.
	private static func localized(_ key: String?, args: [String]) -> String? {
		guard let key else { return nil }
		let format = Bundle.main.localizedString(forKey: key, value: "\u{0}", table: nil)
		guard format != "\u{0}", format != key else { return nil }
		return String(format: format, arguments: args.map { $0 as CVarArg })
	}
}
