// Made by Lumaa

import SwiftUI
import Safyn

/// The menu of a track that plays but is not in the viewer's library (a collaborator's in a shared playlist, a featured
/// one): what needs no library entry of theirs. The counterpart of ``TrackMenuItems``; playback actions and the place's
/// own destructive ones ("Remove from playlist") are added around it, in DESIGN.md's order.
struct SharedTrackMenuItems: View {
	let track: MediaRow

	var body: some View {
		ViewMenuItems(targets: self.viewTargets)

		ExternalLinkMenuItems(item: ExternalShareItem(title: self.track.title, artist: self.track.artistName))

		Divider()

		if DownloadManager.shared.isDownloaded(trackId: self.track.id) {
			Button(role: .destructive) {
				DownloadManager.shared.deleteDownloads(trackIds: [self.track.id])
			} label: {
				Label(String(localized: "remove-download"), systemImage: "arrow.down.circle.fill")
			}
			.tint(Color.red)
		} else {
			Button {
				DownloadManager.shared.downloadTrack(self.track)
			} label: {
				Label(String(localized: "download"), systemImage: "arrow.down.circle")
			}
			.tint(Color.primary)
			.disabled(DownloadManager.shared.isDownloading(trackId: self.track.id) || NetworkMonitor.shared.isOffline)
		}
	}

	/// The catalog's screens: MusicBrainz IDs only, which a manual import has none of.
	private var viewTargets: [ViewMenuItems.Target] {
		var targets: [ViewMenuItems.Target] = []
		if self.track.albumId.isMusicBrainzId {
			targets.append(.album { self.open(.album(id: self.track.albumId)) })
		}
		if let artistId = self.track.artistMbid, artistId.isMusicBrainzId {
			targets.append(.artist { self.open(.artist(id: artistId)) })
		}
		if self.track.musicbrainzId.isMusicBrainzId {
			targets.append(.track { self.open(.track(id: self.track.musicbrainzId)) })
		}
		return targets
	}

	private func open(_ path: Navigator.Paths) {
		// the full player is a cover over the tabs; close it so the pushed screen is visible
		PlayerEngine.shared.isExpanded = false
		Navigator.shared.send(to: path)
	}
}
