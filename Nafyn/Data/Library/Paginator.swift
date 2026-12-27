// Made by Lumaa

import SwiftUI
import Safyn

/// Generic infinite-scroll pagination state for any Safyn endpoint that returns a ``PaginatedResponse``.
///
/// The server says how many items there are in all (`total`) with every page, so a list draws a skeleton for each of
/// the ones not loaded yet (``PaginatorTailRows``, ``PaginatorTailCards``): its length and its scroll bar are right from
/// the first page, and whichever skeletons are on screen are what gets loaded.
@Observable
final class Paginator<Item: Codable & Sendable & Identifiable & Hashable> {
	private(set) var items: [Item] = []
	private(set) var isLoadingPage = false
	private(set) var hasMore = true
	private(set) var error: Error? = nil
	/// How many items there are in all; `nil` until the first page came.
	private(set) var total: Int? = nil

	private var currentPage = 0
	/// Loaded items removed since the last page was asked for: the server's pages have moved back by as many, so the
	/// next one starts that much earlier (what was already loaded is skipped).
	@ObservationIgnored private var removedSincePage = 0
	/// The skeletons on screen, by their position in the whole list.
	@ObservationIgnored private var visibleSkeletons: Set<Int> = []
	@ObservationIgnored private var isFilling = false

	private let pageSize: Int
	private let fetchPage: (_ page: Int, _ limit: Int) async throws -> PaginatedResponse<Item>

	init(pageSize: Int = 50, seed: PaginatedResponse<Item>? = nil, fetchPage: @escaping (Int, Int) async throws -> PaginatedResponse<Item>) {
		self.pageSize = pageSize
		self.fetchPage = fetchPage

		if let seed {
			self.items = seed.items
			self.currentPage = seed.page
			self.hasMore = seed.hasMore
			self.total = seed.total
		}
	}

	/// How many items are still on the server: as many skeletons to draw. A few while the first page is on its way.
	var remaining: Int {
		if self.error != nil { return 0 }
		guard self.hasMore else { return 0 }
		guard let total else { return 8 }
		return max(total - self.items.count, self.isLoadingPage ? 1 : 0)
	}

	/// Loads the first page, replacing any existing items. Call from `.task`/`.refreshable`.
	func reset() async {
		self.currentPage = 0
		self.removedSincePage = 0
		self.visibleSkeletons = []
		self.items = []
		self.hasMore = true
		self.error = nil
		await self.loadMore()
	}

	/// Loads the next page, appending to `items`. No-op while already loading or once `hasMore` is `false`.
	func loadMore() async {
		guard !self.isLoadingPage, self.hasMore else { return }

		self.isLoadingPage = true
		defer { self.isLoadingPage = false }

		let removed = self.removedSincePage
		let pagesBack = (removed + self.pageSize - 1) / self.pageSize
		let nextPage = max(1, self.currentPage + 1 - pagesBack)
		do {
			let page = try await self.fetchPage(nextPage, self.pageSize)
			let known = Set(self.items.map(\.id))
			self.items.append(contentsOf: page.items.filter { !known.contains($0.id) })
			self.currentPage = page.page
			self.removedSincePage -= removed
			self.hasMore = page.hasMore
			self.total = page.total
			self.error = nil
		} catch {
			self.error = error
		}
	}

	/// Loads every page still missing: "Select all", or playing a whole list, is about all of it, not about what was
	/// scrolled to. Throws what stopped it.
	func loadAll() async throws {
		self.error = nil
		while self.hasMore {
			try Task.checkCancellation()
			if self.isLoadingPage {
				try await Task.sleep(for: .milliseconds(40))
			} else {
				await self.loadMore()
			}
			if let error = self.error { throw error }
		}
	}

	/// Tries again after a page failed, where the list stopped.
	func retry() async {
		self.error = nil
		await self.loadMore()
	}

	/// Removes items matching `predicate` from the already-loaded list, e.g. after a successful delete.
	func remove(where predicate: (Item) -> Bool) {
		let before = self.items.count
		self.items.removeAll(where: predicate)
		let removed = before - self.items.count
		self.removedSincePage += removed
		self.total = self.total.map { max(0, $0 - removed) }
	}

	/// Inserts a freshly created item at the front of the already-loaded list.
	func prepend(_ item: Item) {
		self.items.insert(item, at: 0)
		self.total = self.total.map { $0 + 1 }
	}

	/// Mutates the already-loaded item with the given `id` in place, e.g. after a partial update.
	func update(id: Item.ID, transform: (inout Item) -> Void) {
		guard let index = self.items.firstIndex(where: { $0.id == id }) else { return }
		transform(&self.items[index])
	}

	/// Rewrites the already-loaded items in place, e.g. after marking several as read. Same items, same order.
	func updateAll(_ transform: (Item) -> Item) {
		self.items = self.items.map(transform)
	}

	/// Reorders the already-loaded list in place, e.g. for drag-to-reorder — the caller is responsible
	/// for persisting the new order server-side.
	func move(fromOffsets: IndexSet, toOffset: Int) {
		self.items.move(fromOffsets: fromOffsets, toOffset: toOffset)
	}

	/// Call from a row's `.onAppear` — triggers `loadMore()` once the visible item is near the tail.
	func loadNextPageIfNeeded(currentItem: Item) {
		guard self.error == nil, let index = self.items.firstIndex(where: { $0.id == currentItem.id }) else { return }
		let thresholdIndex = self.items.index(self.items.endIndex, offsetBy: -5, limitedBy: self.items.startIndex) ?? self.items.startIndex
		guard index >= thresholdIndex else { return }

		Task { await self.loadMore() }
	}

	/// The skeleton standing at `position` in the list came on screen: pages are loaded until it is replaced, or gone.
	func skeletonAppeared(at position: Int) {
		self.visibleSkeletons.insert(position)
		guard !self.isFilling else { return }
		self.isFilling = true
		Task {
			defer { self.isFilling = false }
			while self.hasMore, self.error == nil {
				self.visibleSkeletons = self.visibleSkeletons.filter { $0 >= self.items.count }
				if self.visibleSkeletons.isEmpty { break }
				if self.isLoadingPage {
					try? await Task.sleep(for: .milliseconds(60))
				} else {
					await self.loadMore()
					// lets the new rows push away the skeletons that are no longer needed before asking for more
					try? await Task.sleep(for: .milliseconds(60))
				}
			}
		}
	}

	func skeletonDisappeared(at position: Int) {
		self.visibleSkeletons.remove(position)
	}
}
