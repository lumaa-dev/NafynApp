// Made by Lumaa

import SwiftUI
import Safyn

/// Writes a notification to other accounts (`Permissions.createNotifications`): a title and a message, nothing
/// attached and leading nowhere. A small sheet (DESIGN.md "Modals / Sheets"): Close leading, Send trailing.
struct NewNotificationSheet: View {
	@Environment(\.server) private var server: NafynServer?
	@Environment(\.dismiss) private var dismiss

	/// Same limits as the server's.
	private static let titleLimit = 80
	private static let bodyLimit = 500

	var onSent: () -> Void

	@State private var title = ""
	@State private var message = ""
	@State private var recipients: [NotificationRecipient] = []
	@State private var chosen: Set<String> = []
	@State private var query = ""
	@State private var recipientsError: Error? = nil
	@State private var isSending = false
	@State private var toast = ToastState()

	private var canSend: Bool {
		!self.isSending
			&& !NetworkMonitor.shared.isOffline
			&& !self.chosen.isEmpty
			&& !self.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
			&& !self.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
	}

	private var shownRecipients: [NotificationRecipient] {
		let query = self.query.trimmingCharacters(in: .whitespaces)
		guard !query.isEmpty else { return self.recipients }
		return self.recipients.filter {
			$0.username.localizedCaseInsensitiveContains(query) || ($0.displayName?.localizedCaseInsensitiveContains(query) ?? false)
		}
	}

	var body: some View {
		NavigationStack {
			Form {
				Section {
					TextField(String(localized: "title"), text: self.$title)
						.onChange(of: self.title) { _, value in
							if value.count > Self.titleLimit { self.title = String(value.prefix(Self.titleLimit)) }
						}
					TextField(String(localized: "notification-message"), text: self.$message, axis: .vertical)
						.lineLimit(3...8)
						.onChange(of: self.message) { _, value in
							if value.count > Self.bodyLimit { self.message = String(value.prefix(Self.bodyLimit)) }
						}
				} footer: {
					Text("\(self.message.count)/\(Self.bodyLimit)")
				}
				.sheetRows()

				Section {
					if let recipientsError {
						// DESIGN.md "Error messages": where the people would have been listed
						Text(recipientsError.localizedDescription)
							.foregroundStyle(DTColor.textPrimary.opacity(0.7))
					} else if self.recipients.isEmpty {
						ProgressView()
							.tint(DTColor.textPrimary)
							.frame(maxWidth: .infinity)
					} else {
						let allChosen = self.chosen.count == self.recipients.count
						Button {
							self.chosen = allChosen ? [] : Set(self.recipients.map(\.id))
						} label: {
							Label(allChosen ? String(localized: "deselect-all") : String(localized: "select-all"), systemImage: allChosen ? "circle" : "checkmark.circle")
						}
						.tint(Color.primary)

						ForEach(self.shownRecipients) { recipient in
							Toggle(isOn: Binding(
								get: { self.chosen.contains(recipient.id) },
								set: { isOn in
									if isOn { self.chosen.insert(recipient.id) } else { self.chosen.remove(recipient.id) }
								}
							)) {
								VStack(alignment: .leading, spacing: 2) {
									Text(recipient.displayName ?? recipient.username)
									Text(verbatim: "@\(recipient.username)")
										.font(DTFont.system(13))
										.foregroundStyle(DTColor.textPrimary.opacity(0.7))
								}
							}
						}
					}
				} header: {
					Text("recipients-\(self.chosen.count)")
				}
				.sheetRows()
			}
			.searchable(text: self.$query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: String(localized: "find-someone"))
			.scrollEdgeEffectStyle(.soft, for: .all)
			.navigationTitle(String(localized: "new-notification"))
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button {
						self.dismiss()
					} label: {
						Label(String(localized: "close"), systemImage: "xmark")
							.labelStyle(.iconOnly)
					}
					.tint(Color.primary)
				}
				ToolbarItem(placement: .confirmationAction) {
					Button {
						self.send()
					} label: {
						Label(String(localized: "send"), systemImage: "paperplane")
							.labelStyle(.iconOnly)
					}
					.disabled(!self.canSend)
					.tint(Color.accentColor)
				}
			}
			.task {
				guard self.recipients.isEmpty, let server else { return }
				do {
					self.recipients = try await server.send(Notifications.recipients)
				} catch {
					self.recipientsError = error
				}
			}
			.toast(self.toast)
		}
		.sheetBackground()
		.presentationDetents([.medium, .large])
	}

	private func send() {
		guard let server, self.canSend else { return }
		self.isSending = true
		Task {
			defer { self.isSending = false }
			do {
				let _: SentNotificationResponse = try await server.send(Notifications.send(
					recipients: Array(self.chosen),
					title: self.title.trimmingCharacters(in: .whitespacesAndNewlines),
					body: self.message.trimmingCharacters(in: .whitespacesAndNewlines)
				))
				Haptics.success()
				self.onSent()
				self.dismiss()
			} catch {
				self.toast.failure(error)
			}
		}
	}
}
