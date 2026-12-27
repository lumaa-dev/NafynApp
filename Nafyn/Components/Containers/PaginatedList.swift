// Made by Lumaa

import SwiftUI
import Safyn

/// A `List`-based infinite-scroll wrapper around a ``Paginator``: fetches the first page on appear,
/// loads more as the user nears the tail, and supports pull-to-refresh.
struct PaginatedList<Item: Codable & Sendable & Identifiable & Hashable, RowContent: View>: View {
	@State var paginator: Paginator<Item>

	@ViewBuilder let row: (Item) -> RowContent

	var body: some View {
		List {
			ForEach(self.paginator.items) { item in
				self.row(item)
					.onAppear { self.paginator.loadNextPageIfNeeded(currentItem: item) }
			}

			PaginatorTailRows(paginator: self.paginator)
		}
		.listStyle(.insetGrouped)
		.scrollContentBackground(.hidden)
		.scrollEdgeEffectStyle(.soft, for: .all)
		.contentColumn()
		.background(DTColor.background.ignoresSafeArea())
		.task {
			guard self.paginator.items.isEmpty else { return }
			await self.paginator.reset()
		}
		.refreshable {
			await self.paginator.reset()
		}
	}
}
