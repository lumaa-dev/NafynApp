// Made by Lumaa

import Foundation
import Safyn

/// Watches for someone who can't log in to this account and asks for a new password: the server asks the device the
/// account was used on last, which may be this one. Checked while the app is in front (and when the push about it comes
/// or is opened), silently.
@Observable
final class PasswordRequestMonitor {
	static let shared = PasswordRequestMonitor()

	/// What the sheet shows, see `View.passwordRequestSheet(isActive:)`.
	private(set) var current: PasswordRequest?

	/// Set by the sheet once it is really on screen: another one may have been in the way.
	@ObservationIgnored var isPresented = false

	@ObservationIgnored private weak var server: NafynServer?
	/// Closed without an answer: not brought up again by itself.
	@ObservationIgnored private var closedId: String?
	@ObservationIgnored private var polling: Task<Void, Never>?

	private static let interval: Duration = .seconds(20)

	private init() {}

	func start(server: NafynServer) {
		self.server = server
		self.polling?.cancel()
		self.polling = Task { [weak self] in
			while !Task.isCancelled {
				await self?.check()
				try? await Task.sleep(for: Self.interval)
			}
		}
	}

	/// The app is leaving the foreground, or the account is.
	func stop() {
		self.polling?.cancel()
		self.polling = nil
	}

	func signOut() {
		self.stop()
		self.server = nil
		self.current = nil
	}

	/// - Parameter reopen: The person asked for it (they opened the notification), even if they closed it before.
	func check(reopen: Bool = false) async {
		guard let server else { return }
		guard let answer = try? await server.send(User.passwordRequest) as PendingPasswordRequest else { return }
		if reopen { self.closedId = nil }

		guard let request = answer.request, request.id != self.closedId else {
			// answered elsewhere, or over
			if !self.isPresented || answer.request == nil { self.current = nil }
			return
		}
		if self.current?.id == request.id, !self.isPresented {
			// something else was on screen when it was asked for: ask again
			self.current = nil
			try? await Task.sleep(for: .milliseconds(100))
		}
		self.current = request
	}

	/// The sheet closed, answered or not.
	func close() {
		self.closedId = self.current?.id ?? self.closedId
		self.current = nil
	}
}
