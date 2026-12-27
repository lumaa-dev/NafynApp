// Made by Lumaa

import AuthenticationServices
import SwiftUI
import Safyn

/// Settings > Privacy: how the account is logged in to (password, two-factor codes, passkeys).
struct LoginSecuritySections: View {
	@Environment(\.server) private var server: NafynServer?
	@Environment(\.webAuthenticationSession) private var browser: WebAuthenticationSession

	let toast: ToastState

	@State private var twoFactor: TwoFactorStatus? = nil
	@State private var passkeys: [PasskeySummary]? = nil
	@State private var isAddingPasskey = false
	@State private var sheet: Sheet? = nil

	private enum Sheet: String, Identifiable {
		case password, twoFactor
		var id: String { self.rawValue }
	}

	/// Passkeys only exist over a secure connection.
	private var hasPasskeys: Bool {
		self.server?.instance.baseURL.scheme == "https"
	}

	var body: some View {
		Group {
			Section {
				Button {
					self.sheet = .password
				} label: {
					Label(String(localized: "change-password"), systemImage: "key")
						.foregroundStyle(DTColor.textPrimary)
				}
				.tint(Color.primary)
				.disabled(NetworkMonitor.shared.isOffline)
				// on one row, never on the group: there, each section gets a sheet of its own and they close each other
				.task {
					guard self.twoFactor == nil, let server else { return }
					self.twoFactor = try? await server.send(User.twoFactor)
					self.passkeys = try? await server.send(User.passkeys)
				}
				.sheet(item: self.$sheet) { sheet in
					switch sheet {
						case .password:
							ChangePasswordSheet {
								self.toast.success(String(localized: "password-changed"))
							}
						case .twoFactor:
							TwoFactorSheet(isEnabled: self.twoFactor?.enabled ?? false) { status in
								self.twoFactor = status
								self.toast.success(String(localized: status.enabled ? "two-factor-turned-on" : "two-factor-turned-off"))
							}
					}
				}

				if let twoFactor {
					Button {
						self.sheet = .twoFactor
					} label: {
						LabeledContent {
							Text(twoFactor.enabled ? "on" : "off")
								.foregroundStyle(DTColor.textPrimary)
						} label: {
							Label(String(localized: "two-factor-codes"), systemImage: "lock.rotation")
								.foregroundStyle(DTColor.textPrimary)
						}
					}
					.tint(Color.primary)
					.disabled(NetworkMonitor.shared.isOffline)
				}
			} header: {
				Text("login")
			} footer: {
				Text("two-factor-footer")
			}

			if self.hasPasskeys, let passkeys {
				Section {
					ForEach(passkeys) { passkey in
						VStack(alignment: .leading, spacing: 2) {
							Text(passkey.label ?? String(localized: "passkey"))
								.foregroundStyle(DTColor.textPrimary)
							Text(passkey.createdAtDate, style: .date)
								.font(DTFont.text(.footnote))
								.foregroundStyle(DTColor.textPrimary.opacity(0.55))
						}
						.swipeActions {
							Button(role: .destructive) {
								self.delete(passkey)
							} label: {
								Label(String(localized: "delete"), systemImage: "trash")
							}
							.tint(DTColor.dangerText)
							.disabled(NetworkMonitor.shared.isOffline)
						}
					}

					Button {
						self.addPasskey()
					} label: {
						Label(String(localized: "add-passkey"), systemImage: "plus")
					}
					.disabled(self.isAddingPasskey || NetworkMonitor.shared.isOffline)
				} header: {
					Text("passkeys")
				} footer: {
					Text("passkeys-footer")
				}
			}
		}
	}

	/// The passkey is made on the instance's own page, in the system's browser (see `PasskeyPage`).
	private func addPasskey() {
		guard let server else { return }
		self.isAddingPasskey = true
		Task {
			defer { self.isAddingPasskey = false }
			do {
				let ticket: PasskeyTicket = try await server.send(User.passkeyTicket)
				let page = PasskeyPage.registration(on: server.instance, ticket: ticket, label: DeviceManager.shared.deviceName)
				guard let callback = try await self.browser.open(page), page.added(from: callback) else { return }
				self.passkeys = try await server.send(User.passkeys)
				self.toast.success(String(localized: "passkey-added"))
			} catch {
				self.toast.failure(error)
			}
		}
	}

	private func delete(_ passkey: PasskeySummary) {
		guard let server else { return }
		Task {
			do {
				_ = try await server.sendRaw(User.deletePasskey(id: passkey.id))
				self.passkeys?.removeAll { $0.id == passkey.id }
			} catch {
				self.toast.failure(error)
			}
		}
	}
}

/// Turns two-factor codes on (password, key into an authenticator app, first code) or off (password).
struct TwoFactorSheet: View {
	@Environment(\.server) private var server: NafynServer?
	@Environment(\.dismiss) private var dismiss

	let isEnabled: Bool
	let onChanged: (TwoFactorStatus) -> Void

	@State private var password = ""
	@State private var setup: TwoFactorSetup? = nil
	@State private var code = ""
	@State private var isBusy = false
	@State private var toast = ToastState()

	/// Easier to read and to type by hand in groups of four.
	private var spacedSecret: String {
		let secret = Array(self.setup?.secret ?? "")
		return stride(from: 0, to: secret.count, by: 4)
			.map { String(secret[$0..<min($0 + 4, secret.count)]) }
			.joined(separator: " ")
	}

	var body: some View {
		AccountSheet(title: String(localized: "two-factor-codes"), isBusy: self.isBusy, canSubmit: self.setup == nil ? !self.password.isEmpty : self.code.count == 6, submit: self.submit) {
			if let setup {
				Section {
					Text(self.spacedSecret)
						.font(.system(.body, design: .monospaced))
						.foregroundStyle(DTColor.textPrimary)
						.textSelection(.enabled)

					Button {
						UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: setup.secret]], options: [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(120)])
						self.toast.success(String(localized: "two-factor-copied"))
					} label: {
						Label(String(localized: "two-factor-copy"), systemImage: "document.on.document")
					}
					.tint(Color.primary)

					Button {
						guard let url = URL(string: setup.uri) else { return }
						UIApplication.shared.open(url)
					} label: {
						Label(String(localized: "two-factor-open"), systemImage: "arrow.up.forward.app")
					}
					.tint(Color.primary)
				} footer: {
					Text("two-factor-setup-footer")
				}

				Section {
					TwoFactorCodeField(code: self.$code)
				} footer: {
					Text("two-factor-code-hint")
				}
			} else {
				Section {
					SecureField(String(localized: "password"), text: self.$password)
						.textContentType(.password)
				} footer: {
					Text(self.isEnabled ? "two-factor-off-footer" : "two-factor-on-footer")
				}
			}
		}
		.toast(self.toast)
	}

	private func submit() {
		guard let server else { return }
		self.isBusy = true
		Task {
			defer { self.isBusy = false }
			do {
				if self.isEnabled {
					self.finish(try await server.send(User.disableTwoFactor(password: self.password)))
				} else if self.setup == nil {
					self.setup = try await server.send(User.setUpTwoFactor(password: self.password))
					self.password = ""
				} else {
					self.finish(try await server.send(User.confirmTwoFactor(code: self.code)))
				}
			} catch {
				self.toast.failure(error)
			}
		}
	}

	private func finish(_ status: TwoFactorStatus) {
		self.onChanged(status)
		self.dismiss()
	}
}
