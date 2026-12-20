// Made by Lumaa

import SwiftUI
import PhotosUI
import Safyn

/// "Feature a track" (`Permissions.createNotifications`): a track of the person's own library, a title of their own
/// and an optional banner (else the track's cover, blurred). It replaces the featured track at the top of Discover
/// for everyone, joins the Featured Tracks playlist, notifies everyone else and can't be removed afterwards.
///
/// A large sheet (DESIGN.md "Modals / Sheets"): Close leading, the checkmark trailing, the title centered.
struct FeatureTrackSheet: View {
	@Environment(\.server) private var server: NafynServer?
	@Environment(\.dismiss) private var dismiss

	/// Same limit as the server's (`FEATURED_TITLE_MAX`).
	private static let titleLimit = 120

	var onFeatured: (FeaturedTrack) -> Void

	@State private var title = ""
	@State private var query = ""
	@State private var tracks: [MediaRow] = []
	@State private var selected: MediaRow? = nil
	@State private var loadError: Error? = nil
	@State private var isLoaded = false
	@State private var photoItem: PhotosPickerItem? = nil
	@State private var bannerData: Data? = nil
	@State private var bannerImage: UIImage? = nil
	@State private var isSending = false
	@State private var myName = ""
	@State private var toast = ToastState()

	private var canSend: Bool {
		!self.isSending
			&& !NetworkMonitor.shared.isOffline
			&& self.selected != nil
			&& !self.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
	}

