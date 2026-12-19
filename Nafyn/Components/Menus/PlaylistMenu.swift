// Made by Lumaa

import SwiftUI
import PhotosUI
import Safyn

/// What choosing an item of ``PlaylistMenuItems`` does. The playlist's own screen and its card in a grid supply
/// different closures (the screen already holds the data and the sheets), but the menu itself is the same.
struct PlaylistMenuActions {
	var play: (_ shuffle: Bool) -> Void
	var addTracks: () -> Void
	var members: () -> Void
	var edit: () -> Void
	var changeImage: () -> Void
	var reorder: () -> Void
	var download: () -> Void
	var share: () -> Void
	var delete: () -> Void
	var leave: () -> Void
}

/// The one menu of a playlist: its card's context menu in a grid and the "more actions" menu of its own screen
/// (DESIGN.md "Menus": the toolbar menu reuses the context menu's actions, in the same order). Categories, divided:
/// playback; "View" and playlists; modifications; destructive.
struct PlaylistMenuItems: View {
	let playlist: PlaylistRow
	let isOwner: Bool
	let isMember: Bool
	/// A manual playlist whose every track is loaded, for the one who may reorder it.
	let canReorder: Bool
	let actions: PlaylistMenuActions

	var body: some View {
		ControlGroup {
			Button {
				self.actions.play(false)
			} label: {
				Label(String(localized: "play"), systemImage: "play.fill")
			}
			.tint(Color.primary)

			Button {
				self.actions.play(true)
			} label: {
				Label(String(localized: "shuffle"), systemImage: "shuffle")
			}
			.tint(Color.primary)
		}

		Divider()

		if self.isOwner || self.isMember {
			Button {
				self.actions.addTracks()
			} label: {
				Label(String(localized: "add-tracks"), systemImage: "plus")
			}
			.tint(Color.primary)
			.disabled(NetworkMonitor.shared.isOffline)
		}

		Button {
			self.actions.members()
		} label: {
			Label(String(localized: "members"), systemImage: "person.2")
		}
		.tint(Color.primary)
		.disabled(NetworkMonitor.shared.isOffline)

		PinMenuButton(target: .playlist(self.playlist.id))

		// a private playlist has no page to share: the item is there, disabled. (A ShareLink inside a menu never
		// presented its share sheet: the item opens the sheet that holds the ShareLinks.)
		Button {
			self.actions.share()
		} label: {
			Label(String(localized: "share"), systemImage: "square.and.arrow.up")
		}
		.tint(Color.primary)
		.disabled(self.playlist.privacy != .public)

		Divider()

		if self.isOwner {
			Button {
				self.actions.edit()
			} label: {
				Label(String(localized: "edit"), systemImage: "pencil")
			}
			.tint(Color.primary)
			.disabled(NetworkMonitor.shared.isOffline)

			Button {
				self.actions.changeImage()
			} label: {
				Label(String(localized: "change-image"), systemImage: "photo")
			}
			.tint(Color.primary)
			.disabled(NetworkMonitor.shared.isOffline)
		}

		if self.canReorder {
			Button {
				self.actions.reorder()
			} label: {
				Label(String(localized: "reorder"), systemImage: "arrow.up.arrow.down")
			}
			.tint(Color.primary)
		}

		Button {
			self.actions.download()
		} label: {
			Label(String(localized: "download-playlist"), systemImage: "arrow.down.circle")
		}
		.tint(Color.primary)
		.disabled(NetworkMonitor.shared.isOffline)

		if self.isOwner {
			Divider()

			Button(role: .destructive) {
				self.actions.delete()
			} label: {
				Label(String(localized: "delete"), systemImage: "trash")
			}
			.tint(Color.red)
			.disabled(NetworkMonitor.shared.isOffline)
		} else if self.isMember {
			Divider()

			Button(role: .destructive) {
				self.actions.leave()
			} label: {
				Label(String(localized: "leave"), systemImage: "rectangle.portrait.and.arrow.right")
			}
			.tint(Color.red)
			.disabled(NetworkMonitor.shared.isOffline)
		}
	}
}

extension PlaylistRow {
	/// Opens the share sheet (link and 9:16 image) of the playlist's page on the Nafyn web app.
	@MainActor
	func presentShareSheet(server: NafynServer?) {
		guard self.privacy == .public else { return }
		Navigator.shared.sheet = Navigator.Paths.shareCatalog(
			path: "l/playlist/\(self.id)",
			title: self.title,
			subtitle: self.description,
			coverURL: self.image == nil ? nil : MusicCardEntry.playlistImageURL(pid: self.id, server: server)
		)
	}
}

extension View {
	/// A playlist card's context menu: ``PlaylistMenuItems`` with everything it needs (sheets, confirmations, the
	/// picker for the image), so every grid showing playlists offers exactly what the playlist's own screen does.
	/// `onChanged` runs after an edit, a new image or new tracks; `onRemoved` after a delete or leaving.
	func playlistMenu(playlist: PlaylistRow, play: @escaping PlaybackQueueLoader, onChanged: (() -> Void)? = nil, onRemoved: (() -> Void)? = nil) -> some View {
		PlaylistCardMenuHost(content: self, playlist: playlist, play: play, onChanged: onChanged, onRemoved: onRemoved)
	}
}

private struct PlaylistCardMenuHost<Content: View>: View {
	let content: Content
	let playlist: PlaylistRow
	let play: PlaybackQueueLoader
	let onChanged: (() -> Void)?
	let onRemoved: (() -> Void)?

	@Environment(\.server) private var server: NafynServer?

