// Made by Lumaa

import SwiftUI

/// A zero radius means edge to edge: no clip at all, so `backgroundExtensionEffect()` sees the raw image.
private struct CornerClip: ViewModifier {
	var radius: CGFloat

	@ViewBuilder
	func body(content: Content) -> some View {
		if self.radius > 0 {
			content.clipShape(RoundedRectangle(cornerRadius: self.radius))
		} else {
			content
		}
	}
}

private struct CoverTaskID: Equatable {
	var url: URL
	var epoch: Int
}

/// The `AsyncImage` + placeholder pattern shared by `MusicCard` and every detail/player screen.
///
/// Server cover paths (`/api/v1/art/...`, relative) are fetched through `CoverArtLoader`, which prepends the
/// session's server URL and sends its auth; every other URL (uploaded covers, playlist images, avatars,
/// artist photos) goes straight through `AsyncImage`.
struct CoverImage: View {
	var url: URL?
	var cornerRadius: CGFloat = 10.0

	/// A smaller version of the same cover, drawn from the loader's cache (never fetched) while `url` is not loaded
	/// yet: the large cover of Now Playing opens on the mini player's cover instead of a grey square, then sharpens.
	var fallbackURL: URL? = nil

	/// Shown while the cover loads, or when there is none.
	var placeholder: Color = DTColor.surfaceSelect

	/// The cover `loaded` was fetched for, so a stale image is never shown after `url` changes.
	@State private var loaded: (url: URL, image: UIImage)? = nil

	/// A skeleton (`redacted(reason: .placeholder)`, DESIGN.md "Skeleton loading") draws the cover's shape only and
	/// loads nothing.
	@Environment(\.redactionReasons) private var redactionReasons

	var body: some View {
		// read so the view is evaluated again once the loader is bound to the server
		let _ = CoverArtEpoch.shared.epoch
		Group {
			if self.redactionReasons.contains(.placeholder) {
				DTColor.surfaceSelect
			} else if let url {
				if CoverArtLoader.shared.isConfigured, CoverArtReference(url: url) != nil {
					self.served(url)
				} else {
					AsyncImage(url: url) { image in
						self.filling(image)
					} placeholder: {
						self.placeholder
					}
				}
			} else {
				self.placeholder
			}
		}
		.modifier(CornerClip(radius: self.cornerRadius))
	}

	/// The picture filling the frame it is given, whatever either's shape: cropped, never stretched (a playlist's image
	/// or a featured track's banner is rarely square). An overlay, so the picture's own size never decides the layout.
	private func filling(_ image: Image) -> some View {
		Color.clear
			.overlay {
				image
					.resizable()
					.scaledToFill()
			}
			.clipped()
			.contentShape(Rectangle())
	}

	@ViewBuilder
	private func served(_ url: URL) -> some View {
		// redrawn when this cover lands, whoever asked for it (`CoverSlots`): a row of an album's track list must not
		// depend on its own task to see the cover another row loaded
		let _ = CoverArtReference(url: url).map { CoverSlots.shared.generation(for: $0.cacheKey) }
		// The synchronous cache hit keeps an already-loaded cover from flashing its placeholder.
		let image = CoverArtLoader.shared.cachedImage(for: url)
			?? (self.loaded?.url == url ? self.loaded?.image : nil)
			?? self.fallbackURL.flatMap { CoverArtLoader.shared.cachedImage(for: $0) }

		Group {
			if let image {
				self.filling(Image(uiImage: image))
			} else {
				self.placeholder
			}
		}
		.task(id: CoverTaskID(url: url, epoch: CoverArtEpoch.shared.epoch)) {
			// Several views of the same cover loading it for the first time: another one may have finished
			// between this view's `body` (which drew the placeholder) and this task starting. The loader's cache
			// is not observable, so nothing would redraw this view, and it stayed grey until it left the screen
			// and came back (its `body` then found the cache). Put the image in state instead of just returning.
			if let cached = CoverArtLoader.shared.cachedImage(for: url) {
				if self.loaded?.url != url { self.loaded = (url, cached) }
				return
			}
			// A failed load (dropped connection, a busy server) is tried again a few times instead of leaving the
			// placeholder for good; only "the server has no cover" is final.
			for attempt in 0 ..< 4 {
				if let image = await CoverArtLoader.shared.image(for: url) {
					self.loaded = (url, image)
					return
				}
				if Task.isCancelled || CoverArtLoader.shared.isKnownMissing(url) { return }
				try? await Task.sleep(for: .seconds(1.5 * Double(attempt + 1)))
				if Task.isCancelled { return }
			}
		}
	}
}
