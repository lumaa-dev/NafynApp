// Made by Lumaa

import Foundation
import AVFoundation
import OSLog
import MediaPlayer
#if canImport(NowPlaying)
import NowPlaying
#endif
import Safyn

/// The kind of media a fresh `play(_:queue:recordContext:)` call should record as recently-played.
/// Internal `next()`/`prev()` calls pass no context, since they're continuing an existing session
/// rather than starting a new "play this" action.
struct RecordContext {
	let type: RecentEntryKind
	let refId: String
}

extension RecordContext {
	/// The `Insights` play-event source matching this record context.
	var playEventSource: PlayEventSource {
		switch self.type {
			case .track:
				return .track
			case .album:
				return .album
			case .playlist:
				return .playlist
		}
	}
}

enum RepeatMode {
	case off
	case queue
	case track

	/// Cycles off → queue → track → off, for a single toggle button.
	var next: RepeatMode {
		switch self {
			case .off: .queue
			case .queue: .track
			case .track: .off
		}
	}

	/// The Nafyn Unity wire value for this mode, as the web player names it (`"off" | "queue" | "track"`),
	/// used when publishing/receiving `UnityPlaybackState.repeatMode`/`UnityCommand.setRepeat`.
	var wireValue: String {
		switch self {
			case .off: "off"
			case .queue: "queue"
			case .track: "track"
		}
	}

	/// Also reads the `"all"`/`"one"` spelling Safyn's docs mention, in case a device sends it.
	init(wireValue: String) {
		switch wireValue {
			case "queue", "all": self = .queue
			case "track", "one": self = .track
			default: self = .off
		}
	}
}

/// Global singleton audio engine, mirroring the web app's `usePlayer.ts`: one shared player that
/// survives navigation, streams via HTTP Range requests against `Library.stream`, and integrates with
/// the lock screen / Control Center.
///
/// Two integration paths coexist, chosen once at `configure(server:)` and never mixed:
/// - iOS/tvOS/watchOS/visionOS 27+: the new `NowPlaying` framework (`MediaSession`), which observes
///   this class's `content`/`playbackSnapshot`/`commands` automatically — no manual push needed.
/// - Earlier OS versions: the classic `MPRemoteCommandCenter.shared()`/`MPNowPlayingInfoCenter.default()`
///   singletons, updated manually from `updateNowPlayingInfo()`.
@Observable
final class PlayerEngine: NSObject {
	static let shared = PlayerEngine()

	/// Stable identifier for the app's one Now Playing session (`MediaSessionRepresentable`'s
	/// `Identifiable` requirement on iOS 27+; unused, but harmless, on earlier OS versions).
	let id = "fr.lumaa.Nafyn.player"

	private(set) var queue: [MediaRow] = [] {
		didSet {
			self.queueRevision &+= 1
			self.schedulePersist()
		}
	}

	/// Bumped on every change to `queue`, so Nafyn Unity can re-encode the queue only when it changed.
	@ObservationIgnored private(set) var queueRevision = 0
	private(set) var currentIndex: Int = -1 {
		didSet { self.schedulePersist() }
	}
	private(set) var isPlaying = false
	private(set) var currentTime: TimeInterval = 0
	private(set) var duration: TimeInterval = 0
	private(set) var lastError: String? = nil
	var isExpanded = false
	/// Repeat and shuffle are the listener's own settings: kept on this device (`UserDefaults`), so they are still on
	/// after the app is closed. Never synced to another device or account.
	var repeatMode: RepeatMode = RepeatMode(wireValue: UserDefaults.standard.string(forKey: PlayerEngine.repeatDefaultsKey) ?? "off") {
		didSet {
			UserDefaults.standard.set(self.repeatMode.wireValue, forKey: Self.repeatDefaultsKey)
			self.mirrorRepeatShuffleToRemoteCommands()
			UnityEngine.shared.playerDidChange()
		}
	}
	private(set) var shuffleEnabled = UserDefaults.standard.bool(forKey: PlayerEngine.shuffleDefaultsKey) {
		didSet { UserDefaults.standard.set(self.shuffleEnabled, forKey: Self.shuffleDefaultsKey) }
	}
	private static let repeatDefaultsKey = "player.repeatMode"
	private static let shuffleDefaultsKey = "player.shuffleEnabled"

	/// The songs played before the current one, oldest first, capped to ``Self/historyLimit``. Shown in the Queue
	/// panel (DESIGN.md "Queue Panel"): it never holds the current song nor a song twice in a row, so repeating a
	/// track (Repeat One) adds it once, and it is in memory only (gone when the app is closed).
	private(set) var history: [MediaRow] = []
	static let historyLimit = 50

	/// The song loaded last, which is the one that enters ``history`` when a different one takes over.
	@ObservationIgnored private var lastStartedTrack: MediaRow? = nil

	private(set) var volume: Double = 1
	private(set) var isMuted = false

	/// Queue indices in shuffled playback order: the songs already heard, then the current one, then what is left.
	/// Only consulted by `next()`/`prev()` while `shuffleEnabled` is `true`. Drawn when shuffle is turned on or a
	/// queue is started; queue edits adjust it in place, so they never bring a heard song back.
	private var shuffledOrder: [Int] = []

	/// The songs heard from the current source (the album, playlist or list the queue was started from), oldest
	/// first: a shuffle of that source leaves them out. Unrelated to ``history``, which spans every source.
	@ObservationIgnored private var playedIds: [String] = []
	/// What ``playedIds`` belongs to: the record context's key, or else the set of songs that were started.
	@ObservationIgnored private var sourceKey: String? = nil
	@ObservationIgnored private var sourceIds: Set<String> = []

	var currentTrack: MediaRow? {
		self.queue.indices.contains(self.currentIndex) ? self.queue[self.currentIndex] : nil
	}

	/// Indices into ``queue`` of what plays after the current song, in playing order (index `0` of this array is the
	/// next song). Never the current song nor an earlier one: those are the history's.
	var upcomingIndices: [Int] {
		if self.shuffleEnabled {
			guard let position = self.shuffledOrder.firstIndex(of: self.currentIndex) else { return [] }
			return Array(self.shuffledOrder.dropFirst(position + 1))
		}
		let start = self.currentIndex + 1
		return start < self.queue.count ? Array(start ..< self.queue.count) : []
	}

	/// Plays a song of the ``history`` right now, keeping it out of the way of what was queued: it takes the next
	/// spot in the queue and is started, so the queue carries on from where it was afterwards.
	func playFromHistory(_ track: MediaRow) {
		guard self.queue.indices.contains(self.currentIndex) else {
			self.play(track)
			return
		}
		self.insertNext([track])
		self.playQueueIndex(self.currentIndex + 1)
	}

