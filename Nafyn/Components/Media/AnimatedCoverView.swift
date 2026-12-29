// Made by Lumaa

import AVFoundation
import Safyn
import SwiftUI

/// The shape of a vertical animated cover, width over height - and of the area a still cover is extended to in the same
/// place (``ExtendedCover``: a detail screen, Now Playing), so nothing around it moves when one takes over from the other.
let animatedCoverRatio: CGFloat = 3 / 4

extension View {
	/// The bottom of a tall cover, still or animated, fades into what is behind it.
	func tallCoverFade() -> some View {
		self.mask {
			LinearGradient(
				stops: [
					.init(color: .black, location: 0),
					.init(color: .black, location: 0.86),
					.init(color: .black.opacity(0.35), location: 0.95),
					.init(color: .clear, location: 1)
				],
				startPoint: .top,
				endPoint: .bottom
			)
		}
	}
}

/// A vertical animated cover: a silent video that starts over forever while the app is in front, and stands still
/// while it isn't. It is always whole (never cropped), fading out at the bottom only, into what is behind it.
///
/// Its player is its own: muted, never sent to AirPlay, and it leaves the audio session and the system's Now Playing
/// alone, so the song goes on whatever happens here.
struct AnimatedCoverView: View {
	var video: AnimatedCover.Video
	/// `false` stops the video, for a cover that is behind another screen.
	var isActive: Bool = true
	/// Whether there is a picture to show. Until then (and again if the video fails) the still cover is to be shown.
	@Binding var isReady: Bool

	@Environment(\.scenePhase) private var scenePhase
	@State private var isOnScreen = false

	var body: some View {
		LoopingVideo(url: self.video.hls, isPlaying: self.isActive && self.isOnScreen && self.scenePhase == .active, isReady: self.$isReady)
			// another video is another player, so the last one's picture never shows under the new cover's name
			.id(self.video.hls)
			.aspectRatio(animatedCoverRatio, contentMode: .fit)
			.tallCoverFade()
			.allowsHitTesting(false)
			.accessibilityHidden(true)
			.onAppear { self.isOnScreen = true }
			.onDisappear { self.isOnScreen = false }
	}
}

private struct LoopingVideo: UIViewRepresentable {
	var url: URL
	var isPlaying: Bool
	@Binding var isReady: Bool

	func makeUIView(context: Context) -> LoopingVideoView {
		LoopingVideoView(url: self.url)
	}

	func updateUIView(_ view: LoopingVideoView, context: Context) {
		view.onReadyChange = { self.isReady = $0 }
		view.isPlaying = self.isPlaying
	}

	static func dismantleUIView(_ view: LoopingVideoView, coordinator: ()) {
		view.stop()
	}
}

private final class LoopingVideoView: UIView {
	override static var layerClass: AnyClass { AVPlayerLayer.self }

	var onReadyChange: (Bool) -> Void = { _ in }

	var isPlaying = false {
		didSet {
			guard self.isPlaying != oldValue else { return }
			if self.isPlaying { self.player.play() } else { self.player.pause() }
		}
	}

	private let player: AVPlayer
	private var observations: [NSKeyValueObservation] = []
	private var loop: (any NSObjectProtocol)?

	init(url: URL) {
		let item = AVPlayerItem(url: url)
		// The playlist goes up to 4K at 20 Mb/s: a phone's width is enough, and the song needs the network more.
		item.preferredMaximumResolution = CGSize(width: 1080, height: 1440)
		item.preferredPeakBitRate = 8_000_000
		item.preferredPeakBitRateForExpensiveNetworks = 3_000_000

		let player = AVPlayer(playerItem: item)
		player.isMuted = true
		player.actionAtItemEnd = .none
		player.allowsExternalPlayback = false
		player.preventsDisplaySleepDuringVideoPlayback = false
		player.audiovisualBackgroundPlaybackPolicy = .pauses
		player.networkResourcePriority = .low
		self.player = player
		super.init(frame: .zero)

		guard let layer = self.layer as? AVPlayerLayer else { return }
		layer.player = player
		layer.videoGravity = .resizeAspect

		self.observations = [
			layer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] _, change in
				let isReady = change.newValue ?? false
				Task { @MainActor [weak self] in self?.onReadyChange(isReady) }
			},
			item.observe(\.status, options: [.new]) { [weak self] item, _ in
				guard item.status == .failed else { return }
				Task { @MainActor [weak self] in self?.onReadyChange(false) }
			}
		]
		// what was read once stays in memory: starting over downloads nothing
		self.loop = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak player] _ in
			player?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	func stop() {
		self.onReadyChange = { _ in }
		self.observations = []
		if let loop = self.loop { NotificationCenter.default.removeObserver(loop) }
		self.loop = nil
		self.player.pause()
		self.player.replaceCurrentItem(with: nil)
	}
}
