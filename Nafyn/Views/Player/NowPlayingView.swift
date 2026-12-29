// Made by Lumaa

import SwiftUI
import AVKit
import Safyn

struct NowPlayingView: View {
	/// Shared with `MiniPlayerBar`, whose cover is the source of this screen's zoom transition.
	let namespace: Namespace.ID

	private enum PanelTab {
		case queue
		case lyrics
	}

	@Environment(\.horizontalSizeClass) private var horizontalSizeClass
	@Environment(\.verticalSizeClass) private var verticalSizeClass

	@State private var activePanel: PanelTab? = nil

	/// The song on screen, kept by `PlaybackTrackWatcher` and changed only when the song itself does (another one,
	/// or its details): never by a clock tick or by a Unity state report about the same song. "Repeat One"
	/// starting the song again changes nothing.
	@State private var shownTrack: MediaRow? = PlaybackSource.track
	@State private var isPresentingAddToPlaylist = false

	/// The vertical video of the song's cover, once the server said there is one, and whether it has a picture yet.
	@State private var video: AnimatedCover.Video?
	@State private var isVideoReady = false
	/// The whole window, safe areas included: what the video spreads over.
	@State private var windowSize = CGSize.zero
	/// The status bar / Dynamic Island strip, which a still cover starts under.
	@State private var topInset: CGFloat = 0
	@Environment(\.accessibilityReduceMotion) private var reduceMotion

	/// Whether the window is wider than tall, measured on the container rather than the screen.
	@State private var isLandscape = false

	/// Whether the device is partly folded: a `division` reserved region (the fold) is active over this view.
	@State private var isFolded = false

	/// An iPhone held sideways: a window too short for the stacked cover-over-controls layout.
	private var isShortLandscape: Bool {
		!self.isFolded && self.verticalSizeClass == .compact
	}

	/// The artwork and controls sit beside (or, in a taller-than-wide window, stacked with) the queue/lyrics
	/// when the device is partly folded in either orientation, or when the window is regular in both
	/// directions and wider than tall (iPhone Duo inner display held sideways, iPad landscape). A fully open,
	/// upright inner display keeps the compact layout, where a panel replaces the artwork exactly as on any
	/// other iPhone; so does an iPhone held sideways, through its own ``landscapeLayout(_:)``.
	private var isWide: Bool {
		self.isFolded || (self.horizontalSizeClass == .regular && self.isLandscape && self.verticalSizeClass != .compact)
	}

	/// Points the titles, actions, scrubber and transport need under an animated cover.
	private static let controlsHeight: CGFloat = 300

	/// Whether the cover spreads edge to edge from the top of the screen: in the stacked layout with no panel open, and
	/// only when a whole 3:4 area fits above the controls. An animated cover fills it, a still one is a square extended to
	/// it (``ExtendedCover``): the titles stand where they stand.
	private var spreadsCover: Bool {
		!self.isWide && !self.isShortLandscape && self.activePanel == nil
			&& self.windowSize.width / animatedCoverRatio + Self.controlsHeight <= self.windowSize.height
	}

	private var fittingVideo: AnimatedCover.Video? {
		self.spreadsCover && !self.reduceMotion ? self.video : nil
	}

	private var showsVideo: Bool { self.fittingVideo != nil && self.isVideoReady }

	/// The panel currently on screen. A wide layout always has room for one, so it falls back to the queue.
	private var visiblePanel: PanelTab? {
		self.isWide ? (self.activePanel ?? .queue) : self.activePanel
	}

	@State private var isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled

	/// Auto-lock is off while the lyrics panel is open, except in Low Power Mode.
	private var keepsScreenAwake: Bool {
		self.visiblePanel == .lyrics && !self.isLowPowerMode
	}

