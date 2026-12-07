// Made by Lumaa

import SwiftUI
import Safyn

/// Settings → Changelog: what changed in Nafyn (server and web, the iPhone/iPad app, the Android app), newest first,
/// one day or period of days per section. Written in English for every language, like the server sends it.
struct ChangelogView: View {
	@Environment(\.server) private var server: NafynServer?

	var body: some View {
		AsyncContentView(
			load: { () async throws -> [ChangelogEntry] in
				guard let server else { throw NafynError.unauthenticated }
				return try await server.send(Changelog.list)
			},
			skeleton: { AnyView(SkeletonTextLines()) },
			showsBackground: false
		) { entries, _ in
			Form {
				Section {
					Text("changelog-intro")
						.font(DTFont.text(.footnote))
						.foregroundStyle(DTColor.textPrimary.opacity(0.7))
				}

				if entries.isEmpty {
					Text("changelog-empty")
						.foregroundStyle(DTColor.textPrimary.opacity(0.7))
				}

				ForEach(entries) { entry in
					Section {
						ForEach(Array(entry.changes.enumerated()), id: \.offset) { _, change in
							VStack(alignment: .leading, spacing: 6) {
								// the platform is written out, never told by a colour
								Text(Self.platformName(change.platform))
									.font(DTFont.system(12, weight: .semibold))
									.foregroundStyle(DTColor.textPrimary)
									.padding(.horizontal, 8)
									.padding(.vertical, 2)
									.overlay(Capsule().strokeBorder(DTColor.textPrimary, lineWidth: 1))
								Text(verbatim: change.text)
									.foregroundStyle(DTColor.textPrimary)
									.environment(\.locale, Locale(identifier: "en"))
							}
							.padding(.vertical, 2)
						}
					} header: {
						Text(verbatim: entry.label)
							.font(DTFont.serif(22))
							.foregroundStyle(DTColor.textPrimary)
							.textCase(nil)
					}
				}
			}
			.scrollContentBackground(.hidden)
		}
		.background(DTColor.background.ignoresSafeArea())
		.navigationTitle(String(localized: "changelog"))
	}

	private static func platformName(_ platform: ChangelogPlatform) -> String {
		switch platform {
			case .nafyn: String(localized: "changelog-nafyn")
			case .ios: String(localized: "changelog-ios")
			case .android: String(localized: "changelog-android")
		}
	}
}
