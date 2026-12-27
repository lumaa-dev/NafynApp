// Made by Lumaa

import SwiftUI
import Safyn

/// The context menu items every owned track shares, in the categories of DESIGN.md (divider-separated): add to a
/// playlist, pin, open it; change its album, download; remove the download, delete from the library. Used by library track rows, cards, charts and the mini player; each
/// place adds its own extras (Play / Shuffle, …) around it.
///
/// Only the track's ID is needed: places that know just that (a recently played card, a chart row) pass
/// `trackId`, and the full row is fetched only if the user picks "Download".
struct TrackMenuItems: View {
	@Environment(\.server) private var server: NafynServer?

	let trackId: String
	var track: MediaRow?

	/// Offer "View track". Off where the menu already sits on that track's own screen.
	var showsViewTrack = true

	/// Shows the playlist picker instead of the app's own sheet: over the full player, which that sheet would be under.
	var onAddToPlaylist: (() -> Void)?

	/// Called when "Remove from playlist" is chosen (a playlist's rows); `nil` leaves the item out.
	var onRemoveFromPlaylist: (() -> Void)?

	/// Called when "Delete" is chosen; the owner confirms and removes. `nil` leaves the item out.
	var onDelete: (() -> Void)?

	/// Title + artist for "Open on YouTube" / "Share", when only the ID is known (taken from `track` otherwise).
	var share: ExternalShareItem?

	init(track: MediaRow, showsViewTrack: Bool = true, onAddToPlaylist: (() -> Void)? = nil, onDelete: (() -> Void)? = nil) {
		self.trackId = track.id
		self.track = track
		self.showsViewTrack = showsViewTrack
		self.onAddToPlaylist = onAddToPlaylist
		self.onDelete = onDelete
		self.share = ExternalShareItem(title: track.title, artist: track.artistName)
	}

	init(trackId: String, share: ExternalShareItem? = nil, showsViewTrack: Bool = true, onRemoveFromPlaylist: (() -> Void)? = nil, onDelete: (() -> Void)? = nil) {
		self.trackId = trackId
		self.track = nil
		self.showsViewTrack = showsViewTrack
		self.onRemoveFromPlaylist = onRemoveFromPlaylist
		self.onDelete = onDelete
		self.share = share
	}

	var body: some View {
		// Categories, in the order Nafyn's DESIGN.md sets, each ending in a divider: "View" and playlists,
		// modifications, destructive actions. (Playback - Play / Shuffle - is added by the caller, above.)
		Button {
			if let onAddToPlaylist = self.onAddToPlaylist {
				onAddToPlaylist()
			} else {
				Navigator.shared.sheet = Navigator.Paths.addToPlaylist(mediaIds: [self.trackId])
			}
		} label: {
			Label(String(localized: "add-to-playlist"), systemImage: "text.badge.plus")
		}
		.tint(Color.primary)

		PinMenuButton(target: .track(self.trackId))

		// the MusicBrainz versions of the track's album and artist, not the library's
		ViewMenuItems(targets: self.viewTargets)

		if let share = self.share {
			ExternalLinkMenuItems(item: share)
		}

		// the track's catalog page: a library entry is private, the MusicBrainz recording behind it is not
		Button {
			self.shareCatalogPage()
		} label: {
			Label(String(localized: "share"), systemImage: "square.and.arrow.up")
		}
		.tint(Color.primary)

		Divider()

		Button {
			PlayerEngine.shared.isExpanded = false
			Navigator.shared.sheet = Navigator.Paths.editMetadata(trackIds: [self.trackId])
		} label: {
			Label(String(localized: "edit-metadata"), systemImage: "pencil")
		}
		.tint(Color.primary)
		.disabled(NetworkMonitor.shared.isOffline)

		Button {
			PlayerEngine.shared.isExpanded = false
			Navigator.shared.sheet = Navigator.Paths.changeAlbum(trackId: self.trackId)
		} label: {
			Label(String(localized: "change-album"), systemImage: "square.stack")
		}
		.tint(Color.primary)
		.disabled(NetworkMonitor.shared.isOffline)

		if !DownloadManager.shared.isDownloaded(trackId: self.trackId) {
			Button {
				self.download()
			} label: {
				Label(String(localized: "download"), systemImage: "arrow.down.circle")
			}
			.tint(Color.primary)
			.disabled(DownloadManager.shared.isDownloading(trackId: self.trackId) || NetworkMonitor.shared.isOffline)
		}

		if DownloadManager.shared.isDownloaded(trackId: self.trackId) || self.onRemoveFromPlaylist != nil || self.onDelete != nil {
			Divider()
		}

		if DownloadManager.shared.isDownloaded(trackId: self.trackId) {
			Button(role: .destructive) {
				DownloadManager.shared.deleteDownloads(trackIds: [self.trackId])
			} label: {
				Label(String(localized: "remove-download"), systemImage: "arrow.down.circle.fill")
			}
			.tint(Color.red)
		}

		if let onRemoveFromPlaylist = self.onRemoveFromPlaylist {
			Button(role: .destructive) {
				onRemoveFromPlaylist()
			} label: {
				Label(String(localized: "remove-from-playlist"), systemImage: "minus.circle")
			}
			.tint(Color.red)
			.disabled(NetworkMonitor.shared.isOffline)
		}

		if let onDelete = self.onDelete {
			Button(role: .destructive) {
				onDelete()
			} label: {
				Label(String(localized: "delete"), systemImage: "trash")
			}
			.tint(Color.red)
			.disabled(NetworkMonitor.shared.isOffline)
		}
	}

