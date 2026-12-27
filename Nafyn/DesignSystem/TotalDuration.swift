// Made by Lumaa

import Foundation

/// How long a whole album or playlist lasts, in hours, minutes and seconds ("1h 12m 5s", in the app's language).
enum TotalDuration {
	static func text(_ seconds: TimeInterval) -> String {
		Duration.seconds(max(0, seconds.rounded()))
			.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow))
	}

	/// "12 tracks · 48m 5s".
	static func summary(tracks: Int, seconds: TimeInterval?) -> String {
		let count = "\(tracks) " + String(localized: "tracks")
		guard let seconds, seconds > 0 else { return count }
		return "\(count) · \(self.text(seconds))"
	}
}
