// Made by Lumaa

import SwiftUI
import UIKit

/// Calls `action` once the presentation that brought this view on screen has finished. SwiftUI's `onAppear` runs
/// before the transition starts; `viewDidAppear` runs after it.
struct PresentationCompletionReader: UIViewControllerRepresentable {
	let action: () -> Void

	func makeUIViewController(context: Context) -> Controller {
		Controller(action: self.action)
	}

	func updateUIViewController(_ controller: Controller, context: Context) {}

	final class Controller: UIViewController {
		private let action: () -> Void

		init(action: @escaping () -> Void) {
			self.action = action
			super.init(nibName: nil, bundle: nil)
		}

		required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

		override func viewDidAppear(_ animated: Bool) {
			super.viewDidAppear(animated)
			// after the flight riding on the same transition has ended too
			Task { [action] in
				try? await Task.sleep(for: .milliseconds(150))
				action()
			}
		}
	}
}
