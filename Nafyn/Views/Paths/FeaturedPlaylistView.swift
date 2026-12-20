// Made by Lumaa

import SwiftUI
import Safyn

/// The Featured Tracks playlist: every featured track, newest first, each once (`Featured.playlist`).
///
/// Read-only for everyone, administrators included - it is not a playlist row server-side, so there is nothing to
/// rename, reorder, add, remove or delete here, and the screen says so. Every entry plays for anyone logged in.
struct FeaturedPlaylistView: View {
	@Environment(\.server) private var server: NafynServer?

	var body: some View {
		AsyncContentView {
			guard let server else { throw NafynError.unauthenticated }
			return try await server.send(Featured.playlist(limit: 200)) as FeaturedPlaylistPage
		} skeleton: {
			AnyView(SkeletonTrackRows())
		} content: { page, _ in
			FeaturedPlaylistContent(page: page)
		}
		.navigationTitle(String(localized: "featured-tracks"))
		.navigationBarTitleDisplayMode(.inline)
	}
}

private struct FeaturedPlaylistContent: View {
	let page: FeaturedPlaylistPage

	private var tracks: [MediaRow] { self.page.items.map(\.media) }

	var body: some View {
		ScrollView {
			VStack(alignment: .leading, spacing: 16) {
				self.header

				if self.page.items.isEmpty {
					Text("featured-tracks-empty")
						.font(DTFont.system(15))
						.foregroundStyle(DTColor.textPrimary.opacity(0.7))
				} else {
					LazyVStack(spacing: 0) {
						ForEach(self.page.items) { entry in
							TrackRow(
								coverURL: entry.media.highResCoverURL,
								index: String(entry.position + 1),
								title: entry.media.title,
								subtitle: "\(entry.media.artistName) · \(String(localized: "featured-suggested-by")) \(entry.suggestedBy?.name ?? String(localized: "featured-deleted-user"))",
								duration: entry.media.duration,
								fileSize: entry.media.fileSize
							) {
								self.play(entry)
							} trailing: {
								EmptyView()
							}
							// a track the viewer doesn't own has no library menu (details, pin, delete are an owner's)
							.libraryItemMenu(item: entry.inLibrary ? .track(id: entry.media.id) : nil, play: nil)
						}
					}

					Text("featured-tracks-readonly")
						.font(DTFont.system(12))
						.foregroundStyle(DTColor.textPrimary.opacity(0.6))
						.frame(maxWidth: .infinity, alignment: .center)
						.padding(.vertical, 8)
				}
			}
			.padding(.horizontal)
			.padding(.vertical)
		}
		.scrollEdgeEffectStyle(.soft, for: .all)
		.contentColumn()
		.background(DTColor.background.ignoresSafeArea())
	}

	@ContentBuilder
	private var header: some View {
		VStack(alignment: .leading, spacing: 10) {
			MixCover(covers: self.page.items.prefix(4).compactMap { $0.media.coverArt })
				.frame(width: 160)

			Text("featured-tracks")
				.font(DTFont.serif(40))
				.foregroundStyle(DTColor.textPrimary)

			Text(String(localized: "\(self.page.total)-tracks-count"))
				.font(DTFont.system(14))
				.foregroundStyle(DTColor.textPrimary.opacity(0.7))

			if !self.tracks.isEmpty {
				HStack(spacing: 10) {
					Button {
						guard let first = self.tracks.first else { return }
						PlaybackSource.play(first, queue: self.tracks)
					} label: {
						Label(String(localized: "play"), systemImage: "play.fill")
							.frame(maxWidth: .infinity)
					}
					.buttonStyle(.filled())

					Button {
						guard let first = self.tracks.first else { return }
						PlaybackSource.play(first, queue: self.tracks, shuffled: true)
					} label: {
						Label(String(localized: "shuffle"), systemImage: "shuffle")
							.frame(maxWidth: .infinity)
					}
					.buttonStyle(.hollow())
				}
				.padding(.top, 4)
			}
		}
	}

	private func play(_ entry: FeaturedEntry) {
		PlaybackSource.play(entry.media, queue: self.tracks)
	}
}
