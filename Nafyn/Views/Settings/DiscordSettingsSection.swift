// Made by Lumaa

import AuthenticationServices
import SwiftUI
import Safyn

/// Discord Rich Presence: the server shows the playing song on the Discord account once one is connected, whichever
/// device plays it, so nothing here touches playback. The account is connected on Discord's own page, in the system's
/// browser (see `DiscordAuthorization`).
struct DiscordSettingsSection: View {
	@Environment(\.server) private var server: NafynServer?
	@Environment(\.webAuthenticationSession) private var browser: WebAuthenticationSession

	@State private var connection: DiscordConnection?
	@State private var isBusy = false
	@State private var toast = ToastState()

	var body: some View {
		Group {
			Section {
				if let connection {
					if let username = connection.username {
						LabeledContent(String(localized: "discord-account"), value: username)

						Picker(String(localized: "discord-display"), selection: Binding(
							get: { connection.display },
							set: { self.setDisplay($0) }
						)) {
							ForEach(DiscordConnection.Display.allCases, id: \.self) { display in
								Text(display.label)
									.tag(display)
							}
						}
						.disabled(self.isBusy || NetworkMonitor.shared.isOffline)
					} else {
						Button {
							self.connect()
						} label: {
							Label(String(localized: "discord-connect"), systemImage: "link")
								.foregroundStyle(Color.primary)
						}
						.tint(Color.primary)
						.disabled(self.isBusy || NetworkMonitor.shared.isOffline || !connection.available || !connection.historyEnabled)
					}
				} else {
					ProgressView()
						.tint(DTColor.textPrimary)
				}
			} footer: {
				VStack(alignment: .leading, spacing: 4) {
					Text("discord-footer")
					if let notice = self.connection?.notice {
						Text(notice)
					}
				}
			}

			if self.connection?.isConnected == true {
				Section {
					Button(role: .destructive) {
						self.disconnect()
					} label: {
						Text("discord-disconnect")
					}
					.tint(DTColor.dangerText)
					.disabled(self.isBusy || NetworkMonitor.shared.isOffline)
				}
			}
		}
		.task { await self.load() }
		.toast(self.toast)
	}

	private func load() async {
		guard let server else { return }
		do {
			self.connection = try await server.send(User.discord)
		} catch {
			self.toast.failure(error)
		}
	}

	private func connect() {
		self.run { server in
			let page: DiscordAuthorization = try await server.send(User.authorizeDiscord)
			guard let callback = try await self.browser.open(page) else { return }
			guard let connect = DiscordAuthorization.connection(from: callback) else {
				if DiscordAuthorization.wasRefused(callback) {
					self.toast.failure(String(localized: "discord-refused"))
				}
				return
			}
			self.connection = try await server.send(connect)
			self.toast.success(String(localized: "discord-connected"))
		}
	}

	private func setDisplay(_ display: DiscordConnection.Display) {
		self.run { server in
			self.connection = try await server.send(User.updateDiscord(display: display))
		}
	}

	private func disconnect() {
		self.run { server in
			let _: RemovedResponse = try await server.send(User.disconnectDiscord)
			await self.load()
		}
	}

	private func run(_ work: @escaping (NafynServer) async throws -> Void) {
		guard let server, !self.isBusy else { return }
		self.isBusy = true
		Task {
			defer { self.isBusy = false }
			do {
				try await work(server)
			} catch {
				self.toast.failure(error)
			}
		}
	}
}

private extension DiscordConnection {
	/// Why nothing can be connected, or is shown.
	var notice: String? {
		if !self.available { return String(localized: "discord-unavailable") }
		if !self.historyEnabled { return self.isConnected ? String(localized: "discord-history-off-connected") : String(localized: "discord-history-off") }
		if !self.unityEnabled { return String(localized: "discord-unity-off") }
		return nil
	}
}

private extension DiscordConnection.Display {
	var label: String {
		switch self {
			case .track: String(localized: "discord-display-track")
			case .album: String(localized: "discord-display-album")
			case .artist: String(localized: "discord-display-artist")
			case .nafyn: String(localized: "discord-display-nafyn")
		}
	}
}

private extension WebAuthenticationSession {
	/// Shows Discord's authorization page and waits for the address it ends on. `nil` when the person closed it.
	func open(_ page: DiscordAuthorization) async throws -> URL? {
		do {
			// shared: someone logged in to Discord in the browser only has to accept
			return try await self.authenticate(using: page.url, callback: .customScheme(DiscordAuthorization.callbackScheme), preferredBrowserSession: .shared, additionalHeaderFields: [:])
		} catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
			return nil
		}
	}
}
