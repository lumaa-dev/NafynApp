// Made by Lumaa

import AuthenticationServices
import SwiftUI
import SwiftData
import Safyn
import UnionToast

struct OnboardingView: View {
	@Environment(\.modelContext) private var modelContext: ModelContext
	@Environment(\.verticalSizeClass) private var verticalSizeClass
	@Environment(\.webAuthenticationSession) private var browser: WebAuthenticationSession

	@Binding var onboarding: OnboardingView.OnboardingSteps

	/// Signing in again to an account whose session ran out: straight to the login form, with a way to another account.
	private let isSigningInAgain: Bool
	private let useAnother: () -> Void

	@FocusState private var codeFocused: Bool
	@State private var signIn: SignIn
	@State private var isForgotPasswordPresented: Bool = false

	@State private var onboardingBusy: Bool = false
	@State private var showError: Bool = false
	@State private var errorMessage: String = ""

	private var isStepCompleted: Bool {
		switch self.onboarding {
			case .welcome:
				return true
			case .server:
				return !self.signIn.serverURL.isEmpty
			case .login:
				return self.signIn.canSubmit
			case .complete:
				return false
		}
	}

	init(onboarding: Binding<OnboardingView.OnboardingSteps>, account: AuthInfo? = nil, useAnother: @escaping () -> Void = {}) {
		self._onboarding = onboarding
		self.isSigningInAgain = account != nil
		self.useAnother = useAnother

		let signIn = SignIn()
		signIn.serverURL = account?.server ?? ""
		signIn.username = account?.username ?? ""
		self._signIn = State(initialValue: signIn)
	}

	var body: some View {
		ZStack {
			DTColor.background
				.ignoresSafeArea()

			// a short window (an iPhone held sideways) scrolls instead of clipping the card and button; keyed
			// on the size class so the keyboard appearing never swaps the tree and drops the text field's focus
			if self.verticalSizeClass == .compact {
				ScrollView {
					self.content
						.padding(.vertical)
				}
				.scrollDismissesKeyboard(.interactively)
			} else {
				self.content
			}
		}
		.toast(isPresented: $showError) {
			Label(self.errorMessage, systemImage: "xmark.seal")
				.foregroundStyle(DTColor.textPrimary)
		}
		.sheet(isPresented: self.$isForgotPasswordPresented) {
			ForgotPasswordSheet(signIn: self.signIn) { account in
				self.perform { try self.finish(account); self.advance() }
			}
		}
	}

	/// Under the login form: a passkey, a forgotten password, another account.
	private var otherWaysIn: some View {
		VStack(spacing: 14) {
			if self.signIn.canUsePasskey {
				Button {
					self.perform {
						guard let account = try await self.signIn.signIn(browser: self.browser) else { return }
						try self.finish(account)
						self.advance()
					}
				} label: {
					Label(String(localized: "login-passkey"), systemImage: "person.badge.key")
						.frame(maxWidth: .infinity, minHeight: 20)
				}
				.buttonStyle(.hollow())
			}

			HStack(spacing: 24) {
				Button(String(localized: "forgot-password")) {
					self.isForgotPasswordPresented = true
				}

				if self.isSigningInAgain {
					Button(String(localized: "use-another-account"), action: self.useAnother)
				}
			}
			.font(DTFont.system(16))
			.foregroundStyle(DTColor.textPrimary)
			.underline()
			.buttonStyle(.plain)
		}
		.disabled(self.onboardingBusy)
	}

	@ViewBuilder
	private var content: some View {
		VStack {
			Spacer()

			VStack(alignment: .leading, spacing: 24.0) {
				VStack(alignment: .leading, spacing: 6.0) {
					onboarding.badge

					Text(onboarding.title)
						.font(DTFont.serif(31))
						.foregroundStyle(DTColor.textPrimary)
						.lineLimit(1)
						.contentTransition(.numericText(countsDown: true))
						.multilineTextAlignment(.leading)

					Text(onboarding.description)
						.font(DTFont.system(18))
						.foregroundStyle(DTColor.textPrimary)
						.multilineTextAlignment(.leading)
				}

				self.stepView
			}
			.padding(18.0)
			.background(DTColor.surfaceSelect, in: RoundedRectangle(cornerRadius: DTRadius.textArea, style: .continuous))
			.overlay(RoundedRectangle(cornerRadius: DTRadius.textArea, style: .continuous).strokeBorder(DTColor.borderSelect, lineWidth: 1))

			Spacer()

			Button {
				self.nextStep()
			} label: {
				HStack(alignment: .center, spacing: 10) {
					Text("onboarding.next")
					Image(systemName: "arrow.forward")
				}
				.frame(maxWidth: .infinity, minHeight: 20)
			}
			.disabled(self.onboardingBusy || !self.isStepCompleted)
			.buttonStyle(.filled())
			.padding(.bottom, self.onboarding == .login ? 0 : nil)

			if self.onboarding == .login {
				self.otherWaysIn
					.padding(.bottom)
			}
		}
		.padding(.horizontal)
		.frame(maxWidth: DTLayout.panelWidth)
	}