	private func recordHistory(startingWith track: MediaRow) {
		defer { self.lastStartedTrack = track }
		guard let previous = self.lastStartedTrack, previous.id != track.id else { return }
		self.appendToHistory(previous)
	}

	private func appendToHistory(_ track: MediaRow) {
		// "Listening history" confirmed off (Settings → Privacy) means no history here either
		guard PlayTracker.shared.settings?.historyEnabled ?? true else {
			self.history = []
			return
		}
		guard self.history.last?.id != track.id else { return }
		self.history.append(track)
		if self.history.count > Self.historyLimit {
			self.history.removeFirst(self.history.count - Self.historyLimit)
		}
	}

	private var player: AVPlayer?
	/// Feeds the current remote track to the player ten seconds at a time (nil for a file on disk).
	@ObservationIgnored private var chunkLoader: ChunkedStreamLoader?
	/// The tries made at starting the current song: 0 chunked, 1 chunked again, 2 plain URL. See `recoverStalledItem()`.
	@ObservationIgnored private var startAttempt = 0
	@ObservationIgnored private var watchdog: Timer?
	/// Seconds the player has been unable to play while it is meant to.
	@ObservationIgnored private var stuckSeconds = 0
	/// A restored song loaded paused: the listen is only reported to the play tracker when it really starts.
	@ObservationIgnored private var awaitingFirstPlay = false
	@ObservationIgnored private var persistTask: Task<Void, Never>?
	@ObservationIgnored private var lastTimePersist = Date.distantPast
	@ObservationIgnored private var didRestorePlayback = false
	private var didConfigureRemoteCommands = false
	private weak var server: NafynServer?
	private var timeObserver: Any?

	/// Seeks that haven't completed yet; while any are pending the time observer must not overwrite `currentTime`.
	@ObservationIgnored private var pendingSeeks = 0
	/// Bumped whenever the item changes, so a seek of the previous item can't touch the counter of the new one.
	@ObservationIgnored private var seekGeneration = 0
	private var artworkCache: [String: MPMediaItemArtwork] = [:]
	/// The animated cover of the current song, for the system's Now Playing. Observed through `content`.
	private var animatedCover: AnimatedCover?
	/// The album `animatedCover` belongs to: the next song of the same album keeps it while its own is looked up.
	@ObservationIgnored private var animatedCoverAlbum: String?
	private var itemObservers: [any NSObjectProtocol] = []
	private var interruptionObservers: [NotificationCenter.ObservationToken] = []
	@ObservationIgnored private var mediaServicesObserver: (any NSObjectProtocol)?

	/// Tracks whether the playback audio session is currently active, so `activateAudioSession()` only
	/// calls into `AVAudioSession` when there's actually a state change to make. Calling `activate(options:
	/// completionHandler:)`/`setActive(true)` again while already active is a harmless no-op as far as
	/// playback goes, but each call re-registers a completion handler with CoreAudio's session-core HAL
	/// dispatch table, and that's what was spamming the console with "cannot add handler to 0 from 0 -
	/// dropping" on every play/pause/resume.
	private var isAudioSessionActive = false

	private nonisolated static let logger = Logger(subsystem: "fr.lumaa.Nafyn", category: "Playback")

	/// Type-erased storage for `MediaSession<PlayerEngine>` (iOS 27+ only) — the concrete generic type
	/// can't be named in a stored property that must also compile on older OS versions, since
	/// `PlayerEngine`'s conformance to `MediaSessionRepresentable` is itself `@available`-gated below.
	private var mediaSessionBox: Any? = nil

	/// Where the current queue was started from, reported with every play event sent to `Insights`.
	private var playSource: PlayEventSource = .library

	/// The playlist the current queue was started from, if any, for the same reason.
	private var playPlaylistId: String? = nil

	private override init() {
		super.init()
	}

	func configure(server: NafynServer) {
		self.server = server

		self.activateAudioSession()
		self.observeAudioInterruptions()

		if #available(iOS 27.0, tvOS 27.0, watchOS 27.0, visionOS 27.0, *) {
			self.setupMediaSession()
		} else {
			self.setupRemoteCommandCenter()
		}