	var body: some View {
		// No navigation container on purpose: `ArrangementView` must not live inside one, and this screen
		// has no navigation of its own (it is a full-screen cover; links dismiss it and push on the tab).
		Group {
			if let track = self.shownTrack {
				if self.isWide {
					self.wideLayout(track)
				} else if self.isShortLandscape {
					self.landscapeLayout(track)
				} else {
					self.compactLayout(track)
				}
			} else {
				VStack {
					Spacer()
					Text("nothing-playing")
						.font(DTFont.system(18))
						.foregroundStyle(Color.white.opacity(0.85))
					Spacer()
				}
			}
		}
		// DESIGN.md "Contrast": the mesh is always dark (its scrim is sized to keep white labels at 7:1), so the labels are
		// white whatever the device's appearance - `Color.primary` in the System theme's light mode was black on it
		.environment(\.colorScheme, .dark)
		// edge to edge, under the status bar, over the mesh it fades into
		.background(alignment: .top) {
			if self.spreadsCover, let track = self.shownTrack {
				ZStack(alignment: .top) {
					ExtendedCover(topInset: self.topInset) {
						CoverImage(url: track.setCoverSize(1000), cornerRadius: 0, fallbackURL: track.listCoverURL, placeholder: .clear)
					}
					.opacity(self.showsVideo ? 0 : 1)

					if let video = self.fittingVideo {
						AnimatedCoverView(video: video, isReady: self.$isVideoReady)
							.opacity(self.showsVideo ? 1 : 0)
					}
				}
				.accessibilityHidden(true)
				.ignoresSafeArea()
				.transition(.opacity)
			}
		}
		.background {
			if let track = self.shownTrack {
				CoverMeshBackground(coverURL: track.setCoverSize(500))
					.ignoresSafeArea()
			} else {
				DTColor.background.ignoresSafeArea()
			}
		}
		.animation(.easeInOut(duration: 0.25), value: self.showsVideo)
		.task(id: self.shownTrack?.id) { await self.loadVideo() }
		.onChange(of: self.shownTrack?.albumId) {
			// another album: its still cover at once, never the last album's video
			self.video = nil
			self.isVideoReady = false
		}
		.onChange(of: self.fittingVideo) { _, video in
			// taken off the screen (a panel opened): it comes back once its new player has a picture
			if video == nil { self.isVideoReady = false }
		}
		.onGeometryChange(for: CGSize.self) { proxy in
			let insets = proxy.safeAreaInsets
			return CGSize(width: proxy.size.width + insets.leading + insets.trailing, height: proxy.size.height + insets.top + insets.bottom)
		} action: { size in
			self.windowSize = size
		}
		.onGeometryChange(for: CGFloat.self) { proxy in
			proxy.safeAreaInsets.top
		} action: { inset in
			self.topInset = inset
		}
		.onGeometryChange(for: Bool.self) { proxy in
			proxy.size.width > proxy.size.height
		} action: { newValue in
			self.isLandscape = newValue
		}
		.onGeometryChange(for: Bool.self) { proxy in
			if #available(iOS 27.1, *) {
				return !proxy.reservedRegions(kind: .division).isEmpty
			}
			return false
		} action: { newValue in
			self.isFolded = newValue
		}
		// lyrics are read, not touched: keep the screen on while they're open, unless the battery is being saved
		.onChange(of: self.keepsScreenAwake, initial: true) { _, keepsAwake in
			UIApplication.shared.isIdleTimerDisabled = keepsAwake
		}
		.onDisappear {
			UIApplication.shared.isIdleTimerDisabled = false
		}
		.task {
			for await _ in NotificationCenter.default.notifications(named: .NSProcessInfoPowerStateDidChange) {
				self.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
			}
		}
		.background {
			PlaybackTrackWatcher(track: self.$shownTrack)
		}
		// without a `navigationTransition` a `fullScreenCover` cannot be dismissed by dragging
		.navigationTransition(.zoom(sourceID: "miniPlayer", in: self.namespace))
		.passwordRequestSheet(isActive: true)
		.sheet(isPresented: self.$isPresentingAddToPlaylist) {
			if let trackId = self.shownTrack?.id {
				AddToPlaylistSheet(mediaIds: [trackId])
			}
		}
	}

	private func loadVideo() async {
		guard let track = self.shownTrack else { return }
		let video = await AnimatedCoverStore.shared.cover(for: .libraryTrack(id: track.id))?.vertical
		// the next song of the album has the same video: it plays on
		guard !Task.isCancelled, video != self.video else { return }
		self.isVideoReady = false
		self.video = video
	}

	@ViewBuilder
	private func compactLayout(_ track: MediaRow) -> some View {
		VStack(spacing: 0) {
			// (over an edge-to-edge cover the titles say it, with a way out)
			if let error = PlayerEngine.shared.lastError, !self.spreadsCover {
				Text(error)
					.font(DTFont.system(13))
					.foregroundStyle(DTColor.statusFailure)
					.padding(.bottom, 8)
			}

			if self.spreadsCover {
				// the cover behind takes the room above
				Spacer(minLength: 0)
				self.titles(track)
					.frame(maxWidth: .infinity, alignment: .leading)
			} else if self.activePanel == nil {
				self.fullHeader(track)
				Spacer(minLength: 20)
			} else {
				Spacer(minLength: 4)
				self.panelContent(self.activePanel!)
					.frame(maxHeight: .infinity)
			}

			self.actionRow(track)
				.padding(.vertical, 14)

			self.scrubber
			self.transportControls
				.padding(.top, 18)
		}
		.padding(.horizontal)
		.padding(.top, self.activePanel == nil ? 20 : 12)
		.padding(.bottom, 8)
		// an upright inner display is far wider than a phone: keep the phone-sized column, centered
		.frame(maxWidth: DTLayout.panelWidth)
		.frame(maxWidth: .infinity)
	}

	/// An iPhone held sideways. The portrait layout turned on its side: the cover (or, when one is open, the
	/// lyrics/queue panel in its place) on one side, title, actions, scrubber and transport on the other.
	@ViewBuilder
	private func landscapeLayout(_ track: MediaRow) -> some View {
		SplitPanes {
			Group {
				if let panel = self.activePanel {
					self.panelContent(panel)
				} else {
					self.largeCover(track)
				}
			}
			.frame(maxWidth: .infinity, maxHeight: .infinity)
		} secondary: {
			VStack(spacing: 0) {
				if let error = PlayerEngine.shared.lastError {
					Text(error)
						.font(DTFont.system(13))
						.foregroundStyle(DTColor.statusFailure)
						.padding(.bottom, 8)
				}

				self.titles(track)
					.frame(maxWidth: .infinity, alignment: .leading)

				Spacer(minLength: 8)

				self.actionRow(track)
					.padding(.vertical, 8)

				self.scrubber
				self.transportControls
					.padding(.top, 8)
			}
			.frame(maxWidth: 460)
			.frame(maxWidth: .infinity, maxHeight: .infinity)
		}
		.padding(.horizontal)
		.padding(.vertical, 8)
	}

	/// Cover, actions, scrubber and transport beside (or, in a window taller than wide, stacked with) the
	/// queue/lyrics. `ArrangementView` picks the side-by-side or stacked placement and respaces the two
	/// around the fold when an iPhone Duo is partly open. Side by side the controls lead; stacked the
	/// panel takes the upper half and the controls the lower, within thumb reach.
	@ViewBuilder
	private func wideLayout(_ track: MediaRow) -> some View {
		Group {
			if self.isLandscape {
				SplitPanes {
					self.controlsPane(track)
				} secondary: {
					self.panel
				}
			} else {
				SplitPanes {
					self.panel
				} secondary: {
					self.controlsPane(track)
				}
			}
		}
		.padding(.horizontal, 32)
		.padding(.top, 20)
		.padding(.bottom, 8)
	}

	private var panel: some View {
		self.panelContent(self.visiblePanel ?? .queue)
			.frame(maxWidth: .infinity, maxHeight: .infinity)
	}

	@ViewBuilder
	private func controlsPane(_ track: MediaRow) -> some View {
		VStack(spacing: 0) {
			if let error = PlayerEngine.shared.lastError {
				Text(error)
					.font(DTFont.system(13))
					.foregroundStyle(DTColor.statusFailure)
					.padding(.bottom, 8)
			}

			// the cover is the flexible piece: it shrinks to whatever height the pane has left
			self.fullHeader(track)

			Spacer(minLength: 20)

			self.actionRow(track)
				.padding(.vertical, 14)

			self.scrubber
			self.transportControls
				.padding(.top, 18)
		}
		.frame(maxWidth: 460)
		.frame(maxWidth: .infinity)
	}

	/// The cover with the title/artist left-aligned beneath it, where it doesn't spread over the top of the screen (a
	/// window too short for that, or the wide layouts).
	@ViewBuilder
	private func fullHeader(_ track: MediaRow) -> some View {
		VStack(alignment: .leading, spacing: 16) {
			// the width frame goes outside the morph's marker, so it lands on the cover and not its row
			self.largeCover(track)
				.frame(maxWidth: .infinity)

			self.titles(track)
				.frame(maxWidth: .infinity, alignment: .leading)
		}
	}

	private func largeCover(_ track: MediaRow) -> some View {
		CoverImage(url: track.setCoverSize(1000), fallbackURL: track.listCoverURL)
			.aspectRatio(1, contentMode: .fit)
	}

	@ViewBuilder
	private func titles(_ track: MediaRow) -> some View {
		VStack(alignment: .leading, spacing: 4) {
			Text(track.title)
				.font(DTFont.serif(26))
				.foregroundStyle(Color.white)
				.lineLimit(1)
			Text(track.artistName)
				.font(DTFont.serif(17))
				.foregroundStyle(Color.white.opacity(0.85))
				.lineLimit(1)

			// Playback gave up (DESIGN.md "Error messages": at the place the screen should have changed, with a way
			// out). It used to stop in silence, with nothing to read and nothing to press.
			if let error = PlayerEngine.shared.lastError, !PlayerEngine.shared.isPlaying {
				HStack(spacing: 10) {
					VStack(alignment: .leading, spacing: 2) {
						Text("player-error-title")
							.font(DTFont.system(14, weight: .semibold))
						Text(error)
							.font(DTFont.system(13))
							.lineLimit(2)
					}
					.foregroundStyle(Color.white)
					Spacer(minLength: 8)
					Button {
						PlayerEngine.shared.retryPlayback()
					} label: {
						Text("player-retry")
							.lineLimit(1)
					}
					.buttonStyle(.hollow())
				}
				.padding(.top, 8)
				.accessibilityElement(children: .combine)
			}
		}
	}

	/// "Playing on {device}" while this screen is only mirroring another device (Nafyn Unity slave).
	private var hostBadge: some View {
		NowPlayingHostBadge()
	}

	@ViewBuilder
	private func panelContent(_ panel: PanelTab) -> some View {
		switch panel {
			case .queue:
				QueuePanel()
			case .lyrics:
				if let trackId = self.shownTrack?.id {
					LyricsPanel(trackId: trackId)
						.id(trackId)
				}
		}
	}

	// MARK: - Action row

	/// Lyrics toggle · contextual pill · queue toggle, mirroring the reference's row directly below the
	/// header/panel rather than the previous bottom-of-screen toggle row. The pill itself is contextual:
	/// track actions (add to playlist, more) when the full header is showing, or a tappable
	/// "title • artist" label that collapses back to it when a panel is open.
	@ViewBuilder
	private func actionRow(_ track: MediaRow) -> some View {
		GlassEffectContainer {
			HStack(spacing: 10) {
				self.circleToggle(icon: "quote.bubble.fill", isActive: self.visiblePanel == .lyrics) {
					self.togglePanel(.lyrics)
				}

				self.pill(track)

				self.circleToggle(icon: "list.bullet", isActive: self.visiblePanel == .queue) {
					self.togglePanel(.queue)
				}
			}
		}
	}

	/// Compact: a second tap on the open panel closes it. Wide: one panel is always showing, so a tap
	/// only ever switches to the other one.
	private func togglePanel(_ panel: PanelTab) {
		withAnimation(.easeInOut(duration: 0.25)) {
			if self.isWide {
				self.activePanel = panel
			} else {
				self.activePanel = self.activePanel == panel ? nil : panel
			}
		}
	}

	@ViewBuilder
	private func circleToggle(icon: String, isActive: Bool, action: @escaping () -> Void) -> some View {
		Button(action: action) {
			Image(systemName: icon)
				.font(DTFont.system(15))
				.foregroundStyle(Color.white.opacity(0.85))
				.frame(width: 36, height: 36)
				.glassEffect(.regular.interactive().tint(isActive ? Color.blue : Color.clear), in: Circle())
		}
		.buttonStyle(.plain)
	}

	@ViewBuilder
	private func pill(_ track: MediaRow) -> some View {
		Group {
			// the wide layout already shows title/artist beside the panel, so the pill stays on the actions
			if self.activePanel != nil && !self.isWide {
				Button {
					withAnimation(.easeInOut(duration: 0.25)) {
						self.activePanel = nil
					}
				} label: {
					Text("\(track.title) • \(track.artistName)")
						.font(DTFont.system(14, weight: .medium))
						.lineLimit(1)
				}
				.buttonStyle(.plain)
				.foregroundStyle(Color.white)
			} else {
				HStack(spacing: 32) {
					Button {
						self.isPresentingAddToPlaylist = true
					} label: {
						Image(systemName: "text.badge.plus")
					}

					Menu {
						ViewMenuItems(targets: [
							track.albumId.isEmpty ? nil : .album {
								Navigator.shared.send(to: .album(id: track.albumId))
								PlayerEngine.shared.isExpanded = false
							},
							track.artistMbid.map { artistId in .artist {
								Navigator.shared.send(to: .artist(id: artistId))
								PlayerEngine.shared.isExpanded = false
							} }
						].compactMap { $0 })
						Button {
							self.isPresentingAddToPlaylist = true
						} label: {
							Label("add-to-playlist", systemImage: "text.badge.plus")
						}
						.tint(Color.primary)
					} label: {
						Image(systemName: "ellipsis")
					}
					.tint(Color.primary)
				}
				.foregroundStyle(Color.white.opacity(0.85))
			}
		}
		.padding(.all, 8)
		.glassEffect(.regular.interactive(), in: Capsule())
		.frame(maxWidth: .infinity)
	}

	// MARK: - Scrubber and transport

	/// Their own views: they follow the playback clock (0.1 s ticks) and the play state, and only they are redrawn
	/// that often. Read from this view's `body`, the clock used to redraw the whole screen - menus, panels and all -
	/// ten times a second, and a menu opened meanwhile lost taps.
	private var scrubber: some View {
		NowPlayingScrubber()
	}

	private var transportControls: some View {
		NowPlayingTransport()
	}
}

