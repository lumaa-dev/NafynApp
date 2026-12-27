// Made by Lumaa

import SwiftUI
import Safyn

/// The Featured Tracks playlist: every featured track, newest first, each once (`Featured.playlist`). Laid out like any
/// other playlist or a mix (``AdaptiveCoverDetail``): its first four covers edge to edge, its colours after them.
///
/// Read-only for everyone, administrators included - it is not a playlist row server-side, so there is nothing to
/// rename, reorder, add, remove or delete here, and the screen says so. Every entry plays for anyone logged in.
struct FeaturedPlaylistView: View {
	@Environment(\.server) private var server: NafynServer?

	var body: some View {
		AsyncContentView {
			guard let server else { throw NafynError.unauthenticated }
			return try await server.send(Featured.playlist(limit: FeaturedPlaylistContent.pageSize)) as FeaturedPlaylistPage
		} skeleton: {
			AnyView(SkeletonDetailScreen())
		} content: { page, _ in
			FeaturedPlaylistContent(page: page)
		}
		.navigationBarTitleDisplayMode(.inline)
	}
}

private struct FeaturedPlaylistContent: View {
	static let pageSize = 100

	@Environment(\.server) private var server: NafynServer?
	@Environment(\.colorScheme) private var colorScheme

	let page: FeaturedPlaylistPage

	@State private var paginator: Paginator<FeaturedEntry>? = nil
	/// The first cover's dominant colours (hex), for the cover-themed screen; `nil` until read.
	@State private var imageColors: [String]? = nil
	@State private var toast = ToastState()

	private var entries: [FeaturedEntry] { self.paginator?.items ?? self.page.items }
	private var tracks: [MediaRow] { self.entries.map(\.media) }
	private var covers: [String] { self.page.items.prefix(4).compactMap { $0.media.coverArt } }

	var body: some View {
		let palette = CoverPalette(imageColors: self.imageColors, colorScheme: self.colorScheme)

		AdaptiveCoverDetail(palette: palette) {
			self.header(palette: palette)
		} compact: {
			self.details(palette: palette)
			self.actions
			self.trackList(palette: palette)
		} primary: {
			self.details(palette: palette)
		} secondary: {
			self.actions
			self.trackList(palette: palette)
		}
		.animation(.easeOut(duration: 0.25), value: self.imageColors)
		.task(id: self.covers.first) {
			self.imageColors = await CoverPaletteExtractor.hexColors(of: self.covers.first?.coverArtURL(size: 250))
		}
		.task {
			guard self.paginator == nil, let server else { return }
			for entry in self.page.items {
				PlaylistTrackOwnership.record(mediaId: entry.media.id, owned: entry.inLibrary)
			}
			self.paginator = Paginator<FeaturedEntry>(
				pageSize: Self.pageSize,
				seed: PaginatedResponse(items: self.page.items, page: self.page.page, limit: self.page.limit, total: self.page.total, hasMore: self.page.hasMore),
				fetchPage: { page, limit in
					let next: FeaturedPlaylistPage = try await server.send(Featured.playlist(page: page, limit: limit))
					for entry in next.items {
						PlaylistTrackOwnership.record(mediaId: entry.media.id, owned: entry.inLibrary)
					}
					return PaginatedResponse(items: next.items, page: next.page, limit: next.limit, total: next.total, hasMore: next.hasMore)
				}
			)
		}
		.toast(self.toast)
	}

	private func header(palette: CoverPalette) -> some View {
		CoverHeader(url: nil, palette: palette, artwork: AnyView(MixCover(covers: self.covers, size: 1000, cornerRadius: 0, fillsFrame: true))) {
			Text("featured-tracks")
				.font(DTFont.serif(31))
				.foregroundStyle(palette.primary)
		}
	}

	/// How many tracks and how long they last, and that nobody edits this playlist.
	@ViewBuilder
	private func details(palette: CoverPalette) -> some View {
		Text(TotalDuration.summary(tracks: self.page.total, seconds: self.page.duration))
			.font(DTFont.system(16))
			.foregroundStyle(palette.secondary)

		Text(self.page.items.isEmpty ? LocalizedStringKey("featured-tracks-empty") : LocalizedStringKey("featured-tracks-readonly"))
			.font(DTFont.system(16))
			.foregroundStyle(palette.secondary)
	}

	@ViewBuilder
	private var actions: some View {
		if !self.page.items.isEmpty {
			HStack {
				Button {
					self.playAll(shuffle: false)
				} label: {
					Label(String(localized: "play"), systemImage: "play.fill")
						.frame(maxWidth: .infinity)
				}
				.buttonStyle(.filled())

				Button {
					self.playAll(shuffle: true)
				} label: {
					Label(String(localized: "shuffle"), systemImage: "shuffle")
						.frame(maxWidth: .infinity)
				}
				.buttonStyle(.hollow())
			}
		}
	}

	private func trackList(palette: CoverPalette) -> some View {
		LazyVStack(spacing: 0) {
			ForEach(self.entries) { entry in
				self.row(entry)
					.onAppear { self.paginator?.loadNextPageIfNeeded(currentItem: entry) }

				if entry.id != self.entries.last?.id {
					Divider()
						.overlay(palette.secondary.opacity(0.3))
				}
			}

			if let paginator {
				PaginatorTailRows(paginator: paginator, verticalPadding: 8)
			}
		}
	}

	@ViewBuilder
	private func row(_ entry: FeaturedEntry) -> some View {
		let suggester = entry.suggestedBy?.name ?? String(localized: "featured-deleted-user")
		let row = TrackRow(
			coverURL: entry.media.listCoverURL,
			title: entry.media.title,
			subtitle: "\(entry.media.artistName) · \(String(localized: "featured-suggested-by")) \(suggester)",
			duration: entry.media.duration,
			fileSize: entry.media.fileSize,
			verticalPadding: 8
		) {
			PlaybackSource.play(entry.media, queue: self.tracks)
		}

		if entry.inLibrary {
			row.libraryItemMenu(item: .track(id: entry.media.id), play: { ([entry.media], nil) }, share: ExternalShareItem(title: entry.media.title, artist: entry.media.artistName))
		} else {
			// a track the viewer doesn't own has no library menu (details, pin, delete are an owner's)
			row.contextMenu { SharedTrackMenuItems(track: entry.media) }
		}
	}

	/// The whole playlist, not only what was scrolled to.
	private func playAll(shuffle: Bool) {
		Task {
			do {
				try await self.paginator?.loadAll()
			} catch {
				self.toast.failure(error)
			}
			let queue = shuffle ? self.tracks.shuffled() : self.tracks
			guard let first = queue.first else { return }
			PlaybackSource.play(first, queue: queue, shuffled: shuffle)
		}
	}
}
