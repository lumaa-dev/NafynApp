<div align="center">
    <img src="./.github/assets/NafynApp.png" width=200 />
    <hr />
</div>

**NafynApp** is a native iOS client, written in [SwiftUI](https://developer.apple.com/documentation/swiftui), for a self-hosted [Nafyn](https://github.com/lumaa-dev/Nafyn) music server. It is a single Xcode target with no local Swift packages, built for iPhone, the iPhone Duo folding device and iPad from one code base. The app does not own a music catalog. It is a window onto the user's own server: it signs in, streams audio, mirrors library state, and exposes that state to the system through [Now Playing](https://developer.apple.com/documentation/nowplaying), [Live Activities](https://developer.apple.com/documentation/activitykit), [notifications](https://developer.apple.com/documentation/usernotifications), [Spotlight](https://developer.apple.com/documentation/corespotlight), [App Intents and Siri](https://developer.apple.com/documentation/appintents).

## Architecture at a glance

- **Language and platform:** Swift 5 mode, [SwiftUI](https://developer.apple.com/documentation/swiftui), deployment target iOS 27.0, device families iPhone and iPad (`TARGETED_DEVICE_FAMILY = "1,2"`) on the app and every extension. Dark mode is forced app-wide unless the user picks the System theme.
- **Layering:** `Data/` holds app-wide singletons, one folder per domain (Session, Navigation, Playback, Audio, Library, Artwork, Device, Push). `Views/` holds screens (Tabs, Paths, Player, Playlists, Settings, Insights). `Components/` holds reusable pieces grouped by role (Media, Menus, Containers, Audio, Sharing, Feedback). `DesignSystem/` holds tokens, button and text-field styles, and the adaptive layout helpers. `Extensions/` extends the [Safyn](https://github.com/lumaa-dev/Safyn) networking types. `Intents/` holds App Intents, entities and Spotlight indexing. `Shared/` is a synchronized group compiled into the app and its extensions.
- **Networking is delegated.** The [Safyn](https://github.com/lumaa-dev/Safyn) Swift package (`NafynInstance`, `NafynServer`, typed `NafynEndpoint` enums, response models) owns every API call. The app never adds endpoints by hand: it calls `NafynServer.send(_:)`. Known gaps in Safyn are bridged by local `NafynServer+*` extensions, some of which handle inconsistently shaped server responses leniently.
- **One server per session.** `RootView` tries each saved account (default first) through `NafynInstance.connect` and `NafynServer(...)`, refreshes an expired token through `Auth.login`, then threads the server through a custom `EnvironmentValues` entry (`\.server`). Intents, which can run before any view exists, get it from `AppSession.shared.resolveServer()` instead.
- **Persistence:** a [SwiftData](https://developer.apple.com/documentation/swiftdata) `AuthInfo` model stores server URL, username, password, bearer token and expiry, and is `Codable` for import and export. Playback state (queue, current song, position) is a JSON file in Application Support. The Shared [Keychain](https://developer.apple.com/documentation/security) group carries the server URL and token to the extensions.
- **State and observation:** app singletons such as `PlayerEngine` and `Navigator` use the [Observation](https://developer.apple.com/documentation/observation) framework (`@Observable`).

## Playback

- **Engine:** [`PlayerEngine`](https://developer.apple.com/documentation/avfoundation/avplayer) is an `@Observable` [`NSObject`](https://developer.apple.com/documentation/objectivec/nsobject) singleton wrapping [`AVPlayer`](https://developer.apple.com/documentation/avfoundation/avplayer). It streams with HTTP `Range` requests through `ChunkedStreamLoader`: ten seconds of audio per request, never more than 40 seconds ahead of the playhead. Precise-duration timing is never set on streamed [`AVURLAsset`](https://developer.apple.com/documentation/avfoundation/avurlasset)s, because AVFoundation would otherwise read the whole file.
- **Watchdog:** A started song is watched by `watchdogTick`. An item that fails while loading, or produces no audio for 12 seconds, is reloaded from where it stopped: chunked twice, then directly from the URL. After that the player reports `player-stalled`.
- **Two system integrations, never mixed:** iOS 27 and later use the [Now Playing](https://developer.apple.com/documentation/nowplaying) framework (`MediaSession`), with `PlayerEngine` conforming to `MediaSessionRepresentable`. Earlier systems use [`MPRemoteCommandCenter`](https://developer.apple.com/documentation/mediaplayer/mpremotecommandcenter) and [`MPNowPlayingInfoCenter`](https://developer.apple.com/documentation/mediaplayer/mpnowplayinginfocenter) from [MediaPlayer](https://developer.apple.com/documentation/mediaplayer), updated by hand. Both are chosen once in `configure(server:)`.
- **Remote session:** The `RemoteMediaSessionExtension` target receives commands on iOS 27 and forwards them to Nafyn Unity, a companion playback surface, over `NafynUnitySocket`.
- **Restore:** The queue and position are saved and restored paused at launch. A restored song counts toward play statistics (`PlayTracker`) only once it actually starts. `stop()` and sign-out clear the saved state.
- **Previews:** Catalog previews play on a separate `AVPlayer` (`PreviewPlayer`), so they never touch statistics, the queue or Unity. Starting real playback stops them.

## Navigation and presentation

`Navigator` is an `@Observable` singleton holding the current tab, one navigation stack per tab (`[Tabs: [Paths]]`) and the active sheet. Destinations are a `Paths` enum, each with a `view` property. Tab roots are Library, Requests and Search, inside a [`.sidebarAdaptable`](https://developer.apple.com/documentation/swiftui/tabviewstyle/sidebaradaptable) `TabView`. The Now Playing screen is a full-screen cover whose presentation state is mirrored into local `@State` in `RootView`, so the zoom transition keeps its source geometry. Card covers zoom into the detail screen they open (`CardZoom`, [`matchedTransitionSource`](https://developer.apple.com/documentation/swiftui/view/matchedtransitionsource(id:in:configuration:)) with a shared namespace), and only when the card is on screen at push time. Web links open in an in-app sheet through a custom `openURL` environment action.

## Adaptive layout (iPhone, iPhone Duo, iPad)

The layout branches on the window, never on the device. The code never reads [`UIDevice.userInterfaceIdiom`](https://developer.apple.com/documentation/uikit/uidevice), `UIDevice.orientation` or [`UIScreen.main`](https://developer.apple.com/documentation/uikit/uiscreen). It uses `horizontalSizeClass`, `verticalSizeClass` and geometry readers. Fold-specific APIs ([`ArrangementView`](https://developer.apple.com/documentation/swiftui/arrangementview), reserved regions, hinge changes) are iOS 27.1 and are gated with `#available` and a plain fallback. Two-pane screens go through `SplitPanes` and `AdaptiveDetail`, which become an `HStack` or a single column where the fold API is absent. Grids of cards use `FoldGrid`, which leaves a gap at the hinge. Content columns are width-capped through `.contentColumn()`, and Now Playing has a landscape layout, a wide layout for half-folded or regular-width windows, and a compact layout for phones.

## Live Activities, push and extensions

- **Push:** `PushManager` owns notification permission (requested lazily), the APNs token, and registration of the device and [Live Activity](https://developer.apple.com/documentation/activitykit) tokens with the server, with retry on failure and on foreground. Notifications use [UserNotifications](https://developer.apple.com/documentation/usernotifications). Taps are routed through `DeepLink`. Foreground banners are suppressed when the user is already on the relevant screen.
- **Live Activities** are started by the server through push-to-start, never locally. They use [ActivityKit](https://developer.apple.com/documentation/activitykit). Their attribute types are a contract with the server: type names and `releaseAt` are Unix-seconds `TimeInterval`, never `Date`.
- **`NafynNotificationService`** is a [`UNNotificationServiceExtension`](https://developer.apple.com/documentation/usernotifications/unnotificationserviceextension) that attaches cover art to incoming notifications. Alert strings live in `Localizable.xcstrings` under `NAFYN_*` keys.
- **`NafynWidgets`** is built with [WidgetKit](https://developer.apple.com/documentation/widgetkit) and hosts both [Live Activities](https://developer.apple.com/documentation/activitykit).

## App Intents, Siri and Spotlight

Entities (`SongEntity`, `AlbumEntity`, `ArtistEntity`, `PlaylistEntity`, and the generic `LibraryItemEntity`) conform to [`AppEntity`](https://developer.apple.com/documentation/appintents/appentity) and expose only the signed-in user's own library, through `LibraryCatalog`. Shortcuts are declared with [`AppShortcutsProvider`](https://developer.apple.com/documentation/appintents/appshortcutsprovider); the intents themselves come from the [App Intents](https://developer.apple.com/documentation/appintents) framework. Siri never waits for the network: `LibraryCatalog` serves an on-disk snapshot, refreshes it in the background, and only the first request after sign-in waits. Spoken names are matched by `LibrarySearch`, which ignores accents, case and punctuation. Every intent Siri can run returns a dialog. `SpotlightIndexer` donates tracks and albums to the `NafynLibrary` index through [Core Spotlight](https://developer.apple.com/documentation/corespotlight), downloads their covers to disk first, and removes entries when items are deleted. Intent strings are localized in `Localizable.xcstrings` and shortcut phrases in `AppShortcuts.xcstrings`.

## Library, downloads and sharing

Library lists are paginated (`Paginator`) and searchable with [`.searchable`](https://developer.apple.com/documentation/swiftui/view/searchable(text:placement:prompt:)) and a sort menu. Search and sort are sent to the server, and downloaded tracks are merged in and sorted locally. Long-press menus come from one builder, `libraryItemMenu`, so the same actions appear everywhere. Deleting an item also removes its download, queue entry and Spotlight entry. Covers are loaded by `CoverArtLoader`, which resolves the server's relative art paths with authentication and retries with growing pauses. Images for sharing (track, album, lyrics) are rendered at 9:16 with [`ImageRenderer`](https://developer.apple.com/documentation/swiftui/imagerenderer).

## Design system and conventions

- Tokens (`DTColor`, `DTFont`, `DTRadius`, `DTSpacing`, `DTMotion`) follow `DESIGN.md` from the web repository, which is the design source of truth. Custom serif fonts are registered at launch with [`CTFontManagerRegisterFontsForURL`](https://developer.apple.com/documentation/coretext/ctfontmanagerregisterfontsforurl(_:_:_:)) and scale with Dynamic Type.
- Loading uses `AsyncContentView` for single fetches and placeholder-driven skeletons for first paint. Skeletons never fetch, and their covers never load.
- Menus, toolbars and sheets have explicit tinting, sheet backgrounds and row styling so they match the rest of the app. Haptics use [`sensoryFeedback`](https://developer.apple.com/documentation/swiftui/view/sensoryfeedback(_:trigger:)) and [UIKit](https://developer.apple.com/documentation/uikit) feedback generators.
- A hidden warm-up view mounts [`List`](https://developer.apple.com/documentation/swiftui/list), [`.swipeActions`](https://developer.apple.com/documentation/swiftui/view/swipeactions(edge:allowsfullswipe:content:)) and `.searchable` during the launch spinner, moving UIKit's first-use cost out of the first user interaction.
- Performance guidance followed across the code base: [Performance and metrics](https://developer.apple.com/documentation/xcode/performance-and-metrics).

## Dependencies and API references

| Package | Usage | Source |
| --- | --- | --- |
| Safyn | Networking client for the Nafyn server API | [lumaa-dev/Safyn](https://github.com/lumaa-dev/Safyn) |
| union-gestures | Gesture utilities | [unionst/union-gestures](https://github.com/unionst/union-gestures) |
| union-haptics | Haptics utilities | [unionst/union-haptics](https://github.com/unionst/union-haptics) |
| union-scroll | Scroll utilities | [unionst/union-scroll](https://github.com/unionst/union-scroll) |
| union-toast | Toast UI | [unionst/union-toast](https://github.com/unionst/union-toast) |
| DiscogsKit | Public Discogs collection import | [The-Amber-Team/DiscogsKit](https://github.com/The-Amber-Team/DiscogsKit) |
