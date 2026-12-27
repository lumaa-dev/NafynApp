// Made by Lumaa

import Foundation

/// The position of a song another device plays, between that device's once-a-second reports.
///
/// Reports take a varying time to arrive, so each one says a slightly different "now": jumping to every one made the
/// slider and the lyrics stutter back and forth. Here the clock runs on its own, and a report that is only a little off
/// changes its speed for a moment instead of its position. A real jump - another song, a seek, play or pause - is
/// followed at once.
struct RemoteClock {
	/// A report further off than this is a seek, not the network.
	static let jumpThreshold: TimeInterval = 1
	/// How much faster or slower the clock runs while it catches up.
	static let slewRate = 0.1
	/// A report behind the clock is mostly one that travelled longer: only part of the difference is believed.
	private static let lateReportWeight = 0.25

	private var base: TimeInterval = 0
	private var baseAt = Date.distantPast
	private var isRunning = false
	private var correction: TimeInterval = 0

	func time(at now: Date) -> TimeInterval {
		guard self.isRunning else { return self.base }
		let elapsed = max(0, now.timeIntervalSince(self.baseAt))
		let slew = min(abs(self.correction), elapsed * Self.slewRate)
		return self.base + elapsed + (self.correction < 0 ? -slew : slew)
	}

	/// - Parameter jumped: the report is about something else than the last one (another song), however close it is.
	mutating func report(_ time: TimeInterval, isPlaying: Bool, jumped: Bool, at now: Date) {
		let estimate = self.time(at: now)
		let error = time - estimate
		if jumped || !isPlaying || !self.isRunning || abs(error) > Self.jumpThreshold {
			self.base = time
			self.correction = 0
		} else {
			self.base = estimate
			self.correction = error > 0 ? error : error * Self.lateReportWeight
		}
		self.baseAt = now
		self.isRunning = isPlaying
	}
}