	@ViewBuilder
	private var stepView: some View {
		switch self.onboarding {
			case .server:
				TextField(String(localized: "server.url"), text: self.$signIn.serverURL)
					.textFieldStyle(.pill)
					.textContentType(.URL)
					#if !os(macOS)
					.keyboardType(.URL)
					.textInputAutocapitalization(.never)
					#endif
					.autocorrectionDisabled()
					.submitLabel(.next)
					.onSubmit {
						guard self.isStepCompleted && !self.onboardingBusy else { return }
						self.nextStep()
					}
			case .login:
				VStack(alignment: .leading, spacing: 6.0) {
					TextField(String(localized: "username"), text: self.$signIn.username)
						.textFieldStyle(.pill)
						.textContentType(.username)
						#if !os(macOS)
						.keyboardType(.asciiCapable)
						.textInputAutocapitalization(.never)
						#endif
						.autocorrectionDisabled()

					SecureField(String(localized: "password"), text: self.$signIn.password)
						.textFieldStyle(.pill)
						.textContentType(.password)
						.submitLabel(.go)
						.onSubmit {
							guard self.isStepCompleted && !self.onboardingBusy else { return }
							self.nextStep()
						}

					if self.signIn.needsCode {
						TwoFactorCodeField(code: self.$signIn.code)
							.textFieldStyle(.pill)
							.focused(self.$codeFocused)
							.onAppear { self.codeFocused = true }

						Text("two-factor-code-hint")
							.font(DTFont.system(14))
							.fixedSize(horizontal: false, vertical: true)
							.foregroundStyle(DTColor.textPrimary)
					}
				}
			default:
				EmptyView()
		}
	}

	private func nextStep() {
		self.perform {
			try await self.stepAction {
				self.advance()
			}
		}
	}

	private func advance() {
		let allCases: [OnboardingView.OnboardingSteps] = OnboardingView.OnboardingSteps.allCases
		let curI: Int = allCases.firstIndex(of: self.onboarding) ?? 0
		withAnimation {
			self.showError = false
			self.onboarding = allCases[min(curI + 1, allCases.count - 1)]
		}
	}

	/// Runs something the person started, one at a time, and shows why it failed.
	private func perform(_ work: @escaping () async throws -> Void) {
		Task {
			withAnimation { self.onboardingBusy = true }
			defer { withAnimation { self.onboardingBusy = false } }
			do {
				try await work()
			} catch {
				print("[Onboarding Error] - \(error)")
				withAnimation {
					self.errorMessage = error.localizedDescription
					self.showError = true
				}
			}
		}
	}

	private func finish(_ account: SignIn.Account) throws {
		try AuthInfo.save(account, in: self.modelContext)
		UserDefaults.standard.set(true, forKey: "onboarded")
	}

	private func stepAction(onSuccess: () -> Void) async throws {
		switch self.onboarding {
			case .welcome:
				onSuccess()
			case .server:
				_ = try await self.signIn.connect()
				onSuccess()
			case .login:
				// nothing yet: the account asks for a two-factor code, and the form now shows its field
				guard let account = try await self.signIn.signIn() else { return }
				try self.finish(account)
				onSuccess()
			case .complete:
				onSuccess()
		}
	}

	enum OnboardingSteps: CaseIterable, Equatable {
		case welcome
		case server
		case login
		case complete

		var title: String {
			switch self {
				case .welcome:
					"Nafyn"
				case .server:
					String(localized: "onboarding.server.title")
				case .login:
					String(localized: "onboarding.login.title")
				case .complete:
					String(localized: "onboarding.complete.title")
			}
		}

		var description: String {
			switch self {
				case .welcome:
					String(localized: "onboarding.welcome")
				case .server:
					String(localized: "onboarding.server")
				case .login:
					String(localized: "onboarding.login")
				case .complete:
					String(localized: "onboarding.complete")
			}
		}

		@ViewBuilder
		var badge: some View {
			let squareSize: CGFloat = 50.0

			ZStack {
				RoundedRectangle(cornerRadius: 14.0, style: .continuous)
					.fill(self.color)
					.frame(width: squareSize, height: squareSize)

				Image(systemName: self.symbol)
					.resizable()
					.scaledToFit()
					.frame(width: squareSize * 0.5, height: squareSize * 0.5)
					.foregroundStyle(Color.white)
			}
		}

		private var color: Color {
			switch self {
				case .welcome:
					DTColor.accentStart
				case .server:
					Color.gray
				case .login:
					Color.orange
				case .complete:
					Color.green
			}
		}

		private var symbol: String {
			switch self {
				case .welcome:
					"hand.wave.fill"
				case .server:
					"server.rack"
				case .login:
					"person.crop.square.filled.and.at.rectangle.fill"
				case .complete:
					"checkmark"
			}
		}
	}
}
