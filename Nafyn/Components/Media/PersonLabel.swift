// Made by Lumaa

import SwiftUI
import Safyn

/// Somebody, on one line: their picture and their name. The picture is left out when they have none (or on a server
/// that doesn't send it), the name always says who it is.
struct PersonLabel: View {
	@Environment(\.server) private var server: NafynServer?

	struct Person: Hashable, Identifiable {
		let id: String
		let name: String
		/// The version of their picture (`NafynUser.avatar`), `nil` when they have none.
		let avatar: String?
	}

	let person: Person
	var pictureSize: CGFloat = 18

	var body: some View {
		HStack(spacing: self.pictureSize / 3) {
			if let url = self.server?.avatarURL(userId: self.person.id, version: self.person.avatar) {
				CoverImage(url: url, cornerRadius: 0)
					.frame(width: self.pictureSize, height: self.pictureSize)
					.clipShape(Circle())
					.accessibilityHidden(true)
			}
			Text(verbatim: self.person.name)
				.lineLimit(1)
		}
	}
}

extension PersonLabel.Person {
	init(_ user: NafynUser) {
		self.init(id: user.id, name: user.displayName ?? user.username, avatar: user.avatar)
	}

	init(_ owner: LibraryMediaEntry.Owner) {
		self.init(id: owner.userId, name: owner.displayName ?? owner.username, avatar: owner.avatar)
	}

	init(_ user: LibraryUser) {
		self.init(id: user.id, name: user.displayName ?? user.username, avatar: user.avatar)
	}
}