/// Native AirPlay/Bluetooth route picker, wrapping the system's own `AVRoutePickerView` since SwiftUI has no
/// first-party equivalent. Its glyph is invisible: it only catches taps over the AirPlay pill's label.
private struct RoutePickerButton: UIViewRepresentable {
	func makeUIView(context: Context) -> AVRoutePickerView {
		let view = AVRoutePickerView()
		view.backgroundColor = .clear
		view.prioritizesVideoDevices = false
		view.tintColor = UIColor.clear
		view.activeTintColor = UIColor.clear
		return view
	}

	func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// The progress slider and its times: the one part of Now Playing that follows the clock (0.1 s ticks).
private struct NowPlayingScrubber: View {
	@State private var sliderValue: Float = Float(PlaybackSource.currentTime)
	@State private var isDraggingSlider = false

	var body: some View {
		VStack(spacing: 6) {
			PlayerSlider(
				self.$sliderValue,
				range: 0...Float(max(PlaybackSource.duration, 1)),
				isDragging: self.$isDraggingSlider
			) {
				PlaybackSource.seek(to: TimeInterval(self.sliderValue))
			}
			.frame(height: 20)
			.onChange(of: PlaybackSource.currentTime) { _, newValue in
				guard !self.isDraggingSlider else { return }
				self.sliderValue = Float(newValue)
			}

			HStack {
				Text(Self.formatted(PlaybackSource.currentTime))
				Spacer()
				Text(Self.formatted(PlaybackSource.duration))
			}
			.font(DTFont.system(11))
			.foregroundStyle(Color.white.opacity(0.85))
		}
	}

