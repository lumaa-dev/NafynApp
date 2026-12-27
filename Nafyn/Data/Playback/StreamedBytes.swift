// Made by Lumaa

import Foundation

/// The bytes of one song that were already streamed, in a temporary file, so none of them is asked for twice: a song on
/// "Repeat One" is downloaded once, and going back in it is instant.
///
/// The file is as long as the song but sparse: `present` says which bytes were really written. It lives exactly as long
/// as the ``ChunkedStreamLoader`` of the song (a crash's leftovers are in the system's temporary folder, which it
/// empties itself). Nothing here ever fails the playback: without a file, every byte simply comes from the server.
final class StreamedBytes: @unchecked Sendable {
	private let lock = NSLock()
	private let url: URL
	private let handle: FileHandle?
	private var present = IndexSet()

	init() {
		self.url = FileManager.default.temporaryDirectory.appending(path: "nafyn-stream-\(UUID().uuidString)")
		FileManager.default.createFile(atPath: self.url.path(percentEncoded: false), contents: nil)
		self.handle = try? FileHandle(forUpdating: self.url)
	}

	deinit {
		try? self.handle?.close()
		try? FileManager.default.removeItem(at: self.url)
	}

	/// The bytes from `first` that are on the device, up to `last` (both included), or `nil` when `first` itself is not.
	func read(from first: Int, to last: Int) -> Data? {
		guard let handle, first >= 0, last >= first else { return nil }
		return self.lock.withLock {
			guard let range = self.present.rangeView(of: first ..< last + 1).first, range.lowerBound == first else { return nil }
			do {
				try handle.seek(toOffset: UInt64(first))
				guard let data = try handle.read(upToCount: range.count), data.count == range.count else { return nil }
				return data
			} catch {
				return nil
			}
		}
	}

	func write(_ data: Data, at offset: Int) {
		guard let handle, !data.isEmpty, offset >= 0 else { return }
		self.lock.withLock {
			do {
				try handle.seek(toOffset: UInt64(offset))
				try handle.write(contentsOf: data)
				self.present.insert(integersIn: offset ..< offset + data.count)
			} catch {
				// a full disk: these bytes are streamed again the next time
			}
		}
	}
}
