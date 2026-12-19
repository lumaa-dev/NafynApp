// Made by Lumaa

import SwiftUI
import Safyn

/// The cover at both ends of the mini player's Portal morph.
///
/// Both ends have to be this exact type. When they differ, Portal only scales a snapshot of the departing view, so
/// the mini player's corner radius grew with it (10 pt at 44 pt became about 80 pt at full size). With one type the
/// cover is laid out at every size of the flight and keeps its radius.
struct MorphingCover: View {
	let url: URL?
	var fallbackURL: URL? = nil

	var body: some View {
		CoverImage(url: self.url, fallbackURL: self.fallbackURL)
	}
}