	private static func formatted(_ time: TimeInterval) -> String {
		let total = Int(time.rounded())
		return String(format: "%d:%02d", total / 60, total % 60)
	}
}

/// Output · previous · play/pause · next · shuffle/repeat. Follows the play state, not the clock.
private struct NowPlayingTransport: View {
	var body: some View {
		HStack {
			Group {
				if PlaybackSource.isRemote {
					Image(.nafynUnity)
						.foregroundStyle(Color.white.opacity(0.85))
				} else {
					self.airPlayRow
				}
			}
			.frame(maxWidth: .infinity)

			Button {
				PlaybackSource.prev()
			} label: {
				Image(systemName: "backward.fill")
					.font(DTFont.text(.title2))
					.foregroundStyle(Color.white)
			}
			.frame(maxWidth: .infinity)

			Button {
				PlaybackSource.togglePlay()
			} label: {
				Image(systemName: PlaybackSource.isPlaying ? "pause.fill" : "play.fill")
					.font(DTFont.system(38))
					.foregroundStyle(Color.white)
			}
			.keyboardShortcut(.space, modifiers: [])
			.frame(maxWidth: .infinity)

			Button {
				PlaybackSource.next()
			} label: {
				Image(systemName: "forward.fill")
					.font(DTFont.text(.title2))
					.foregroundStyle(Color.white)
			}
			.frame(maxWidth: .infinity)

			self.shuffleRepeatButton
				.frame(maxWidth: .infinity)
		}
		.buttonStyle(.plain)
	}

