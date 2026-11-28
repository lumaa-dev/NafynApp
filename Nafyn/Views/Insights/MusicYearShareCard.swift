// Made by Lumaa

import SwiftUI
import Safyn

/// A period-agnostic snapshot of what a recap share card shows, decoupled from `YearlyInsights`/
/// `MonthlyInsights` directly so one card view serves both.
struct RecapSummary {
	/// "September" (month name only, no year) for a monthly recap, or "2026" for a yearly one.
	let title: String
	let totalMinutes: Int
	/// Up to 3 top artists.
	let topArtists: [RankedEntity]
	/// Up to 3 top tracks.
	let topTracks: [RankedEntity]
	/// Up to 3 top albums.
	let topAlbums: [RankedEntity]

	init(yearly: YearlyInsights) {
		self.title = String(yearly.year)
		self.totalMinutes = yearly.totals.totalMinutes
		self.topArtists = Array((yearly.top.artist ?? []).prefix(3))
		self.topTracks = Array((yearly.top.track ?? []).prefix(3))
		self.topAlbums = Array((yearly.top.album ?? []).prefix(3))
	}

	init(monthly: MonthlyInsights) {
		let parts = monthly.month.split(separator: "-")
		let month = parts.count == 2 ? Int(parts[1]) ?? 1 : 1
		self.title = InsightsFormat.monthName(month)
		self.totalMinutes = monthly.totals.totalMinutes
		self.topArtists = Array((monthly.top.artist ?? []).prefix(3))
		self.topTracks = Array((monthly.top.track ?? []).prefix(3))
		self.topAlbums = Array((monthly.top.album ?? []).prefix(3))
	}
}

/// The card rendered into an image for sharing a recap's highlights — the same card serves both the monthly and
/// yearly recaps, driven entirely by ``RecapSummary``. 9:16, 360 x 640 points rendered at 3x: 1080 x 1920, like
/// every image Nafyn shares (DESIGN.md "Sharing": Instagram / Snapchat stories).
///
/// Rendered off-screen through `ImageRenderer`, which draws only what it can resolve synchronously —
/// `AsyncImage` would come out blank, so cover art is fetched up front by ``loadCovers(for:)`` and
/// handed in as already-decoded images.
struct MusicYearShareCard: View {
	let summary: RecapSummary
	#if canImport(UIKit)
	let covers: [String: UIImage]
	#else
	let covers: [String: Never]
	#endif

	/// The card's size in points, the same as ``ShareCardView``'s.
	static let size = CGSize(width: 360, height: 640)
	private static let padding: CGFloat = 28
	/// The picture of a section: the #1 of that section, on the right of its row.
	private static let imageSide: CGFloat = 104

	/// The card's sections, in the order they are drawn: at most three, each a row with up to three names on its
	/// left and the picture of its #1 on its right. A kind with nothing ranked has no row at all.
	private var sections: [RecapSection] {
		let all = [
			RecapSection(heading: "top-artists", entities: self.summary.topArtists, isRound: true),
			RecapSection(heading: "top-tracks", entities: self.summary.topTracks, isRound: false),
			RecapSection(heading: "top-albums", entities: self.summary.topAlbums, isRound: false),
		]
		return Array(all.filter { !$0.entities.isEmpty }.prefix(3))
	}

	private struct RecapSection {
		let heading: LocalizedStringKey
		let entities: [RankedEntity]
		let isRound: Bool
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			HStack(alignment: .firstTextBaseline) {
				Text(self.summary.title)
					.font(DTFont.serif(56))
					.foregroundStyle(DTColor.textPrimary)
					.lineLimit(1)
					.minimumScaleFactor(0.5)
					.frame(maxWidth: .infinity, alignment: .leading)

				Text(String("Nafyn"))
					.font(DTFont.serifItalic(16))
					.foregroundStyle(DTColor.textPrimary)
					.lineLimit(1)
			}

			Text(String(localized: "\(self.summary.totalMinutes)-minutes"))
				.font(DTFont.system(15))
				.foregroundStyle(DTColor.textPrimary)
				.lineLimit(1)
				.padding(.bottom, 28)

			VStack(alignment: .leading, spacing: 22) {
				ForEach(Array(self.sections.enumerated()), id: \.offset) { _, section in
					self.row(section)
				}
			}

			Spacer(minLength: 0)
		}
		// a story's top and bottom sit under the app's own controls: the content keeps clear of both edges
		.padding(.horizontal, Self.padding)
		.padding(.vertical, Self.padding * 2)
		.frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
		.background(DTColor.background)
		.environment(\.colorScheme, .dark)
	}

	// MARK: - One section: names on the left, the #1's picture on the right

	@ContentBuilder
	private func row(_ section: RecapSection) -> some View {
		HStack(alignment: .top, spacing: 16) {
			VStack(alignment: .leading, spacing: 6) {
				Text(section.heading)
					.font(DTFont.serifItalic(23))
					.foregroundStyle(DTColor.textPrimary)
					.lineLimit(1)

				ForEach(Array(section.entities.prefix(3).enumerated()), id: \.offset) { index, entity in
					Text("\(index + 1)  \(entity.title ?? entity.entityId)")
						.font(DTFont.system(16))
						.foregroundStyle(DTColor.textPrimary)
						.lineLimit(1)
				}
			}
			.frame(maxWidth: .infinity, alignment: .leading)

			#if canImport(UIKit)
			self.picture(of: section.entities.first, isRound: section.isRound)
			#endif
		}
	}

	#if canImport(UIKit)
	@ContentBuilder
	private func picture(of entity: RankedEntity?, isRound: Bool) -> some View {
		let shape = isRound ? AnyShape(.circle) : AnyShape(RoundedRectangle(cornerRadius: 10))
		if let entity, let image = self.covers[entity.entityId] {
			Image(uiImage: image)
				.resizable()
				.scaledToFill()
				.frame(width: Self.imageSide, height: Self.imageSide)
				.clipShape(shape)
		} else {
			shape
				.fill(DTColor.surfaceSelect)
				.frame(width: Self.imageSide, height: Self.imageSide)
		}
	}

	/// Downloads the artwork the card shows: the #1 of each section, keyed by `entityId`, concurrently. A playlist's
	/// or other relative image is turned into its server URL by `CoverArtLoader.contents(of:)`'s own rules.
	static func loadCovers(for summary: RecapSummary) async -> [String: UIImage] {
		let entities = [summary.topArtists.first, summary.topTracks.first, summary.topAlbums.first].compactMap { $0 }
		var seen = Set<String>()
		let unique = entities.filter { seen.insert($0.entityId).inserted }

		return await withTaskGroup(of: (String, UIImage?).self) { group in
			for entity in unique {
				group.addTask {
					guard let url = entity.cover.flatMap(URL.init(string:)), let data = await CoverArtLoader.shared.contents(of: url), let image = UIImage(data: data) else { return (entity.entityId, nil) }
					return (entity.entityId, image)
				}
			}

			var result: [String: UIImage] = [:]
			for await (id, image) in group {
				if let image { result[id] = image }
			}
			return result
		}
	}
	#endif
}
