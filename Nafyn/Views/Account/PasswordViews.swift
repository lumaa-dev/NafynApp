// Made by Lumaa

import SwiftUI
import SwiftData
import Safyn

/// The 6 digits of an authenticator app. Whatever is typed or pasted around them ("123 456") is dropped.
struct TwoFactorCodeField: View {
	@Binding var code: String

	var body: some View {
		TextField(String(localized: "two-factor-code"), text: Binding(
			get: { self.code },
			set: { self.code = String($0.filter { $0.isASCII && $0.isNumber }.prefix(6)) }
		))
		.textContentType(.oneTimeCode)
		.keyboardType(.numberPad)
		.autocorrectionDisabled()
	}
}

/// A new password, typed twice, as the rows of a form's section.
struct NewPasswordFields: View {
	@Binding var password: String
	@Binding var repeated: String

	/// The server's own rule: 8 characters at least, 72 bytes at most.
	static func isValid(_ password: String, repeated: String) -> Bool {
		password.count >= 8 && password.utf8.count <= 72 && password == repeated
	}

	/// What to say under the fields.
	static func hint(_ password: String, repeated: String) -> String {
		password.hasPrefix(repeated) ? String(localized: "password-rule") : String(localized: "password-mismatch")
	}

	var body: some View {
		SecureField(String(localized: "password-new"), text: self.$password)
			.textContentType(.newPassword)
		SecureField(String(localized: "password-repeat"), text: self.$repeated)
			.textContentType(.newPassword)
	}
}

/// The frame of the small account sheets: a form, a Close button and, when there is something to submit, a Save one.
struct AccountSheet<Content: View>: View {
	@Environment(\.dismiss) private var dismiss

	let title: String
	var isBusy = false
	var canSubmit = false
	var submit: (() -> Void)? = nil
	@ViewBuilder let content: () -> Content

	var body: some View {
		NavigationStack {
			Form {
				self.content()
					.sheetRows()
			}
			.scrollContentBackground(.hidden)
			.scrollEdgeEffectStyle(.soft, for: .all)
			.contentColumn(maxWidth: DTLayout.panelWidth)
			.navigationTitle(self.title)
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button {
						self.dismiss()
					} label: {
						Label(String(localized: "close"), systemImage: "xmark")
							.labelStyle(.iconOnly)
					}
					.tint(Color.primary)
				}

				if let submit {
					ToolbarItem(placement: .confirmationAction) {
						Button {
							submit()
						} label: {
							if self.isBusy {
								ProgressView()
									.tint(DTColor.textPrimary)
							} else {
								Label(String(localized: "save"), systemImage: "checkmark")
									.labelStyle(.iconOnly)
							}
						}
						.disabled(self.isBusy || !self.canSubmit)
						.tint(Color.accentColor)
					}
				}
			}
		}
		.sheetBackground()
	}
}

/// Settings > Privacy > Change password, for someone who knows the one they have.
struct ChangePasswordSheet: View {
	@Environment(\.server) private var server: NafynServer?
	@Environment(\.modelContext) private var modelContext
	@Environment(\.dismiss) private var dismiss

	let onChanged: () -> Void

	@State private var current = ""
	@State private var password = ""
	@State private var repeated = ""
	@State private var signOutOthers = false
	@State private var isBusy = false
	@State private var toast = ToastState()

	var body: some View {
		AccountSheet(title: String(localized: "change-password"), isBusy: self.isBusy, canSubmit: !self.current.isEmpty && NewPasswordFields.isValid(self.password, repeated: self.repeated), submit: self.change) {
			Section {
				SecureField(String(localized: "password-current"), text: self.$current)
					.textContentType(.password)
			}

			Section {
				NewPasswordFields(password: self.$password, repeated: self.$repeated)
			} footer: {
				Text(NewPasswordFields.hint(self.password, repeated: self.repeated))
			}

			Section {
				Toggle(String(localized: "sign-out-others"), isOn: self.$signOutOthers)
			}
		}
		.toast(self.toast)
	}

	private func change() {
		guard let server else { return }
		self.isBusy = true
		Task {
			defer { self.isBusy = false }
			do {
				_ = try await server.sendRaw(User.changePassword(currentPassword: self.current, password: self.password, signOutOthers: self.signOutOthers))
				AuthInfo.passwordChanged(to: self.password, on: server, in: self.modelContext)
				self.onChanged()
				self.dismiss()
			} catch {
				self.toast.failure(error)
			}
		}
	}
}

/// Someone who can't log in to this account asked for a new password, and this is the device it was used on last.
struct PasswordRequestSheet: View {
	@Environment(\.server) private var server: NafynServer?
	@Environment(\.modelContext) private var modelContext
	@Environment(\.dismiss) private var dismiss

	let request: PasswordRequest

	@State private var password = ""
	@State private var repeated = ""
	@State private var signOutOthers = false
	@State private var isBusy = false
	@State private var toast = ToastState()

	var body: some View {
		AccountSheet(title: String(localized: "change-password"), isBusy: self.isBusy, canSubmit: NewPasswordFields.isValid(self.password, repeated: self.repeated), submit: self.answer) {
			Section {
				Text("password-request-body \(self.request.device)")
					.foregroundStyle(DTColor.textPrimary)
			}

			Section {
				NewPasswordFields(password: self.$password, repeated: self.$repeated)
			} footer: {
				Text(NewPasswordFields.hint(self.password, repeated: self.repeated))
			}

			Section {
				Toggle(String(localized: "sign-out-others"), isOn: self.$signOutOthers)
			}

			Section {
				Button(role: .destructive) {
					self.send(User.dismissPasswordRequest(id: self.request.id)) {}
				} label: {
					Text("password-request-dismiss")
				}
				.tint(DTColor.dangerText)
				.disabled(self.isBusy)
			}
		}
		.toast(self.toast)
	}

	private func answer() {
		self.send(User.answerPasswordRequest(id: self.request.id, password: self.password, signOutOthers: self.signOutOthers)) {
			guard let server = self.server else { return }
			AuthInfo.passwordChanged(to: self.password, on: server, in: self.modelContext)
		}
	}

	private func send(_ endpoint: User, then: @escaping () -> Void) {
		guard let server else { return }
		self.isBusy = true
		Task {
			defer { self.isBusy = false }
			do {
				_ = try await server.sendRaw(endpoint)
				then()
				self.dismiss()
			} catch {
				self.toast.failure(error)
			}
		}
	}
}

extension View {
	/// Shows ``PasswordRequestSheet`` when someone asks for a new password. Now Playing covers the tabs, so both have it
	/// and `isActive` says which one is in front.
	func passwordRequestSheet(isActive: Bool) -> some View {
		self.sheet(item: Binding(
			get: { isActive ? PasswordRequestMonitor.shared.current : nil },
			set: { if $0 == nil, PasswordRequestMonitor.shared.isPresented { PasswordRequestMonitor.shared.close() } }
		)) { request in
			PasswordRequestSheet(request: request)
				.onAppear { PasswordRequestMonitor.shared.isPresented = true }
				.onDisappear { PasswordRequestMonitor.shared.isPresented = false }
		}
	}
}