	var body: some View {
		NavigationStack {
			Form {
				Section {
					self.preview
						.listRowInsets(EdgeInsets())
				} footer: {
					Text("feature-track-note")
				}
				.sheetRows()

				Section {
					TextField(String(localized: "feature-track-title-placeholder"), text: self.$title, axis: .vertical)
						.lineLimit(1...3)
						.onChange(of: self.title) { _, value in
							if value.count > Self.titleLimit { self.title = String(value.prefix(Self.titleLimit)) }
						}
				} header: {
					Text("title")
				} footer: {
					Text(verbatim: "\(self.title.count)/\(Self.titleLimit)")
				}
				.sheetRows()

				Section {
					PhotosPicker(selection: self.$photoItem, matching: .images) {
						Label(self.bannerData == nil ? String(localized: "feature-track-add-banner") : String(localized: "feature-track-change-banner"), systemImage: "photo")
							.foregroundStyle(Color.primary)
					}
					.tint(Color.primary)

					if self.bannerData != nil {
						Button(role: .destructive) {
							self.photoItem = nil
							self.bannerData = nil
							self.bannerImage = nil
						} label: {
							Label(String(localized: "feature-track-remove-banner"), systemImage: "xmark.circle")
						}
						.tint(DTColor.dangerText)
					}
				} footer: {
					Text("feature-track-banner-hint")
				}
				.sheetRows()

				Section {
					if let loadError {
						// DESIGN.md "Error messages": where the tracks would have been listed
						Text(loadError.localizedDescription)
							.foregroundStyle(DTColor.textPrimary.opacity(0.7))
					} else if !self.isLoaded {
						ProgressView()
							.tint(DTColor.textPrimary)
							.frame(maxWidth: .infinity)
					} else if self.tracks.isEmpty {
						Text("feature-track-no-tracks")
							.foregroundStyle(DTColor.textPrimary.opacity(0.7))
					} else {
						ForEach(self.tracks, id: \.id) { track in
							self.trackRow(track)
						}
					}
				} header: {
					Text("feature-track-from-library")
				}
				.sheetRows()
			}
			.searchable(text: self.$query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: String(localized: "feature-track-search"))
			.scrollEdgeEffectStyle(.soft, for: .all)
			.navigationTitle(String(localized: "feature-track"))
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button {
						self.dismiss()
					} label: {
						Label(String(localized: "close"), systemImage: "xmark")
							.labelStyle(.iconOnly)
					}
					.tint(Color.primary)
				}
				ToolbarItem(placement: .confirmationAction) {
					Button {
						self.send()
					} label: {
						Label(String(localized: "feature-track-submit"), systemImage: "checkmark")
							.labelStyle(.iconOnly)
					}
					.disabled(!self.canSend)
					.tint(Color.accentColor)
				}
			}
			.task(id: self.query) {
				// debounced: a library search per pause in typing, not per keystroke
				if self.isLoaded { try? await Task.sleep(for: .milliseconds(300)) }
				guard !Task.isCancelled else { return }
				await self.loadTracks()
			}
			.task {
				guard let server, let me = try? await server.send(User.me) as NafynUser else { return }
				self.myName = me.displayName?.isEmpty == false ? me.displayName! : me.username
			}
			.onChange(of: self.photoItem) { _, item in
				guard let item else { return }
				Task {
					// the server takes PNG, JPEG or WebP: a HEIC photo is sent as JPEG
					guard let data = try? await item.loadTransferable(type: Data.self),
						  let image = UIImage(data: data),
						  let jpeg = image.jpegData(compressionQuality: 0.9) else { return }
					self.bannerData = jpeg
					self.bannerImage = image
				}
			}
			.toast(self.toast)
		}
		.sheetBackground()
		.presentationDetents([.large])
	}

	/// The banner as everyone will see it on Discover.
	private var preview: some View {
		ZStack(alignment: .topLeading) {
			Color.black
			if let bannerImage {
				Image(uiImage: bannerImage)
					.resizable()
					.scaledToFill()
			} else if let selected {
				CoverImage(url: selected.highResCoverURL, cornerRadius: 0, placeholder: .black)
					.scaleEffect(1.4)
					.blur(radius: 28)
			}
			LinearGradient(colors: [Color.black.opacity(0.62), Color.black.opacity(0.8)], startPoint: .top, endPoint: .bottom)

			VStack(alignment: .leading, spacing: 2) {
				Text(self.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? String(localized: "feature-track-title-placeholder") : self.title)
					.font(DTFont.serifItalic(22))
					.lineLimit(2)
				Text("\(String(localized: "featured-suggested-by")) \(self.myName)")
					.font(DTFont.serifItalic(17))
					.lineLimit(1)
					.opacity(0.9)
			}
			.foregroundStyle(Color.white)
			.padding(16)
		}
		.aspectRatio(3, contentMode: .fit)
		.clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
		.accessibilityHidden(true)
	}

	private func trackRow(_ track: MediaRow) -> some View {
		let isSelected = self.selected?.id == track.id
		return Button {
			self.selected = track
		} label: {
			HStack(spacing: 12) {
				CoverImage(url: track.highResCoverURL, cornerRadius: 6)
					.frame(width: 44, height: 44)
				VStack(alignment: .leading, spacing: 2) {
					Text(track.title)
						.foregroundStyle(DTColor.textPrimary)
						.lineLimit(1)
					Text(track.artistName)
						.font(DTFont.system(13))
						.foregroundStyle(DTColor.textPrimary.opacity(0.7))
						.lineLimit(1)
				}
				Spacer(minLength: 0)
				// the chosen row says so by a symbol too, never by colour alone
				if isSelected {
					Image(systemName: "checkmark")
						.foregroundStyle(DTColor.textPrimary)
				}
			}
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.accessibilityAddTraits(isSelected ? .isSelected : [])
	}

	private func loadTracks() async {
		guard let server else { return }
		do {
			let page: PaginatedResponse<MediaRow> = try await server.fetchLibraryPage(path: "/api/v1/library/tracks", page: 1, limit: 50, query: self.query.trimmingCharacters(in: .whitespaces), sort: .added)
			self.tracks = page.items
			self.loadError = nil
		} catch {
			self.loadError = error
		}
		self.isLoaded = true
	}

	private func send() {
		guard let server, let selected, self.canSend else { return }
		self.isSending = true
		Task {
			defer { self.isSending = false }
			do {
				let featured: FeaturedTrack = try await server.send(Featured.create(
					mediaId: selected.id,
					title: self.title.trimmingCharacters(in: .whitespacesAndNewlines),
					banner: self.bannerData
				))
				Haptics.success()
				self.onFeatured(featured)
				self.dismiss()
			} catch {
				// nothing on screen changes when it fails: a toast (DESIGN.md "Error messages")
				self.toast.failure(error)
			}
		}
	}
}
