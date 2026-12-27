// Made by Lumaa

import AuthenticationServices
import SwiftUI
import SwiftData
import Safyn

struct LocalAccountsSettingsSection: View {
	@Environment(\.server) private var server: NafynServer?
	@Environment(\.modelContext) private var modelContext: ModelContext
	@Query private var auths: [AuthInfo]

	@State private var showingAddAccount = false

	private var sortedAuths: [AuthInfo] {
		self.auths.sorted { lhs, rhs in
			if lhs.defaultAuth != rhs.defaultAuth {
				return lhs.defaultAuth && !rhs.defaultAuth
			}
			if lhs.server != rhs.server {
				return lhs.server.localizedCaseInsensitiveCompare(rhs.server) == .orderedAscending
			}
			return lhs.username.localizedCaseInsensitiveCompare(rhs.username) == .orderedAscending
		}
	}

	var body: some View {
		Section {
			ForEach(self.sortedAuths) { auth in
				HStack(spacing: 12) {
					Image(systemName: auth.defaultAuth ? "checkmark.circle.fill" : "person.crop.circle")
						.imageScale(.large)
						.foregroundStyle(auth.defaultAuth ? DTColor.statusSuccess : DTColor.textPrimary.opacity(0.35))

					VStack(alignment: .leading, spacing: 2) {
						Text(auth.username)
							.foregroundStyle(DTColor.textPrimary)
						Text(auth.server)
							.font(DTFont.text(.footnote))
							.foregroundStyle(DTColor.textPrimary.opacity(0.55))
							.lineLimit(1)
					}

					Spacer()

					if !auth.defaultAuth {
						Button(String(localized: "switch")) {
							self.activate(auth)
						}
						.buttonStyle(.borderless)
					}
				}
				.swipeActions {
					Button(role: .destructive) {
						self.delete(auth)
					} label: {
						Label(String(localized: "delete"), systemImage: "trash")
					}
					.tint(DTColor.dangerText)
				}
			}

			Button {
				self.showingAddAccount = true
			} label: {
				Label(String(localized: "add-account"), systemImage: "plus")
			}
		}
		header: {
			Text(String(localized: "app-accounts"))
		} footer: {
			Text(String(localized: "app-accounts-footer"))
		}
		.sheet(isPresented: self.$showingAddAccount) {
			AddLocalAccountSheet()
		}
	}

	private func activate(_ auth: AuthInfo) {
		for savedAuth in self.auths {
			savedAuth.defaultAuth = savedAuth.id == auth.id
		}
		try? self.modelContext.save()
	}

	private func delete(_ auth: AuthInfo) {
		let wasDefault = auth.defaultAuth

		// removing the account in use signs it out server-side too, which drops this login's push tokens
		if wasDefault {
			PushManager.shared.signOut(server: self.server)
		}
		self.modelContext.delete(auth)

		if wasDefault, let nextAuth = self.auths.first(where: { $0.id != auth.id }) {
			nextAuth.defaultAuth = true
		}

		try? self.modelContext.save()
	}
}

private struct AddLocalAccountSheet: View {
	@Environment(\.dismiss) private var dismiss
	@Environment(\.modelContext) private var modelContext: ModelContext
	@Environment(\.webAuthenticationSession) private var browser: WebAuthenticationSession

	@State private var signIn = SignIn()
	@State private var isForgotPasswordPresented = false
	@State private var isSaving = false
	@State private var errorMessage: String? = nil

	var body: some View {
		AccountSheet(title: String(localized: "add-account"), isBusy: self.isSaving, canSubmit: !self.signIn.serverURL.isEmpty && self.signIn.canSubmit, submit: { self.add { try await self.signIn.signIn() } }) {
			Section {
				TextField(String(localized: "server.url"), text: self.$signIn.serverURL)
					.textContentType(.URL)
					.keyboardType(.URL)
					.textInputAutocapitalization(.never)
					.autocorrectionDisabled()

				TextField(String(localized: "username"), text: self.$signIn.username)
					.textContentType(.username)
					.keyboardType(.asciiCapable)
					.textInputAutocapitalization(.never)
					.autocorrectionDisabled()

				SecureField(String(localized: "password"), text: self.$signIn.password)
					.textContentType(.password)
			}

			if self.signIn.needsCode {
				Section {
					TwoFactorCodeField(code: self.$signIn.code)
				} footer: {
					Text("two-factor-code-hint")
				}
			}

			if let errorMessage {
				Section {
					Text(errorMessage)
						.foregroundStyle(DTColor.dangerText)
				}
			}

			Section {
				if self.signIn.canUsePasskey {
					Button {
						self.add { try await self.signIn.signIn(browser: self.browser) }
					} label: {
						Label(String(localized: "login-passkey"), systemImage: "person.badge.key")
					}
				}

				Button {
					self.isForgotPasswordPresented = true
				} label: {
					Label(String(localized: "forgot-password"), systemImage: "questionmark.circle")
				}
			}
			.tint(Color.primary)
			.disabled(self.signIn.serverURL.isEmpty || self.isSaving)
		}
		.sheet(isPresented: self.$isForgotPasswordPresented) {
			ForgotPasswordSheet(signIn: self.signIn) { account in
				self.add { account }
			}
		}
	}

	/// `nil` from `account` means there is nothing to save yet (a two-factor code is asked for, the browser was closed).
	private func add(_ account: @escaping () async throws -> SignIn.Account?) {
		Task {
			withAnimation {
				self.isSaving = true
				self.errorMessage = nil
			}
			defer { withAnimation { self.isSaving = false } }
			do {
				guard let account = try await account() else { return }
				try AuthInfo.save(account, in: self.modelContext)
				self.dismiss()
			} catch {
				withAnimation { self.errorMessage = error.localizedDescription }
			}
		}
	}
}
