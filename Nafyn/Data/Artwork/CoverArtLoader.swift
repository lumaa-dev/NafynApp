// Made by Lumaa

import Foundation
import UIKit
import Safyn

/// Loads covers from the server (`Library.coverArt`) and keeps what it loaded in memory. The covers Nafyn
/// hands out are relative paths, so the request is built from the current session's server URL and token.
///
/// Concurrent requests for one cover share a single fetch, the server's `504` ("not cached yet, the source
/// was too slow") is retried a few times as its docs ask, and a `404` ("there is no cover") is
/// remembered so a cover-less album isn't asked for again on every render. Fetching and image decoding both
/// happen off the main thread.
///
/// Not an actor on purpose: `CoverImage` needs a synchronous cache lookup in `body` so a cover that was
/// already loaded never flashes its placeholder.
final class CoverArtLoader: @unchecked Sendable {
	static let shared = CoverArtLoader()

	private static let maxAttempts = 4
	private static let retryDelay: Duration = .seconds(1.5)

	private let lock = NSLock()
	private var server: NafynServer?
	private var inFlight: [String: Task<Data?, Never>] = [:]
	private var missing: Set<String> = []

	private let dataCache = NSCache<NSString, NSData>()
	private let imageCache = NSCache<NSString, UIImage>()

	private init() {
		self.dataCache.totalCostLimit = 64 * 1024 * 1024
		self.imageCache.totalCostLimit = 96 * 1024 * 1024
	}

	/// Binds the loader to the logged-in server. Called alongside `PlayerEngine.configure(server:)`.
	func configure(server: NafynServer) {
		self.lock.lock()
		self.server = server
		// A cover that was missing a moment ago may exist on the new account's server.
		self.missing = []
		self.lock.unlock()
		// Covers asked for before the server was bound came back empty: tell the views to ask again.
		Task { @MainActor in CoverArtEpoch.shared.epoch += 1 }
	}

	/// Whether the server said there is no cover for `url` (a 404): asking again is pointless.
	func isKnownMissing(_ url: URL) -> Bool {
		guard let reference = CoverArtReference(url: url) else { return false }
		return self.lock.withLock { self.missing.contains(reference.cacheKey) }
	}

	/// Whether covers can be fetched through the server — `false` while logged out / on the offline library.
	var isConfigured: Bool {
		self.lock.lock()
		defer { self.lock.unlock() }
		return self.server != nil
	}

	/// The absolute URL of a cover a user uploaded for track `mediaId` (`Library.cover`), token in the query since
	/// `AsyncImage` can't send the Authorization header. `nil` while no server is bound.
	func uploadedCoverURL(mediaId: String) -> URL? {
		self.lock.lock()
		let server = self.server
		self.lock.unlock()
		guard let server else { return nil }

		let endpoint = Library.cover(id: mediaId, token: server.authToken)
		guard var components = URLComponents(url: server.instance.baseURL, resolvingAgainstBaseURL: false) else { return nil }
		components.path += endpoint.path
		if !endpoint.queries.isEmpty {
			components.queryItems = endpoint.queries
		}
		return components.url
	}

	// MARK: - Cache

	/// An already-decoded image, if this cover was loaded before. Synchronous and cheap.
	func cachedImage(for url: URL) -> UIImage? {
		guard let reference = CoverArtReference(url: url) else { return nil }
		return self.imageCache.object(forKey: reference.cacheKey as NSString)
	}

	// MARK: - Loading

	/// The decoded cover for `url`, or `nil` when it isn't a server cover path, the server has no cover,
	/// or it couldn't be fetched.
	func image(for url: URL) async -> UIImage? {
		guard let reference = CoverArtReference(url: url) else { return nil }
		let key = reference.cacheKey as NSString

		if let cached = self.imageCache.object(forKey: key) {
			return cached
		}
		guard let data = await self.data(for: reference) else { return nil }

		let image = await Task.detached(priority: .userInitiated) {
			UIImage(data: data)?.preparingForDisplay()
		}.value

		if let image {
			let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
			self.imageCache.setObject(image, forKey: key, cost: cost)
		}
		return image
	}

	/// The raw `image/jpeg` bytes for `url`, for consumers that want data rather than an image (Now Playing
	/// artwork, palette extraction). `nil` under the same conditions as `image(for:)`.
	func data(for url: URL) async -> Data? {
		guard let reference = CoverArtReference(url: url) else { return nil }
		return await self.data(for: reference)
	}

	/// The bytes behind any cover URL: a server cover path through this loader, any other URL (an uploaded
	/// cover, a photo) directly. For consumers that need data rather than a view.
	func contents(of url: URL) async -> Data? {
		if CoverArtReference(url: url) != nil {
			return await self.data(for: url)
		}
		return try? await URLSession.shared.data(from: url).0
	}

	private func data(for reference: CoverArtReference) async -> Data? {
		let key = reference.cacheKey

		if let cached = self.dataCache.object(forKey: key as NSString) {
			return cached as Data
		}

		let task: Task<Data?, Never>? = self.lock.withLock {
			if self.missing.contains(key) { return nil }
			if let existing = self.inFlight[key] { return existing }
			guard let server = self.server else { return nil }

			// Unstructured on purpose: a view scrolling away cancels *its* wait, not the shared fetch.
			let task = Task.detached(priority: .userInitiated) { [weak self] in
				await self?.fetch(reference, from: server)
			}
			self.inFlight[key] = task
			return task
		}
		return await task?.value
	}

	private func fetch(_ reference: CoverArtReference, from server: NafynServer) async -> Data? {
		let key = reference.cacheKey
		defer { self.lock.withLock { _ = self.inFlight.removeValue(forKey: key) } }

		for attempt in 1...Self.maxAttempts {
			do {
				let data = try await server.sendRaw(reference.endpoint)
				guard !data.isEmpty else { return nil }
				self.dataCache.setObject(data as NSData, forKey: key as NSString, cost: data.count)
				return data
			} catch NafynError.server(let statusCode, _) where statusCode == 404 {
				self.lock.withLock { _ = self.missing.insert(key) }
				return nil
			} catch NafynError.server(let statusCode, _) where (statusCode == 504 || statusCode == 502 || statusCode == 503 || statusCode == 429) && attempt < Self.maxAttempts {
				try? await Task.sleep(for: Self.retryDelay)
			} catch NafynError.server {
				// 401 / 403 / other: asking again right away changes nothing; the view tries again later
				return nil
			} catch {
				// the connection dropped or timed out - the usual cause of a cover that never appears
				guard attempt < Self.maxAttempts else { return nil }
				try? await Task.sleep(for: .seconds(0.6 * Double(attempt)))
			}
		}
		return nil
	}
}

/// Bumped each time the loader is bound to a server, so covers that were requested before it could answer are
/// requested again (`CoverImage` reads it as part of its task identity).
@MainActor
@Observable
final class CoverArtEpoch {
	static let shared = CoverArtEpoch()
	var epoch = 0
	private init() {}
}
