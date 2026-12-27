// Made by Lumaa

import SwiftUI
import Safyn

/// Admin view: every media row across every user's library, with per-owner remove actions.
/// Requires `manageMusic` — reached only via a link from `SettingsView`'s Storage section, but the
/// server itself enforces the permission regardless of how this screen is reached.
struct AllLibraryView: View {
	@Environment(\.server) private var server: NafynServer?
	@State private var paginator: Paginator<LibraryMediaEntry>? = nil
	@State private var toast = ToastState()
	/// Everyone with something in their library, for the filter.
	@State private var users: [LibraryUser] = []
	@State private var ownId: String? = nil
	/// The user the list is narrowed to; `nil` for everyone.
	@State private var filteredUser: String? = nil

	var body: some View {
		Group {
			if let paginator {
				PaginatedList(paginator: paginator) { entry in
					self.row(entry)
				}
				// the list keeps the paginator it was made with: another filter is another list
				.id(ObjectIdentifier(paginator))
			} else {
				List {
					SkeletonTrackRows()
				}
				.listStyle(.insetGrouped)
				.scrollContentBackground(.hidden)
			}
		}
		.task {
			guard self.paginator == nil else { return }
			self.load()
		}
		.task {
			guard self.users.isEmpty, let server else { return }
			// without them there is no filter, and the list is there all the same
			self.users = (try? await server.send(Library.owners) as [LibraryUser]) ?? []
			self.ownId = (try? await server.send(User.me) as NafynUser)?.id
		}
		.navigationTitle(String(localized: "everyone-library"))
		.toolbar {
			if self.users.count > 1 {
				ToolbarItem(placement: .primaryAction) {
					self.filterMenu
				}
			}
		}
		.toast(self.toast)
	}

	private func load() {
		guard let server else { return }
		let user = self.filteredUser
		self.paginator = Paginator<LibraryMediaEntry> { page, limit in
			try await server.fetchPaginated(path: "/api/v1/library/all", page: page, limit: limit, extraQueryItems: user.map { [URLQueryItem(name: "user", value: $0)] } ?? [])
		}
	}

	/// "Filter by user": one of them at a time, or everyone. The icon fills while the list is narrowed, like the
	/// Requests filter.
	private var filterMenu: some View {
		Menu {
			Picker(String(localized: "filter-by-user"), selection: Binding(get: { self.filteredUser }, set: { user in
				guard user != self.filteredUser else { return }
				self.filteredUser = user
				self.load()
			})) {
				Label(String(localized: "everyone"), systemImage: "person.2")
					.tag(String?.none)
				ForEach(self.users) { user in
					let name = user.displayName ?? user.username
					Label(user.id == self.ownId ? String(localized: "you-name-\(name)") : name, systemImage: "person")
						.tag(Optional(user.id))
				}
			}
			.pickerStyle(.inline)
		} label: {
			Label(String(localized: "filter-by-user"), systemImage: self.filteredUser == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
				.labelStyle(.iconOnly)
		}
		.tint(Color.primary)
	}

	@ViewBuilder
	private func row(_ entry: LibraryMediaEntry) -> some View {
		VStack(alignment: .leading, spacing: 6) {
			TrackRow(title: entry.media.title, subtitle: entry.media.artistName, duration: entry.media.duration, fileSize: entry.media.fileSize)

			FlowLayout(spacing: 6, lineSpacing: 6) {
				ForEach(entry.owners, id: \.userId) { owner in
					Menu {
						Button(role: .destructive) {
							self.removeForUser(entry, owner: owner)
						} label: {
							Label(String(localized: "remove"), systemImage: "trash")
						}
						.tint(Color.red)
						.disabled(NetworkMonitor.shared.isOffline)
					} label: {
						PersonLabel(person: .init(owner))
							.font(DTFont.system(14))
							.foregroundStyle(DTColor.textPrimary.opacity(0.7))
							.padding(.horizontal, 8)
							.padding(.vertical, 3)
							.background(DTColor.surfaceInput, in: Capsule())
					}
					.tint(Color.primary)
				}
			}
		}
		.padding(.vertical, 4)
	}

	private func removeForUser(_ entry: LibraryMediaEntry, owner: LibraryMediaEntry.Owner) {
		guard let server else { return }
		Task {
			do {
				_ = try await server.send(Library.removeForUser(id: entry.media.id, userId: owner.userId)) as RemovedWithFileResponse
				if entry.owners.count <= 1 {
					self.paginator?.remove(where: { $0.media.id == entry.media.id })
				} else if owner.userId == self.filteredUser {
					self.paginator?.remove(where: { $0.media.id == entry.media.id })
				} else {
					self.paginator?.update(id: entry.id) { item in
						item = LibraryMediaEntry(media: item.media, owners: item.owners.filter { $0.userId != owner.userId })
					}
				}
			} catch {
				self.toast.failure(error)
			}
		}
	}
}
