// Made by Lumaa

import AVFoundation
import Foundation
import Safyn
import UIKit

/// What an animated cover is asked for: the same four things that have a still one.
enum AnimatedCoverSource: Hashable {
	/// A track the user can play (`MediaRow.id`).
	case libraryTrack(id: String)
	/// An album of the user's library.
	case libraryAlbum(id: String)
	/// A MusicBrainz recording.
	case track(id: String)
	/// A MusicBrainz release-group.
	case album(id: String)

	fileprivate var endpoint: any NafynEndpoint {
		switch self {
			case .libraryTrack(let id): Library.animatedCover(id: id)
			case .libraryAlbum(let id): Library.albumAnimatedCover(id: id)
			case .track(let id): Track.animatedCover(tid: id)
			case .album(let id): Album.animatedCover(aid: id)
		}
	}
}

/// Asks the server which covers are animated and remembers the answers, "none" included, for as long as the app runs.
///
/// An animated cover is an extra over the still one, so nothing is ever reported: whatever goes wrong, the still
/// cover stays.
final class AnimatedCoverStore {
	static let shared = AnimatedCoverStore()

	private static let maxAnswers = 500

	private weak var server: NafynServer?
	private var answers: [AnimatedCoverSource: AnimatedCover?] = [:]
	private var inFlight: [AnimatedCoverSource: Task<AnimatedCover?, Never>] = [:]

	private init() {}

	/// Binds the store to the logged-in server. Called alongside `CoverArtLoader.configure(server:)`.
	func configure(server: NafynServer) {
		self.server = server
		self.answers = [:]
		self.inFlight = [:]
	}

	func cover(for source: AnimatedCoverSource) async -> AnimatedCover? {
		// loading nothing is what "Reduce Motion" is promised in the privacy notice
		guard !UIAccessibility.isReduceMotionEnabled, let server = self.server else { return nil }
		if let answer = self.answers[source] { return answer }
		if let task = self.inFlight[source] { return await task.value }

		let task = Task { () -> AnimatedCover? in
			do {
				let cover: AnimatedCover = try await server.send(source.endpoint)
				self.remember(cover, for: source, from: server)
				return cover
			} catch NafynError.server(statusCode: 404, _) {
				self.remember(nil, for: source, from: server)
			} catch {
				// unavailable for now: asked again the next time the cover is shown
			}
			return nil
		}
		self.inFlight[source] = task
		let cover = await task.value
		if self.inFlight[source] == task { self.inFlight[source] = nil }
		return cover
	}

	private func remember(_ cover: AnimatedCover?, for source: AnimatedCoverSource, from server: NafynServer) {
		// the account changed while the answer was on its way
		guard server === self.server else { return }
		if self.answers.count >= Self.maxAnswers { self.answers = [:] }
		self.answers[source] = .some(cover)
	}
}

/// Animated covers as files, for the system's Now Playing (Lock Screen, Control Center): it plays them outside the
/// app and takes a file, not a stream. Kept in the caches folder, the latest few only.
actor AnimatedCoverFiles {
	static let shared = AnimatedCoverFiles()

	private static let maxFiles = 12

	private var downloads: [URL: Task<URL, Error>] = [:]

	private var folder: URL {
		FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "AnimatedCovers", directoryHint: .isDirectory)
	}

	/// The video at `remote` as a local file, downloaded once.
	func file(for remote: URL) async throws -> URL {
		let local = self.folder.appending(path: remote.lastPathComponent)
		if FileManager.default.fileExists(atPath: local.path) {
			try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: local.path)
			return local
		}
		if let download = self.downloads[remote] { return try await download.value }

		let download = Task { try await self.download(remote, to: local) }
		self.downloads[remote] = download
		defer { self.downloads[remote] = nil }
		return try await download.value
	}

	/// The first frame of the video at `remote`: the still the system shows until the video plays, so that one turns
	/// into the other without a jump.
	func firstFrame(of remote: URL, fitting size: CGSize) async throws -> CGImage {
		let generator = AVAssetImageGenerator(asset: AVURLAsset(url: try await self.file(for: remote)))
		generator.appliesPreferredTrackTransform = true
		generator.maximumSize = size
		return try await generator.image(at: .zero).image
	}

	private func download(_ remote: URL, to local: URL) async throws -> URL {
		var request = URLRequest(url: remote)
		// about 10 MB of decoration: not in Low Data Mode
		request.allowsConstrainedNetworkAccess = false
		let (temporary, response) = try await URLSession.shared.download(for: request)
		guard (response as? HTTPURLResponse)?.statusCode == 200 else {
			try? FileManager.default.removeItem(at: temporary)
			throw URLError(.badServerResponse)
		}
		try FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
		try? FileManager.default.removeItem(at: local)
		try FileManager.default.moveItem(at: temporary, to: local)
		self.prune()
		return local
	}

	private func prune() {
		let files = (try? FileManager.default.contentsOfDirectory(at: self.folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
		guard files.count > Self.maxFiles else { return }
		let dated = files.map { file in
			(file: file, date: (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast)
		}
		for old in dated.sorted(by: { $0.date > $1.date }).dropFirst(Self.maxFiles) {
			try? FileManager.default.removeItem(at: old.file)
		}
	}
}