	/// The current output's symbol and name in a glass pill/circle, with an invisible system route picker laid over
	/// it so a tap anywhere on the pill opens the AirPlay/Bluetooth picker. AirPlay routes this device's own
	/// audio, so the row is gone while mirroring another device through Unity.
	@ViewBuilder
	private var airPlayRow: some View {
		if !PlaybackSource.isRemote {
			let route = AudioRouteMonitor.shared

			HStack {
				Label {
					Text(route.deviceName ?? String("AirPlay"))
				} icon: {
					route.deviceSymbol
				}
				.labelStyle(.iconOnly)
				.foregroundStyle(Color.white)
				.lineLimit(1)
				.multilineTextAlignment(.leading)
				.frame(width: 40, height: 40, alignment: .center)
				.padding(.horizontal)
				.overlay {
					RoutePickerButton()
						.zIndex(50)
				}
				.glassEffect(Glass.clear.interactive(), in: Circle())

				Spacer()
			}
		}
	}

	/// A single glyph doing shuffle's job on tap and repeat's on long-press, mirroring Apple Music's own
	/// now-playing row (which only has room for one icon in this slot): tapping always toggles shuffle;
	/// holding cycles `repeatMode`, taking over the glyph — and the accent tint — while active.
	@ViewBuilder
	private var shuffleRepeatButton: some View {
		if PlaybackSource.isRemote {
			self.remoteRepeatButton
		} else {
			self.localShuffleRepeatButton
		}
	}

