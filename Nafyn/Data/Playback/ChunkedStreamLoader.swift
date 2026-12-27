// Made by Lumaa

import AVFoundation
import UniformTypeIdentifiers

/// Feeds a streamed track to `AVPlayer` in chunks of about ten seconds of audio, instead of one long request for the
/// whole file.
///
/// AVFoundation asks its resource loader for "everything from byte N" and reads as fast as the connection allows. That
/// is a full download of a song the listener may skip after five seconds, and one long-lived request that dies as a
/// whole when the network blinks. Here each request is answered by a series of short `Range` requests
/// (`chunkSeconds` of audio each, sized from the file's average bitrate), and the next chunk is only fetched while
/// the playhead is closer than `lookaheadSeconds` to the end of what was already delivered.
///
/// What was fetched stays on the device while the song is loaded (``StreamedBytes``): "Repeat One" starts the song over
/// without asking the server for it again.
///
/// The player is given a `nafyn-chunk://` URL (`wrapped(_:)`); this object turns it back into the real one.
final class ChunkedStreamLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
	static let scheme = "nafyn-chunk"

	/// Audio fetched per request.
	static let chunkSeconds: Double = 10
	/// How far ahead of the playhead data is delivered before the loader waits.
	static let lookaheadSeconds: Double = 40

	/// A chunk is tried again this many times, waiting `retryPause` x the try's number in between (0.8 + 1.6 + 2.4 +
	/// 3.2 s). A cellular handover or dropout lasts seconds: two quick retries gave up inside it and failed the song.
	private static let maxRetries = 4
	private static let retryPause = 800

	private struct ContentInfo {
		let length: Int
		let contentType: String
	}

	struct LoaderError: LocalizedError {
		let message: String
		var errorDescription: String? { self.message }
	}

	/// The queue AVFoundation calls the delegate on; set as the delegate's queue by `attach(to:)`.
	let queue = DispatchQueue(label: "fr.lumaa.Nafyn.chunkLoader")

	private let remoteURL: URL
	private let knownDuration: TimeInterval
	private let playhead: @Sendable () -> TimeInterval
	private let isStarved: @Sendable () -> Bool
	private let session: URLSession
	private let streamed = StreamedBytes()

	private let lock = NSLock()
	private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
	private var infoTask: Task<ContentInfo, Error>?

	/// - Parameters:
	///   - remoteURL: the real `Library.stream` URL (token included).
	///   - duration: the track's length, from its metadata, to turn bytes into seconds.
	///   - playhead: where the player is now, in seconds; read from the loader's own queues.
	///   - isStarved: whether the player is waiting for data before it plays on.
	init(remoteURL: URL, duration: TimeInterval, playhead: @escaping @Sendable () -> TimeInterval, isStarved: @escaping @Sendable () -> Bool) {
		self.remoteURL = remoteURL
		self.knownDuration = duration
		self.playhead = playhead
		self.isStarved = isStarved

		let configuration = URLSessionConfiguration.ephemeral
		configuration.timeoutIntervalForRequest = 20
		configuration.waitsForConnectivity = false
		configuration.httpMaximumConnectionsPerHost = 4
		self.session = URLSession(configuration: configuration)
		super.init()
	}

	deinit {
		self.cancelAll()
		self.session.invalidateAndCancel()
	}

	/// `url` under the loader's own scheme, which is what makes AVFoundation ask this delegate instead of the network.
	static func wrapped(_ url: URL) -> URL? {
		guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
		components.scheme = self.scheme
		return components.url
	}

	/// Makes `asset` read through this loader. The asset keeps only a weak reference: the caller holds the loader.
	func attach(to asset: AVURLAsset) {
		asset.resourceLoader.setDelegate(self, queue: self.queue)
	}

	/// Stops every request in flight (the track changed, or the player was torn down).
	func cancelAll() {
		self.lock.lock()
		let running = self.tasks.values
		self.tasks.removeAll()
		self.infoTask?.cancel()
		self.infoTask = nil
		self.lock.unlock()
		running.forEach { $0.cancel() }
	}

	// MARK: - AVAssetResourceLoaderDelegate

	func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
		guard loadingRequest.request.url?.scheme == Self.scheme else { return false }

		let key = ObjectIdentifier(loadingRequest)
		let task = Task { [weak self] in
			await self?.serve(loadingRequest)
			self?.forget(key)
		}
		self.lock.lock()
		self.tasks[key] = task
		self.lock.unlock()
		return true
	}

	func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
		let key = ObjectIdentifier(loadingRequest)
		self.lock.lock()
		let task = self.tasks.removeValue(forKey: key)
		self.lock.unlock()
		task?.cancel()
	}

	private func forget(_ key: ObjectIdentifier) {
		self.lock.lock()
		self.tasks.removeValue(forKey: key)
		self.lock.unlock()
	}

	// MARK: - Serving one request

	private func serve(_ request: AVAssetResourceLoadingRequest) async {
		do {
			let info = try await self.contentInfo()

			if let contentRequest = request.contentInformationRequest {
				contentRequest.contentType = info.contentType
				contentRequest.contentLength = Int64(info.length)
				contentRequest.isByteRangeAccessSupported = true
			}

			if let dataRequest = request.dataRequest {
				try await self.pump(dataRequest, of: request, info: info)
			}

			if !request.isCancelled, !request.isFinished {
				request.finishLoading()
			}
		} catch is CancellationError {
			// the player moved on (seek, next track): nothing to report
		} catch {
			if !request.isCancelled, !request.isFinished {
				request.finishLoading(with: error)
			}
		}
	}

	/// Answers a data request chunk after chunk, waiting between chunks while the player is far from needing more.
	private func pump(_ dataRequest: AVAssetResourceLoadingDataRequest, of request: AVAssetResourceLoadingRequest, info: ContentInfo) async throws {
		let start = Int(dataRequest.requestedOffset)
		var offset = Int(dataRequest.currentOffset)
		let end = dataRequest.requestsAllDataToEndOfResource
			? info.length
			: min(info.length, start + dataRequest.requestedLength)

		let bytesPerSecond = self.bytesPerSecond(length: info.length)
		let chunkBytes = min(max(Int(bytesPerSecond * Self.chunkSeconds), 64 * 1024), 8 * 1024 * 1024)
		let lookaheadBytes = Int(bytesPerSecond * Self.lookaheadSeconds)

		while offset < end {
			try Task.checkCancellation()
			if request.isCancelled { return }

			// Wait while the delivered data is far enough ahead of what is being played. The reference point is
			// never behind where this request began: right after a seek the playhead still reads the old position.
			// Never while the player is starved: it may want more than the lookahead before it plays on, and since
			// the playhead does not move meanwhile, holding data back would leave both waiting for each other.
			while !self.isStarved() {
				let playheadByte = Int(self.playhead() * bytesPerSecond)
				if offset - max(start, playheadByte) <= lookaheadBytes { break }
				try await Task.sleep(for: .milliseconds(400))
				try Task.checkCancellation()
				if request.isCancelled { return }
			}

			let last = min(offset + chunkBytes, end) - 1
			let data = try await self.fetch(from: offset, to: last)
			try Task.checkCancellation()
			if request.isCancelled { return }

			dataRequest.respond(with: data)
			offset += data.count
		}
	}

	private func bytesPerSecond(length: Int) -> Double {
		guard self.knownDuration > 1 else { return 32_000 }
		return max(Double(length) / self.knownDuration, 4_000)
	}

	// MARK: - Network

	/// The probe's task, started by whoever asks first; later callers share it.
	private func infoProbe() -> Task<ContentInfo, Error> {
		self.lock.withLock {
			if let existing = self.infoTask { return existing }
			let task = Task { [remoteURL = self.remoteURL, session = self.session] () throws -> ContentInfo in
				var request = URLRequest(url: remoteURL)
				request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
				let (_, response) = try await Self.retrying { try await session.data(for: request) }
				guard let http = response as? HTTPURLResponse else { throw LoaderError(message: "No response") }
				guard (200 ..< 300).contains(http.statusCode) else { throw Self.statusError(http.statusCode) }

				var length = 0
				if let range = http.value(forHTTPHeaderField: "Content-Range"), let total = range.split(separator: "/").last, let value = Int(total) {
					length = value
				} else if http.statusCode == 200, http.expectedContentLength > 0 {
					length = Int(http.expectedContentLength)
				}
				guard length > 0 else { throw LoaderError(message: "Unknown file size") }
				return ContentInfo(length: length, contentType: Self.uti(for: http.mimeType ?? ""))
			}
			self.infoTask = task
			return task
		}
	}

	/// A failed probe must not stay cached: the next request tries again.
	private func dropInfoProbe(_ task: Task<ContentInfo, Error>) {
		self.lock.withLock {
			if self.infoTask == task { self.infoTask = nil }
		}
	}

	private func contentInfo() async throws -> ContentInfo {
		let task = self.infoProbe()
		do {
			return try await task.value
		} catch {
			self.dropInfoProbe(task)
			throw error
		}
	}

	/// Bytes from `first`, up to `last`: the ones already streamed (which may stop short of `last`), else the server's.
	private func fetch(from first: Int, to last: Int) async throws -> Data {
		if let data = self.streamed.read(from: first, to: last) { return data }

		var request = URLRequest(url: self.remoteURL)
		request.setValue("bytes=\(first)-\(last)", forHTTPHeaderField: "Range")
		let session = self.session
		let (data, response) = try await Self.retrying { try await session.data(for: request) }
		guard let http = response as? HTTPURLResponse else { throw LoaderError(message: "No response") }
		// 200 would be the whole file sent back for a range: it cannot be used as the chunk that was asked for
		guard http.statusCode == 206 else { throw Self.statusError(http.statusCode) }
		guard !data.isEmpty else { throw LoaderError(message: "Empty chunk") }
		self.streamed.write(data, at: first)
		return data
	}

	/// Network blips and 5xx answers are retried a couple of times; everything else (401, 404...) is final.
	private static func retrying(_ work: () async throws -> (Data, URLResponse)) async throws -> (Data, URLResponse) {
		var attempt = 0
		while true {
			do {
				let result = try await work()
				if let http = result.1 as? HTTPURLResponse, http.statusCode >= 500, attempt < Self.maxRetries {
					attempt += 1
					try await Task.sleep(for: .milliseconds(Self.retryPause * attempt))
					continue
				}
				return result
			} catch is CancellationError {
				throw CancellationError()
			} catch let error as URLError where error.code == .cancelled {
				throw CancellationError()
			} catch {
				guard attempt < Self.maxRetries else { throw error }
				attempt += 1
				try await Task.sleep(for: .milliseconds(Self.retryPause * attempt))
			}
		}
	}

	private static func statusError(_ code: Int) -> LoaderError {
		LoaderError(message: code == 401 ? "Not authenticated" : "The server answered \(code)")
	}

	/// AVFoundation wants a UTI for what the loader serves, not a MIME type.
	private static func uti(for mimeType: String) -> String {
		switch mimeType.lowercased() {
			case "audio/mpeg", "audio/mp3": return "public.mp3"
			case "audio/flac", "audio/x-flac": return "org.xiph.flac"
			case "audio/mp4", "audio/x-m4a", "audio/m4a": return "com.apple.m4a-audio"
			case "audio/aac": return "public.aac-audio"
			case "video/quicktime": return "com.apple.quicktime-movie"
			case "audio/wav", "audio/x-wav": return "com.microsoft.waveform-audio"
			default: return UTType(mimeType: mimeType)?.identifier ?? "public.audio"
		}
	}
}
