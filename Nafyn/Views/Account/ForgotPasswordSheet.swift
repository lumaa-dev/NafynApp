// Made by Lumaa

import SwiftUI
import Safyn

/// "Forgot your password?" at sign-in. Nafyn has no e-mail address to write to: the way back in is a device that is
/// still logged in, which chooses the new password, or a two-factor code.
struct ForgotPasswordSheet: View {
	@Environment(\.dismiss) private var dismiss

	let signIn: SignIn
	/// Changed with a two-factor code, which signs in too.
	let onSignedIn: (SignIn.Account) -> Void

	@State private var step: Step = .account
	@State private var username: String
	@State private var methods: [PasswordResetOptions.Method] = []
	@State private var ticket: PasswordRequestTicket? = nil
	@State private var outcome: PasswordRequestState.Status = .pending
	@State private var code = ""
	@State private var password = ""
	@State private var repeated = ""
	@State private var isBusy = false
	@State private var toast = ToastState()

	private enum Step {
		case account, choice, none, session, totp
	}

	init(signIn: SignIn, onSignedIn: @escaping (SignIn.Account) -> Void) {
		self.signIn = signIn
		self.onSignedIn = onSignedIn
		self._username = State(initialValue: signIn.username)
	}

	private var canSubmit: Bool {
		switch self.step {
			case .account: !self.username.isEmpty
			case .totp: self.code.count == 6 && NewPasswordFields.isValid(self.password, repeated: self.repeated)
			default: false
		}
	}

	private var submit: (() -> Void)? {
		switch self.step {
			case .account: { self.attempt(self.findMethods) }
			case .totp: { self.attempt(self.reset) }
			default: nil
		}
	}

	var body: some View {
		AccountSheet(title: String(localized: "forgot-password"), isBusy: self.isBusy, canSubmit: self.canSubmit, submit: self.submit) {
			switch self.step {
				case .account:
					Section {
						TextField(String(localized: "username"), text: self.$username)
							.textContentType(.username)
							.keyboardType(.asciiCapable)
							.textInputAutocapitalization(.never)
							.autocorrectionDisabled()
							.submitLabel(.next)
							.onSubmit {
								guard self.canSubmit, !self.isBusy else { return }
								self.submit?()
							}
					} footer: {
						Text("forgot-password-intro")
					}

				case .choice:
					Section {
						self.sessionButton("forgot-password-session")
						self.totpButton
					} header: {
						Text("forgot-password-choose")
					}

				case .none:
					Section {
						Text("forgot-password-none")
							.foregroundStyle(DTColor.textPrimary)
					}

				case .session:
					Section {
						HStack(spacing: 12) {
							if self.outcome == .pending {
								ProgressView()
									.tint(DTColor.textPrimary)
							}
							Text(self.outcomeText)
								.foregroundStyle(DTColor.textPrimary)
						}
					}
					Section {
						if self.outcome != .pending {
							self.sessionButton("forgot-password-again")
						}
						if self.methods.contains(.totp) {
							self.totpButton
						}
					}

				case .totp:
					Section {
						TwoFactorCodeField(code: self.$code)
					} footer: {
						Text("two-factor-code-hint")
					}
					Section {
						NewPasswordFields(password: self.$password, repeated: self.$repeated)
					} footer: {
						Text(NewPasswordFields.hint(self.password, repeated: self.repeated))
					}
			}
		}
		.toast(self.toast)
		// ends with the sheet, or when another request replaces this one
		.task(id: self.ticket?.id) {
			await self.waitForAnswer()
		}
	}

	private var outcomeText: LocalizedStringKey {
		switch self.outcome {
			case .pending: "forgot-password-waiting"
			case .completed: "forgot-password-changed"
			case .dismissed: "forgot-password-dismissed"
			case .expired: "forgot-password-expired"
		}
	}

	private func sessionButton(_ title: LocalizedStringKey) -> some View {
		Button(title) {
			self.attempt(self.askSession)
		}
		.tint(Color.primary)
		.disabled(self.isBusy)
	}

	private var totpButton: some View {
		Button("forgot-password-totp") {
			self.ticket = nil
			self.step = .totp
		}
		.tint(Color.primary)
		.disabled(self.isBusy)
	}

	private func attempt(_ work: @escaping () async throws -> Void) {
		self.isBusy = true
		Task {
			defer { self.isBusy = false }
			do {
				try await work()
			} catch {
				self.toast.failure(error)
			}
		}
	}

	private func findMethods() async throws {
		let options: PasswordResetOptions = try await self.signIn.connect().send(Auth.passwordOptions(username: self.username))
		self.methods = options.methods
		if options.methods.isEmpty {
			self.step = .none
		} else if options.methods.count > 1 {
			self.step = .choice
		} else if options.methods.first == .totp {
			self.step = .totp
		} else {
			try await self.askSession()
		}
	}

	private func askSession() async throws {
		self.ticket = try await self.signIn.connect().send(Auth.requestPassword(username: self.username))
		self.outcome = .pending
		self.step = .session
	}

	/// Asks every few seconds what became of the request, until it is over.
	private func waitForAnswer() async {
		guard let ticket, let server = try? await self.signIn.connect() else { return }
		while !Task.isCancelled {
			try? await Task.sleep(for: .seconds(3))
			guard !Task.isCancelled else { return }
			guard let state = try? await server.send(Auth.passwordRequest(id: ticket.id)) as PasswordRequestState, state.status != .pending else { continue }
			self.outcome = state.status
			if state.status == .completed {
				self.signIn.username = self.username
				self.signIn.password = ""
				try? await Task.sleep(for: .seconds(2))
				self.dismiss()
			}
			return
		}
	}

	private func reset() async throws {
		let response: AuthResponse = try await self.signIn.connect().send(Auth.resetPassword(username: self.username, code: self.code, password: self.password))
		self.onSignedIn(self.signIn.account(response, password: self.password))
		self.dismiss()
	}
}