		self.restorePersistedPlayback()
	}

	// MARK: - Audio session

	/// Activates the playback audio session, and re-activates it after anything that may have torn it
	/// down (an interruption, a route loss).
	///
	/// A paused app whose audio session is inactive is not a Now Playing app as far as iOS is concerned,
	/// and the system drops its Now Playing entry — so the session is activated on every resume rather
	/// than only once at launch, and it is never deactivated on pause.
	///
	/// `force` skips the "already active" shortcut: every explicit start (a new song, a resume, a recovery) forces
	/// it, because that flag is only a belief. It used to be set before the activation ran and never undone when
	/// the activation failed (an interruption that was not followed by a clean resume, the media services being
	/// reset), after which every play, resume and recovery skipped the activation for good: the player showed
	/// "playing" in silence and nothing - another song, a seek - could start it again until the app was restarted.
	private func activateAudioSession(force: Bool = false) {
		#if canImport(UIKit) || canImport(AVFAudio)
		guard force || !self.isAudioSessionActive else { return }
		self.isAudioSessionActive = true

		// `setCategory`/`setActive` can block for disk/IPC work under the hood; SessionCore warns if
		// they're called on the main thread while the session is active, so they run off it here.
		Task.detached(priority: .userInitiated) { [weak self] in
			let audioSession = AVAudioSession.sharedInstance()
			do {
				try audioSession.setCategory(.playback, mode: .default)
			} catch {
				Self.logger.error("Setting the audio session category failed: \(error.localizedDescription, privacy: .public)")
			}
			if #available(iOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *) {
				audioSession.activate { success, error in
					guard !success else { return }
					Self.logger.error("Activating the audio session failed: \(error?.localizedDescription ?? "no error", privacy: .public)")
					Task { @MainActor [weak self] in self?.isAudioSessionActive = false }
				}
			} else {
				do {
					try audioSession.setActive(true)
				} catch {
					Self.logger.error("Activating the audio session failed: \(error.localizedDescription, privacy: .public)")
					await MainActor.run { [weak self] in self?.isAudioSessionActive = false }
				}
			}
		}
		#endif
	}

	/// Keeps the Now Playing entry alive across interruptions (a call, another app taking the session).
	///
	/// An interruption pauses playback without any of this class's own pause paths running, so without
	/// this the reported state stays "playing" while nothing plays, and the entry is dropped when the
	/// interruption ends and the session isn't re-activated.
	private func observeAudioInterruptions() {
		#if canImport(AVFAudio)
		guard self.interruptionObservers.isEmpty else { return }

		let session = AVAudioSession.sharedInstance()

		// The system has already paused the player by the time this fires; mirror that so the Now
		// Playing entry shows a paused — not a stale playing — state.
		let inactiveToken = NotificationCenter.default.addObserver(
			of: session,
			for: AVAudioSession.DidBecomeInactiveMessage.self
		) { [weak self] _ in
			guard let self else { return }
			self.isAudioSessionActive = false
			guard self.isPlaying else { return }
			self.isPlaying = false
			PlayTracker.shared.paused()
			self.updateNowPlayingInfo()
		}

		let resumptionToken = NotificationCenter.default.addObserver(
			of: session,
			for: AVAudioSession.ResumptionRecommendationMessage.self
		) { [weak self] message in
			guard let self, message.recommendation == .shouldResume else { return }
			self.activateAudioSession(force: true)
			self.updateNowPlayingInfo()
			self.reassertNowPlayingSession()
		}

		// The system rebuilt its audio services (it happens): the session it had is gone, and so are the player's
		// render objects. Nothing says "inactive" then, so the next start would believe the old session is live.
		let resetToken = NotificationCenter.default.addObserver(
			forName: AVAudioSession.mediaServicesWereResetNotification,
			object: nil,
			queue: .main
		) { [weak self] _ in
			guard let self else { return }
			Self.logger.error("The media services were reset: reloading the current song")
			self.isAudioSessionActive = false
			self.activateAudioSession(force: true)
			if self.currentTrack != nil {
				self.startCurrentItem(autoplay: self.isPlaying, startAt: self.currentTime, attempt: self.startAttempt)
			}
		}
		self.mediaServicesObserver = resetToken

		self.interruptionObservers = [inactiveToken, resumptionToken]
		#endif
	}

	// MARK: - Playback control

	/// - Parameter shuffled: `queue` is a freshly shuffled source ("Shuffle"): the songs already heard from it go
	///   behind the current one, and playback starts on one that was not (`track` is ignored).
	func play(_ track: MediaRow, queue: [MediaRow]? = nil, recordContext: RecordContext? = nil, shuffled: Bool = false) {
		let source = queue ?? [track]
		let key = recordContext.map { "\($0.type.rawValue):\($0.refId)" }
		let ids = Set(source.map(\.id))
		let isSameSource = key == nil ? self.sourceKey == nil && ids == self.sourceIds : key == self.sourceKey
		if !isSameSource {
			self.playedIds = []
		}
		self.sourceKey = key
		self.sourceIds = ids

		if shuffled, let queue, !queue.isEmpty {
			self.startShuffledQueue(queue)
		} else if let queue, let index = queue.firstIndex(where: { $0.id == track.id }) {
			self.queue = queue
			self.currentIndex = index
		} else {
			self.queue = [track]
			self.currentIndex = 0
		}

		self.playSource = recordContext.map(\.playEventSource) ?? .library
		self.playPlaylistId = recordContext.flatMap { $0.type == .playlist ? $0.refId : nil }

		if self.shuffleEnabled {
			self.reshuffle()
		}

		self.startCurrentItem()

		if let recordContext {
			self.recordRecentlyPlayed(recordContext)
		}
	}

	func togglePlay() {
		guard let player else { return }
		if self.isPlaying {
			player.pause()
			self.isPlaying = false
			PlayTracker.shared.paused()
			self.persistNow()
		} else {
			// Resuming from a long pause can find the session deactivated (an interruption, another app
			// having taken it); activating first means `play()` isn't silently dropped.
			self.activateAudioSession(force: true)
			// A song that failed to load (the network went away mid-song, recovery gave up) is not resumed by
			// `play()`: it stays failed. Load it again where it stopped.
			if self.lastError != nil || player.currentItem == nil || player.currentItem?.status == .failed {
				Self.logger.notice("Resuming a failed song: loading it again at \(self.currentTime, privacy: .public) s")
				self.startCurrentItem(autoplay: true, startAt: self.currentTime)
				UnityEngine.shared.playerDidChange()
				return
			}
			player.play()
			self.isPlaying = true
			if self.awaitingFirstPlay, let track = self.currentTrack {
				self.awaitingFirstPlay = false
				PlayTracker.shared.began(track: track, source: self.playSource, playlistId: self.playPlaylistId)
			} else {
				PlayTracker.shared.resumed()
			}
			self.startWatchdog()
		}
		self.updateNowPlayingInfo()
		self.reassertNowPlayingSession()
		UnityEngine.shared.playerDidChange()
	}

	func next() {
		guard !self.queue.isEmpty else { return }

		if self.shuffleEnabled {
			guard let position = self.shuffledOrder.firstIndex(of: self.currentIndex) else { return }
			if position + 1 < self.shuffledOrder.count {
				self.currentIndex = self.shuffledOrder[position + 1]
			} else if self.repeatMode == .queue {
				self.playedIds = []
				self.currentIndex = self.shuffledOrder[0]
			} else {
				self.stop()
				return
			}
			self.startCurrentItem()
			return
		}

		if self.currentIndex + 1 < self.queue.count {
			self.currentIndex += 1
		} else if self.repeatMode == .queue {
			self.playedIds = []
			self.currentIndex = 0
		} else {
			self.stop()
			return
		}
		self.startCurrentItem()
	}

	func prev() {
		guard !self.queue.isEmpty else { return }

		if self.currentTime > 3 {
			self.seek(to: 0)
			return
		}

		if self.shuffleEnabled {
			guard let position = self.shuffledOrder.firstIndex(of: self.currentIndex) else { return }
			if position - 1 >= 0 {
				self.currentIndex = self.shuffledOrder[position - 1]
				self.startCurrentItem()
			} else {
				self.seek(to: 0)
			}
			return
		}

		if self.currentIndex - 1 >= 0 {
			self.currentIndex -= 1
			self.startCurrentItem()
		} else {
			self.seek(to: 0)
		}
	}

	/// Toggles shuffle, recomputing `shuffledOrder` when turning it on.
	func toggleShuffle() {
		self.shuffleEnabled.toggle()
		if self.shuffleEnabled {
			self.reshuffle()
		}
		self.mirrorRepeatShuffleToRemoteCommands()
		UnityEngine.shared.playerDidChange()
	}

	/// Reorders what plays after the current song, once, at random (the "Shuffle" of a Nafyn Unity web player).
	/// Songs already heard from this source (and second copies) are not shuffled back in: they go behind the
	/// current song. The history stays as it is.
	func shuffleUpcoming() {
		guard self.queue.indices.contains(self.currentIndex) else { return }
		let current = self.queue[self.currentIndex]
		var seen = Set(self.playedIds)
		seen.insert(current.id)
		var fresh: [MediaRow] = []
		var stale: [MediaRow] = []
		for track in self.queue[(self.currentIndex + 1)...] {
			if seen.insert(track.id).inserted {
				fresh.append(track)
			} else {
				stale.append(track)
			}
		}
		guard !fresh.isEmpty || !stale.isEmpty else { return }
		fresh.shuffle()
		let behind = Array(self.queue[..<self.currentIndex]) + stale
		self.queue = behind + [current] + fresh
		self.currentIndex = behind.count
		if self.shuffleEnabled {
			self.reshuffle()
		}
		UnityEngine.shared.playerDidChange()
	}

	/// The queue of a "Shuffle": `tracks` (already in random order) with each song once, the heard ones first, in the
	/// order they were heard, and the current song on the first one left. Once all were heard, it starts over.
	private func startShuffledQueue(_ tracks: [MediaRow]) {
		var byId: [String: MediaRow] = [:]
		var unique: [MediaRow] = []
		for track in tracks where byId[track.id] == nil {
			byId[track.id] = track
			unique.append(track)
		}
		var heard = self.playedIds.compactMap { byId[$0] }
		let heardIds = Set(heard.map(\.id))
		var rest = unique.filter { !heardIds.contains($0.id) }
		if rest.isEmpty {
			self.playedIds = []
			heard = []
			rest = unique
		}
		self.queue = heard + rest
		self.currentIndex = heard.count
	}

	/// Draws the shuffled order: what was heard (and second copies of a song) behind the current song, which stays
	/// put so enabling shuffle never jumps playback, then the rest at random.
	private func reshuffle() {
		guard !self.queue.isEmpty else { self.shuffledOrder = []; return }
		let current = self.currentTrack?.id
		let heardIds = Set(self.playedIds)
		var seen = heardIds
		if let current { seen.insert(current) }

		var upcoming: [Int] = []
		var copies: [Int] = []
		for index in self.queue.indices where index != self.currentIndex && !heardIds.contains(self.queue[index].id) {
			if seen.insert(self.queue[index].id).inserted {
				upcoming.append(index)
			} else {
				copies.append(index)
			}
		}
		upcoming.shuffle()

		// in the order they were heard, so Previous walks back through them
		let heard = self.playedIds.filter { $0 != current }.flatMap { id in
			self.queue.indices.filter { $0 != self.currentIndex && self.queue[$0].id == id }
		}
		let currentSlot = self.queue.indices.contains(self.currentIndex) ? [self.currentIndex] : []
		// other copies of the current song once it counts as heard (before that they are among `copies`)
		let currentCopies = self.queue.indices.filter { $0 != self.currentIndex && self.queue[$0].id == current && heardIds.contains(self.queue[$0].id) }
		self.shuffledOrder = copies + currentCopies + heard + currentSlot + upcoming
	}

	/// Reorders the queue, keeping the currently-playing track's identity (not its index) as the source of
	/// truth for `currentIndex` afterward — correct for any move, single or multi-item, without needing to
	/// track index shifts by hand. `Array.move(fromOffsets:toOffset:)` lives in SwiftUI, which this pure
	/// data-layer file deliberately doesn't import, so the same semantics are reimplemented manually here.
	func moveInQueue(from source: IndexSet, to destination: Int) {
		let playingId = self.currentTrack?.id

		// where each entry ends up, to carry the shuffled order over
		var slots = Array(self.queue.indices)
		let movedSlots = source.map { slots[$0] }
		for index in source.sorted(by: >) {
			slots.remove(at: index)
		}
		slots.insert(contentsOf: movedSlots, at: destination - source.filter { $0 < destination }.count)
		let newIndices = Dictionary(uniqueKeysWithValues: slots.enumerated().map { ($0.element, $0.offset) })

		let itemsToMove = source.map { self.queue[$0] }
		for index in source.sorted(by: >) {
			self.queue.remove(at: index)
		}
		let adjustedDestination = destination - source.filter { $0 < destination }.count
		self.queue.insert(contentsOf: itemsToMove, at: adjustedDestination)

		if let playingId, let newIndex = self.queue.firstIndex(where: { $0.id == playingId }) {
			self.currentIndex = newIndex
		}
		self.shuffledOrder = self.shuffledOrder.compactMap { newIndices[$0] }
		UnityEngine.shared.playerDidChange()
	}

	func seek(to time: TimeInterval) {
		if let player {
			// the periodic observer reports the pre-seek position until the seek lands, which would drag
			// `currentTime` (and what Nafyn Unity publishes) back for a moment
			self.pendingSeeks += 1
			let generation = self.seekGeneration
			let target = CMTime(seconds: time, preferredTimescale: 600)
			// Zero tolerance: the default lets AVPlayer land on the nearest "cheap" frame of a streamed file,
			// seconds away from `time`, while `currentTime` (and so the lyrics) already says `time`.
			player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
				DispatchQueue.main.async {
					guard let self, generation == self.seekGeneration else { return }
					self.pendingSeeks = max(self.pendingSeeks - 1, 0)
					if self.pendingSeeks == 0 {
						let actual = player.currentTime().seconds
						self.currentTime = actual.isFinite ? actual : time
						self.updateNowPlayingInfo()
						UnityEngine.shared.playerDidChange()
					}
				}
			}
		}
		self.currentTime = time
		self.updateNowPlayingInfo()
		UnityEngine.shared.playerDidChange()
	}

	func removeFromQueue(at index: Int) {
		guard self.queue.indices.contains(index) else { return }
		// removing the current song while shuffled moves on in the shuffled order, not to the next row
		var following: Int? = nil
		if self.shuffleEnabled, index == self.currentIndex, let position = self.shuffledOrder.firstIndex(of: index), position + 1 < self.shuffledOrder.count {
			following = self.shuffledOrder[position + 1]
		}
		self.queue.remove(at: index)
		self.shuffledOrder = self.shuffledOrder.filter { $0 != index }.map { $0 > index ? $0 - 1 : $0 }

		if index < self.currentIndex {
			self.currentIndex -= 1
		} else if index == self.currentIndex {
			if let following {
				self.currentIndex = following > index ? following - 1 : following
				self.startCurrentItem()
			} else if !self.shuffleEnabled, self.queue.indices.contains(index) {
				self.startCurrentItem()
			} else {
				self.stop()
				return
			}
		}

		UnityEngine.shared.playerDidChange()
	}

	/// Appends a track to the end of the queue, e.g. from a Nafyn Unity `addToQueue` remote command.
	func appendToQueue(_ track: MediaRow) {
		self.playedIds.removeAll { $0 == track.id } // asked for again
		self.queue.append(track)
		if self.shuffleEnabled {
			// somewhere among what is left to play
			let first = (self.shuffledOrder.firstIndex(of: self.currentIndex) ?? -1) + 1
			self.shuffledOrder.insert(self.queue.count - 1, at: Int.random(in: first ... self.shuffledOrder.count))
		}
		UnityEngine.shared.playerDidChange()
	}

	/// Queues `tracks` right after the current one ("Play Next"), without interrupting what is playing.
	func insertNext(_ tracks: [MediaRow]) {
		guard !tracks.isEmpty else { return }
		let position = self.queue.indices.contains(self.currentIndex) ? self.currentIndex + 1 : self.queue.count
		let added = Set(tracks.map(\.id))
		self.playedIds.removeAll { added.contains($0) } // asked for again
		self.queue.insert(contentsOf: tracks, at: position)
		self.shuffledOrder = self.shuffledOrder.map { $0 >= position ? $0 + tracks.count : $0 }
		if self.shuffleEnabled {
			// right after the current song in playing order too
			let next = (self.shuffledOrder.firstIndex(of: self.currentIndex) ?? -1) + 1
			self.shuffledOrder.insert(contentsOf: position ..< position + tracks.count, at: next)
		}
		UnityEngine.shared.playerDidChange()
	}

	/// Jumps directly to a queue index and plays it, e.g. from a Nafyn Unity `playFromQueue` remote command.
	func playQueueIndex(_ index: Int) {
		guard self.queue.indices.contains(index) else { return }
		self.currentIndex = index
		self.startCurrentItem()
	}

	/// Sets playback volume, `0...1`, e.g. from a Nafyn Unity `setVolume` remote command.
	func setVolume(_ value: Double) {
		self.volume = min(max(value, 0), 1)
		self.player?.volume = Float(self.volume)
		UnityEngine.shared.playerDidChange()
	}

	func toggleMute() {
		self.isMuted.toggle()
		self.player?.isMuted = self.isMuted
		UnityEngine.shared.playerDidChange()
	}

	func stop() {
		PlayTracker.shared.finished(completed: false)

		if let last = self.lastStartedTrack { self.appendToHistory(last) }
		self.lastStartedTrack = nil

		AudioReactivityEngine.shared.detach()
		self.player?.pause()
		self.removeTimeObserver()
		self.itemObservers.forEach(NotificationCenter.default.removeObserver)
		self.itemObservers = []
		self.player = nil
		self.isPlaying = false
		self.currentTime = 0
		self.duration = 0
		self.queue = []
		self.currentIndex = -1
		self.shuffledOrder = []
		self.playedIds = []
		self.sourceKey = nil
		self.sourceIds = []
		self.stopWatchdog()
		self.chunkLoader?.cancelAll()
		self.chunkLoader = nil
		self.awaitingFirstPlay = false
		self.animatedCover = nil
		self.animatedCoverAlbum = nil
		self.persistTask?.cancel()
		PlaybackStateStore.clear()

		// On iOS 27+, `content`/`playbackSnapshot` above already become `nil` now that `currentTrack`
		// is `nil` — `MediaSession` observes that automatically and clears the system's Now Playing UI.
		// Only the legacy singleton needs to be told explicitly.
		if #unavailable(iOS 27.0, tvOS 27.0, watchOS 27.0, visionOS 27.0) {
			// `playbackState` first: clearing `nowPlayingInfo` while the state still reads `.playing`
			// leaves the system with a playing app that has no item.
			MPNowPlayingInfoCenter.default().playbackState = .stopped
			MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
		}

		UnityEngine.shared.playerDidChange()
	}

	// MARK: - Item loading

	/// Loads the current song into the player.
	/// - Parameters:
	///   - autoplay: false loads it paused (a restored session).
	///   - startAt: where in the song it begins.
	///   - attempt: how many times this song already failed to start; a retry is not a new listen.
	private func startCurrentItem(autoplay: Bool = true, startAt: TimeInterval = 0, attempt: Int = 0) {
		// the last-resort attempts also give up on the seekable copy, in case it is what fails to play
		guard let track = self.currentTrack, let url = self.streamURL(for: track, seekable: attempt < 2) else { return }

		let isRetry = attempt > 0
		if !isRetry {
			self.recordHistory(startingWith: track)
			self.playedIds.removeAll { $0 == track.id }
			self.playedIds.append(track.id)
		}
		self.removeTimeObserver()
		self.stopWatchdog()

		self.startAttempt = attempt
		self.seekGeneration += 1
		self.pendingSeeks = 0

		// A remote song is read through the chunk loader (ten seconds of audio per request); a file on disk, or the
		// last-resort attempt after the chunked ones failed twice, is read straight from its URL.
		self.chunkLoader?.cancelAll()
		self.chunkLoader = nil
		let asset: AVURLAsset
		if !url.isFileURL, attempt < 2, let wrapped = ChunkedStreamLoader.wrapped(url) {
			asset = AVURLAsset(url: wrapped)
			let loader = ChunkedStreamLoader(remoteURL: url, duration: track.duration) { [weak self] in
				let seconds = self?.player?.currentTime().seconds ?? 0
				return seconds.isFinite ? max(seconds, 0) : 0
			} isStarved: { [weak self] in
				self?.player?.timeControlStatus == .waitingToPlayAtSpecifiedRate
			}
			loader.attach(to: asset)
			self.chunkLoader = loader
		} else if url.isFileURL {
			// Precise timing is cheap for a local file; for a streamed one it makes AVFoundation read the whole
			// file to measure it, which is exactly what chunked loading avoids.
			asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
		} else {
			asset = AVURLAsset(url: url)
		}
		let item = AVPlayerItem(asset: asset)
		if let player {
			player.replaceCurrentItem(with: item)
		} else {
			let player = AVPlayer(playerItem: item)
			// Audio-only AirPlay: with external playback on, the stream (whose container can carry the
			// embedded cover as a video track) is handed to the Apple TV / smart TV as a video session
			// and the TV shows an empty video feed. Off, the audio goes out through the AirPlay audio
			// route, and the TV shows the Now Playing metadata like for any music app.
			player.allowsExternalPlayback = false
			self.player = player
		}
		AudioReactivityEngine.shared.attach(to: item)

		// Block-based, delivered on the main queue: AVFoundation posts these from its own internal
		// queue, and both handlers touch main-actor state (`@Observable` playback properties, and
		// `PlayTracker`'s event session).
		self.itemObservers.forEach(NotificationCenter.default.removeObserver)
		self.itemObservers = [
			NotificationCenter.default.addObserver(
				forName: AVPlayerItem.didPlayToEndTimeNotification,
				object: item,
				queue: .main
			) { [weak self] _ in
				self?.itemDidPlayToEnd()
			},
			NotificationCenter.default.addObserver(
				forName: AVPlayerItem.failedToPlayToEndTimeNotification,
				object: item,
				queue: .main
			) { [weak self] notification in
				self?.itemFailedToPlay(notification)
			},
		]

		self.currentTime = startAt
		self.duration = track.duration
		self.lastError = nil

		self.player?.volume = Float(self.volume)
		self.player?.isMuted = self.isMuted
		if startAt > 0 {
			self.pendingSeeks += 1
			let generation = self.seekGeneration
			self.player?.seek(to: CMTime(seconds: startAt, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
				DispatchQueue.main.async {
					guard let self, generation == self.seekGeneration else { return }
					self.pendingSeeks = max(self.pendingSeeks - 1, 0)
				}
			}
		}

		if autoplay {
			self.activateAudioSession(force: true)
			self.player?.play()
			self.isPlaying = true
			self.awaitingFirstPlay = false
			if !isRetry {
				PlayTracker.shared.began(track: track, source: self.playSource, playlistId: self.playPlaylistId)
			}
			self.startWatchdog()
		} else {
			self.player?.pause()
			self.isPlaying = false
			self.awaitingFirstPlay = true
		}

		self.addTimeObserver()
		self.updateNowPlayingInfo()
		UnityEngine.shared.playerDidChange()

		self.fetchAnimatedCover(for: track)

		// On iOS 27+, `Artwork`'s provider closure (in the `content` conformance below) fetches
		// artwork lazily and on-demand — no need for the legacy path's manual prefetch/cache.
		if #unavailable(iOS 27.0, tvOS 27.0, watchOS 27.0, visionOS 27.0) {
			self.fetchArtwork(for: track)
		}
	}

	/// "Try again" after playback gave up: loads the current song again where it stopped.
	func retryPlayback() {
		guard self.currentTrack != nil else { return }
		Self.logger.notice("Playback retried by the user")
		self.activateAudioSession(force: true)
		self.startCurrentItem(autoplay: true, startAt: self.currentTime)
	}

	// MARK: - Stuck playback

	/// Polls once a second while the player is meant to be playing. A song that never starts (a request that hung, an
	/// item that failed while loading - `failedToPlayToEndTime` only covers failures *during* playback) used to leave
	/// the player "playing" in silence until the app was relaunched.
	private func startWatchdog() {
		self.stopWatchdog()
		let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
			self?.watchdogTick()
		}
		RunLoop.main.add(timer, forMode: .common)
		self.watchdog = timer
	}

	private func stopWatchdog() {
		self.watchdog?.invalidate()
		self.watchdog = nil
		self.stuckSeconds = 0
	}

	private func watchdogTick() {
		guard self.isPlaying, let player, let item = player.currentItem else {
			self.stuckSeconds = 0
			return
		}
		if item.status == .failed {
			self.recoverStalledItem(reason: item.error?.localizedDescription)
			return
		}
		if player.timeControlStatus == .playing {
			self.stuckSeconds = 0
			return
		}
		self.stuckSeconds += 1
		// 12 s without a single sample of audio is not buffering any more
		if self.stuckSeconds >= 12 {
			self.recoverStalledItem(reason: nil)
		}
	}

	/// Loads the song again where it stopped: twice through the chunk loader, then straight from the URL. After that
	/// the failure is reported instead of spinning forever.
	private func recoverStalledItem(reason: String?) {
		self.stopWatchdog()
		let next = self.startAttempt + 1
		Self.logger.error("Playback stalled (try \(next, privacy: .public)): \(reason ?? "no audio for 12 s", privacy: .public)")
		guard next <= 3, self.currentTrack != nil else {
			self.lastError = String(localized: "player-stalled")
			self.isPlaying = false
			self.player?.pause()
			PlayTracker.shared.paused()
			self.updateNowPlayingInfo()
			UnityEngine.shared.playerDidChange()
			return
		}
		let position = self.currentTime
		// A cellular dropout lasts seconds: reloading at once burnt all the tries inside one of them. Each try now
		// waits a little longer than the last (and the session is activated again, in case that is what broke).
		let generation = self.seekGeneration
		let delay = Double(next) * 1.5
		DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
			guard let self, generation == self.seekGeneration, self.isPlaying, self.currentTrack != nil else { return }
			self.activateAudioSession(force: true)
			self.startCurrentItem(autoplay: true, startAt: position, attempt: next)
		}
	}

	private func itemFailedToPlay(_ notification: Notification) {
		let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
		if self.isPlaying {
			self.recoverStalledItem(reason: error?.localizedDescription)
			return
		}
		self.lastError = error?.localizedDescription ?? "Playback failed"
		self.isPlaying = false
	}

	private func itemDidPlayToEnd() {
		// Close the play event here rather than letting the next `startCurrentItem()`/`stop()` do it, so
		// this play is recorded as having reached the end of the file.
		PlayTracker.shared.finished(completed: true)

		if self.repeatMode == .track {
			self.seek(to: 0)
			self.player?.play()
			self.isPlaying = true
			// Every time round is a listen of its own (repeat listening is counted in full, see the server's
			// insights rules): the session closed above is not reopened by anything else, since the item never
			// changes, so without this only the first play of a looped track ever reached the statistics.
			if let track = self.currentTrack {
				PlayTracker.shared.began(track: track, source: self.playSource, playlistId: self.playPlaylistId)
			}
		} else {
			self.next()
		}
	}

	/// - Parameter seekable: asks the server for the copy with a seek table (`?seekable=1`). Without one AVFoundation
	///   guesses where a time sits in an MP3 or FLAC, and after a seek the audio plays seconds away from `currentTime`
	///   (slider, lyrics and end of song all wrong). A server too old to know the parameter sends the original file.
	private func streamURL(for track: MediaRow, seekable: Bool) -> URL? {
		// Offline-downloaded tracks play straight from disk — this is what makes airplane-mode
		// playback actually work, and it skips the network entirely even when it isn't needed.
		if let localURL = DownloadManager.shared.localFileURL(for: track.id) {
			return localURL
		}

		guard let server = self.server else { return nil }

		let endpoint = Library.stream(id: track.id, token: server.authToken)
		guard var components = URLComponents(url: server.instance.baseURL, resolvingAgainstBaseURL: false) else { return nil }
		components.path += endpoint.path
		var queries = endpoint.queries
		if seekable {
			queries.append(URLQueryItem(name: "seekable", value: "1"))
		}
		if !queries.isEmpty {
			components.queryItems = queries
		}
		return components.url
	}

	private func recordRecentlyPlayed(_ context: RecordContext) {
		guard let server = self.server else { return }
		Task {
			_ = try? await server.send(Library.recordRecentlyPlayed(type: context.type, refId: context.refId)) as RecordedResponse
		}
	}

	// MARK: - Saved playback

	/// Writes the queue, the current song and the position soon (changes arrive in bursts: a whole album queued).
	private func schedulePersist() {
		guard self.didRestorePlayback else { return }
		self.persistTask?.cancel()
		self.persistTask = Task { [weak self] in
			try? await Task.sleep(for: .seconds(1))
			guard !Task.isCancelled else { return }
			self?.persistNow()
		}
	}

	/// Saves right now: when playback pauses and when the app leaves the foreground.
	func persistNow() {
		guard self.didRestorePlayback, self.currentTrack != nil else { return }
		self.lastTimePersist = .now
		PlaybackStateStore.save(queue: self.queue, currentIndex: self.currentIndex, currentTime: self.currentTime, played: self.playedIds, source: self.sourceKey)
	}

	/// Brings back what was playing when the app closed, paused: the same queue, song and position.
	private func restorePersistedPlayback() {
		guard !self.didRestorePlayback else { return }
		defer { self.didRestorePlayback = true }
		// something is already loaded (the session was re-activated, not relaunched)
		guard self.queue.isEmpty, let saved = PlaybackStateStore.load() else { return }
		guard saved.queue.indices.contains(saved.currentIndex) else { return }

		self.queue = saved.queue
		self.currentIndex = saved.currentIndex
		self.playSource = .library
		self.playPlaylistId = nil
		self.playedIds = saved.played ?? []
		self.sourceKey = saved.source
		self.sourceIds = Set(saved.queue.map(\.id))
		if self.shuffleEnabled {
			self.reshuffle()
		}
		let track = saved.queue[saved.currentIndex]
		let position = saved.currentTime < track.duration - 3 ? max(saved.currentTime, 0) : 0
		self.startCurrentItem(autoplay: false, startAt: position)
	}

	// MARK: - Time observation

	private func addTimeObserver() {
		guard let player else { return }
		// 0.1s (rather than the usual 0.5s) so `currentTime`-driven UI (the scrubber, syllable-level
		// lyrics highlighting) tracks playback smoothly instead of visibly stepping.
		self.timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] time in
			guard let self, self.pendingSeeks == 0 else { return }
			self.currentTime = time.seconds.isFinite ? time.seconds : 0
			if self.isPlaying, Date.now.timeIntervalSince(self.lastTimePersist) > 5 {
				self.persistNow()
			}
			if let itemDuration = player.currentItem?.duration.seconds, itemDuration.isFinite {
				self.duration = itemDuration
			}
		}
	}

	private func removeTimeObserver() {
		if let timeObserver, let player {
			player.removeTimeObserver(timeObserver)
		}
		self.timeObserver = nil
	}

	// MARK: - Remote command actions (shared by both integration paths)

	private func remotePlay() {
		guard !self.isPlaying else { return }
		self.togglePlay()
	}

	private func remotePause() {
		guard self.isPlaying else { return }
		self.togglePlay()
	}

	// MARK: - Legacy path (< iOS 27): MPRemoteCommandCenter / MPNowPlayingInfoCenter

	private func setupRemoteCommandCenter() {
		guard !self.didConfigureRemoteCommands else { return }
		self.didConfigureRemoteCommands = true

		let center = MPRemoteCommandCenter.shared()
		center.playCommand.isEnabled = true
		center.pauseCommand.isEnabled = true
		center.togglePlayPauseCommand.isEnabled = true
		center.nextTrackCommand.isEnabled = true
		center.previousTrackCommand.isEnabled = true
		center.changePlaybackPositionCommand.isEnabled = true
		center.changeRepeatModeCommand.isEnabled = true
		center.changeShuffleModeCommand.isEnabled = true

		center.playCommand.addTarget { [weak self] _ in
			self?.remotePlay()
			return .success
		}
		center.pauseCommand.addTarget { [weak self] _ in
			self?.remotePause()
			return .success
		}
		center.togglePlayPauseCommand.addTarget { [weak self] _ in
			self?.togglePlay()
			return .success
		}
		center.nextTrackCommand.addTarget { [weak self] _ in
			self?.next()
			return .success
		}
		center.previousTrackCommand.addTarget { [weak self] _ in
			self?.prev()
			return .success
		}
		center.changePlaybackPositionCommand.addTarget { [weak self] event in
			guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
			self?.seek(to: event.positionTime)
			return .success
		}
		center.changeRepeatModeCommand.addTarget { [weak self] event in
			guard let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
			switch event.repeatType {
				case .off: self?.repeatMode = .off
				case .all: self?.repeatMode = .queue
				case .one: self?.repeatMode = .track
				@unknown default: break
			}
			return .success
		}
		center.changeShuffleModeCommand.addTarget { [weak self] event in
			guard let event = event as? MPChangeShuffleModeCommandEvent, let self else { return .commandFailed }
			if (event.shuffleType != .off) != self.shuffleEnabled {
				self.toggleShuffle()
			}
			return .success
		}

		self.mirrorRepeatShuffleToRemoteCommands()
	}

	/// Mirrors `repeatMode`/`shuffleEnabled` into the legacy command center so Control Center/lock-screen
	/// glyphs reflect in-app state (and app-initiated changes don't look stale remotely). No-op on iOS 27+,
	/// where `MediaSession` doesn't expose repeat/shuffle commands to mirror into.
	private func mirrorRepeatShuffleToRemoteCommands() {
		guard #unavailable(iOS 27.0, tvOS 27.0, watchOS 27.0, visionOS 27.0) else { return }
		guard self.didConfigureRemoteCommands else { return }

		let center = MPRemoteCommandCenter.shared()
		center.changeRepeatModeCommand.currentRepeatType = switch self.repeatMode {
			case .off: .off
			case .queue: .all
			case .track: .one
		}
		center.changeShuffleModeCommand.currentShuffleType = self.shuffleEnabled ? .items : .off
	}

	private func updateNowPlayingInfo() {
		// `MediaSession` (iOS 27+) observes `content`/`playbackSnapshot` on its own; pushing to the
		// legacy singleton too would just be redundant (and could momentarily race with it).
		guard #unavailable(iOS 27.0, tvOS 27.0, watchOS 27.0, visionOS 27.0) else { return }
		guard let track = self.currentTrack else { return }

		var info: [String: Any] = [
			MPMediaItemPropertyTitle: track.title,
			MPMediaItemPropertyArtist: track.artistName,
			MPMediaItemPropertyPlaybackDuration: self.duration,
			MPNowPlayingInfoPropertyElapsedPlaybackTime: self.currentTime,
			// Pausing only ever changes the rate to 0 here — title/artist/artwork/duration stay
			// populated, so the system's Now Playing surface stays up with a paused state instead of
			// disappearing.
			MPNowPlayingInfoPropertyPlaybackRate: self.isPlaying ? 1.0 : 0.0,
			MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
		]
		if let album = track.album {
			info[MPMediaItemPropertyAlbumTitle] = album
		}
		if let artwork = self.artworkCache[track.id] {
			info[MPMediaItemPropertyArtwork] = artwork
		}

		MPNowPlayingInfoCenter.default().nowPlayingInfo = info

		// iOS drops a Now Playing entry whose owner never reports a state — a rate of 0 alone reads as
		// "stopped playing" and takes the entry with it. `.paused` is what keeps the item on screen,
		// with its controls live, while nothing is coming out of the speaker.
		MPNowPlayingInfoCenter.default().playbackState = self.isPlaying ? .playing : .paused
	}

	/// Cover bytes for Now Playing artwork.
	fileprivate static func artworkData(from url: URL) async -> Data? {
		await CoverArtLoader.shared.contents(of: url)
	}

	private func fetchAnimatedCover(for track: MediaRow) {
		if track.albumId.isEmpty || track.albumId != self.animatedCoverAlbum { self.animatedCover = nil }
		self.animatedCoverAlbum = track.albumId

		Task {
			let cover = await AnimatedCoverStore.shared.cover(for: .libraryTrack(id: track.id))
			guard self.currentTrack?.id == track.id, self.animatedCover != cover else { return }
			self.animatedCover = cover
		}
	}

	private func fetchArtwork(for track: MediaRow) {
		guard self.artworkCache[track.id] == nil, let url = track.highResCoverURL else { return }

		Task {
			guard let data = await Self.artworkData(from: url) else { return }
			#if canImport(UIKit)
			guard let image = UIImage(data: data) else { return }
			let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
			#elseif canImport(AppKit)
			guard let image = NSImage(data: data) else { return }
			let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
			#else
			return
			#endif

			await MainActor.run {
				self.artworkCache[track.id] = artwork
				if self.currentTrack?.id == track.id {
					self.updateNowPlayingInfo()
				}
			}
		}
	}

	// MARK: - iOS 27+ path: NowPlaying framework (MediaSession)

	/// Re-requests application-primary status when the session has lost it.
	///
	/// Pausing can cost the app its primary session on iOS 27 betas, which removes the Now Playing entry
	/// outright instead of leaving it paused and resumable. Asking for it back after every pause/resume
	/// (and after an interruption) restores the entry; it's a no-op whenever the session is still
	/// primary, which is the case on a healthy system.
	private func reassertNowPlayingSession() {
		#if canImport(NowPlaying)
		guard #available(iOS 27.0, tvOS 27.0, watchOS 27.0, visionOS 27.0, *) else { return }
		guard let session = self.mediaSessionBox as? MediaSession<PlayerEngine> else { return }
		guard self.currentTrack != nil else { return }

		Task { @MainActor in
			guard !session.isApplicationPrimary, session.canBecomeApplicationPrimary else { return }
			try? await session.requestToBecomeApplicationPrimary()
		}
		#endif
	}

	@available(iOS 27.0, tvOS 27.0, watchOS 27.0, visionOS 27.0, *)
	private func setupMediaSession() {
		#if canImport(NowPlaying)
		guard self.mediaSessionBox == nil else { return }
		let session = MediaSession(self)
		self.mediaSessionBox = session
		Task {
			try? await session.requestToBecomeApplicationPrimary()
		}
		#endif
	}
}