	/// Unity has no shuffle command, only repeat: tapping cycles the master's repeat mode.
	@ViewBuilder
	private var remoteRepeatButton: some View {
		let mode = RepeatMode(wireValue: UnityEngine.shared.remoteState?.repeatMode ?? "off")

		Image(systemName: mode == .track ? "repeat.1" : "repeat")
			.font(DTFont.text(.body))
			.foregroundStyle(mode == .off ? Color.white.opacity(0.85) : DTColor.accentStart)
			.frame(width: 44, height: 44)
			.contentShape(Rectangle())
			.onTapGesture {
				UnityEngine.shared.sendCommand(.cycleRepeat)
			}
			.sensoryFeedback(.selection, trigger: mode)
	}

	@ViewBuilder
	private var localShuffleRepeatButton: some View {
		let repeatMode = PlayerEngine.shared.repeatMode
		let showingRepeat = repeatMode != .off

		Image(systemName: showingRepeat ? (repeatMode == .track ? "repeat.1" : "repeat") : "shuffle")
			.font(DTFont.text(.body))
			.foregroundStyle(showingRepeat || PlayerEngine.shared.shuffleEnabled ? DTColor.accentStart : Color.white.opacity(0.85))
			.frame(width: 44, height: 44)
			.contentShape(Rectangle())
			.onTapGesture {
				PlayerEngine.shared.toggleShuffle()
			}
			.onLongPressGesture(minimumDuration: 0.25) {
				PlayerEngine.shared.repeatMode = PlayerEngine.shared.repeatMode.next
			}
			.sensoryFeedback(.selection, trigger: repeatMode)
	}
}

/// Mirrors `PlaybackSource.track` into `track` only when it really changes. Its own body is what reads the playback
/// state (cheap: nothing to draw), so the screen that holds it is not redrawn by every report about the same song.
struct PlaybackTrackWatcher: View {
	@Binding var track: MediaRow?

	var body: some View {
		let current = PlaybackSource.track
		Color.clear
			.allowsHitTesting(false)
			.accessibilityHidden(true)
			.onChange(of: current, initial: true) { _, newValue in
				if newValue != self.track { self.track = newValue }
			}
	}
}

private struct NowPlayingHostBadge: View {
	/// "Playing on {device}" while this screen is only mirroring another device (Nafyn Unity slave).
	var body: some View {
		if let host = PlaybackSource.hostLabel {
			Label {
				Text(String(format: String(localized: "unity-playing-on"), host))
			} icon: {
				Image(.nafynUnity)
			}
			.font(DTFont.system(13, weight: .medium))
			.foregroundStyle(Color.white.opacity(0.85))
			.padding(.top, 2)
		}
	}
}
