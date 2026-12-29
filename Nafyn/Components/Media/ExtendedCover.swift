// Made by Lumaa

import SwiftUI

extension View {
	/// `backgroundExtensionEffect()` for a picture that loads. When there is nothing at all to draw at first (an `AsyncImage`
	/// with a clear placeholder: Now Playing), the effect never notices the picture that comes later and extends nothing.
	/// The background, too faint to be seen, is what it needs.
	func extendedPicture() -> some View {
		self
			.background(Color.black.opacity(0.01))
			.backgroundExtensionEffect()
	}
}

/// A still cover in the place a vertical animated one takes (3:4, ``animatedCoverRatio``, edge to edge from the very top
/// of the screen): the cover itself stays a square, never cropped, starting right under the status bar, and
/// `backgroundExtensionEffect()` fills the rest - the status bar strip above it, and below it down to 3:4. The bottom
/// fades into what is behind.
struct ExtendedCover<Picture: View>: View {
	/// The status bar / Dynamic Island strip the cover starts under. A toolbar is not part of it: the cover runs beneath.
	var topInset: CGFloat
	/// The leading/trailing safe area the cover stays out of (only those two are used).
	var sideInsets = EdgeInsets()
	/// Fills the square it is given.
	@ViewBuilder var picture: () -> Picture

	var body: some View {
		Color.clear
			.aspectRatio(animatedCoverRatio, contentMode: .fit)
			.overlay {
				GeometryReader { proxy in
					let width = proxy.size.width - self.sideInsets.leading - self.sideInsets.trailing
					let side = max(0, min(width, proxy.size.height - self.topInset))
					let margin = max(0, (width - side) / 2)

					self.picture()
						.frame(width: side, height: side)
						.clipped()
						.extendedPicture()
						.safeAreaInset(edge: .top, spacing: 0) {
							Color.clear.frame(height: self.topInset)
						}
						.safeAreaInset(edge: .bottom, spacing: 0) {
							Color.clear.frame(height: max(0, proxy.size.height - self.topInset - side))
						}
						.safeAreaInset(edge: .leading, spacing: 0) {
							Color.clear.frame(width: self.sideInsets.leading + margin)
						}
						.safeAreaInset(edge: .trailing, spacing: 0) {
							Color.clear.frame(width: self.sideInsets.trailing + margin)
						}
				}
			}
			// the effect's copies are as large as the cover: only what is inside the frame is wanted
			.clipped()
			.tallCoverFade()
	}
}
