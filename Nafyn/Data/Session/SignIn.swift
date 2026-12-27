// Made by Lumaa

import AuthenticationServices
import Foundation
import SwiftData
import SwiftUI
import Safyn

/// Signing in to an instance, as the first launch and "Add account" both do: password, two-factor code, passkey.
///
/// The password is sent alone first; an account with two-factor codes makes the server ask for one, and
/// ``needsCode`` tells the form to show its field.
@Observable
final class SignIn {
	var serverURL = ""
	var username = "" {
		didSet {
			// another account may have no two-factor codes
			guard oldValue != self.username else { return }
			self.needsCode = false
			self.code = ""
		}
	}
	var password = ""
	var code = ""

	private(set) var needsCode = false

	/// The server, once it answered as a Nafyn one. Dropped when another address is typed.
	private var connected: (address: String, server: NafynServer)?

	/// Someone who signed in: what an ``AuthInfo`` is made of.
	struct Account {
		let server: String
		let username: String
		/// Empty after a passkey: the app then has nothing to sign in again with by itself.
		let password: String
		let token: String
	}

	var canSubmit: Bool {
		!self.username.isEmpty && !self.password.isEmpty && (!self.needsCode || self.code.count == 6)
	}

	/// A passkey belongs to a web address and browsers only use it over a secure connection.
	var canUsePasskey: Bool {
		!self.serverURL.lowercased().hasPrefix("http://")
	}

	/// The server typed in, checked to be a Nafyn one.
	func connect() async throws -> NafynServer {
		var address = self.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
		if !address.lowercased().hasPrefix("http://") && !address.lowercased().hasPrefix("https://") {
			address = "https://\(address)"
		}
		while address.hasSuffix("/") {
			address.removeLast()
		}
		if let connected, connected.address == address { return connected.server }

		guard let url = URL(string: address) else { throw NafynError.invalidURL }
		let instance = try await NafynInstance.connect(appName: "Nafyn on \(DeviceManager.shared.deviceName)", to: url)
		let server = NafynServer(instance: instance)
		self.connected = (address, server)
		self.serverURL = address
		return server
	}

	/// Signs in with the password. `nil` when the account asks for a two-factor code, which the form then shows.
	func signIn() async throws -> Account? {
		let server = try await self.connect()
		do {
			let response: AuthResponse = try await server.send(Auth.login(username: self.username, password: self.password, code: self.needsCode ? self.code : nil))
			return self.account(response, password: self.password)
		} catch NafynError.server(_, let error) where error.code == NuxtError.Code.totpRequired {
			self.needsCode = true
			return nil
		}
	}

	/// Signs in on the instance's own passkey page, in the system's browser (see `PasskeyPage`). `nil` when it was closed.
	func signIn(browser: WebAuthenticationSession) async throws -> Account? {
		let server = try await self.connect()
		let page = PasskeyPage.login(on: server.instance)
		guard let callback = try await browser.open(page), let exchange = page.exchange(from: callback) else { return nil }
		let response: AuthResponse = try await server.send(exchange)
		return self.account(response, password: "")
	}

	/// What a new password set with a two-factor code signs in with.
	func account(_ response: AuthResponse, password: String) -> Account {
		Account(server: self.serverURL, username: response.user.username, password: password, token: response.token)
	}
}

extension WebAuthenticationSession {
	/// Shows an instance's passkey page and waits for the address it ends on. `nil` when the person closed it.
	func open(_ page: PasskeyPage) async throws -> URL? {
		do {
			// ephemeral: nothing of the browser's own session is needed, and no "wants to sign in" question is asked first
			return try await self.authenticate(using: page.url, callback: .customScheme(PasskeyPage.callbackScheme), preferredBrowserSession: .ephemeral, additionalHeaderFields: [:])
		} catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
			return nil
		}
	}
}

extension AuthInfo {
	/// Saves an account that just signed in and makes it the one the app uses. An account signed in again keeps its place.
	static func save(_ account: SignIn.Account, in context: ModelContext) throws {
		let saved = try context.fetch(FetchDescriptor<AuthInfo>())
		for auth in saved {
			auth.defaultAuth = false
		}

		let expires = Date.now.addingTimeInterval(60 * 60 * 24 * 7)
		if let known = saved.first(where: { $0.server == account.server && $0.username.caseInsensitiveCompare(account.username) == .orderedSame }) {
			known.password = account.password
			known.token = account.token
			known.tokenExpire = expires
			known.defaultAuth = true
		} else {
			context.insert(AuthInfo(server: account.server, username: account.username, password: account.password, token: account.token, tokenExpire: expires, defaultAuth: true))
		}
		try context.save()
	}

	/// The account's password was changed from this app: the saved one follows, or the next silent sign-in would fail.
	static func passwordChanged(to password: String, on server: NafynServer, in context: ModelContext) {
		guard let auth = try? context.fetch(FetchDescriptor<AuthInfo>()).first(where: { $0.token == server.authToken }) else { return }
		auth.password = password
		try? context.save()
	}
}