#if canImport(NowPlaying)
@available(iOS 27.0, tvOS 27.0, watchOS 27.0, visionOS 27.0, *)
extension PlayerEngine: MediaSessionRepresentable {
	var content: (any MediaContentRepresentable)? {
		guard let track = self.currentTrack else { return nil }

		let artwork = track.highResCoverURL.map { url in
			Artwork(id: track.id) { _ in
				guard let data = await Self.artworkData(from: url) else { throw URLError(.cannotLoadFromNetwork) }
				return try ArtworkRepresentation(data: data)
			}
		}

		if let artwork, let animatedArtwork = self.animatedCover.flatMap({ Self.animatedArtwork($0) }) {
			return MusicContent(
				id: track.id,
				songTitle: track.title,
				artistName: track.artistName,
				albumName: track.album ?? "",
				type: .audio,
				duration: .finite(max(self.duration, track.duration)),
				artwork: artwork,
				animatedArtwork: animatedArtwork
			)
		}

		return MusicContent(
			id: track.id,
			songTitle: track.title,
			artistName: track.artistName,
			albumName: track.album ?? "",
			type: .audio,
			duration: .finite(max(self.duration, track.duration)),
			artwork: artwork
		)
	}

	/// An animated cover the way the system takes it: files, asked for only when it is about to show them.
	private static func animatedArtwork(_ cover: AnimatedCover) -> AnimatedArtwork? {
		let square = cover.square?.mp4
		let tall = cover.vertical?.mp4
		var ratios: [AnimatedArtwork.AspectRatio] = []
		if square != nil { ratios.append(.square) }
		if tall != nil { ratios.append(.tall) }
		guard let id = (tall ?? square)?.lastPathComponent else { return nil }

		return AnimatedArtwork(id: id, supportedAspectRatios: ratios) { size, ratio in
			guard let video = ratio == .tall ? tall : square else { throw URLError(.fileDoesNotExist) }
			let frame = try await AnimatedCoverFiles.shared.firstFrame(of: video, fitting: size)
			guard let data = UIImage(cgImage: frame).jpegData(compressionQuality: 0.9) else { throw URLError(.cannotDecodeContentData) }
			return try ArtworkRepresentation(data: data)
		} video: { _, ratio in
			guard let video = ratio == .tall ? tall : square else { throw URLError(.fileDoesNotExist) }
			return try await AnimatedCoverFiles.shared.file(for: video)
		}
	}

	var playbackSnapshot: MediaPlaybackSnapshot? {
		guard self.currentTrack != nil else { return nil }
		let state: MediaPlaybackSnapshot.PlaybackState = self.isPlaying ? .playing(rate: 1.0) : .paused
		return MediaPlaybackSnapshot(state: state, defaultPlaybackRate: 1.0, elapsedTime: self.currentTime, timestamp: .now)
	}

	// `NowPlaying`/`MediaSession` (this framework) has no repeat/shuffle `MediaCommand` case as of iOS 27 —
	// unlike the legacy path below, repeat/shuffle here are in-app-only controls with no lock-screen/
	// Control Center remote-command counterpart to wire up.
	var commands: [MediaCommand] {
		[
			.play { [weak self] in self?.remotePlay() },
			.pause { [weak self] in self?.remotePause() },
			.togglePlayPause { [weak self] in self?.togglePlay() },
			.next { [weak self] in self?.next() },
			.previous { [weak self] in self?.prev() },
			.seekToPosition { [weak self] time in self?.seek(to: time) },
		]
	}
}
#endif
