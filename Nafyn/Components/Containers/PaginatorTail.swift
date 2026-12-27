// Made by Lumaa

import SwiftUI
import Safyn

/// What stands after the loaded rows of a paginated list: a skeleton row for every item still on the server, or the
/// error that stopped it, with a way to go on. Put it after the rows' own `ForEach`, in a lazy container.
struct PaginatorTailRows<Item: Codable & Sendable & Identifiable & Hashable>: View {
	let paginator: Paginator<Item>
	var showsCover: Bool = true
	var verticalPadding: CGFloat = 2

	var body: some View {
		let start = self.paginator.items.count
		ForEach(start ..< start + self.paginator.remaining, id: \.self) { position in
			SkeletonTrackRow(showsCover: self.showsCover, verticalPadding: self.verticalPadding, variant: position)
				.listRowSeparator(.hidden)
				.onAppear { self.paginator.skeletonAppeared(at: position) }
				.onDisappear { self.paginator.skeletonDisappeared(at: position) }
		}

		PaginatorError(paginator: self.paginator)
	}
}

/// The same for a grid of cards: put it in the ``FoldGrid`` itself, after the cards, so the skeletons take the next
/// cells. The error goes under the grid (``PaginatorError``).
struct PaginatorTailCards<Item: Codable & Sendable & Identifiable & Hashable>: View {
	let paginator: Paginator<Item>

	var body: some View {
		let start = self.paginator.items.count
		ForEach(start ..< start + self.paginator.remaining, id: \.self) { position in
			SkeletonMusicCard(type: .highlight)
				.onAppear { self.paginator.skeletonAppeared(at: position) }
				.onDisappear { self.paginator.skeletonDisappeared(at: position) }
		}
	}
}

/// DESIGN.md "Error messages": where the items should have been, with a way to try again. Nothing without an error.
struct PaginatorError<Item: Codable & Sendable & Identifiable & Hashable>: View {
	let paginator: Paginator<Item>

	var body: some View {
		if let error = self.paginator.error {
			VStack(spacing: 12) {
				Text(error.localizedDescription)
					.font(DTFont.system(16))
					.foregroundStyle(DTColor.textPrimary.opacity(0.7))
					.multilineTextAlignment(.center)

				Button(String(localized: "retry")) {
					Task { await self.paginator.retry() }
				}
				.buttonStyle(.hollow())
			}
			.frame(maxWidth: .infinity)
			.padding()
			.listRowSeparator(.hidden)
			.listRowBackground(Color.clear)
		}
	}
}
