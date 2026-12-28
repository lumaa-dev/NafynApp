// Made by Lumaa

import Foundation
import Safyn

/// What the player had when the app closed: the queue, the song in it and how far in it was. Kept in a file (a
/// queue of a whole library can be large for `UserDefaults`) and read back at launch, paused.
enum PlaybackStateStore {
	nonisolated struct Snapshot: Codable {
		var queue: [MediaRow]
		var currentIndex: Int
		var currentTime: TimeInterval
		/// The songs heard from the queue's source and what that source is, so a shuffle still leaves them out.
		var played: [String]? = nil
		var source: String? = nil
	}

	private static let queueLabel = "fr.lumaa.Nafyn.playbackState"
	private static let writer = DispatchQueue(label: queueLabel, qos: .utility)

	private static var fileURL: URL? {
		guard let base = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else { return nil }
		return base.appendingPathComponent("playback-state.json")
	}

	static func save(queue: [MediaRow], currentIndex: Int, currentTime: TimeInterval, played: [String], source: String?) {
		guard let url = self.fileURL, queue.indices.contains(currentIndex) else { return }
		let snapshot = Snapshot(queue: queue, currentIndex: currentIndex, currentTime: currentTime.isFinite ? currentTime : 0, played: played, source: source)
		// encoding and writing happen off the main thread: the queue can hold thousands of rows
		self.writer.async {
			guard let data = try? JSONEncoder().encode(snapshot) else { return }
			try? data.write(to: url, options: .atomic)
		}
	}

	static func load() -> Snapshot? {
		guard let url = self.fileURL, let data = try? Data(contentsOf: url) else { return nil }
		return try? JSONDecoder().decode(Snapshot.self, from: data)
	}

	static func clear() {
		guard let url = self.fileURL else { return }
		self.writer.async {
			try? FileManager.default.removeItem(at: url)
		}
	}
}
