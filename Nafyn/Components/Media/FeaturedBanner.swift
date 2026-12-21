// Made by Lumaa

import SwiftUI
import Safyn

/// The featured track at the top of Discover: the creator's banner (else the track's cover, blurred) behind a dark
/// scrim, its title, "Suggested by <name>" (never written by anyone), the track, a play button (it plays from the
/// Featured Tracks playlist, not a preview) and Request.
///
/// DESIGN.md has no section for it: built from `CoverImage`, an icon-only button (a circle) and a Filled button,
/// like the web's `FeaturedBanner.vue`. Text is always white: the scrim keeps it at AAA contrast on any image.
struct FeaturedBanner: View {
	@Environment(\.server) private var server: NafynServer?
	@Environment(\.horizontalSizeClass) private var sizeClass

	let featured: FeaturedTrack
	var onPlay: () -> Void

	@State private var requested: Bool
	@State private var isRequesting = false
	@State private var toast = ToastState()

	init(featured: FeaturedTrack, onPlay: @escaping () -> Void) {
		self.featured = featured
		self.onPlay = onPlay
		self._requested = State(initialValue: featured.requested)
	}

	private var isWide: Bool { self.sizeClass == .regular }
	private var coverSize: CGFloat { self.isWide ? 150 : 96 }

	private var suggesterName: String {
		self.featured.suggestedBy?.name ?? String(localized: "featured-deleted-user")
	}

	var body: some View {
		VStack(alignment: .leading, spacing: self.isWide ? 28 : 18) {
			self.header

			if self.isWide {
				HStack(alignment: .bottom, spacing: 20) {
					self.track
					Spacer(minLength: 12)
					self.actions
						.frame(maxWidth: 320)
				}
			} else {
				self.track
				self.actions
			}
		}
		.padding(self.isWide ? 30 : 18)
		.frame(maxWidth: .infinity, alignment: .leading)
		.background { self.backdrop }
		.clipShape(RoundedRectangle(cornerRadius: self.isWide ? 32 : 24, style: .continuous))
		.environment(\.colorScheme, .dark)
		.toast(self.toast)
		.onChange(of: self.featured) { _, next in self.requested = next.requested }
	}

	private var header: some View {
		VStack(alignment: .leading, spacing: 4) {
			Text(self.featured.title)
				.font(DTFont.serifItalic(self.isWide ? 30 : 24))
				.foregroundStyle(Color.white)
				.fixedSize(horizontal: false, vertical: true)

			HStack(spacing: 6) {
				Text("featured-suggested-by")
				if let who = self.featured.suggestedBy {
					if let avatar = self.server?.avatarURL(userId: who.id, version: who.avatar) {
						CoverImage(url: avatar, cornerRadius: 11)
							.frame(width: 22, height: 22)
							.clipShape(Circle())
							.accessibilityHidden(true)
					}
				}
				Text(verbatim: self.suggesterName)
					.lineLimit(1)
			}
			.font(DTFont.serifItalic(self.isWide ? 22 : 18))
			.foregroundStyle(Color.white.opacity(0.9))
			.accessibilityElement(children: .combine)
		}
	}

	private var track: some View {
		HStack(alignment: .bottom, spacing: 14) {
			// TODO: `CoverImage` is used whenever the banner is a cover art. But doesn't properly support non-square custom banners
			CoverImage(url: self.featured.media.highResCoverURL, cornerRadius: 16)
				.frame(width: self.coverSize, height: self.coverSize)
				.accessibilityHidden(true)

			VStack(alignment: .leading, spacing: 2) {
				Text(self.featured.media.title)
					.font(DTFont.serifItalic(self.isWide ? 34 : 26))
					.lineLimit(2)
				Text(self.featured.media.artistName)
					.font(DTFont.serifItalic(self.isWide ? 22 : 18))
					.lineLimit(1)
			}
			.foregroundStyle(Color.white)
			.padding(.bottom, 4)
		}
		.accessibilityElement(children: .combine)
	}

	private var actions: some View {
		HStack(spacing: 12) {
			// DESIGN.md "Icon-only buttons": a circle, the symbol at least 70% of its width, an accessible label
			Button(action: self.onPlay) {
				Image(systemName: "play.fill")
					.font(.system(size: 20, weight: .semibold))
					.frame(width: 48, height: 48)
					.contentShape(Circle())
			}
			.buttonStyle(.plain)
			.foregroundStyle(Color.white)
			.background(Color.black.opacity(0.35), in: Circle())
			.overlay(Circle().strokeBorder(Color.white, lineWidth: 1))
			.accessibilityLabel(String(localized: "featured-play-\(self.featured.media.title)"))

			if self.featured.requestable || self.featured.inLibrary {
				Button {
					self.request()
				} label: {
					Text(self.requestLabel)
						.lineLimit(1)
						.frame(maxWidth: .infinity)
				}
				.buttonStyle(.filled())
				.disabled(self.featured.inLibrary || self.requested || self.isRequesting)
			}
		}
	}

	private var requestLabel: String {
		if self.featured.inLibrary { return String(localized: "featured-in-library") }
		if self.requested { return String(localized: "featured-requested") }
		return String(localized: "request")
	}

	private var backdrop: some View {
		ZStack {
			Color.black
			if let banner = self.server?.featuredBannerURL(self.featured) {
				CoverImage(url: banner, cornerRadius: 0, placeholder: .black)
			} else {
				CoverImage(url: self.featured.media.highResCoverURL, cornerRadius: 0, placeholder: .black)
					.scaleEffect(1.4)
					.blur(radius: 36)
			}
			// the scrim keeps white text at AAA contrast on any banner
			LinearGradient(colors: [Color.black.opacity(0.62), Color.black.opacity(0.55), Color.black.opacity(0.82)], startPoint: .top, endPoint: .bottom)
		}
		.accessibilityHidden(true)
	}

	private func request() {
		guard let server, !self.isRequesting else { return }
		self.isRequesting = true
		Task {
			defer { self.isRequesting = false }
			do {
				_ = try await server.send(Request.create(id: self.featured.media.musicbrainzId, type: .track)) as NafynRequest
				self.requested = true
				RecommendationFeedback.shared.requested(recordingId: self.featured.media.musicbrainzId)
				self.toast.success(String(localized: "request-sent"))
				await PushManager.shared.requestAuthorizationIfNeeded()
			} catch {
				self.toast.failure(error)
			}
		}
	}
}