	@State private var toast = ToastState()
	@State private var detail: PlaylistDetail? = nil
	@State private var showEdit = false
	@State private var showMembers = false
	@State private var showAddTracks = false
	@State private var showCoverPicker = false
	@State private var coverPickerItem: PhotosPickerItem? = nil
	@State private var reorderEntries: [PlaylistEntry]? = nil
	@State private var showDeleteConfirm = false
	@State private var showLeaveConfirm = false

	/// The playlists a user lists are theirs or ones they were invited to.
	private var isOwner: Bool {
		self.playlist.ownerId == AppSession.shared.userId
	}

	var body: some View {
		self.content
			.contextMenu {
				PlaylistMenuItems(
					playlist: self.playlist,
					isOwner: self.isOwner,
					isMember: !self.isOwner,
					canReorder: self.isOwner && self.playlist.sortMode == .manual && !NetworkMonitor.shared.isOffline,
					actions: self.actions
				)
			}
			.toast(self.toast)
			.sheet(isPresented: self.$showEdit) {
				PlaylistEditSheet(playlist: self.playlist) { _ in
					self.onChanged?()
				}
			}
			.sheet(isPresented: self.$showMembers) {
				if let detail = self.detail {
					PlaylistMembersSheet(playlistId: self.playlist.id, owner: detail.owner, isOwner: detail.viewer.isOwner, members: detail.members) { _ in
						self.onChanged?()
					}
				}
			}
			.sheet(isPresented: self.$showAddTracks) {
				AddTracksToPlaylistSheet(playlistId: self.playlist.id, existingMediaIds: Set(self.detail?.entries.map { $0.media.id } ?? [])) {
					self.onChanged?()
				}
			}
			.sheet(isPresented: Binding(get: { self.reorderEntries != nil }, set: { if !$0 { self.reorderEntries = nil } })) {
				if let entries = self.reorderEntries {
					PlaylistReorderSheet(entries: entries) { from, to in
						self.reorderEntries?.move(fromOffsets: from, toOffset: to)
						self.persistOrder()
					}
				}
			}
			.photosPicker(isPresented: self.$showCoverPicker, selection: self.$coverPickerItem, matching: .images)
			.onChange(of: self.coverPickerItem) { _, newItem in
				guard let newItem else { return }
				Task {
					guard let data = try? await newItem.loadTransferable(type: Data.self) else { return }
					await self.uploadCover(data: data)
				}
			}
			.alert(String(localized: "delete-playlist-confirm"), isPresented: self.$showDeleteConfirm) {
				Button(String(localized: "cancel"), role: .cancel) {}
				Button(String(localized: "delete"), role: .destructive) {
					self.run { server in
						_ = try await server.send(Playlist.delete(pid: self.playlist.id)) as RemovedResponse
						self.onRemoved?()
					}
				}
			}
			.alert(String(localized: "leave-playlist-confirm"), isPresented: self.$showLeaveConfirm) {
				Button(String(localized: "cancel"), role: .cancel) {}
				Button(String(localized: "leave"), role: .destructive) {
					self.run { server in
						_ = try await server.send(Playlist.leave(pid: self.playlist.id)) as RemovedResponse
						self.onRemoved?()
					}
				}
			}
	}

	private var actions: PlaylistMenuActions {
		PlaylistMenuActions(
			play: { shuffle in self.playAll(shuffle: shuffle) },
			addTracks: { self.withDetail { self.showAddTracks = true } },
			members: { self.withDetail { self.showMembers = true } },
			edit: { self.showEdit = true },
			changeImage: { self.showCoverPicker = true },
			reorder: { self.loadAllEntries() },
			download: { DownloadManager.shared.downloadPlaylist(id: self.playlist.id, title: self.playlist.title) },
			share: { self.playlist.presentShareSheet(server: self.server) },
			delete: { self.showDeleteConfirm = true },
			leave: { self.showLeaveConfirm = true }
		)
	}

	private func run(_ work: @escaping (NafynServer) async throws -> Void) {
		guard let server else { return }
		Task { @MainActor in
			do {
				try await work(server)
			} catch {
				self.toast.failure(error)
			}
		}
	}

	private func playAll(shuffle: Bool) {
		Task { @MainActor in
			do {
				var (queue, context) = try await self.play()
				guard !queue.isEmpty else { return }
				if shuffle {
					queue.shuffle()
				}
				PlaybackSource.play(queue[0], queue: queue, recordContext: context, shuffled: shuffle)
			} catch {
				self.toast.failure(error)
			}
		}
	}

	/// Members and the track picker need the playlist's detail: fetched when one of them is chosen.
	private func withDetail(_ then: @escaping () -> Void) {
		if self.detail != nil {
			then()
			return
		}
		self.run { server in
			self.detail = try await server.fetchPlaylistDetail(pid: self.playlist.id)
			then()
		}
	}

	private func loadAllEntries() {
		self.run { server in
			var all: [PlaylistEntry] = []
			var page = 1
			while true {
				let response = try await server.fetchPlaylistTracks(pid: self.playlist.id, page: page, limit: 100)
				all += response.items
				guard response.hasMore else { break }
				page += 1
			}
			self.reorderEntries = all
		}
	}

	private func persistOrder() {
		guard let entries = self.reorderEntries else { return }
		self.run { server in
			_ = try await server.send(Playlist.reorder(pid: self.playlist.id, order: entries.map { $0.entryId })) as ReorderedResponse
			self.onChanged?()
		}
	}

	private func uploadCover(data: Data) async {
		guard let server else { return }
		do {
			_ = try await server.send(Playlist.setImage(pid: self.playlist.id, data: data, filename: "cover.jpg", mimeType: "image/jpeg")) as PlaylistRow
			self.onChanged?()
		} catch {
			self.toast.failure(error)
		}
	}
}