	/// The row, from the one already known or else fetched.
	private func resolvedTrack() async -> MediaRow? {
		if let track = self.track { return track }
		guard let server else { return nil }
		return (try? await server.send(Library.track(id: self.trackId)) as LibraryTrackResponse)?.row
	}

	private func shareCatalogPage() {
		Task { @MainActor in
			guard let track = await self.resolvedTrack(), !track.musicbrainzId.isEmpty else { return }
			PlayerEngine.shared.isExpanded = false
			Navigator.shared.sheet = Navigator.Paths.shareCatalog(path: "t/\(track.musicbrainzId)", title: track.title, subtitle: track.artistName, coverURL: track.setCoverSize(1000))
		}
	}

	/// View > Album | Artist | Track, each only when the track has one to go to.
	private var viewTargets: [ViewMenuItems.Target] {
		var targets: [ViewMenuItems.Target] = []
		if self.track.map({ !$0.albumId.isEmpty }) ?? true {
			targets.append(.album(catalog: true) { self.openCatalogAlbum() })
		}
		if self.track.map({ $0.artistMbid != nil }) ?? true {
			targets.append(.artist { self.openArtist() })
		}
		if self.showsViewTrack {
			targets.append(.track {
				// the full player is a cover over the tabs; close it so the pushed screen is visible
				PlayerEngine.shared.isExpanded = false
				Navigator.shared.send(to: .libraryTrack(id: self.trackId))
			})
		}
		return targets
	}

	private func openCatalogAlbum() {
		Task { @MainActor in
			guard let albumId = await self.resolvedTrack()?.albumId, !albumId.isEmpty else { return }
			// the full player is a cover over the tabs; close it so the pushed screen is visible
			PlayerEngine.shared.isExpanded = false
			Navigator.shared.send(to: .album(id: albumId))
		}
	}

	private func openArtist() {
		Task { @MainActor in
			guard let artistId = await self.resolvedTrack()?.artistMbid else { return }
			PlayerEngine.shared.isExpanded = false
			Navigator.shared.send(to: .artist(id: artistId))
		}
	}

	private func download() {
		if let track = self.track {
			DownloadManager.shared.downloadTrack(track)
			return
		}

		let trackId = self.trackId
		let server = self.server
		Task { @MainActor in
			guard let server, let response = try? await server.send(Library.track(id: trackId)) as LibraryTrackResponse else { return }
			DownloadManager.shared.downloadTrack(response.row)
		}
	}
}
