// Made by Lumaa

import SwiftUI
import Safyn

/// Given a playlist, browse the user's tracks that are not in it yet and add them one at a time: searched, sorted and
/// paged by the server like the Tracks screen. An added track leaves the list. Mirrors the web app's `AddTracksModal.vue`.
struct AddTracksToPlaylistSheet: View {
	@Environment(\.server) private var server: NafynServer?
	@Environment(\.dismiss) private var dismiss

	var playlistId: String
	/// Called once, when the sheet closes and something was added.
	var onAdded: () -> Void

	@State private var paginator: Paginator<MediaRow>? = nil
	@State private var toast = ToastState()
	@State private var addingIds: Set<String> = []
	@State private var didAdd = false
	@State private var searchText = ""
	@State private var sort: LibrarySort = .added

	private struct ListKey: Equatable {
		var search: String
		var sort: LibrarySort
	}

	private var listKey: ListKey {
		ListKey(search: self.searchText.trimmingCharacters(in: .whitespacesAndNewlines), sort: self.sort)
	}

	var body: some View {
		NavigationStack {
			List {
				if let paginator {
					ForEach(paginator.items) { track in
						self.row(track)
							.onAppear { paginator.loadNextPageIfNeeded(currentItem: track) }
							.sheetRows()
					}

					PaginatorTailRows(paginator: paginator)
						.sheetRows()

					if paginator.items.isEmpty, !paginator.hasMore {
						Text(self.listKey.search.isEmpty ? LocalizedStringKey("add-tracks-none-left") : LocalizedStringKey("no-results"))
							.font(DTFont.system(18))
							.foregroundStyle(DTColor.textPrimary.opacity(0.7))
							.multilineTextAlignment(.center)
							.frame(maxWidth: .infinity)
							.padding(.top, 40)
							.listRowSeparator(.hidden)
							.listRowBackground(Color.clear)
					}
				} else {
					SkeletonTrackRows()
						.sheetRows()
				}
			}
			.listStyle(.insetGrouped)
			.scrollContentBackground(.hidden)
			.scrollEdgeEffectStyle(.soft, for: .all)
			.background(DTColor.background.ignoresSafeArea())
			// `id` runs this again on every change of the search or the order and cancels the previous run: the sleep is
			// the debounce, the first run goes straight through
			.task(id: self.listKey) {
				guard let server else { return }
				if self.paginator != nil {
					try? await Task.sleep(for: .milliseconds(350))
					guard !Task.isCancelled else { return }
				}
				let key = self.listKey
				let playlistId = self.playlistId
				let paginator = Paginator<MediaRow> { page, limit in
					try await server.fetchPaginated(
						path: "/api/v1/library/tracks",
						page: page,
						limit: limit,
						extraQueryItems: Library.tracks(query: key.search, sort: key.sort, notInPlaylist: playlistId).queries
					)
				}
				self.paginator = paginator
				await paginator.reset()
			}
			.searchable(text: self.$searchText, prompt: String(localized: "search-tracks"))
			.navigationTitle(String(localized: "add-tracks"))
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button {
						self.dismiss()
					} label: {
						Label(String(localized: "done"), systemImage: "xmark")
							.labelStyle(.iconOnly)
					}
					.tint(Color.primary)
				}

				ToolbarItem(placement: .primaryAction) {
					LibrarySortMenu(sort: self.$sort)
				}
			}
			.toast(self.toast)
		}
		.sheetBackground()
		.onDisappear {
			if self.didAdd { self.onAdded() }
		}
	}

	private func row(_ track: MediaRow) -> some View {
		TrackRow(coverURL: track.listCoverURL, title: track.title, subtitle: track.artistName, duration: track.duration, onTap: {
			self.add(track)
		}) {
			if self.addingIds.contains(track.id) {
				ProgressView()
					.tint(DTColor.textPrimary)
					.frame(width: 24)
			} else {
				Image(systemName: "plus.circle")
					.font(DTFont.system(20))
					.foregroundStyle(DTColor.textPrimary)
					.frame(width: 24)
					.accessibilityHidden(true)
			}
		}
		.accessibilityHint(String(localized: "add"))
		.disabled(self.addingIds.contains(track.id) || NetworkMonitor.shared.isOffline)
	}

	private func add(_ track: MediaRow) {
		guard let server, self.addingIds.insert(track.id).inserted else { return }

		Task {
			defer { self.addingIds.remove(track.id) }
			do {
				_ = try await server.sendRaw(Playlist.addTracks(pid: self.playlistId, mediaIds: [track.id]))
				self.didAdd = true
				withAnimation(DTMotion.toolbar) {
					self.paginator?.remove(where: { $0.id == track.id })
				}
				// the last loaded rows are gone: nothing left on screen would ask for the next page
				if let paginator, paginator.items.count < 12 { await paginator.loadMore() }
			} catch {
				self.toast.failure(error)
			}
		}
	}
}
