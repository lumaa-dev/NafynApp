// Made by Lumaa

import Foundation
import Safyn

extension NafynServer {
	/// A featured track's banner (`Featured.banner(id:token:version:)`), `nil` when it has none (the banner is then
	/// the track's cover, blurred). The token rides in the query: the image loader can't set headers.
	func featuredBannerURL(_ featured: FeaturedTrack) -> URL? {
		guard let version = featured.banner else { return nil }
		let endpoint = Featured.banner(id: featured.id, token: self.authToken, version: version)
		guard var components = URLComponents(url: self.instance.baseURL, resolvingAgainstBaseURL: false) else { return nil }
		components.path += endpoint.path
		components.queryItems = endpoint.queries
		return components.url
	}
}
